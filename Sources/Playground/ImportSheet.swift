import AppKit

/// A read-only review; neither opening the sheet nor closing it writes anything.
enum ImportSheet {
    enum Action { case close, preview(ImportReviewMatch), add([ImportReviewMatch]), show(LerpCollection) }

    static func present(_ summary: ImportReviewSummary, on window: NSWindow, then done: @escaping (Action) -> Void) {
        let alert = NSAlert()
        alert.messageText = placard(summary.title, limit: 120)
        alert.informativeText = "Quarantine review. Only matching installed looks can be used. Nothing from this import will be installed or run."
        let matches = summary.matches, homes = summary.homes
        var choices: [(title: String, action: Action)] = [("Close", .close)]
        if let first = matches.first {
            choices.append((matches.count == 1 ? "Preview Safe Look" : "Preview First Safe Look", .preview(first)))
            choices.append(("Add Eligible Looks to Rotation", .add(matches)))
        }
        if let home = homes.first { choices.append(("Show \(home.title)", .show(home))) }
        for choice in choices { alert.addButton(withTitle: choice.title) }
        alert.buttons[0].keyEquivalent = "\r"
        let text = (["Artist: " + (summary.authors.isEmpty ? "Not provided" : summary.authors.joined(separator: ", ")),
                     summary.lineage, "License: " + (summary.license ?? "Not provided"), "",
                     "\(matches.count) eligible · \(summary.items.filter { $0.match == nil && $0.home == nil }.count) unavailable"
                        + (homes.isEmpty ? "" : " · \(summary.items.filter { $0.home != nil }.count) not installed")]
                    .compactMap { $0 }.map { placard($0, limit: 300) }
                    + summary.items.map { "\n\(placard($0.title, limit: 120))\n\(placard($0.detail, limit: 160))" })
                    .joined(separator: "\n")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 460, height: 180)
        scroll.borderType = .bezelBorder
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isRichText = false
            view.isAutomaticLinkDetectionEnabled = false
            view.textContainerInset = NSSize(width: 9, height: 9)
            view.font = .systemFont(ofSize: 12)
            view.string = text
            view.scrollToBeginningOfDocument(nil)
        }
        alert.accessoryView = scroll
        alert.beginSheetModal(for: window) { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            done(choices.indices.contains(index) ? choices[index].action : .close)
        }
    }

    static func preview(_ entry: LerpRotationEntry, of shader: LerpShader, on window: NSWindow,
                        then done: @escaping () -> Void) throws {
        let frame = NSRect(x: 0, y: 0, width: 460, height: 295)
        guard let render = LerpMetalView(frame: frame, mode: .still) else { throw PreviewError.unavailable }
        render.config = LerpMetalView.Config(shaderName: nil, renderScale: 1, shuffleInterval: .infinity)
        guard render.show(entry, of: shader) else { throw PreviewError.unavailable }
        let alert = NSAlert()
        alert.messageText = "Safe Preview · \(entry.key)"
        alert.informativeText = "A preview of the installed look. Your workspace and rotation are unchanged."
        alert.accessoryView = render
        alert.addButton(withTitle: "Done")
        alert.beginSheetModal(for: window) { _ in
            render.stop()
            done()
        }
        render.start()
        render.renderOnce()
    }

    private enum PreviewError: LocalizedError {
        case unavailable
        var errorDescription: String? { "The installed look could not be rendered." }
    }

    /// Keep untrusted placard text on one line and prevent bidi formatting
    /// controls from impersonating the sheet’s own labels or status.
    private static func placard(_ raw: String, limit: Int) -> String {
        let scalars = raw.unicodeScalars.prefix(limit).map { scalar -> String in
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) { return " " }
            return String(scalar)
        }
        return scalars.joined()
    }
}
