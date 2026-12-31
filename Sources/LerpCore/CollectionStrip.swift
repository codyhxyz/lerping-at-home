import AppKit

// Collections as tall cards in a strip that scrolls sideways and never up and
// down. Discover, the first-launch window and `LerpPreview
// --collections-snapshot` all draw this one view.
//
// A card is two spaces. The poster is the picture, and nothing is drawn over
// it. Under it, apart, are the words and one button: where you decide whether
// you want that picture around.
//
// Everything here is handed values and answers through closures. It knows no
// store, no network and nothing about what installing means, which is what lets
// it be drawn without a window.

// MARK: - Where everything goes

/// The strip's geometry, apart from its views so it can be checked by number.
/// Document coordinates, flipped.
public struct CollectionStripLayout: Equatable {
    /// The two are equal on purpose: in a window one card wide the next card
    /// starts exactly at the edge, rather than showing a sliver of itself.
    public static let margin: CGFloat = 24, gap: CGFloat = 24
    /// Between two runs, with a rule down the middle.
    static let runGap: CGFloat = 57
    static let smallestCard: CGFloat = 120
    static let mostSummaryLines = 3
    static let summaryLine: CGFloat = 15
    static let buttonHeight: CGFloat = 28

    private static let top: CGFloat = 18, headingHeight: CGFloat = 18, belowHeading: CGFloat = 12
    private static let belowPoster: CGFloat = 14, titleHeight: CGFloat = 20, belowTitle: CGFloat = 3
    private static let aboveButton: CGFloat = 12, bottom: CGFloat = 22

    public struct Card: Equatable {
        public var poster, title, summary, button: NSRect
    }
    public struct Run: Equatable {
        public var minX, maxX: CGFloat
    }

    public let viewport: NSSize
    public let cards: [Card]
    public let runs: [Run]
    /// The slot after the last card, when there is something to say there.
    public let tail: NSRect?
    public let headingY: CGFloat
    public let summaryLines: Int
    public let contentWidth: CGFloat
    /// The offsets it comes to rest at: a card at the leading margin, or the end.
    public let stops: [CGFloat]

    /// `fits` says whether every summary fits this many lines at this width. The
    /// lines are the same for every card, so the buttons line up.
    public init(viewport: NSSize, runs counts: [Int], hasHeadings: Bool, hasTail: Bool = false,
                fits: (_ lines: Int, _ width: CGFloat) -> Bool) {
        self.viewport = viewport
        let above = Self.top + (hasHeadings ? Self.headingHeight + Self.belowHeading : 0)
        func below(_ lines: Int) -> CGFloat {
            Self.belowPoster + Self.titleHeight + Self.belowTitle + CGFloat(lines) * Self.summaryLine
                + Self.aboveButton + Self.buttonHeight + Self.bottom
        }
        // As tall as there is room for, until the window is narrower than that
        // card: then as wide as there is room for.
        func width(_ lines: Int) -> CGFloat {
            max(Self.smallestCard, min((viewport.height - above - below(lines)) / 1.5,
                                       viewport.width - 2 * Self.margin)).rounded(.down)
        }
        var lines = 1
        while lines < Self.mostSummaryLines, !fits(lines, width(lines)) { lines += 1 }
        summaryLines = lines
        let cardWidth = width(lines), posterHeight = (cardWidth * 1.5).rounded()
        let slack = max(0, viewport.height - above - posterHeight - below(lines))
        headingY = (slack / 2).rounded(.down) + Self.top
        let posterY = headingY - Self.top + above

        var cards: [Card] = [], runs: [Run] = []
        var x = Self.margin
        for count in counts where count > 0 {
            if let last = runs.last { x = last.maxX + Self.runGap }
            let start = x
            for _ in 0..<count {
                let poster = NSRect(x: x, y: posterY, width: cardWidth, height: posterHeight)
                let title = NSRect(x: x, y: poster.maxY + Self.belowPoster, width: cardWidth, height: Self.titleHeight)
                let summary = NSRect(x: x, y: title.maxY + Self.belowTitle, width: cardWidth,
                                     height: CGFloat(lines) * Self.summaryLine)
                cards.append(Card(poster: poster, title: title, summary: summary,
                                  button: NSRect(x: x, y: summary.maxY + Self.aboveButton,
                                                 width: cardWidth, height: Self.buttonHeight)))
                x += cardWidth + Self.gap
            }
            runs.append(Run(minX: start, maxX: x - Self.gap))
        }
        self.cards = cards
        self.runs = runs
        tail = hasTail ? NSRect(x: x, y: posterY, width: cardWidth, height: posterHeight) : nil
        let last = tail?.maxX ?? runs.last?.maxX
        let content = last.map { $0 + Self.margin } ?? 0
        contentWidth = content
        let end = max(0, content - viewport.width)
        let starts = cards.map { min($0.poster.minX - Self.margin, end) } + [end]
        stops = Array(Set(starts)).sorted()
    }

