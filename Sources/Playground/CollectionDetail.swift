import AppKit

/// The page of one collection or screensaver: its poster and words, its one
/// button, and what is in it as tiles that play when they are pointed at.
///
/// A tile plays only what is already on this Mac. Nothing from the internet is
/// compiled because somebody looked at a page.
final class CollectionDetail: NSView, DiscoverPage {
    var onOpen: ((LerpRotationEntry) -> Void)?

    let minimumSize = DiscoverController.oneCard
    var firstView: NSView? { scroll }

    private struct Cell {
        let tile: RotationTile
        let opinion: OpinionControl?
    }

    private final class Page: NSView {
        override var isFlipped: Bool { true }
    }

    private let model: DiscoverModel
    private let preview: RotationPreviewPlayer
    private lazy var thumbnails = RotationThumbnails(
        searchURLs: RepoLocation.searchURLs,
        readOnlyDirectories: RotationThumbnails.bundledDirectories() + RotationThumbnails.installedSaverDirectories())

    private let scroll = NSScrollView()
    private let page = Page()
    private let notice = CollectionNoticeView()
    private let poster = CollectionPosterView()
    private let title = CollectionDetail.words(size: 22, weight: .semibold, .labelColor)
    private let byline = CollectionDetail.words(size: 12, .secondaryLabelColor)
    private let summary = CollectionDetail.words(size: 13, .labelColor)
    private let problem = CollectionDetail.words(size: 12, EditorTheme.error)
    private let control = CollectionControlView()
    private let opinion: OpinionControl

    private var id: Community.ListingID?
    private var item: DiscoverItem?
    private var cells: [Cell] = []
    /// What the cells were made from.
    private var made: [String]?
    private var loading: Task<Void, Never>?

