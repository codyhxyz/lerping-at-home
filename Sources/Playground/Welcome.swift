import AppKit

/// The window over the main one on the first launch, and in Help after that:
/// what there is to install, the app's own first and other people's after it.
///
/// It leads by its buttons alone. One of them is blue at a time, and is what
/// Return does: a collection's own until that is installed or on its way, then
/// Continue, which goes to the next. The sidebar goes anywhere at any time.
final class Welcome: NSWindowController, NSWindowDelegate {
    private static let shownKey = "InstallCollectionsShown"

    /// Without a record nothing was chosen, and the first collection installed
    /// is then the only one. That question is put once, to somebody new: for
    /// anyone who was asked, or was here before there was a window to ask them,
    /// what they have is the answer.
    static func settle(_ rotation: UserDefaults?, library: ShaderLibrary) {
        guard UserDefaults.standard.bool(forKey: shownKey) || OpeningShader.remembered() != nil else { return }
        do { try RotationStore.keepEverything(catalog: library.discover().rotationEntries(), defaults: rotation) }
        catch { NSApp.presentError(error) }
    }

    /// Only where no rotation was ever stored, and only once.
    static func isDue(_ rotation: UserDefaults?) -> Bool {
        !RotationStore.hasRecord(in: rotation) && !UserDefaults.standard.bool(forKey: shownKey)
    }

