import AppKit

/// The measured frame rate, floating in the render's bottom-left corner. A
/// subview of the render view, so it goes full screen with it, and never part
/// of the picture: exports and snapshots draw the look offscreen.
final class FrameRateLabel: NSTextField {
    private static let attributes: [NSAttributedString.Key: Any] = {
        // White on any picture: the shadow is what carries it over a bright one.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.9)
        shadow.shadowBlurRadius = 2.5
        return [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor(white: 1, alpha: 0.85), .shadow: shadow]
    }()

    init(over view: NSView) {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        setAccessibilityIdentifier("frame-rate")
        translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -7),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String) {
        guard stringValue != text else { return }
        attributedStringValue = NSAttributedString(string: text, attributes: Self.attributes)
    }

    /// Clicks and drags are the render's.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