    init(_ model: DiscoverModel, preview: RotationPreviewPlayer) {
        self.model = model
        self.preview = preview
        opinion = OpinionControl(model.community)
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = NSScroller.preferredScrollerStyle == .overlay
        scroll.documentView = page
        scroll.contentView.postsBoundsChangedNotifications = true
        [poster, title, byline, summary, problem, control, opinion].forEach(page.addSubview)
        fill(with: scroll)
        fill(with: notice)
        control.onPress = { [weak self] in
            if let self, let item { self.model.press(item) }
        }
        notice.onPress = { [weak self] in self?.load() }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh), name: DiscoverModel.changed, object: model)
        center.addObserver(self, selector: #selector(refresh), name: Community.changed, object: model.community)
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                           object: scroll.contentView)
    }

    required init?(coder: NSCoder) { nil }

    private static func words(size: CGFloat, weight: NSFont.Weight = .regular, _ color: NSColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: "")
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    // MARK: What it is about

    /// Without an `item`, one is asked for.
    func show(_ id: Community.ListingID, item: DiscoverItem?) {
        loading?.cancel()
        self.id = id
        self.item = item
        made = nil
        poster.poster = .waiting
        scroll.contentView.setBoundsOrigin(.zero)
        if item == nil { load() } else { showItem() }
    }

    func appear(again: Bool) {}

    func disappear() {
        loading?.cancel()
        thumbnails.cancel()
        id = nil
        item = nil
    }

    private func load() {
        guard let id else { return }
        notice.notice = .loading
        scroll.isHidden = true
        loading = Task {
            do {
                let found = try await model.item(id)
                guard !Task.isCancelled else { return }
                item = found
                showItem()
            } catch {
                guard !Task.isCancelled else { return }
                notice.notice = .message(error.localizedDescription, button: "Retry")
            }
        }
    }

    private func showItem() {
        guard let id, let item else { return }
        notice.notice = nil
        scroll.isHidden = false
        opinion.listing = id
        refresh()
        model.posters.find(for: item, in: model.catalog) { [weak self] in
            if self?.id == id { self?.poster.poster = $0 }
        }
    }

    // MARK: Showing it

    @objc private func refresh() {
        guard let id, item != nil else { return }
        // Installing it, or taking it off this Mac, changes what there is to
        // play. What was fetched stays good for the rest.
        if let local = model.local(id) { item = local }
        guard let item else { return }
        let collection = item.collection
        title.stringValue = collection.title
        poster.title = collection.title
        summary.stringValue = collection.summary
        problem.stringValue = model.problem(with: id) ?? ""
        let installs = model.community.knownCounts(of: id)?.installs ?? 0
        byline.stringValue = [collection.author, installs == 0 ? "" : installs == 1 ? "1 install"
            : installs.formatted(.number.notation(.compactName)) + " installs"]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        for field in [byline, summary, problem] { field.isHidden = field.stringValue.isEmpty }
        control.subject = collection.title
        control.value = model.control(for: item)

        let shaders = model.catalog.shaders
        let pieces = collection.items.map { item -> (LerpCollectionItem, LerpShader?) in (item, shaders.named(item.look.shader)) }
        let recipe = pieces.map { item, shader in
            [item.title, item.look.key, shader.map { "\($0.source.hashValue) \(model.isInWorkspace($0))" } ?? ""]
                .joined(separator: "\u{1}")
        }
        if recipe != made {
            made = recipe
            makeCells(pieces)
        }
        needsLayout = true
    }

    private func makeCells(_ pieces: [(LerpCollectionItem, LerpShader?)]) {
        preview.stop()
        cells.forEach {
            $0.tile.removeFromSuperview()
            $0.opinion?.removeFromSuperview()
        }
        var jobs: [RotationThumbnails.Job] = []
        var waiting: [LerpRotationEntry: [RotationTile]] = [:]
        cells = pieces.map { item, shader in
            let look = shader.flatMap { item.looks(of: $0).first }
            let tile = RotationTile(entry: look ?? item.look, shaderTitle: item.title,
                                    size: RotationTile.size(width: 150), showsRotationBadge: false)
            tile.summary = ""
            page.addSubview(tile)
            guard let shader, let look else {
                tile.placeholder = ""
                tile.isLive = false
                return Cell(tile: tile, opinion: nil)
            }
            jobs.append(.init(entry: look, shader: shader))
            waiting[look, default: []].append(tile)
            tile.onHover = { [weak self] tile, inside in
                guard let self else { return }
                if inside, tile.window?.isKeyWindow == true { preview.want(tile, shader: shader) }
                else { preview.leave(tile) }
            }
            if model.isInWorkspace(shader) { tile.onOpen = { [weak self] in self?.onOpen?($0) } }
            // One that came inside a collection has no page of its own to be
            // voted on, and the presets of one screensaver share its page.
            guard id?.kind == .collection, let listing = Community.ListingID(builtIn: shader) else {
                return Cell(tile: tile, opinion: nil)
            }
            let opinion = OpinionControl(model.community, listing: listing)
            page.addSubview(opinion)
            return Cell(tile: tile, opinion: opinion)
        }
        thumbnails.start(jobs, onImage: { entry, image in waiting[entry]?.forEach { $0.image = image } },
                         onProgress: { _, _ in }, onFinished: {})
    }

    @objc private func scrolled() { preview.stop() }

    // MARK: Layout

    override func layout() {
        super.layout()
        guard item != nil else { return }
        let inset: CGFloat = 24, width = scroll.contentSize.width, room = width - 2 * inset
        guard room > 0 else { return }

        let isWide = width >= 600
        let posterWidth = isWide ? 220 : min(240, room)
        poster.frame = NSRect(x: inset, y: 20, width: posterWidth, height: (posterWidth * 1.5).rounded())
        let x = isWide ? poster.frame.maxX + inset : inset
        var y = isWide ? poster.frame.minY : poster.frame.maxY + 18
        let column = min(560, width - inset - x)
        for (field, below) in [(title, 4), (byline, 12), (summary, 8), (problem, 8)] as [(NSTextField, CGFloat)]
        where !field.isHidden {
            // A label's text starts two points inside its frame.
            let height = field.sizeThatFits(NSSize(width: column + 4, height: .greatestFiniteMagnitude)).height
            field.frame = NSRect(x: x - 2, y: y, width: column + 4, height: height.rounded(.up))
            y = field.frame.maxY + below
        }
        y += 8
        let button = control.intrinsicContentSize, pill = opinion.fittingSize
        control.frame = NSRect(x: x, y: y, width: button.width, height: button.height)
        let isBeside = button.width + 12 + pill.width <= column
        opinion.frame = NSRect(x: isBeside && button.width > 0 ? x + button.width + 12 : x,
                               y: isBeside ? y + ((button.height - pill.height) / 2).rounded() : y + button.height + 10,
                               width: pill.width, height: pill.height)
        y = max(poster.frame.maxY, control.frame.maxY, opinion.frame.maxY) + 28

        let gap: CGFloat = 18, tile = RotationTile.size(width: 150)
        let columns = max(1, Int((room + gap) / (tile.width + gap)))
        let hasOpinions = cells.contains { $0.opinion != nil }
        let row = tile.height + (hasOpinions ? PlayerStyle.height + 6 : 0) + gap
        for (index, cell) in cells.enumerated() {
            let origin = NSPoint(x: inset + CGFloat(index % columns) * (tile.width + gap), y: y + CGFloat(index / columns) * row)
            cell.tile.frame = NSRect(origin: origin, size: tile)
            // The picture starts four points inside its tile.
            cell.opinion?.frame = NSRect(origin: NSPoint(x: origin.x + 4, y: origin.y + tile.height + 6),
                                         size: cell.opinion!.fittingSize)
        }
        let rows = (cells.count + columns - 1) / columns
        page.frame = NSRect(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, y + CGFloat(rows) * row + 6))
    }
}