    var onClose: (() -> Void)?
    private let model: DiscoverModel
    private let sidebar: WelcomeSidebar
    private let showcase: Showcase
    private let titleLabel = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private let control = CollectionControlView()
    private lazy var back = Chrome.button("Back", target: self, action: #selector(goBack))
    private lazy var done = Chrome.button("Done", target: self, action: #selector(finish))
    private lazy var next = Chrome.button("Continue", target: self, action: #selector(goOn))

    init(model: DiscoverModel, over parent: NSWindow) {
        self.model = model
        sidebar = WelcomeSidebar(model)
        showcase = Showcase(model)
        let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? parent.frame
        let size = NSSize(width: min(1080, screen.width * 0.9), height: min(780, screen.height * 0.9))
        let window = NSWindow(contentRect: NSRect(x: (screen.midX - size.width / 2).rounded(), y: (screen.midY - size.height / 2).rounded(),
                                                  width: size.width, height: size.height),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Welcome to Lerping@Home"
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 760, height: 560)
        super.init(window: window)
        window.delegate = self
        build(window)
        sidebar.onChoose = { [weak self] in self?.show($0) }
        sidebar.onStep = { [weak self] in self?.showcase.step($0) }
        sidebar.onReturn = { [weak self] in self?.pressDefault() }
        showcase.onChange = { [weak self] in self?.update() }
        control.onPress = { [weak self] in
            guard let self, let item = sidebar.chosen else { return }
            self.model.press(item)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: DiscoverModel.changed, object: model)
    }

    required init?(coder: NSCoder) { nil }

    func present(over parent: NSWindow) {
        guard let window else { return }
        model.reload()
        sidebar.start()
        if window.parent == nil { parent.addChildWindow(window, ordered: .above) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(sidebar.list)
        UserDefaults.standard.set(true, forKey: Self.shownKey)
    }

    private func build(_ window: NSWindow) {
        titleLabel.font = .systemFont(ofSize: 26, weight: .bold)
        summary.font = .systemFont(ofSize: 13)
        for label in [titleLabel, summary] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let words = NSStackView(views: [titleLabel, summary])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 3
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let header = NSStackView(views: [words, Chrome.flexible(), control])
        header.alignment = .centerY
        header.spacing = 16

        for button in [back, done, next] {
            button.controlSize = .large
            button.font = .systemFont(ofSize: 13)
        }
        let footer = NSStackView(views: [back, Chrome.flexible(), done, next])
        footer.spacing = 10

        let detail = NSView()
        for view in [header, showcase, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            detail.addSubview(view)
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: detail.leadingAnchor, constant: 24),
                                         view.trailingAnchor.constraint(equalTo: detail.trailingAnchor, constant: -24)])
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: detail.topAnchor, constant: 38),
            showcase.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 16),
            footer.topAnchor.constraint(equalTo: showcase.bottomAnchor, constant: 16),
            footer.bottomAnchor.constraint(equalTo: detail.bottomAnchor, constant: -18),
        ])

        let side = NSViewController(), main = NSViewController()
        side.view = sidebar
        main.view = detail
        let split = NSSplitViewController()
        let sideItem = NSSplitViewItem(sidebarWithViewController: side)
        sideItem.canCollapse = false
        sideItem.minimumThickness = 210
        sideItem.maximumThickness = 280
        split.addSplitViewItem(sideItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: main))
        let size = window.contentLayoutRect.size
        window.contentViewController = split
        window.setContentSize(size)
    }

    // MARK: Showing

    private func show(_ item: DiscoverItem) {
        showcase.show(item)
        update()
    }

    @objc private func update() {
        guard let item = sidebar.chosen else { return }
        titleLabel.stringValue = item.collection.title
        let problem = model.problem(with: item.id)
        let by = item.id.path.isBuiltIn ? "" : " By \(item.collection.author)."
        summary.stringValue = problem ?? item.collection.summary + by
        summary.toolTip = summary.stringValue
        summary.textColor = problem == nil ? .secondaryLabelColor : .systemRed
        control.subject = item.collection.title
        control.value = model.control(for: item)

        back.isHidden = sidebar.neighbor(-1) == nil
        let last = sidebar.neighbor(1) == nil
        done.isHidden = last || item.id.path.isBuiltIn
        // Something has to play.
        let bare = last && !model.hasInstalledAny && !model.isFetching
        next.title = !last ? "Continue" : bare ? "Install Recommended" : "Done"
        next.keyEquivalent = offers ? "" : "\r"
    }

    /// Whether the blue button is the collection's.
    private var offers: Bool {
        if case .button(_, prominent: true) = control.value { return true }
        return false
    }

    // MARK: Buttons

    private func pressDefault() { if offers { control.press() } else { goOn() } }

    @objc private func goBack() { sidebar.go(-1) }

    @objc private func goOn() {
        if sidebar.neighbor(1) != nil { sidebar.go(1) }
        else if model.hasInstalledAny || model.isFetching { close() }
        else { model.installRecommended() }
    }

    @objc private func finish() { close() }

    override func cancelOperation(_ sender: Any?) { close() }

    override func keyDown(with event: NSEvent) {
        if !sidebar.handle(event) { super.keyDown(with: event) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        window.parent?.removeChildWindow(window)
        showcase.stop()
        // What is on its way will be the first thing chosen.
        if !model.isFetching { model.keepEverything() }
        onClose?()
        onClose = nil
    }
}

// MARK: - The list