    public var maxOffset: CGFloat { max(0, contentWidth - viewport.width) }

    /// How wide a window this tall has to be to show `count` cards with these
    /// summaries, which decide how tall a poster can be and so how wide.
    public static func width(showing count: CGFloat, height: CGFloat, summaries: [String]) -> CGFloat {
        let one = CollectionStripLayout(viewport: NSSize(width: CGFloat.greatestFiniteMagnitude, height: height),
                                        runs: [1], hasHeadings: true, fits: CollectionStripView.fit(summaries))
        let card = one.cards[0].poster.width
        return (2 * margin + count * card + max(0, count - 1).rounded(.up) * gap).rounded()
    }

    /// The first card that is not cut off at the leading edge.
    func leadingCard(at offset: CGFloat) -> Int? {
        cards.firstIndex { $0.poster.minX >= offset - 0.5 } ?? cards.indices.last
    }

    func isWhole(_ index: Int, at offset: CGFloat) -> Bool {
        let poster = cards[index].poster
        return poster.minX >= offset - 0.5 && poster.maxX <= offset + viewport.width + 0.5
    }

    /// The nearest place to rest with the whole of a card on screen.
    func offset(showing index: Int, from offset: CGFloat) -> CGFloat {
        let poster = cards[index].poster
        let leading = min(poster.minX - Self.margin, maxOffset)
        if poster.minX - Self.margin < offset { return leading }
        let trailing = poster.maxX + Self.margin - viewport.width
        guard trailing > offset else { return offset }
        return stops.first { $0 >= trailing - 0.5 && $0 <= leading } ?? leading
    }

    /// Where a scroll that went from `start` to `offset` comes to rest: on in
    /// the direction it was going, unless it hardly went anywhere.
    func rest(at offset: CGFloat, from start: CGFloat) -> CGFloat {
        let travelled = offset - start
        guard abs(travelled) > (cards.first?.poster.width ?? 0) * 0.1 else {
            return stops.min { abs($0 - offset) < abs($1 - offset) } ?? 0
        }
        return travelled > 0 ? stops.first { $0 >= offset - 1 } ?? maxOffset : stops.last { $0 <= offset + 1 } ?? 0
    }

    func stop(after offset: CGFloat, by direction: Int) -> CGFloat {
        direction > 0 ? stops.first { $0 > offset + 1 } ?? maxOffset : stops.last { $0 < offset - 1 } ?? 0
    }

    /// Where a run's heading is on screen. It stays at the leading edge for as
    /// long as any of its run is there, so a window one card wide still says
    /// which run that card is in.
    func headingX(of run: Int, width: CGFloat, at offset: CGFloat) -> CGFloat {
        min(max(runs[run].minX - offset, Self.margin), runs[run].maxX - width - offset)
    }
}

// MARK: - The poster

public enum CollectionPoster {
    case waiting
    case image(NSImage)
    /// There is no picture, so the title takes its place. The words say why,
    /// when there should have been one.
    case missing(String?)
}

/// A picture that fills its frame, cropping whatever is left over.
public final class CollectionPosterView: NSView {
    static let cornerRadius: CGFloat = 10

    public var poster = CollectionPoster.waiting { didSet { needsDisplay = true } }
    public var title = "" { didSet { if title != oldValue { needsDisplay = true } } }
    /// Setting this is what makes it a button.
    public var onPress: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    public override var isFlipped: Bool { true }

