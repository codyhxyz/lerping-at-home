import AppKit

/// What the user has published and where each stands, with a way to change it
/// and the link to an approved one.
@MainActor
final class PublishSubmissions: NSWindowController {
    private let host: PublishHost
    private var listings: [Community.Submitted] = []
    private let rows = NSStackView()
    private let status = PublishSheet.problemLabel()

    static func show(on parent: NSWindow, host: PublishHost, note: String? = nil) {
        let sheet = PublishSubmissions(host: host)
        guard let window = sheet.window else { return }
        // The closure holds the sheet for as long as it is up.
        parent.beginSheet(window) { _ in withExtendedLifetime(sheet) {} }
        Task { await sheet.load(note) }
    }

    private init(host: PublishHost) {
        self.host = host
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 420, height: 240)
        super.init(window: window)

        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.contentView = TopClipView()
        scroll.documentView = rows
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            rows.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        ])
        status.maximumNumberOfLines = 2
        let done = Chrome.button("Done", target: self, action: #selector(done(_:)))
        done.keyEquivalent = "\u{1b}"
        window.contentView = Chrome.pane([
            Chrome.bar([Chrome.label("My Submissions", size: 13, color: EditorTheme.text), Chrome.flexible()]),
            scroll, Chrome.bar([status, Chrome.flexible(), done]),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private final class TopClipView: NSClipView {
        override var isFlipped: Bool { true }
    }

    // MARK: - The list

    private func say(_ text: String, isError: Bool = false) {
        status.stringValue = text
        status.toolTip = text.isEmpty ? nil : text
        status.textColor = isError ? EditorTheme.error : EditorTheme.dim
    }

    private func load(_ note: String?) async {
        say("Loading…")
        do {
            // Without a handle there are none, and asking would open an account.
            listings = try await host.service.handle() == nil ? [] : host.service.mySubmissions()
            say(note ?? (listings.isEmpty ? "Nothing yet" : ""), isError: note != nil)
        } catch { say(error.localizedDescription, isError: true) }
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, listing) in listings.enumerated() {
            let row = row(listing, index)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
    }

    private func row(_ listing: Community.Submitted, _ index: Int) -> NSView {
        let kind = listing.id.kind == .collection ? "Collection" : "Screensaver"
        let state: String
        switch listing.state {
        case .pending: state = "In review"
        case .approved: state = "Approved"
        case .rejected: state = "Rejected"
        }
        let title = Chrome.label(listing.title, size: 13, color: EditorTheme.text)
        let detail = Chrome.label("\(kind) · \(state)")
        let text = NSStackView(views: [title, detail])
        if let reason = listing.reason, !reason.isEmpty {
            let why = PublishSheet.problemLabel()
            why.stringValue = reason
            text.addArrangedSubview(why)
        }
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        // A long title is cut short rather than widening the window.
        for label in [title, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let copy = Chrome.button("Copy Link", target: self, action: #selector(copyLink(_:)))
        copy.isHidden = listing.state != .approved
        let update = Chrome.button("Update…", target: self, action: #selector(update(_:)))
        copy.tag = index
        update.tag = index
        let row = NSStackView(views: [text, Chrome.flexible(), copy, update])
        row.distribution = .fill
        row.spacing = 7
        row.edgeInsets = NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14)
        return row
    }

    @objc private func done(_ sender: Any?) {
        guard let window else { return }
        window.sheetParent?.endSheet(window)
    }

    @objc private func copyLink(_ sender: NSButton) {
        NSPasteboard.general.clearContents()
        let link = PublishDraft.link(to: listings[sender.tag].id).absoluteString
        if NSPasteboard.general.setString(link, forType: .string) { say("Copied") }
        else { say("Could not copy the link", isError: true) }
    }

    // MARK: - Changing one

    @objc private func update(_ sender: NSButton) {
        let listing = listings[sender.tag]
        sender.isEnabled = false
        say("Loading…")
        Task {
            defer { sender.isEnabled = true }
            do {
                let (draft, poster, shaders) = try await contents(of: listing)
                guard let window, let parent = window.sheetParent else { return }
                parent.endSheet(window)
                PublishSheet.update(draft, poster: poster, shaders: shaders, on: parent, host: host)
            } catch { say(error.localizedDescription, isError: true) }
        }
    }

    /// What is live, for an approved listing. The platform serves nothing of
    /// any other, so that comes from the copy kept when it was sent.
    private func contents(of listing: Community.Submitted) async throws -> (PublishDraft, CGImage?, PublishShaders) {
        let shaders = host.shaders()
        let sent = try PublishSent.standard.submission(of: listing.id)
        guard listing.state == .approved else {
            guard let sent else { throw PublishError("Sent from another Mac") }
            let draft = PublishDraft(updating: listing.id, title: sent.title, summary: sent.summary,
                                     license: sent.license, items: sent.items, in: shaders)
            let bytes = sent.poster.flatMap { sent.uploads[$0] }.flatMap { Data(base64Encoded: $0) }
            return (draft, bytes.flatMap { PublishPoster.image(CGImageSourceCreateWithData($0 as CFData, nil)) }, shaders)
        }
        let live = try await host.service.listing(listing.id)
        let poster = try await host.service.poster(for: live)
        return (PublishDraft(updating: listing.id, title: live.title, summary: live.summary,
                             license: sent?.license, items: live.items, in: shaders),
                poster?.cgImage(forProposedRect: nil, context: nil, hints: nil), shaders)
    }
}
