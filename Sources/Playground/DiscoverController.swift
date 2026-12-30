import AppKit

/// What fills Discover under its bar: a tab, or a page opened from one.
@MainActor
protocol DiscoverPage: NSView {
    var minimumSize: NSSize { get }
    /// What the keys go to first.
    var firstView: NSView? { get }
    /// `again` when it is coming back from a page that was opened from it.
    func appear(again: Bool)
    func disappear()
}

extension DiscoverPage {
    func disappear() {}
}

/// The Discover window: Collections, Community and Picks, and the page of one
/// collection or screensaver in their place, with a way back.
final class DiscoverController: NSWindowController, NSWindowDelegate {
    private enum Tab: String, CaseIterable {
        case collections, community, picks
        var title: String { rawValue.capitalized }
    }

    /// The least a strip of cards can be shown in.
    static let oneCard = NSSize(width: 300, height: 420)
    /// The most that is opened with: any taller, and posters are drawn larger
    /// than they were rendered.
    static let tallest: CGFloat = 860
    private static let barHeight: CGFloat = 46
    private static let tabKey = "DiscoverTab"
    private static let autosave = "LerpDiscoverWindow"

    /// Open a look in the editor. The window closes first.
    var onOpen: ((LerpRotationEntry) -> Void)?
    /// Publish a collection, or the screensaver named, from this window.
    var onPublish: ((_ screensaver: String?, NSWindow) -> Void)?
    /// Show what the user has published.
    var onSubmissions: ((NSWindow) -> Void)?
    /// A sheet on this window is done.
    var onSheetEnd: (() -> Void)?

    let picks: DiscoverPicks
    private let model: DiscoverModel
    private let collections: DiscoverCollections
    private let community: DiscoverCommunity
    private let detail: CollectionDetail
    /// One live view, lent to whichever tile is pointed at on any page.
    private let preview = RotationPreviewPlayer()
    private let tabs = NSSegmentedControl(labels: Tab.allCases.map(\.title), trackingMode: .selectOne,
                                          target: nil, action: nil)
    private lazy var back = Chrome.button("Back", target: self, action: #selector(goBack))
    private let body = NSView()
    private var shown: (any DiscoverPage)?
    /// The pages opened one from another. The last is the one that is shown.
    private var trail: [(id: Community.ListingID, item: DiscoverItem?)] = []

    private var tab: Tab {
        get { Tab(rawValue: UserDefaults.standard.string(forKey: Self.tabKey) ?? "") ?? .collections }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.tabKey) }
    }

    init(model: DiscoverModel) {
        self.model = model
        picks = DiscoverPicks(model, preview: preview)
        collections = DiscoverCollections(model)
        community = DiscoverCommunity(model)
        detail = CollectionDetail(model, preview: preview)
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let height = min(Self.tallest, screen.height * 0.9).rounded()
        let width = min(screen.width * 0.9, CollectionStripLayout.width(
            showing: 3, height: height - Self.barHeight, summaries: model.collections.map(\.collection.summary)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Discover"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true      // pages and cards come and go
        super.init(window: window)
        window.delegate = self
        window.center()
        window.setFrameAutosaveName(Self.autosave)
        build(window)
        picks.onOpen = { [weak self] in self?.open($0) }
        picks.onOpenPage = { [weak self] in self?.show($0.id, item: $0) }
        collections.onOpen = { [weak self] in self?.show($0.id, item: $0) }
        community.onOpen = { [weak self] in self?.show($0.id, item: $0) }
        community.onPublish = { [weak self] name in
            if let self, let window = self.window { onPublish?(name, window) }
        }
        community.onSubmissions = { [weak self] in
            if let self, let window = self.window { onSubmissions?(window) }
        }
        detail.onOpen = { [weak self] in self?.open($0) }
        detail.onOpenPage = { [weak self] in self?.show($0.id, item: $0) }
        model.onOpen = { [weak self] in self?.open($0) }
    }

    required init?(coder: NSCoder) { nil }

    private func build(_ window: NSWindow) {
        tabs.segmentStyle = .rounded
        tabs.target = self
        tabs.action = #selector(chooseTab)
        tabs.setAccessibilityLabel("Section")
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.keyEquivalent = "["
        back.keyEquivalentModifierMask = .command
        let root = NSStackView(views: [Chrome.bar([tabs, back, Chrome.flexible()], height: Self.barHeight), body])
        root.orientation = .vertical
        root.alignment = .width
        root.distribution = .fill
        root.spacing = 0
        window.contentView = root
    }

    // MARK: Going places

    /// Opens on the tab it was last on, or comes forward as it is.
    func present() {
        if window?.isVisible != true {
            refresh()
            show(page(tab), again: false)
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Opens on the page of one listing. Nothing is installed by it.
    func present(_ id: Community.ListingID) {
        if window?.isVisible != true { refresh() }
        trail = []
        show(id, item: model.local(id))
        window?.makeKeyAndOrderFront(nil)
    }

    private func refresh() {
        model.community.sendOpinions()
        model.forgetProblems()
        model.reload()
    }

    private func page(_ tab: Tab) -> any DiscoverPage {
        switch tab {
        case .collections: return collections
        case .community: return community
        case .picks: return picks
        }
    }

    private func show(_ id: Community.ListingID, item: DiscoverItem?) {
        trail.append((id, item))
        detail.show(id, item: item)
        show(detail, again: false)
    }

    private func show(_ page: any DiscoverPage, again: Bool) {
        preview.stop()
        if shown !== page {
            shown?.disappear()
            shown?.removeFromSuperview()
            shown = page
            body.fill(with: page)
        }
        tabs.selectedSegment = Tab.allCases.firstIndex(of: tab)!
        tabs.isHidden = page === detail
        back.isHidden = page !== detail
        makeRoom(for: page.minimumSize)
        page.appear(again: again)
        window?.makeFirstResponder(page.firstView)
    }

    /// Picks needs a wider window than one card does.
    private func makeRoom(for size: NSSize) {
        guard let window else { return }
        let least = NSSize(width: size.width, height: size.height + Self.barHeight)
        window.contentMinSize = least
        let now = window.contentLayoutRect.size
        guard now.width < least.width || now.height < least.height else { return }
        var frame = window.frame
        let taller = max(0, least.height - now.height)
        frame.size.width += max(0, least.width - now.width)
        frame.size.height += taller
        frame.origin.y -= taller
        // Back on the screen, if it grew off the right of it.
        if let screen = window.screen?.visibleFrame, frame.maxX > screen.maxX {
            frame.origin.x = min(frame.minX, max(screen.minX, screen.maxX - frame.width))
        }
        window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true)
    }

    @objc private func chooseTab() {
        tab = Tab.allCases[tabs.selectedSegment]
        show(page(tab), again: false)
    }

    @objc private func goBack() {
        trail.removeLast()
        guard let last = trail.popLast() else { return show(page(tab), again: true) }
        show(last.id, item: model.local(last.id) ?? last.item)
    }

    override func cancelOperation(_ sender: Any?) { if shown === detail { goBack() } }

    private func open(_ entry: LerpRotationEntry) {
        close()
        onOpen?(entry)
    }

    // MARK: Window

    func windowDidResignKey(_ notification: Notification) { preview.stop() }

    func windowDidEndSheet(_ notification: Notification) { onSheetEnd?() }

    func windowWillClose(_ notification: Notification) {
        preview.stop()
        trail = []
        shown?.disappear()
        shown?.removeFromSuperview()
        shown = nil
    }
}

extension NSView {
    func fill(with view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

extension NSBox {
    static func separator() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        return line
    }
}