    /// The part of an image that fills `frame`, in the image's own coordinates.
    static func crop(_ image: NSSize, filling frame: NSSize) -> NSRect {
        guard image.width > 0, image.height > 0, frame.width > 0, frame.height > 0 else { return .zero }
        let scale = max(frame.width / image.width, frame.height / image.height)
        let size = NSSize(width: frame.width / scale, height: frame.height / scale)
        return NSRect(x: (image.width - size.width) / 2, y: (image.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        RotationTile.pictureBacking.setFill()
        path.fill()
        switch poster {
        case .waiting: break
        case .image(let image):
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            // From the pixels straight to the backing store, so the size the
            // file calls itself has no say in how sharp it is.
            image.draw(in: bounds, from: Self.crop(image.size, filling: bounds.size), operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            NSGraphicsContext.restoreGraphicsState()
        case .missing(let why): drawTitle(why)
        }
        NSColor.separatorColor.setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: Self.cornerRadius - 0.5, yRadius: Self.cornerRadius - 0.5)
        edge.stroke()
    }

    private func drawTitle(_ why: String?) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: max(12, min(26, bounds.width * 0.08)), weight: .semibold),
            .foregroundColor: EditorTheme.text, .paragraphStyle: style])
        if let why {
            text.append(NSAttributedString(string: "\n" + why, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: EditorTheme.error, .paragraphStyle: style]))
        }
        let room = bounds.insetBy(dx: 14, dy: 14)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let height = min(room.height, text.boundingRect(with: room.size, options: options).height.rounded(.up))
        text.draw(with: NSRect(x: room.minX, y: room.midY - height / 2, width: room.width, height: height),
                  options: options)
    }

    // MARK: Pointer

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        installGridTracking()
    }

    public override func mouseEntered(with event: NSEvent) { onHover?(true) }
    public override func mouseExited(with event: NSEvent) { onHover?(false) }

    public override func mouseDown(with event: NSEvent) {
        if onPress == nil { super.mouseDown(with: event) }
    }

    public override func mouseUp(with event: NSEvent) {
        guard let onPress else { return super.mouseUp(with: event) }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() }
    }

    // MARK: Accessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { onPress == nil ? .image : .button }
    public override func accessibilityLabel() -> String? { title }
    public override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }
}

// MARK: - The button

/// A collection's one button, and the bar that takes its place while the answer
/// is on its way.
public final class CollectionControlView: NSView {
    public enum Value: Equatable {
        case none
        case button(String, prominent: Bool)
        /// 0 to 1.
        case progress(Double, stops: Bool = false)
    }

    public var value = Value.none { didSet { if value != oldValue { update() } } }
    /// What the button is about, for whoever cannot see what it is under.
    public var subject = "" { didSet { if subject != oldValue { update() } } }
    public var onPress: (() -> Void)?
    var onFocus: (() -> Void)?

