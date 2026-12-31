import AppKit

/// The app people download carries the screensaver. Opening it puts the
/// screensaver where macOS looks for one, and opening a newer app replaces it.
enum SaverInstall {
    enum Outcome: String { case first, updated, kept }

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Screen Savers")
    }

    @MainActor
    static func onLaunch(_ controller: PlaygroundWindowController) {
        guard let carried = LerpBundleResources.carriedSaver?.bundleURL else { return }
        // Off the main thread: opened straight from the disk image, it is a
        // copy of several hundred megabytes and not a clone.
        Task.detached(priority: .userInitiated) {
            let result = Result {
                try adoptPacks(from: folder.appendingPathComponent(carried.lastPathComponent))
                return try install(carried, into: folder)
            }
            await MainActor.run {
                controller.resumePacks()
                switch result {
                case .success(.first): controller.afterWelcome { offerSettings(over: controller.window) }
                case .success: break
                case .failure(let error): NSApp.presentError(error)
                }
            }
        }
    }

    /// A version from before there were packs carried what they hold. It is
    /// kept, and not downloaded again.
    private static func adoptPacks(from old: URL) throws {
        for (slug, name) in [("splats", "Splats"), ("simready", LerpSimReady.bundledFolder)] {
            let carried = old.appendingPathComponent("Contents/Resources").appendingPathComponent(name)
            guard let pack = LerpPacks.catalog[slug], FileManager.default.fileExists(atPath: carried.path) else { continue }
            try LerpPackStore.live.adopt(pack, for: slug, from: carried)
        }
    }

    /// Leaves alone one that is as new, and one whose stamp is not a version:
    /// that is a build somebody made from a checkout.
    static func install(_ carried: URL, into folder: URL) throws -> Outcome {
        let files = FileManager.default
        let target = folder.appendingPathComponent(carried.lastPathComponent)
        let replaces = files.fileExists(atPath: target.path)
        if replaces {
            guard let old = version(of: target), let new = version(of: carried),
                  new.compare(old, options: .numeric) == .orderedDescending else { return .kept }
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appendingPathComponent(carried.lastPathComponent)
        try files.copyItem(at: carried, to: copy)
        // The app was approved when it was opened. What it installs is not a
        // second download for macOS to ask about.
        for path in [copy.path] + (files.subpaths(atPath: copy.path) ?? []).map({ copy.path + "/" + $0 }) {
            removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
        if replaces { _ = try files.replaceItemAt(target, withItemAt: copy) } else { try files.moveItem(at: copy, to: target) }
        // A saver that is already loaded goes on being the old one until its host ends.
        let stop = Process()
        stop.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        stop.arguments = ["-9", "-x", "legacyScreenSaver"]
        try stop.run()
        stop.waitUntilExit()
        return replaces ? .updated : .first
    }

    /// `0.1.0` of a release's `v0.1.0`, and nil for a build from a checkout.
    static func version(of saver: URL) -> String? {
        guard let data = try? Data(contentsOf: saver.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let stamp = info["LerpBuild"] as? String,
              stamp.range(of: #"^v\d+(\.\d+)+$"#, options: .regularExpression) != nil else { return nil }
        return String(stamp.dropFirst())
    }

    /// macOS lets nobody but the user choose the screensaver.
    @MainActor
    private static func offerSettings(over window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "Choose Lerping@Home as your screensaver"
        let pane: String
        if #available(macOS 26, *) {
            alert.informativeText = "In System Settings, open Wallpaper, click Screen Saver… and pick Lerping@Home."
            pane = "com.apple.Wallpaper-Settings.extension"
        } else {
            alert.informativeText = "In System Settings, open Screen Saver and pick Lerping@Home."
            pane = "com.apple.ScreenSaver-Settings.extension"
        }
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        let answer = { (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:\(pane)")!) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: answer) } else { answer(alert.runModal()) }
    }
}
