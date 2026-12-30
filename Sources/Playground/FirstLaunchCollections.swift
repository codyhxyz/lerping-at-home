import AppKit

/// The small window over the main one on the first launch, for a workspace
/// that nothing has been chosen for yet. Discover is the way back to it.
final class FirstLaunchCollections: NSWindowController, NSWindowDelegate {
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
    private let strip: DiscoverCollections
    private lazy var button = Chrome.button("", target: self, action: #selector(pressed))

    init(model: DiscoverModel, over parent: NSWindow) {
        self.model = model
        strip = DiscoverCollections(model)
        let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? parent.frame
        let height = min(DiscoverController.tallest, screen.height * 0.9).rounded(), footer: CGFloat = 52
        let width = min(screen.width * 0.9, CollectionStripLayout.width(
            showing: 2, height: height - footer - 28 - 1, summaries: model.collections.map(\.collection.summary)))
        let window = NSWindow(contentRect: NSRect(x: screen.midX - width / 2, y: screen.midY - height / 2,
                                                  width: width, height: height - 28),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Install Collections"
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.contentMinSize = NSSize(width: strip.minimumSize.width, height: strip.minimumSize.height + footer)
        super.init(window: window)
        window.delegate = self
        button.controlSize = .large
        button.font = .systemFont(ofSize: 13)
        button.keyEquivalent = "\r"
        let root = NSStackView(views: [strip, NSBox.separator(),
                                       Chrome.bar([Chrome.flexible(), button], height: footer)])
        root.orientation = .vertical
        root.alignment = .width
        root.distribution = .fill
        root.spacing = 0
        window.contentView = root
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: DiscoverModel.changed, object: model)
        update()
        parent.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        strip.appear(again: false)
        window.makeFirstResponder(strip.firstView)
        UserDefaults.standard.set(true, forKey: Self.shownKey)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func update() { button.title = model.hasInstalledAny ? "Done" : "Install Recommended" }

    @objc private func pressed() {
        if model.hasInstalledAny { close() } else { model.installRecommended() }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        window.parent?.removeChildWindow(window)
        model.keepEverything()
        onClose?()
    }
}
