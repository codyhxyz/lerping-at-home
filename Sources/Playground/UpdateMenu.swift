import AppKit

// MARK: - Menu bar remote and app-menu updates

/// All builds have the playback remote. Only checkout builds have the
/// release script, so only those get Screen Saver Updates in the app menu.
///
/// Updates are in-app, the Sparkle shape — no background daemon. (A LaunchAgent
/// briefly existed on 2026-09-16; it was ripped out the same day. Chrome and
/// Office update that way, but a personal tool should not plant invisible
/// processes.) The playground checks on launch and every four hours while it
/// runs; when a newer GitHub Release exists it downloads the prebuilt saver
/// zip and installs it, silently. The work itself stays in
/// `scripts/release-update.sh`; this is the scheduler, the switch, and the
/// button.
///
/// Delivery is prebuilt artifacts from GitHub Releases — the standard shape —
/// not a source rebuild on the machine: no checkout update, no compiler
/// needed. The release tag is the version; the bundle's LerpBuild stamp must
/// equal it, and the signature must verify, or the install is refused.
///
/// It lives in the playground because the playground is the only component
/// that is always a real app process — the saver runs inside `legacyScreenSaver`
/// and cannot own a status item, and its sandbox could not reach the network
/// anyway.
///
/// Automatic updates are on by default. Turning the toggle off stops the
/// background checks; it is the supported off-switch.
@MainActor
final class PlaygroundMenus: NSObject, NSMenuDelegate {
    static func make(for controller: PlaygroundWindowController) -> PlaygroundMenus {
        let root: URL?
        switch RepoLocation.settled() {
        case let .found(_, foundRoot, _): root = foundRoot
        case .standalone, .missing, .unset: root = nil
        }
        let item = PlaygroundMenus(repoRoot: root, controller: controller)
        item.showRemote()
        if root != nil {
            UpdateSettings.registerDefaults()
            // A leftover agent would double-install beside the in-app checks.
            UpdateAgent.removeLegacyLaunchAgent()
            item.installUpdatesMenu()
            item.beginAutomaticChecks()
        }
        return item
    }

    private let repoRoot: URL?
    private weak var controller: PlaygroundWindowController?
    private var statusItem: NSStatusItem?
    private var checkItem: NSMenuItem?
    private var toggleItem: NSMenuItem?
    private var checkTimer: Timer?
    private var checkRunning = false

    private init(repoRoot: URL?, controller: PlaygroundWindowController) {
        self.repoRoot = repoRoot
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

    /// On by default: a check shortly after launch, then every four hours while
    /// the app runs. Each check is skipped when the toggle is off. Installing
    /// a release never touches the playground itself: replacing it unattended
    /// could discard unsaved editor state.
    private func beginAutomaticChecks() {
        checkTimer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) {
            [weak self] _ in MainActor.assumeIsolated { self?.performCheck(announce: false) }
        }
        checkTimer?.tolerance = 10 * 60
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            self?.performCheck(announce: false)
        }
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
        let holder = appMenu.insertItem(withTitle: "Screen Saver Updates", action: nil,
                                        keyEquivalent: "", at: 1)
        let menu = NSMenu(title: holder.title)
        menu.autoenablesItems = false
        holder.submenu = menu

        let check = NSMenuItem(title: "Check for Updates", action: #selector(checkForUpdates(_:)),
                               keyEquivalent: "")
        check.target = self
        menu.addItem(check)
        checkItem = check

        let toggle = NSMenuItem(title: "Automatic Updates", action: #selector(toggleAutomatic(_:)),
                                keyEquivalent: "")
        toggle.target = self
        toggle.state = UpdateSettings.isEnabled ? .on : .off
        menu.addItem(toggle)
        toggleItem = toggle

        menu.addItem(.separator())

        let log = NSMenuItem(title: "Show Update Log", action: #selector(showLog(_:)), keyEquivalent: "")
        log.target = self
        menu.addItem(log)
    }

    // MARK: Actions

    /// Manual check: always runs, always reports.
    @objc private func checkForUpdates(_ sender: Any?) {
        performCheck(announce: true)
    }

