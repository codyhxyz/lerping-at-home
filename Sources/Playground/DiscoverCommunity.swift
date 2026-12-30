import AppKit

/// Discover's Community: what other people have made, a page at a time.
/// Nothing is fetched until it is first shown.
final class DiscoverCommunity: NSView, DiscoverPage {
    private enum Order: Int, CaseIterable {
        case top, new, favorites
        var title: String { ["Top", "New", "Favorites"][rawValue] }
    }

    private enum Entry {
        case item(DiscoverItem)
        /// A favorite whose page could not be had, and why.
        case missing(Community.ListingID, String)

        var id: Community.ListingID {
            switch self {
            case .item(let item): return item.id
            case .missing(let id, _): return id
            }
        }
    }

    private enum Phase: Equatable {
        case idle, loading, loaded
        case failed(String)
    }

    var onOpen: ((DiscoverItem) -> Void)?
    /// Publish a collection, or the screensaver named.
    var onPublish: ((_ screensaver: String?) -> Void)?
    var onSubmissions: (() -> Void)?

    private let model: DiscoverModel
    private let kind = NSSegmentedControl(labels: ["Collections", "Screensavers"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let order = NSSegmentedControl(labels: Order.allCases.map(\.title), trackingMode: .selectOne,
                                           target: nil, action: nil)
    private let search = NSSearchField()
    private lazy var publish = Chrome.button("Publish…", target: self, action: #selector(pressedPublish))
    private lazy var submissions = Chrome.button("My Submissions…", target: self, action: #selector(pressedSubmissions))
    private let strip = CollectionStripView()
    private let notice = CollectionNoticeView()

    private var entries: [Entry] = []
    private var next: String?
    private var phase = Phase.idle
    private var loading: Task<Void, Never>?
    private var loadedAt = Date.distantPast
    private var typing: DispatchWorkItem?
    private var query = ""

    let minimumSize = DiscoverController.oneCard
    var firstView: NSView? { strip }

    private var shownKind: Community.Kind { kind.selectedSegment == 1 ? .screensaver : .collection }
    private var shownOrder: Order { Order(rawValue: order.selectedSegment) ?? .top }

    init(_ model: DiscoverModel) {
        self.model = model
        super.init(frame: .zero)
        for (control, name) in [(kind, "Kind"), (order, "Order")] {
            control.segmentStyle = .capsule
            control.controlSize = .small
            control.selectedSegment = 0
            control.target = self
            control.action = #selector(choose)
            control.setAccessibilityLabel(name)
        }
        search.placeholderString = "Search"
        search.controlSize = .small
        search.font = .systemFont(ofSize: 11)
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(typed)

        strip.onOpen = { [weak self] id in self?.open(id) }
        strip.onPress = { [weak self] id in self?.press(id) }
        strip.onNeedPoster = { [weak self] id in self?.findPoster(for: id) }
        strip.onNearEnd = { [weak self] in self?.loadMore() }
        strip.onTail = { [weak self] in self?.loadMore(retrying: true) }
        notice.onPress = { [weak self] in
            guard let self else { return }
            if case .failed = phase { reload() } else { onPublish?(nil) }
        }

        let results = NSView()
        results.fill(with: strip)
        results.fill(with: notice)
        let stack = NSStackView(views: [FlowBar([kind, order, publish, submissions], filling: search), results])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        fill(with: stack)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(modelChanged), name: DiscoverModel.changed, object: model)
        center.addObserver(self, selector: #selector(opinionChanged), name: Community.changed, object: model.community)
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Loading

    func appear(again: Bool) {
        // Coming back from a page keeps the place. Coming back to the tab after
        // a while is asking what is new.
        guard phase == .idle || !again && Date().timeIntervalSince(loadedAt) > 60 else { return show() }
        reload()
        // Asked for once the user is here, and remembered for the built-in
        // pages. They are blank without it, which is all there is to say.
        let community = model.community
        let builtIn = model.catalog.shipped.compactMap(Community.ListingID.init(builtIn:))
            + model.collections.map(\.id).filter(\.path.isBuiltIn)
        Task { _ = try? await community.counts(for: builtIn) }
    }

    @objc private func choose() { reload() }

    @objc private func typed() {
        typing?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let words = search.stringValue.trimmingCharacters(in: .whitespaces)
            guard words != query else { return }
            query = words
            reload()
        }
        typing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func reload() {
        entries = []
        next = nil
        loadedAt = Date()
        strip.scrollToBeginning()
        fetch()
    }

    private func loadMore(retrying: Bool = false) {
        guard next != nil, phase == .loaded || retrying else { return }
        fetch()
    }

    /// The first page, or the one after what is here.
    private func fetch() {
        loading?.cancel()
        phase = .loading
        show()
        let (kind, query, cursor) = (shownKind, query, next)
        let sort: Community.Sort? = switch shownOrder {
        case .top: .top
        case .new: .new
        case .favorites: nil
        }
        loading = Task {
            do {
                if let sort {
                    let page = try await model.community.listings(kind: kind, sort: sort, query: query, cursor: cursor)
                    guard !Task.isCancelled else { return }
                    // Votes move listings between pages while they are read.
                    var known = Set(entries.map(\.id))
                    entries += page.listings.filter { known.insert($0.id).inserted }.compactMap(DiscoverItem.init).map(Entry.item)
                    next = page.next
                } else {
                    let found = await favorites(kind, matching: query)
                    guard !Task.isCancelled else { return }
                    entries = found
                    next = nil
                }
                phase = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
            show()
        }
    }

    /// The user's own, by title. Each is fetched by itself, so one that has
    /// been withdrawn says so on its card and does not take the rest with it.
    private func favorites(_ kind: Community.Kind, matching query: String) async -> [Entry] {
        var found: [Entry] = []
        await withTaskGroup(of: Entry.self) { group in
            for id in model.community.favorites(kind) {
                group.addTask { @MainActor [model] in
                    do { return .item(try await model.item(id)) } catch { return .missing(id, error.localizedDescription) }
                }
            }
            for await entry in group { found.append(entry) }
        }
        func title(_ entry: Entry) -> String {
            if case .item(let item) = entry { return item.collection.title }
            return entry.id.path.description
        }
        return found
            .filter { entry in
                guard !query.isEmpty else { return true }
                var words = title(entry) + " " + entry.id.path.description
                if case .item(let item) = entry { words += " " + item.collection.summary }
                return words.localizedCaseInsensitiveContains(query)
            }
            .sorted { (title($0), $0.id.description) < (title($1), $1.id.description) }
    }

    // MARK: Showing

    @objc private func modelChanged() { if window?.isVisible == true, phase != .idle { show() } }

    /// One was favorited, or no longer is, on its own page.
    @objc private func opinionChanged() {
        guard shownOrder == .favorites, phase == .loaded, query.isEmpty,
              Set(entries.map(\.id)) != Set(model.community.favorites(shownKind)) else { return }
        fetch()
    }

    private func show() {
        publish.isEnabled = shownKind == .collection || !own.isEmpty
        var tail: CollectionNotice?
        notice.notice = nil
        switch phase {
        case .idle: break
        case .loading: if entries.isEmpty { notice.notice = .loading } else if next != nil { tail = .loading }
        case .failed(let why):
            let said = CollectionNotice.message(why, button: "Retry")
            if entries.isEmpty { notice.notice = said } else { tail = said }
        case .loaded: if entries.isEmpty { notice.notice = nothing }
        }
        let cards = entries.map { entry -> CollectionStripView.Card in
            switch entry {
            case .item(let item): return model.card(for: item)
            case .missing(let id, let why):
                return .init(id: id.description, title: id.path.description, summary: "",
                             control: .button("Retry", prominent: false), problem: why)
            }
        }
        strip.show(cards.isEmpty ? [] : [.init(title: nil, cards: cards)], tail: tail)
    }

    private var nothing: CollectionNotice {
        if !query.isEmpty { return .message("No results", button: nil) }
        if shownOrder == .favorites { return .message("No favorites", button: nil) }
        guard shownKind == .collection else { return .message("No screensavers yet", button: nil) }
        return .message("No collections yet", button: "Publish…")
    }

    // MARK: Publishing

    /// The screensavers the user could publish.
    private var own: [LerpShader] { model.catalog.shaders.filter { $0.origin == .personal } }

    @objc private func pressedPublish() {
        guard shownKind == .screensaver else { onPublish?(nil); return }
        let menu = NSMenu()
        for shader in own {
            let item = menu.addItem(withTitle: shader.cardTitle, action: #selector(choseScreensaver), keyEquivalent: "")
            item.target = self
            item.representedObject = shader.name
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: publish.isFlipped ? publish.bounds.maxY + 4 : -4), in: publish)
    }

    @objc private func choseScreensaver(_ sender: NSMenuItem) { onPublish?(sender.representedObject as? String) }

    @objc private func pressedSubmissions() { onSubmissions?() }

    // MARK: Cards

    private func entry(_ id: String) -> Entry? { entries.first { $0.id.description == id } }

    private func open(_ id: String) { if case .item(let item)? = entry(id) { onOpen?(item) } }

    private func press(_ id: String) {
        switch entry(id) {
        case .item(let item)?: model.press(item)
        case .missing?: reload()
        case nil: break
        }
    }

    private func findPoster(for id: String) {
        guard case .item(let item)? = entry(id) else { return strip.setPoster(.missing(nil), for: id) }
        model.posters.find(for: item, in: model.catalog) { [weak self] in self?.strip.setPoster($0, for: id) }
    }
}

/// Controls in a row that wraps when the window is too thin for them. The last
/// takes what width is left.
private final class FlowBar: NSView {
    private let controls: [NSView]
    private let filler: NSView
    private lazy var height = heightAnchor.constraint(equalToConstant: 48)
    private static let inset: CGFloat = 24, gap: CGFloat = 10, row: CGFloat = 24, least: CGFloat = 90, most: CGFloat = 240

    init(_ controls: [NSView], filling filler: NSView) {
        self.controls = controls
        self.filler = filler
        super.init(frame: .zero)
        (controls + [filler]).forEach(addSubview)
        height.isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let right = bounds.width - Self.inset
        var x = Self.inset, y: CGFloat = 12
        for control in controls + [filler] {
            let fit = control.fittingSize
            let least = control === filler ? Self.least : fit.width
            if x + least > right, x > Self.inset { (x, y) = (Self.inset, y + Self.row + 6) }
            let width = control === filler ? max(Self.least, min(Self.most, right - x)) : fit.width
            control.frame = NSRect(x: x, y: y + ((Self.row - fit.height) / 2).rounded(), width: width, height: fit.height)
            x += width + Self.gap
        }
        let wanted = y + Self.row
        if height.constant != wanted { height.constant = wanted }
    }
}
