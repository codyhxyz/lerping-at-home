import AppKit

// MARK: - Menu bar remote and app-menu updates

/// All builds have the playback remote. The app people download also looks for
/// a newer release: soon after launch, once a day while it runs, and from the
/// app menu. A release is one app with its screensaver inside, so the user
/// replaces one thing and `SaverInstall` does the rest. Nothing is replaced
/// unattended: that could discard unsaved editor state.
@MainActor
final class PlaygroundMenus: NSObject, NSMenuDelegate {
    static func make(for controller: PlaygroundWindowController) -> PlaygroundMenus {
        let item = PlaygroundMenus(controller: controller)
        item.showRemote()
        if RepoLocation.isStandalone {
            item.installUpdatesMenu()
            item.beginAutomaticChecks()
        }
        return item
    }

    private weak var controller: PlaygroundWindowController?
    private var statusItem: NSStatusItem?
    private var toggleItem: NSMenuItem?
    private var checkTimer: Timer?

    private init(controller: PlaygroundWindowController) {
        self.controller = controller
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let controller else { return }
        menu.removeAllItems()
        @discardableResult
        func command(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = controller
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }

        let current = controller.currentEntry
        let name = current.shader.replacingOccurrences(of: "-", with: " ").localizedCapitalized
        let look = name + (current.preset.map { " · \($0)" } ?? "")
        menu.addItem(.sectionHeader(title: "Lerping@Home"))
        let title = look.count > 36 ? String(look.prefix(35)) + "…" : look
        let label = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        label.toolTip = look
        menu.addItem(.separator())

        let paused = controller.isPaused
        command(paused ? "Play" : "Pause", paused ? "play.fill" : "pause.fill",
                #selector(PlaygroundWindowController.togglePlayPause(_:)))
        let looks = controller.playableLooks
        let next = looks.contains(current) ? ShaderLibrary.step(in: looks, after: current, offset: 1) : looks.first
        let change = #selector(PlaygroundWindowController.openRemoteLook(_:))
        command("Next Look", "forward.end.fill", change).representedObject = next
        command("Shuffle", "shuffle", change).representedObject = looks.filter { $0 != current }.randomElement()
        menu.addItem(.separator())

        command("Preview Full Screen", "arrow.up.left.and.arrow.down.right",
                #selector(PlaygroundWindowController.toggleRemotePreview(_:)))
        let frame = MainMenu.frameMenu()
        frame.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: nil)
        frame.submenu?.delegate = controller
        menu.addItem(frame)
        command("Desktop Mode", "desktopcomputer", #selector(PlaygroundWindowController.toggleDesktopMode(_:)))
        menu.addItem(.separator())
        command("Open Playground", "macwindow", #selector(PlaygroundWindowController.showPlayground(_:)))
        command("Quit LerpPlayground", "power", #selector(PlaygroundWindowController.quitFromRemote(_:)))
    }

    // MARK: Automatic checks

    private func beginAutomaticChecks() {
        checkTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) {
            [weak self] _ in MainActor.assumeIsolated { self?.checkQuietly() }
        }
        checkTimer?.tolerance = 3600
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.checkQuietly() }
    }

    // MARK: Status item

    private func showRemote() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else {
            NSStatusBar.system.removeStatusItem(item)
            return
        }
        let image = NSImage(systemSymbolName: "sparkles.rectangle.stack",
                            accessibilityDescription: "Lerping@Home")
        image?.isTemplate = true
        button.image = image
        button.toolTip = "Lerping@Home"
        if image == nil { button.title = "L" }

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func installUpdatesMenu() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        let check = appMenu.insertItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates(_:)),
                                       keyEquivalent: "", at: 1)
        check.target = self
        let toggle = appMenu.insertItem(withTitle: "Check Automatically", action: #selector(toggleAutomatic(_:)),
                                        keyEquivalent: "", at: 2)
        toggle.target = self
        toggle.state = AppUpdate.isAutomatic ? .on : .off
        toggleItem = toggle
    }

    // MARK: Actions

    @objc private func toggleAutomatic(_ sender: Any?) {
        AppUpdate.isAutomatic.toggle()
        toggleItem?.state = AppUpdate.isAutomatic ? .on : .off
    }

    /// Always reports.
    @objc private func checkForUpdates(_ sender: Any?) {
        Task {
            do {
                let latest = try await AppUpdate.latest()
                if AppUpdate.isNewer(latest) { offer(latest) } else {
                    let alert = NSAlert()
                    alert.messageText = "You have the newest version"
                    alert.informativeText = "\(PlaygroundMain.name) \(AppUpdate.current)"
                    alert.runModal()
                }
            } catch { NSApp.presentError(error) }
        }
    }

    /// Speaks up once for each new version. Being offline is not news.
    private func checkQuietly() {
        guard AppUpdate.isAutomatic else { return }
        Task {
            guard let latest = try? await AppUpdate.latest(), AppUpdate.isNewer(latest),
                  AppUpdate.offered != latest else { return }
            offer(latest)
        }
    }

    private func offer(_ version: String) {
        AppUpdate.offered = version
        let alert = NSAlert()
        alert.messageText = "Version \(version) is available"
        alert.informativeText = "You have \(AppUpdate.current). Download it, then drag it to Applications to replace this one."
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(AppUpdate.download) }
    }
}

// MARK: - Releases

enum AppUpdate {
    private static let releases = "codyhxyz/lerping-at-home/releases/latest"
    static let download = URL(string: "https://github.com/\(releases)/download/LerpPlayground.dmg")!

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    static func isNewer(_ version: String) -> Bool { version.compare(current, options: .numeric) == .orderedDescending }

    /// The version of the newest release, without its tag's `v`.
    static func latest() async throws -> String {
        struct Release: Decodable { let tag_name: String }
        let (data, response) = try await URLSession.shared.data(from: URL(string: "https://api.github.com/repos/\(releases)")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    static var isAutomatic: Bool {
        get { UserDefaults.standard.object(forKey: "LerpAutoUpdateEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "LerpAutoUpdateEnabled") }
    }

    /// The version last offered, so that Later means later.
    static var offered: String? {
        get { UserDefaults.standard.string(forKey: "LerpUpdateOffered") }
        set { UserDefaults.standard.set(newValue, forKey: "LerpUpdateOffered") }
    }
}
