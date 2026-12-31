import AppKit

/// The controls in the strip under the picture, drawn as one family: every
/// one is 26 points tall and fully rounded, on the same faint fill, with the
/// inspector's accent meaning "on" and its heading grey meaning "not chosen".
///
/// The strip used to be a stock push button reading "Pause", a line of
/// readout text (fps, pixel size, EDR headroom), a stock popup reading
/// "Full", a blue checkbox and a borderless icon — five controls in four
/// visual languages. These replace them with a round play button, a button that
/// opens a menu of graphics qualities, an HDR pill, one that opens a menu of
/// what moves the view, and a round full-screen button.
enum PlayerStyle {
    static let height: CGFloat = 26
    static let fill = NSColor(white: 1, alpha: 0.07)
    static let fillHover = NSColor(white: 1, alpha: 0.12)
    static let fillPressed = NSColor(white: 1, alpha: 0.18)
}

/// A borderless button with a pill or circle behind it. Shared hover and
/// press handling for everything in the strip.
///
/// Every visual change is made here, the moment the mouse does something, and
/// before the action runs. A click flips the *cell's* state, not through
/// `NSButton.state`'s setter, so a `didSet` on `state` alone never saw it: the
/// HDR pill stayed blue until the pointer left it. And the cell's own
/// highlight is not this view's `isHighlighted` either, so pressing showed
/// nothing at all.
class PlayerPill: NSButton {
    fileprivate(set) var hovered = false { didSet { if hovered != oldValue { restyle() } } }
    /// Held down, from mouse-down until the tracking loop returns.
    fileprivate(set) var pressed = false { didSet { if pressed != oldValue { restyle() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        bezelStyle = .regularSquare
        wantsLayer = true
        layer?.cornerRadius = PlayerStyle.height / 2
        setContentHuggingPriority(.required, for: .horizontal)
        heightAnchor.constraint(equalToConstant: PlayerStyle.height).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    /// The pill is the whole view: with a button's own insets a round one comes
    /// out taller than it is wide.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow,
                                                               .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override var state: NSControl.StateValue { didSet { restyle() } }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        super.mouseDown(with: event)      // tracks until mouse-up; sends the action
        pressed = false
    }

    /// The new state is on screen before the action does any work — a frame
    /// redrawn while paused, say — so the click answers at once.
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        restyle()
        displayIfNeeded()
        return super.sendAction(action, to: target)
    }

    func restyle() {
        layer?.backgroundColor = (pressed ? PlayerStyle.fillPressed
            : hovered ? PlayerStyle.fillHover : PlayerStyle.fill).cgColor
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: PlayerStyle.height / 2, yRadius: PlayerStyle.height / 2).fill()
    }
}

/// A round button holding one SF Symbol: play / pause, full screen.
final class PlayerIconButton: PlayerPill {
    private let pointSize: CGFloat

    init(symbol: String, accessibility: String, pointSize: CGFloat = 11,
         target: AnyObject?, action: Selector) {
        self.pointSize = pointSize
        super.init(frame: .zero)
        imagePosition = .imageOnly
        self.target = target
        self.action = action
        widthAnchor.constraint(equalToConstant: PlayerStyle.height).isActive = true
        setSymbol(symbol, accessibility: accessibility)
    }

    required init?(coder: NSCoder) { nil }

    func setSymbol(_ symbol: String, accessibility: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibility)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .bold))
        setAccessibilityLabel(accessibility)
        restyle()
    }

    /// Play / Pause: the icon is what a click does.
    func showPlaying(_ playing: Bool) {
        setSymbol(playing ? "pause.fill" : "play.fill", accessibility: playing ? "Pause" : "Play")
    }

    override func restyle() {
        super.restyle()
        contentTintColor = hovered ? EditorTheme.text : EditorTheme.text.withAlphaComponent(0.85)
    }
}

/// An on/off pill with a word in it — HDR. Accent when on, grey when off,
/// so it reads as a switch rather than as a button.
final class PlayerToggle: PlayerPill {
    private let word: String

    init(_ word: String, target: AnyObject?, action: Selector) {
        self.word = word
        super.init(frame: .zero)
        setButtonType(.pushOnPushOff)
        title = word
        self.target = target
        self.action = action
        setAccessibilityRole(.checkBox)
        restyle()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: (attributedTitle.size().width + 24).rounded(), height: PlayerStyle.height)
    }

    override func restyle() {
        let on = state == .on
        layer?.backgroundColor = (on
            ? InspectorStyle.accent.withAlphaComponent(pressed ? 0.34 : hovered ? 0.28 : 0.22)
            : pressed ? PlayerStyle.fillPressed : hovered ? PlayerStyle.fillHover : PlayerStyle.fill).cgColor
        attributedTitle = NSAttributedString(string: word, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: on ? InspectorStyle.accent : InspectorStyle.heading])
    }
}

