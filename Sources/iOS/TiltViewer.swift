import CoreMotion
import os
import UIKit

/// Turns the device in the hand into where the person is watching from, for
/// the looks that draw the screen as a window (`LerpViewer`).
///
/// The gyroscope's turn, summed, and leaking back to centre over a couple of
/// seconds: a tilt looks round the frame's edge, and however the device ends
/// up being held becomes straight on without a calibration step.
@MainActor
final class TiltViewer {
    nonisolated private static let settle = 2.5
    nonisolated private static let reach: Float = 0.45

    private let motion = CMMotionManager()
    private let state = OSAllocatedUnfairLock(initialState: LerpViewer.centered)
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    nonisolated var viewer: LerpViewer { state.withLock { $0 } }

    func start(for view: UIView) {
        guard motion.isGyroAvailable, !motion.isDeviceMotionActive else { return }
        let interval = 1.0 / 100
        motion.deviceMotionUpdateInterval = interval
        let state = state
        let facing = OSAllocatedUnfairLock(initialState: UIInterfaceOrientation.portrait)
        motion.startDeviceMotionUpdates(to: queue) { [weak view] sample, _ in
            guard let rate = sample?.rotationRate else { return }
            DispatchQueue.main.async {
                guard let now = view?.window?.windowScene?.effectiveGeometry.interfaceOrientation else { return }
                facing.withLock { $0 = now }
            }
            // The device's axes, turned into the picture's right and up.
            let (right, up): (Double, Double) = switch facing.withLock({ $0 }) {
            case .landscapeRight: (-rate.y, rate.x)
            case .landscapeLeft: (rate.y, -rate.x)
            case .portraitUpsideDown: (-rate.x, -rate.y)
            default: (rate.x, rate.y)
            }
            state.withLock { viewer in
                let keep = Float(exp(-interval / Self.settle))
                let x = viewer.offset.x * keep - Float(up * interval)
                let y = viewer.offset.y * keep + Float(right * interval)
                viewer = LerpViewer(x: min(max(x, -Self.reach), Self.reach),
                                    y: min(max(y, -Self.reach), Self.reach))
            }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        state.withLock { $0 = .centered }
    }
}
