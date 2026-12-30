import AppKit

/// Like, dislike and favorite, as one pill of the player bar's family. The
/// numbers are other people's, so there are none until the server has given
/// some, none at zero, and never one for dislikes.
final class OpinionControl: NSStackView {
    /// What it is an opinion of. Nil hides it: the user's own screensavers have
    /// no page to vote on.
    var listing: Community.ListingID? { didSet { if listing != oldValue { refresh() } } }

    private let community: any CommunityService
    private let like = OpinionButton("hand.thumbsup", "Like")
    private let dislike = OpinionButton("hand.thumbsdown", "Dislike")
    private let favorite = OpinionButton("heart", "Favorite")

    init(_ community: any CommunityService, listing: Community.ListingID? = nil) {
        self.community = community
        self.listing = listing
        super.init(frame: .zero)
        spacing = 0
        wantsLayer = true
        layer?.cornerRadius = PlayerStyle.height / 2
        layer?.backgroundColor = PlayerStyle.fill.cgColor
        setHuggingPriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Opinion")
        for button in [like, dislike, favorite] {
            button.target = self
            button.action = #selector(pressed(_:))
            addArrangedSubview(button)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)),
                                               name: Community.changed, object: community)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    private func refresh() {
        isHidden = listing == nil
        guard let listing else { return }
        let opinion = community.opinion(of: listing), counts = community.knownCounts(of: listing)
        like.show(isOn: opinion.vote == .like, count: counts?.likes ?? 0)
        dislike.show(isOn: opinion.vote == .dislike, count: 0)
        favorite.show(isOn: opinion.favorite, count: counts?.favorites ?? 0)
    }

    @objc private func changed(_ note: Notification) {
        guard let listing, (note.userInfo?[Community.changedIDs] as? Set<Community.ListingID>)?.contains(listing) == true
        else { return }
        refresh()
        // Every control for this listing hears of it; the one on screen in the
        // key window is the one to say so.
        if let error = note.userInfo?[Community.changedError] as? Error, window?.isKeyWindow == true { report(error) }
    }

    @objc private func pressed(_ sender: OpinionButton) {
        guard let listing else { return }
        var opinion = community.opinion(of: listing)
        switch sender {
        case like: opinion.vote = opinion.vote == .like ? .none : .like
        case dislike: opinion.vote = opinion.vote == .dislike ? .none : .dislike
        default: opinion.favorite.toggle()
        }
        do { try community.setOpinion(opinion, of: listing) } catch { report(error) }
        refresh()
    }

    private func report(_ error: Error) {
        guard let window, window.attachedSheet == nil else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }
}

/// One of the three: a symbol, filled and in the accent when it is the user's
/// own word, and a count when there is one.
private final class OpinionButton: PlayerPill {
    private let symbol: String
    private let word: String
    private var isOn = false
    private var count = 0

    init(_ symbol: String, _ word: String) {
        self.symbol = symbol
        self.word = word
        super.init(frame: .zero)
        toolTip = word
        // The family draws no focus ring, but its others all have a menu item.
        focusRingType = .exterior
        setAccessibilityRole(.checkBox)
        show(isOn: false, count: 0)
    }

    required init?(coder: NSCoder) { nil }

    func show(isOn: Bool, count: Int) {
        self.isOn = isOn
        self.count = count
        setAccessibilityLabel(count > 0 ? "\(word), \(count)" : word)
        setAccessibilityValue(isOn ? 1 : 0)
        invalidateIntrinsicContentSize()
        restyle()
    }

    private var ink: NSColor { isOn ? InspectorStyle.accent : EditorTheme.text.withAlphaComponent(hovered ? 1 : 0.8) }

    private var number: NSAttributedString? {
        guard count > 0 else { return nil }
        return NSAttributedString(string: count.formatted(.number.notation(.compactName)), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: ink])
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 30 + (number.map { $0.size().width + 3 } ?? 0).rounded(.up), height: PlayerStyle.height)
    }

    override func restyle() {
        title = ""
        layer?.backgroundColor = (pressed ? PlayerStyle.fillPressed : hovered ? PlayerStyle.fillHover : .clear).cgColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            .applying(.init(paletteColors: [ink]))
        guard let icon = NSImage(systemSymbolName: isOn ? symbol + ".fill" : symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        icon.draw(in: NSRect(x: 15 - icon.size.width / 2, y: (bounds.height - icon.size.height) / 2,
                             width: icon.size.width, height: icon.size.height),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        if let number { number.draw(at: NSPoint(x: 26, y: (bounds.height - number.size().height) / 2)) }
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: PlayerStyle.height / 2, yRadius: PlayerStyle.height / 2).fill()
    }
}