/// The app's collections, then everyone else's.
private final class WelcomeSidebar: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case heading(String, sorts: Bool)
        case item(DiscoverItem)
        /// Why there is nothing under a heading. One that can be tried again is pressed.
        case note(String, retries: Bool)
        var item: DiscoverItem? { if case .item(let item) = self { return item } else { return nil } }
    }

    final class List: NSTableView {
        var onKey: ((NSEvent) -> Bool)?
        override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    }

    let list = List()
    var onChoose: ((DiscoverItem) -> Void)?
    var onStep: ((Int) -> Void)?
    var onReturn: (() -> Void)?
    private(set) var chosen: DiscoverItem?

    private let model: DiscoverModel
    private var rows: [Row] = []
    private var posters: [Community.ListingID: NSImage] = [:]
    private var wanted = Set<Community.ListingID>()

    private var listings: [DiscoverItem] = []
    private var cursor: String?
    private var sort = Community.Sort.top
    private var loading: Task<Void, Never>?
    private var problem: String?

    init(_ model: DiscoverModel) {
        self.model = model
        super.init(frame: .zero)
        list.addTableColumn(NSTableColumn(identifier: .init("collection")))
        list.headerView = nil
        list.style = .sourceList
        list.rowSizeStyle = .custom
        list.floatsGroupRows = false
        list.allowsEmptySelection = true
        list.dataSource = self
        list.delegate = self
        list.target = self
        list.action = #selector(clicked)
        list.onKey = { [weak self] in self?.handle($0) ?? false }
        list.setAccessibilityLabel("Collections")
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        fill(with: scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: DiscoverModel.changed, object: model)
    }

    required init?(coder: NSCoder) { nil }

    func start() {
        chosen = nil
        rebuild()
        fetch(again: true)
        if let first = rows.compactMap(\.item).first { choose(first.id) }
    }

    func handle(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 123: onStep?(-1)
        case 124: onStep?(1)
        case 36, 76: onReturn?()
        default: return false
        }
        return true
    }

    // MARK: Going through it

    func neighbor(_ direction: Int) -> DiscoverItem? {
        let items = rows.compactMap(\.item)
        guard let at = items.firstIndex(where: { $0.id == chosen?.id }), items.indices.contains(at + direction) else { return nil }
        return items[at + direction]
    }

    func go(_ direction: Int) { if let item = neighbor(direction) { choose(item.id) } }

    private func choose(_ id: Community.ListingID) {
        guard let row = rows.firstIndex(where: { $0.item?.id == id }) else { return }
        list.selectRowIndexes([row], byExtendingSelection: false)
        list.scrollRowToVisible(row)
    }

    // MARK: Community

    private func fetch(again: Bool) {
        if again { (listings, cursor) = ([], nil) } else if cursor == nil || loading != nil { return }
        loading?.cancel()
        problem = nil
        loading = Task { [sort, cursor] in
            do {
                let page = try await model.community.listings(kind: .collection, sort: sort, query: "", cursor: cursor)
                guard !Task.isCancelled else { return }
                // Votes move listings between pages while they are read.
                var known = Set(listings.map(\.id))
                listings += page.listings.filter { known.insert($0.id).inserted }.compactMap(DiscoverItem.init)
                self.cursor = page.next
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
            loading = nil
            rebuild()
        }
        rebuild()
    }

    @objc private func sorted(_ sender: NSPopUpButton) {
        sort = sender.indexOfSelectedItem == 1 ? .new : .top
        fetch(again: true)
    }

    @objc private func clicked() {
        if rows.indices.contains(list.clickedRow), case .note(_, retries: true) = rows[list.clickedRow] { fetch(again: listings.isEmpty) }
    }

    // MARK: Rows

    private func rebuild() {
        rows = [.heading("Originals", sorts: false)] + model.collections.filter(\.id.path.isBuiltIn).map(Row.item)
        rows.append(.heading("Community", sorts: listings.count > 1))
        // One that is here is shown as it is here.
        rows += listings.map { Row.item(model.local($0.id) ?? $0) }
        if let problem { rows.append(.note(problem, retries: true)) }
        else if listings.isEmpty { rows.append(.note(loading == nil ? "No collections yet" : "Loading…", retries: false)) }
        let id = chosen?.id
        list.reloadData()
        if let id, let row = rows.firstIndex(where: { $0.item?.id == id }) {
            list.selectRowIndexes([row], byExtendingSelection: false)
        } else if id != nil, let first = rows.compactMap(\.item).first {
            choose(first.id)
        }
    }

    /// Progress comes in by the percent, so rows are changed where they are.
    @objc private func refresh() {
        guard window?.isVisible == true else { return }
        list.enumerateAvailableRowViews { _, row in
            guard rows.indices.contains(row), let item = rows[row].item else { return }
            (list.view(atColumn: 0, row: row, makeIfNecessary: false) as? WelcomeCell)?.state = state(of: item)
        }
    }

    private func state(of item: DiscoverItem) -> WelcomeCell.State {
        if case .progress(let done, _) = model.control(for: item) { return .progress(done) }
        return model.isInstalled(item) ? .installed : .none
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { if case .heading = rows[row] { return true } else { return false } }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].item != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .heading: 28
        case .item: 40
        case .note(let text, _): text.count > 28 ? 40 : 28
        }
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        if row >= rows.count - 2 { DispatchQueue.main.async { [weak self] in self?.fetch(again: false) } }
        switch rows[row] {
        case .heading(let title, let sorts):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            guard sorts else { return Self.row([label]) }
            let menu = NSPopUpButton()
            menu.addItems(withTitles: ["Top", "New"])
            menu.selectItem(at: sort == .new ? 1 : 0)
            menu.isBordered = false
            menu.controlSize = .small
            menu.font = .systemFont(ofSize: 11)
            menu.target = self
            menu.action = #selector(sorted)
            menu.setAccessibilityLabel("Order")
            return Self.row([label, Chrome.flexible(), menu])
        case .note(let text, _):
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = .systemFont(ofSize: 12)
            label.textColor = .tertiaryLabelColor
            label.isSelectable = false
            label.maximumNumberOfLines = 2
            return Self.row([label])
        case .item(let item):
            let cell = WelcomeCell()
            cell.textField?.stringValue = item.collection.title
            cell.state = state(of: item)
            cell.imageView?.image = posters[item.id]
            if wanted.insert(item.id).inserted {
                model.posters.find(for: item, in: model.catalog) { [weak self] in
                    guard let self, case .image(let image) = $0 else { return }
                    posters[item.id] = image
                    guard let row = rows.firstIndex(where: { $0.item?.id == item.id }) else { return }
                    (list.view(atColumn: 0, row: row, makeIfNecessary: false) as? WelcomeCell)?.imageView?.image = image
                }
            }
            return cell
        }
    }

    private static func row(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.alignment = .centerY
        let cell = NSTableCellView()
        cell.fill(with: stack)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard rows.indices.contains(list.selectedRow), let item = rows[list.selectedRow].item, item.id != chosen?.id else { return }
        chosen = item
        onChoose?(item)
    }
}