/// One choice out of a few, as a round icon button that opens a menu of the
/// choices with the current one checked. At the usual choice it is only the
/// icon; any other choice is spelled out beside it ("Fastest"), because that is
/// the one time the setting is worth seeing. In a bar too narrow for the word
/// it is the icon again.
final class PlayerChoice: PlayerPill {
    private(set) var selectedIndex = 0
    /// What is being chosen: the menu's heading, and what VoiceOver says.
    private let name: String
    private let choices: [(title: String, symbol: String)]
    /// The choice that needs no label.
    private let usual: Int
    /// The colour of a choice other than the usual one.
    private let accent: NSColor?
    /// What each choice comes to right now, after its title in the menu.
    var details: (() -> [String])?
    /// Another choice was picked from the menu.
    var onChoose: ((Int) -> Void)?

    init(_ name: String, choices: [(title: String, symbol: String)], usual: Int, accent: NSColor? = nil) {
        self.name = name
        self.choices = choices
        self.usual = usual
        self.accent = accent
        super.init(frame: .zero)
        // The press opens the menu, whether it comes from the mouse, the space
        // bar or VoiceOver.
        target = self
        action = #selector(openMenu)
        sendAction(on: .leftMouseDown)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        widthAnchor.constraint(greaterThanOrEqualToConstant: PlayerStyle.height).isActive = true
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(name)
        show(usual)
    }

    required init?(coder: NSCoder) { nil }

    func select(_ index: Int) {
        if index != selectedIndex { show(index) }
    }

    private func show(_ index: Int) {
        selectedIndex = index
        toolTip = "\(name): \(choices[index].title)"
        setAccessibilityValue(choices[index].title)
        invalidateIntrinsicContentSize()
        restyle()
    }

    private var ink: NSColor {
        if hovered { return EditorTheme.text }
        return selectedIndex == usual ? EditorTheme.text.withAlphaComponent(0.85)
            : accent ?? EditorTheme.text.withAlphaComponent(0.88)
    }

    private var label: NSAttributedString? {
        guard selectedIndex != usual else { return nil }
        return NSAttributedString(string: choices[selectedIndex].title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: ink])
    }

    override var intrinsicContentSize: NSSize {
        guard let label else { return NSSize(width: PlayerStyle.height, height: PlayerStyle.height) }
        return NSSize(width: (label.size().width + 40).rounded(.up), height: PlayerStyle.height)
    }

    override func restyle() {
        super.restyle()
        if let accent, selectedIndex != usual {
            layer?.backgroundColor = accent.withAlphaComponent(pressed ? 0.30 : hovered ? 0.24 : 0.15).cgColor
        }
        title = ""
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(.init(paletteColors: [ink]))
        guard let icon = NSImage(systemSymbolName: choices[selectedIndex].symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let label = bounds.width < intrinsicContentSize.width ? nil : label
        let iconX = label == nil ? (bounds.width - icon.size.width) / 2 : 9
        icon.draw(in: NSRect(x: iconX, y: (bounds.height - icon.size.height) / 2,
                             width: icon.size.width, height: icon.size.height),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        if let label {
            let size = label.size()
            label.draw(at: NSPoint(x: iconX + icon.size.width + 5, y: (bounds.height - size.height) / 2))
        }
    }

    func choicesMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.font = .systemFont(ofSize: 12)
        menu.addItem(.sectionHeader(title: name))
        let details = details?()
        for (index, choice) in choices.enumerated() {
            let title = choice.title + (details.map { " · " + $0[index] } ?? "")
            let item = menu.addItem(withTitle: title, action: #selector(picked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = index == selectedIndex ? .on : .off
        }
        return menu
    }

    /// Like a popup button's, the chosen item opens over the pill.
    @objc private func openMenu() {
        let menu = choicesMenu()
        menu.popUp(positioning: menu.items.first { $0.state == .on },
                   at: NSPoint(x: 6, y: bounds.height - 4), in: self)
        hovered = bounds.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard sender.tag != selectedIndex else { return }
        show(sender.tag)
        displayIfNeeded()       // the choice shows before a paused frame is redrawn
        onChoose?(sender.tag)
    }
}

/// A word in a pill: Save and Revert on the editor's bar. Shown only when
/// there is something to save, so Save is drawn as the thing to do — accent
/// filled, with the same dot the switcher uses for unsaved edits — and Revert
/// as the quiet way out beside it.
final class PlayerTextButton: PlayerPill {
    private let word: String
    private let prominent: Bool

    init(_ word: String, prominent: Bool, target: AnyObject?, action: Selector) {
        self.word = word
        self.prominent = prominent
        super.init(frame: .zero)
        self.target = target
        self.action = action
        setAccessibilityLabel(word)
        restyle()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: (label.size().width + (prominent ? 34 : 26)).rounded(), height: PlayerStyle.height)
    }

    private var label: NSAttributedString {
        NSAttributedString(string: word, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: prominent ? NSColor.white
                : hovered ? EditorTheme.text : EditorTheme.text.withAlphaComponent(0.75)])
    }

    override func restyle() {
        title = ""
        if prominent {
            let alpha: CGFloat = !isEnabled ? 0.35 : pressed ? 0.75 : hovered ? 1 : 0.88
            layer?.backgroundColor = InspectorStyle.accent.withAlphaComponent(alpha).cgColor
        } else {
            super.restyle()
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let text = label
        let size = text.size()
        var x = (bounds.width - size.width) / 2
        if prominent {
            x += 4
            NSColor.white.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: x - 10, y: bounds.midY - 2.5, width: 5, height: 5)).fill()
        }
        text.draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2))
    }
}