    /// The toggle is a plain default flip — no daemon to enroll or unload.
    /// Turning it back on checks soon, so re-enabling does not wait four hours.
    @objc private func toggleAutomatic(_ sender: Any?) {
        UpdateSettings.isEnabled.toggle()
        toggleItem?.state = UpdateSettings.isEnabled ? .on : .off
        if UpdateSettings.isEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.performCheck(announce: false)
            }
        }
    }

    @objc private func showLog(_ sender: Any?) {
        let url = UpdateAgent.logURL
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        // The macOS 26 SDK made withApplicationAt non-optional, so the
        // longer open(_:withApplicationAt:...) call no longer compiles
        // with nil. This is the same thing: open with the default app.
        NSWorkspace.shared.open(url)
    }

    // MARK: Checking

    /// Check the installed copy each time: a signed DMG can replace a local
    /// build while the playground is running. Never change the user's toggle.
    private func performCheck(announce: Bool) {
        guard !checkRunning, let repoRoot else { return }
        if !announce, !UpdateSettings.isEnabled { return }
        let script = repoRoot.appendingPathComponent("scripts/release-update.sh")
        guard FileManager.default.isExecutableFile(atPath: script.path) else {
            if announce {
                let alert = NSAlert()
                alert.messageText = "Updater not in this checkout"
                alert.informativeText = "This checkout predates scripts/release-update.sh. " +
                    "Pull the latest and try again."
                alert.runModal()
            }
            return
        }
        checkRunning = true
        checkItem?.title = "Checking for Updates…"
        checkItem?.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = UpdateAgent.check(script: script)
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkRunning = false
                self.checkItem?.title = "Check for Updates"
                self.checkItem?.isEnabled = true
                if announce { self.showOutcome(outcome) }
            }
        }
    }

    // MARK: Outcome UI

    private func showOutcome(_ outcome: UpdateOutcome) {
        let alert = NSAlert()
        switch outcome {
        case .localBuild:
            alert.messageText = "Local screen saver build"
            alert.informativeText = "Use make saver to update this build. Automatic updates apply only to signed releases."
        case .upToDate(let build):
            alert.messageText = "Already up to date"
            alert.informativeText = "No newer screen saver release is available for \(build)."
        case .updated(let build):
            alert.messageText = "Saver updated"
            alert.informativeText = "The new build (\(build)) is installed and takes effect " +
                "the next time the screen saver runs."
        case .skipped(let reason):
            alert.messageText = "Update skipped"
            alert.informativeText = reason
        case .failed(let reason):
            alert.messageText = "Update failed"
            alert.informativeText = "\(reason)\n\nShow Update Log has the details."
        }
        alert.runModal()
    }
}

// MARK: - The toggle

/// On by default: `registerDefaults` runs before the first read, so a fresh
/// machine checks for updates without anyone writing a preference.
enum UpdateSettings {
    private static let key = "LerpAutoUpdateEnabled"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [key: true])
    }

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// MARK: - Running the updater

/// The update itself lives in `scripts/release-update.sh`; this is process
/// plumbing, the log location, and cleanup of the retired LaunchAgent.
enum UpdateAgent {
    static let label = "com.hergenroeder.lerping.autoupdate"

    static func check(script: URL) -> UpdateOutcome {
        // Only suppress make saver's ad-hoc install. All other cases, including
        // missing or duplicate copies, still go through the release checks.
        let relative = "Library/Screen Savers/Lerping@Home.saver"
        let home = FileManager.default.homeDirectoryForCurrentUser
        let saver = home.appendingPathComponent(relative)
        if !FileManager.default.fileExists(atPath: "/" + relative),
           FileManager.default.fileExists(atPath: saver.appendingPathComponent("Contents/Info.plist").path) {
            let signature = run("/usr/bin/codesign", ["-dv", saver.path])
            let lines = signature.output.split(separator: "\n")
            if signature.succeeded && lines.contains("Identifier=com.hergenroeder.lerping")
                && lines.contains("Signature=adhoc") {
                return .localBuild
            }
        }
        let result = run("/bin/bash", [script.path])
        let line = result.output.split(separator: "\n").first { $0.hasPrefix("LERP_RESULT=") }
        return UpdateOutcome.from(line.map(String.init) ?? "")
    }

    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/LerpingAutoUpdate.log")
    }

    /// Removes the LaunchAgent from the brief 2026-09-16 daemon experiment,
    /// when present. Updates are in-app now; a leftover agent would run the
    /// same script on its own schedule. Idempotent.
    static func removeLegacyLaunchAgent() {
        _ = run("/bin/launchctl", ["bootout", "gui/\(Darwin.getuid())/\(label)"])
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
        try? FileManager.default.removeItem(at: plist)
    }

    @discardableResult
    static func run(_ launchPath: String, _ args: [String]) -> (succeeded: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (false, "")
        }
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus == 0, output)
    }
}

// MARK: - Reading the result

/// Local preflight or the script's single `LERP_RESULT=` stdout line.
enum UpdateOutcome {
    case localBuild
    case upToDate(build: String)
    case updated(build: String)
    case skipped(reason: String)
    case failed(reason: String)

    /// `LERP_RESULT=up-to-date BUILD=v1.2.3`, `LERP_RESULT=updated BUILD=…`,
    /// `LERP_RESULT=skipped REASON=…`, `LERP_RESULT=failed REASON=…`.
    /// Anything unrecognized is a failure: the script always prints exactly
    /// one well-formed line, so a missing one means it never got there.
    static func from(_ line: String) -> UpdateOutcome {
        let fields = line.split(separator: " ")
        func token(for key: String) -> String {
            fields.first(where: { $0.hasPrefix(key + "=") })
                .map { String($0.dropFirst(key.count + 1)) } ?? ""
        }
        // REASON is always the last field and may contain spaces: everything
        // after "REASON=" belongs to it. BUILD tags never contain spaces.
        func rest(for key: String) -> String {
            guard let range = line.range(of: key + "=") else { return "" }
            return String(line[range.upperBound...])
        }
        switch token(for: "LERP_RESULT") {
        case "up-to-date": return .upToDate(build: token(for: "BUILD"))
        case "updated":    return .updated(build: token(for: "BUILD"))
        case "skipped":    return .skipped(reason: rest(for: "REASON"))
        case "failed":     return .failed(reason: rest(for: "REASON"))
        default:           return .failed(reason: "the updater produced no result")
        }
    }
}