/// A picture, a name, and whether it is here.
private final class WelcomeCell: NSTableCellView {
    enum State: Equatable { case none, installed, progress(Double) }
    var state = State.none { didSet { if state != oldValue { update() } } }

    private let check = NSImageView(image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Installed")!)
    private let ring = NSProgressIndicator()

    init() {
        super.init(frame: .zero)
        let picture = WelcomePicture(), name = NSTextField(labelWithString: "")
        name.lineBreakMode = .byTruncatingTail
        name.font = .systemFont(ofSize: 13)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (imageView, textField) = (picture, name)
        check.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        check.contentTintColor = .secondaryLabelColor
        ring.style = .spinning
        ring.controlSize = .small
        ring.isIndeterminate = false
        ring.maxValue = 1
        let stack = NSStackView(views: [picture, name, Chrome.flexible(), check, ring])
        stack.alignment = .centerY
        stack.spacing = 9
        fill(with: stack)
        NSLayoutConstraint.activate([picture.widthAnchor.constraint(equalToConstant: 30), picture.heightAnchor.constraint(equalToConstant: 30)])
        update()
    }

    required init?(coder: NSCoder) { nil }

    private func update() {
        check.isHidden = state != .installed
        if case .progress(let done) = state {
            ring.isHidden = false
            ring.doubleValue = done
        } else { ring.isHidden = true }
    }
}

private final class WelcomePicture: NSImageView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        RotationTile.pictureBacking.setFill()
        path.fill()
        guard let image else { return }
        path.addClip()
        image.draw(in: bounds, from: CollectionPosterView.crop(image.size, filling: bounds.size), operation: .sourceOver,
                   fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
    }
}
