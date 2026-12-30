import AppKit

/// The poster in the publishing sheet: the cover's still, or an image with the
/// 2:3 of it that will be used marked, to be dragged or resized by a corner.
final class PublishPosterView: NSView {

    /// An image was dropped here.
    var onImage: ((CGImage) -> Void)?
    var onRefusal: ((String) -> Void)?

    private(set) var image: CGImage?
    private(set) var crop: PublishPoster.Crop?
    /// A still is already the right shape, so there is nothing to choose.
    private var isAdjustable = false
    private var isDropping = false { didSet { needsDisplay = true } }

    private enum Drag { case move(last: CGPoint), corner(right: Bool, bottom: Bool) }
    private var drag: Drag?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .tiff, .png])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Poster")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func show(_ image: CGImage?, adjustable: Bool) {
        self.image = image
        isAdjustable = adjustable
        crop = image.map { PublishPoster.Crop(of: CGSize(width: $0.width, height: $0.height)) }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Where things are

    /// The whole image, fitted.
    private var frameOfImage: NSRect {
        guard let image else { return .zero }
        let scale = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    private var pointsPerPixel: CGFloat { image.map { frameOfImage.width / CGFloat($0.width) } ?? 1 }

    private var frameOfCrop: NSRect {
        guard let crop else { return .zero }
        let scale = pointsPerPixel, frame = frameOfImage
        return NSRect(x: frame.minX + crop.rect.minX * scale, y: frame.minY + crop.rect.minY * scale,
                      width: crop.rect.width * scale, height: crop.rect.height * scale)
    }

    private func pixel(at event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil), frame = frameOfImage, scale = pointsPerPixel
        return CGPoint(x: (point.x - frame.minX) / scale, y: (point.y - frame.minY) / scale)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.04).setFill()
        bounds.fill()
        if let image, let context = NSGraphicsContext.current?.cgContext {
            let frame = frameOfImage
            context.saveGState()
            context.interpolationQuality = .high
            context.translateBy(x: frame.minX, y: frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: frame.size))
            context.restoreGState()
            if isAdjustable { drawCrop() }
        }
        if isDropping {
            InspectorStyle.accent.setStroke()
            let border = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            border.lineWidth = 3
            border.stroke()
        }
    }

    private func drawCrop() {
        let kept = frameOfCrop
        let shade = NSBezierPath(rect: frameOfImage)
        shade.append(NSBezierPath(rect: kept))
        shade.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.62).setFill()
        shade.fill()
        NSColor.white.setStroke()
        NSBezierPath(rect: kept.insetBy(dx: 0.5, dy: 0.5)).stroke()
        NSColor.white.setFill()
        for x in [kept.minX, kept.maxX - 7] {
            for y in [kept.minY, kept.maxY - 7] { NSRect(x: x, y: y, width: 7, height: 7).fill() }
        }
    }

    override func resetCursorRects() {
        if isAdjustable { addCursorRect(frameOfCrop, cursor: .openHand) }
    }

    // MARK: Cropping

    override func mouseDown(with event: NSEvent) {
        guard isAdjustable else { return }
        let point = convert(event.locationInWindow, from: nil), kept = frameOfCrop
        guard kept.insetBy(dx: -8, dy: -8).contains(point) else { return }
        let right = point.x > kept.midX, bottom = point.y > kept.midY
        let corner = NSPoint(x: right ? kept.maxX : kept.minX, y: bottom ? kept.maxY : kept.minY)
        drag = hypot(point.x - corner.x, point.y - corner.y) < 16
            ? .corner(right: right, bottom: bottom) : .move(last: pixel(at: event))
    }

    override func mouseDragged(with event: NSEvent) {
        let now = pixel(at: event)
        switch drag {
        case .move(let last):
            crop?.move(by: CGSize(width: now.x - last.x, height: now.y - last.y))
            drag = .move(last: now)
        case .corner(let right, let bottom): crop?.pull(right: right, bottom: bottom, to: now)
        case nil: return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        window?.invalidateCursorRects(for: self)
    }

    override func magnify(with event: NSEvent) {
        guard isAdjustable else { return }
        crop?.scale(by: 1 / max(0.5, 1 + event.magnification))
        needsDisplay = true
    }

    // MARK: Dropping

    private static func source(in pasteboard: NSPasteboard) -> CGImageSource? {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        if let file = files?.first { return CGImageSourceCreateWithURL(file as CFURL, nil) }
        return pasteboard.availableType(from: [.png, .tiff]).flatMap(pasteboard.data(forType:))
            .flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDropping = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { isDropping = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isDropping = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let image = PublishPoster.image(Self.source(in: sender.draggingPasteboard)) else {
            onRefusal?("Not an image")
            return false
        }
        onImage?(image)
        return true
    }
}