    private final class Button: NSButton {
        var onFocus: (() -> Void)?
        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onFocus?()
            return true
        }
    }

    private let button = Button()
    private let bar = NSProgressIndicator()
    private let stop = NSButton()

    public override init(frame: NSRect) {
        super.init(frame: frame)
        stop.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Stop")
        stop.isBordered = false
        stop.contentTintColor = .secondaryLabelColor
        stop.toolTip = "Stop"
        stop.target = self
        stop.action = #selector(pressed)
        addSubview(stop)
        Chrome.configure(button, title: "", target: self, action: #selector(pressed))
        button.controlSize = .regular
        button.font = .systemFont(ofSize: 13)
        button.onFocus = { [weak self] in self?.onFocus?() }
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        addSubview(button)
        addSubview(bar)
        setContentHuggingPriority(.required, for: .horizontal)
        update()
    }

    public required init?(coder: NSCoder) { nil }

    public override var isFlipped: Bool { true }

    private func update() {
        button.isHidden = true
        bar.isHidden = true
        stop.isHidden = true
        switch value {
        case .none: break
        case .button(let title, let prominent):
            button.isHidden = false
            button.title = title
            button.bezelColor = prominent ? .controlAccentColor : nil
            button.setAccessibilityLabel(subject.isEmpty || title.hasSuffix(subject) ? title : title + " " + subject)
        case .progress(let done, let stops):
            bar.isHidden = false
            stop.isHidden = !stops
            bar.doubleValue = done
            bar.setAccessibilityLabel(subject)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private var width: CGFloat {
        switch value {
        case .none: return 0
        case .button: return max(84, button.intrinsicContentSize.width)
        case .progress: return 120
        }
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: CollectionStripLayout.buttonHeight)
    }

    public override func layout() {
        super.layout()
        // By alignment rect: a bezel is drawn inside its button's frame, and it
        // is the bezel that has to line up with the poster.
        for control in [button, bar] as [NSView] {
            let height = control === button ? min(bounds.height, button.intrinsicContentSize.height) : 16
            control.frame = control.frame(forAlignmentRect: NSRect(
                x: 0, y: ((bounds.height - height) / 2).rounded(),
                width: min(width, bounds.width) - (control === bar && !stop.isHidden ? 22 : 0), height: height))
        }
        stop.frame = NSRect(x: min(width, bounds.width) - 18, y: ((bounds.height - 18) / 2).rounded(), width: 18, height: 18)
    }

    func press() { if !button.isHidden { button.performClick(nil) } }
    @objc private func pressed() { onPress?() }
}

// MARK: - A spinner, or a sentence

/// What is said where cards would be: that they are coming, or why there are
/// none, with the one thing there is to do about it.
public enum CollectionNotice: Equatable {
    case loading
    case message(String, button: String?)
}

public final class CollectionNoticeView: NSView {
    public var notice: CollectionNotice? { didSet { if notice != oldValue { update() } } }
    public var onPress: (() -> Void)?

    private let spinner = NSProgressIndicator()
    private let words = NSTextField(wrappingLabelWithString: "")
    private lazy var button = Chrome.button("", target: self, action: #selector(pressed))

    public override init(frame: NSRect) {
        super.init(frame: frame)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        words.alignment = .center
        words.font = .systemFont(ofSize: 13)
        words.textColor = .secondaryLabelColor
        words.isSelectable = false
        button.controlSize = .regular
        button.font = .systemFont(ofSize: 13)
        let stack = NSStackView(views: [spinner, words, button])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // Gives way while this has no size yet.
        let width = stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32)
        width.priority = .init(999)
        NSLayoutConstraint.activate([
            width,
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            words.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        update()
    }

    public required init?(coder: NSCoder) { nil }

    private func update() {
        isHidden = notice == nil
        var text: String?, title: String?
        if case .message(let said, let button) = notice { (text, title) = (said, button) }
        words.stringValue = text ?? ""
        words.isHidden = text == nil
        button.title = title ?? ""
        button.isHidden = title == nil
        if notice == .loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    @objc private func pressed() { onPress?() }
}

// MARK: - One card

private final class StripCard: NSView {
    /// Room round the poster for the ring that says it is pointed at or focused.
    static let halo: CGFloat = 5

    let id: String
    let poster = CollectionPosterView()
    let control = CollectionControlView()
    private let title = Chrome.label("", size: 15, color: .labelColor)
    private let summary = NSTextField(wrappingLabelWithString: "")
    static let summaryFont = NSFont.systemFont(ofSize: 12)

    /// A poster has been asked for and not since let go.
    var hasAsked = false
    var isFocused = false { didSet { if isFocused != oldValue { needsDisplay = true } } }
    private var isHot = false { didSet { if isHot != oldValue { needsDisplay = true } } }

    var value: CollectionStripView.Card { didSet { if value != oldValue { update() } } }

    init(_ value: CollectionStripView.Card) {
        self.value = value
        id = value.id
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.allowsExpansionToolTips = true
        summary.font = Self.summaryFont
        summary.isSelectable = false
        summary.cell?.truncatesLastVisibleLine = true
        poster.onHover = { [weak self] inside in
            guard let self else { return }
            isHot = inside && poster.onPress != nil
        }
        [poster, title, summary, control].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        update()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    static func words(_ value: CollectionStripView.Card) -> String { value.problem ?? value.summary }

    private func update() {
        title.stringValue = value.title
        poster.title = value.title
        summary.stringValue = Self.words(value)
        summary.textColor = value.problem == nil ? .secondaryLabelColor : EditorTheme.error
        control.subject = value.title
        control.value = value.control
        setAccessibilityLabel(value.title)
    }

    func place(_ layout: CollectionStripLayout.Card, lines: Int) {
        frame = NSRect(x: layout.poster.minX - Self.halo, y: layout.poster.minY - Self.halo,
                       width: layout.poster.width + 2 * Self.halo,
                       height: layout.button.maxY - layout.poster.minY + 2 * Self.halo)
        func local(_ rect: NSRect) -> NSRect { rect.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        poster.frame = local(layout.poster)
        // A label's text starts two points inside its frame.
        title.frame = local(layout.title).insetBy(dx: -2, dy: 0)
        summary.frame = local(layout.summary).insetBy(dx: -2, dy: 0)
        summary.maximumNumberOfLines = lines
        control.frame = local(layout.button)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isFocused {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: poster.frame.insetBy(dx: -2.5, dy: -2.5),
                                    xRadius: CollectionPosterView.cornerRadius + 2.5,
                                    yRadius: CollectionPosterView.cornerRadius + 2.5)
            ring.lineWidth = 3
            ring.stroke()
        } else if isHot {
            RotationTile.drawHalo(around: poster.frame, radius: CollectionPosterView.cornerRadius)
        }
    }
}

// MARK: - The strip

public final class CollectionStripView: NSView {

    public struct Card: Equatable {
        public var id: String
        public var title: String
        public var summary: String
        public var control: CollectionControlView.Value
        /// Why the last press came to nothing. Shown in place of the summary.
        public var problem: String?

        public init(id: String, title: String, summary: String, control: CollectionControlView.Value,
                    problem: String? = nil) {
            self.id = id
            self.title = title
            self.summary = summary
            self.control = control
            self.problem = problem
        }
    }

    /// Cards under one heading.
    public struct Run: Equatable {
        public var title: String?
        public var cards: [Card]

        public init(title: String?, cards: [Card]) {
            self.title = title
            self.cards = cards
        }
    }

    /// A poster was clicked, or ⏎ pressed on it. Without this, posters are
    /// pictures and not buttons.
    public var onOpen: ((String) -> Void)? { didSet { cards.forEach(connect) } }
    public var onPress: ((String) -> Void)?
    /// A card is on screen, or about to be, and has no picture. Answer with
    /// `setPoster`. Asked again if the card goes far away and comes back,
    /// because a long strip lets go of the pictures nobody can see.
    public var onNeedPoster: ((String) -> Void)?
    /// The end is less than a screenful away.
    public var onNearEnd: (() -> Void)?
    /// The button of the notice in the last slot.
    public var onTail: (() -> Void)? { didSet { tailView.onPress = { [weak self] in self?.onTail?() } } }

    private var runs: [Run] = []
    private var cards: [StripCard] = []
    private var headings: [NSTextField] = []
    private var tail: CollectionNotice?
    private var geometry: CollectionStripLayout?
    /// The ids `geometry` has places for, which is `cards` as of the last pass.
    private var laidOut: [String] = []
    private let scroll = StripScrollView()
    private let canvas = StripCanvas()
    private let tailView = CollectionNoticeView()

    public override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        // A scroller that takes up room must always take it up: one that came
        // and went would resize the cards, which would decide whether it came.
        scroll.autohidesScrollers = NSScroller.preferredScrollerStyle == .overlay
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.documentView = canvas
        scroll.onWheel = { [weak self] in self?.wheel($0) }
        scroll.onKey = { [weak self] in self?.keyDown(with: $0) }
        addSubview(scroll)
        canvas.addSubview(tailView)
        scroll.contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                           object: scroll.contentView)
        // Dragging the scroller. A wheel or a trackpad comes through `wheel`.
        center.addObserver(self, selector: #selector(scrollerGrabbed),
                           name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        center.addObserver(self, selector: #selector(scrollerReleased),
                           name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    }

    public required init?(coder: NSCoder) { nil }

    deinit { NotificationCenter.default.removeObserver(self) }

    public override var isFlipped: Bool { true }

    // MARK: Values in

    /// Shows these cards, whose ids are unique. A card that was already here
    /// keeps its poster, and the strip keeps its place.
    public func show(_ runs: [Run], tail: CollectionNotice? = nil) {
        guard runs != self.runs || tail != self.tail else { return }
        let focusedID = focused.flatMap { cards.indices.contains($0) ? cards[$0].id : nil }
        var old = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        self.runs = runs
        self.tail = tail
        tailView.notice = tail
        cards = runs.flatMap(\.cards).map { value in
            if let card = old.removeValue(forKey: value.id) {
                card.value = value
                return card
            }
            let card = StripCard(value)
            connect(card)
            canvas.addSubview(card, positioned: .below, relativeTo: tailView)
            return card
        }
        old.values.forEach { $0.removeFromSuperview() }
        focused = focusedID.flatMap { id in cards.firstIndex { $0.id == id } }

        headings.forEach { $0.removeFromSuperview() }
        headings = runs.filter { !$0.cards.isEmpty }.map { run in
            let heading = Chrome.label(run.title ?? "", size: 13, color: .secondaryLabelColor)
            heading.font = .systemFont(ofSize: 13, weight: .semibold)
            addSubview(heading)
            return heading
        }
        showFocus()
        needsLayout = true
    }

    public func setPoster(_ poster: CollectionPoster, for id: String) {
        cards.first { $0.id == id }?.poster.poster = poster
    }

    /// Goes to a card at once, wherever the strip was.
    public func reveal(_ id: String) {
        layoutSubtreeIfNeeded()
        guard let geometry, let index = cards.firstIndex(where: { $0.id == id }) else { return }
        move(to: geometry.cards[index].poster.minX - CollectionStripLayout.margin, animated: false)
    }

    /// For cards that are about to be different ones: they start at the first.
    public func scrollToBeginning() {
        move(to: 0, animated: false)
        geometry = nil
        needsLayout = true
    }

    private func connect(_ card: StripCard) {
        let id = card.id
        card.poster.onPress = onOpen == nil ? nil : { [weak self] in self?.onOpen?(id) }
        card.control.onPress = { [weak self] in self?.onPress?(id) }
        card.control.onFocus = { [weak self] in
            guard let self, let index = cards.firstIndex(where: { $0.id == id }) else { return }
            focused = index
            bringIn(index)
        }
    }

    // MARK: Layout

    public override func layout() {
        super.layout()
        let anchor = geometry.flatMap { old in
            old.leadingCard(at: offset).map { (id: laidOut[$0], poster: old.cards[$0].poster) }
        }
        scroll.frame = bounds
        scroll.tile()
        let viewport = scroll.contentView.frame.size
        guard viewport.width > 0, viewport.height > 0 else { return }

        let texts = cards.map { StripCard.words($0.value) }
        let next = CollectionStripLayout(
            viewport: viewport, runs: runs.map(\.cards.count), hasHeadings: runs.contains { $0.title != nil },
            hasTail: tail != nil, fits: Self.fit(texts))
        geometry = next
        laidOut = cards.map(\.id)
        canvas.frame = NSRect(x: 0, y: 0, width: max(next.contentWidth, viewport.width), height: viewport.height)
        canvas.rules = zip(next.runs, next.runs.dropFirst()).map { before, after in
            NSRect(x: ((before.maxX + after.minX) / 2).rounded(.down), y: next.headingY, width: 1,
                   height: (next.cards.last?.button.maxY ?? next.headingY) - next.headingY)
        }
        for (card, place) in zip(cards, next.cards) { card.place(place, lines: next.summaryLines) }
        if let slot = next.tail { tailView.frame = slot }
        // Its place is a card, not a number of points.
        if let anchor, let index = laidOut.firstIndex(of: anchor.id), next.cards[index].poster != anchor.poster {
            let poster = next.cards[index].poster
            move(to: poster.width == anchor.poster.width ? offset + poster.minX - anchor.poster.minX
                                                         : poster.minX - CollectionStripLayout.margin,
                 animated: false)
        } else if offset > next.maxOffset {
            move(to: next.maxOffset, animated: false)
        }
        lookAround()
    }

    /// Whether all of these fit that many lines of that width.
    static func fit(_ texts: [String]) -> (_ lines: Int, _ width: CGFloat) -> Bool {
        { count, width in texts.allSatisfy { lines(of: $0, width: width) <= count } }
    }

    private static func lines(of text: String, width: CGFloat) -> Int {
        guard !text.isEmpty else { return 0 }
        let height = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
            attributes: [.font: StripCard.summaryFont]).height
        return Int((height / CollectionStripLayout.summaryLine - 0.1).rounded(.up))
    }

    /// After every move: the headings that stay on screen, the pictures wanted
    /// and no longer wanted, and whether there should be more cards.
    private func lookAround() {
        guard let geometry else { return }
        let seen = offset...(offset + geometry.viewport.width)
        for (index, heading) in headings.enumerated() where geometry.runs.indices.contains(index) {
            let size = heading.intrinsicContentSize
            // By alignment rect: a label's text starts inside its frame, and its
            // size is the size without that.
            heading.frame = heading.frame(forAlignmentRect: NSRect(
                x: geometry.headingX(of: index, width: size.width, at: offset), y: geometry.headingY,
                width: size.width, height: size.height))
        }
        func isWithin(_ screens: CGFloat, _ card: StripCard) -> Bool {
            let reach = screens * geometry.viewport.width
            return card.frame.maxX > seen.lowerBound - reach && card.frame.minX < seen.upperBound + reach
        }
        for card in cards {
            if isWithin(1, card) {
                guard !card.hasAsked else { continue }
                card.hasAsked = true
                onNeedPoster?(card.id)
            } else if card.hasAsked, !isWithin(4, card) {
                card.hasAsked = false
                card.poster.poster = .waiting
            }
        }
        if seen.upperBound > geometry.contentWidth - geometry.viewport.width, onNearEnd != nil {
            // Not from inside a layout pass, which the answer would ask for again.
            DispatchQueue.main.async { [weak self] in self?.onNearEnd?() }
        }
    }

    // MARK: Scrolling

    private var offset: CGFloat { scroll.contentView.bounds.minX }
    /// Where it is on its way to, while it is being moved there.
    private var destination: CGFloat?
    private var settling: DispatchWorkItem?

    /// One gesture at a time: where it began, which way the fingers are going,
    /// and whether it has already been brought to rest.
    private var start: CGFloat = 0
    private var isVertical: Bool?
    private var isOver = true
    private var lastNotch: TimeInterval = 0

    public override func scrollWheel(with event: NSEvent) { wheel(event) }

    /// Every wheel and trackpad moves the strip sideways, whichever way it is
    /// itself moved.
    private func wheel(_ event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return notch(event) }
        let isGesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) || (!isGesture && isOver) { begin() }
        guard !isOver else { return }       // what is left of a flick that has been brought to rest

        let across = event.scrollingDeltaX, down = event.scrollingDeltaY
        if isVertical == nil, across != 0 || down != 0 { isVertical = abs(down) > abs(across) }
        let delta = isVertical == true ? down : across
        if delta != 0 { move(to: offset - delta, animated: false) }

        settling?.cancel()
        if !isGesture {
            settle(after: 0.15)
        } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            settle(after: 0.05)             // unless momentum carries it on
        } else if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled)
            || (event.momentumPhase.contains(.changed) && abs(delta) < 3) {
            settle()                        // before the flick dies away, so it glides in rather than stopping twice
        }
    }

    /// A wheel with clicks in it: a click is a card.
    private func notch(_ event: NSEvent) {
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard let geometry, delta != 0, event.timestamp - lastNotch > 0.1 else { return }
        lastNotch = event.timestamp
        settling?.cancel()
        isOver = true
        move(to: geometry.stop(after: destination ?? offset, by: delta < 0 ? 1 : -1), animated: true)
    }

    private func begin() {
        settling?.cancel()
        move(to: offset, animated: false)
        start = offset
        isVertical = nil
        isOver = false
    }

    private func settle(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in self?.settle() }
        settling = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func settle() {
        isOver = true
        guard let geometry else { return }
        move(to: geometry.rest(at: offset, from: start), animated: true)
    }

    @objc private func scrollerGrabbed() { begin() }
    @objc private func scrollerReleased() { settle() }

    private func move(to x: CGFloat, animated: Bool) {
        guard let geometry else { return }
        let clip = scroll.contentView
        let point = NSPoint(x: min(max(x, 0), geometry.maxOffset), y: 0)
        let wasMoving = destination != nil
        if animated, window != nil, point.x != offset,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            destination = point.x
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.32
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(point)
            }, completionHandler: { [weak self] in
                if self?.destination == point.x { self?.destination = nil }
            })
        } else {
            destination = nil
            // Replaces a move in progress, which would otherwise carry on over
            // the top of this one.
            if wasMoving {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    clip.animator().setBoundsOrigin(point)
                }
            }
            clip.setBoundsOrigin(point)
            scroll.reflectScrolledClipView(clip)
        }
    }

    @objc private func scrolled() {
        scroll.reflectScrolledClipView(scroll.contentView)
        lookAround()
    }

    // MARK: Keyboard

    /// The card the keys act on.
    private var focused: Int?
    /// The ring appears with the first key, not with the window.
    private var usesKeys = false

    public override var acceptsFirstResponder: Bool { true }
    public override var canBecomeKeyView: Bool { !cards.isEmpty }
    public override func becomeFirstResponder() -> Bool { showFocus(true); return true }
    public override func resignFirstResponder() -> Bool { showFocus(false); return true }

    public override func mouseDown(with event: NSEvent) {
        usesKeys = false
        window?.makeFirstResponder(self)
        showFocus()
    }

    private func showFocus(_ isFirst: Bool? = nil) {
        let shows = usesKeys && isFirst ?? (window?.firstResponder === self)
        for (index, card) in cards.enumerated() { card.isFocused = shows && index == focused }
    }

    public override func keyDown(with event: NSEvent) {
        guard let geometry, !cards.isEmpty,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else {
            return super.keyDown(with: event)
        }
        // A card that was scrolled away from is not where the keys carry on.
        let place = destination ?? offset
        let here = usesKeys ? focused.flatMap {
            geometry.cards.indices.contains($0) && geometry.isWhole($0, at: place) ? $0 : nil
        } : nil
        let current = here ?? geometry.leadingCard(at: place) ?? 0
        let step = here == nil ? 0 : 1
        switch event.specialKey {
        case .leftArrow?, .upArrow?, .pageUp?: go(to: current - step)
        case .rightArrow?, .downArrow?, .pageDown?: go(to: current + step)
        case .home?: go(to: 0)
        case .end?: go(to: cards.count - 1)
        case .carriageReturn?, .enter?:
            // Until a card has been chosen ⏎ is the window's default button's.
            guard let onOpen, here != nil else { return super.keyDown(with: event) }
            onOpen(cards[current].id)
        default:
            guard event.charactersIgnoringModifiers == " ", here != nil else { return super.keyDown(with: event) }
            cards[current].control.press()
        }
    }

    private func go(to index: Int) {
        let index = max(0, min(index, cards.count - 1))
        usesKeys = true
        focused = index
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        showFocus()
        bringIn(index)
        NSAccessibility.post(element: cards[index].poster, notification: .focusedUIElementChanged)
    }

    private func bringIn(_ index: Int) {
        guard let geometry, geometry.cards.indices.contains(index) else { return }
        settling?.cancel()
        isOver = true
        let from = destination ?? offset
        let to = geometry.offset(showing: index, from: from)
        if to != from { move(to: to, animated: true) }
    }
}

/// Hands every wheel and key to the strip. `NSScrollView` would otherwise
/// swallow a vertical wheel, having nowhere to go, and scroll a page by its own
/// idea of one.
private final class StripScrollView: NSScrollView {
    var onWheel: ((NSEvent) -> Void)?
    var onKey: ((NSEvent) -> Void)?
    override func scrollWheel(with event: NSEvent) { onWheel?(event) }
    override func keyDown(with event: NSEvent) { onKey?(event) }
}

private final class StripCanvas: NSView {
    var rules: [NSRect] = [] { didSet { if rules != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        rules.forEach { $0.fill() }
    }
}
