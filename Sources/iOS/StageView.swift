import SwiftUI
import UIKit

/// The render, full bleed, and the hands on it.
struct StageView: UIViewRepresentable {
    let stage: Stage
    let onTap: () -> Void

    func makeCoordinator() -> Hands { Hands(stage: stage, onTap: onTap) }

    func makeUIView(context: Context) -> LerpMetalView {
        let view = stage.view
        let hands = context.coordinator
        let pan = UIPanGestureRecognizer(target: hands, action: #selector(Hands.pan))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: hands, action: #selector(Hands.pinch))
        let twice = UITapGestureRecognizer(target: hands, action: #selector(Hands.reset))
        twice.numberOfTapsRequired = 2
        let once = UITapGestureRecognizer(target: hands, action: #selector(Hands.tap))
        once.require(toFail: twice)
        for gesture in [pan, pinch, twice, once] { view.addGestureRecognizer(gesture) }
        view.isAccessibilityElement = true
        view.accessibilityTraits = .image
        return view
    }

    func updateUIView(_ view: LerpMetalView, context: Context) {
        context.coordinator.onTap = onTap
        view.accessibilityLabel = stage.shader.cardTitle
    }

    @MainActor
    final class Hands: NSObject {
        private let stage: Stage
        var onTap: () -> Void

        init(stage: Stage, onTap: @escaping () -> Void) {
            self.stage = stage
            self.onTap = onTap
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let side = max(1, min(view.bounds.width, view.bounds.height))
            func sides(_ point: CGPoint) -> CGSize { CGSize(width: point.x / side, height: -point.y / side) }
            switch gesture.state {
            case .began: stage.grab()
            case .changed: stage.drag(by: sides(gesture.translation(in: view)))
            case .ended: stage.release(velocity: sides(gesture.velocity(in: view)))
            default: stage.letGo()
            }
        }

        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began: stage.pinch(began: true, scale: gesture.scale)
            case .changed: stage.pinch(began: false, scale: gesture.scale)
            default: stage.endPinch()
            }
        }

        @objc func reset() { stage.reset() }
        @objc func tap() { onTap() }
    }
}
