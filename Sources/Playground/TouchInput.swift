import AppKit
import os
import QuartzCore

/// The pointer as one finger, for a render in a window and for Desktop Mode:
/// there while it moves over the picture or a button is down, gone once it has
/// rested. Polled once a frame, main thread only.
final class PointerTouch {
    /// Pointer still this long, seconds, and the finger lifts.
    static let rest = 1.2

    private var tracker = LerpTouchTracker()
    private var last: NSPoint?
    private var onPicture = false
    private var movedAt = -Double.infinity

    /// `rect` is the picture's, in screen coordinates; `reaches` says whether
    /// the pointer is on the picture itself and not on something over it.
    func touches(in rect: NSRect, point: NSPoint = NSEvent.mouseLocation,
                 pressed: Bool = NSEvent.pressedMouseButtons & 1 != 0, at now: Double = CACurrentMediaTime(),
                 reaches: () -> Bool) -> LerpTouches {
        // Asked only as the pointer moves: what is under it takes some finding.
        if point != last {
            onPicture = rect.contains(point) && reaches()
            if last != nil { movedAt = now }
            last = point
        }
        var contacts: [LerpTouchTracker.Contact] = []
        if onPicture, pressed || now - movedAt < Self.rest, rect.width > 0, rect.height > 0 {
            contacts = [.init(id: 0, position: SIMD2(Float((point.x - rect.minX) / rect.width),
                                                     Float((rect.maxY - point.y) / rect.height)),
                              pressure: pressed ? 1 : 0.3)]
        }
        tracker.update(contacts, at: now)
        return tracker.touches(at: now)
    }
}

/// The trackpad laid over a whole screen: a finger at the pad's top left is a
/// finger at the screen's top left, all ten of them. The pointer is hidden and
/// held still meanwhile, so nothing under it is clicked. A touchscreen's
/// fingers land where they are, and a mouse is one finger that its movement
/// pushes around.
@MainActor
final class TouchCapture {
    /// The outer edge of a trackpad is hard to reach, so the picture's edge is
    /// this far in from the pad's.
    static let margin: CGFloat = 0.04
    private static let log = Logger(subsystem: LerpDefaults.productionModule, category: "touch")

    private var tracker = LerpTouchTracker()
    private var fingers: [LerpTouchTracker.Contact] = []
    private var press: Float = 0.3
    private var mouse = SIMD2<Float>(0.5, 0.5)
    private var mouseMovedAt = -Double.infinity
    private var mouseDown = false
    private var logged = false
    private(set) var isOn = false

    func begin(on screen: NSScreen) {
        guard !isOn else { return }
        isOn = true
        logged = false
        let id = AmbientSurfacePolicy.displayID(of: screen) ?? CGMainDisplayID()
        let bounds = CGDisplayBounds(id)
        CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
        CGAssociateMouseAndMouseCursorPosition(0)
        NSCursor.hide()
    }

    func end() {
        guard isOn else { return }
        isOn = false
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
        fingers = []
        mouseDown = false
        press = 0.3
        tracker = LerpTouchTracker()
    }

    /// Every finger there is, from any of the four touch events.
    func touched(_ event: NSEvent, in view: NSView) {
        touched(event.touches(matching: .touching, in: nil), in: view, at: CACurrentMediaTime())
    }

    func touched(_ touches: Set<NSTouch>, in view: NSView, at now: Double) {
        guard isOn else { return }
        fingers = touches.compactMap { touch in
            guard let id = touch.identity as? NSObject else { return nil }
            return .init(id: id, position: Self.position(of: touch, in: view))
        }
        if !logged, !fingers.isEmpty {
            logged = true
            Self.log.notice("touch: \(self.fingers.count) finger(s), \(touches.first?.type == .direct ? "screen" : "trackpad", privacy: .public)")
        }
        push(at: now)
    }

    /// Clicks, presses, and a mouse's movement. A trackpad's own movement is
    /// already here as fingers.
    func pointer(_ event: NSEvent) {
        guard isOn else { return }
        let now = CACurrentMediaTime()
        switch event.type {
        case .leftMouseDown:
            mouseDown = true
            press = 1
        case .leftMouseUp:
            mouseDown = false
            press = 0.3
        case .pressure:
            press = event.stage == 0 ? 0.3 : min(1, 0.6 + 0.4 * (Float(event.stage) - 1 + event.pressure))
        case .mouseMoved, .leftMouseDragged:
            guard event.subtype == .mouseEvent, fingers.isEmpty, let size = event.window?.frame.size,
                  size.width > 0, size.height > 0 else { return }
            mouse += SIMD2(Float(event.deltaX / size.width), Float(event.deltaY / size.height))
            mouse = mouse.clamped(lowerBound: .zero, upperBound: .one)
            mouseMovedAt = now
        default:
            return
        }
        push(at: now)
    }

    func touches(at now: Double = CACurrentMediaTime()) -> LerpTouches {
        push(at: now)
        return tracker.touches(at: now)
    }

    private func push(at now: Double) {
        var contacts = fingers.map { finger in
            var finger = finger
            finger.pressure = press
            return finger
        }
        if fingers.isEmpty, now - mouseMovedAt < PointerTouch.rest || (mouseDown && mouseMovedAt > 0) {
            contacts = [.init(id: "mouse", position: mouse, pressure: press)]
        }
        tracker.update(contacts, at: now)
    }

    static func position(of touch: NSTouch, in view: NSView) -> SIMD2<Float> {
        if touch.type == .direct {
            let point = touch.location(in: view)
            let bounds = view.bounds
            let y = (point.y - bounds.minY) / max(1, bounds.height)
            return SIMD2(Float((point.x - bounds.minX) / max(1, bounds.width)), Float(view.isFlipped ? y : 1 - y))
        }
        func reach(_ x: CGFloat) -> Float { Float((x - margin) / (1 - 2 * margin)) }
        return SIMD2(reach(touch.normalizedPosition.x), reach(1 - touch.normalizedPosition.y))
    }
}
