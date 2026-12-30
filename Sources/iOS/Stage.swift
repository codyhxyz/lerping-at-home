import Observation
import SwiftUI
import UIKit

/// The look on screen and everything a hand can do to it.
///
/// Every gesture, slider and colour well goes through `set`, which is
/// `LerpMetalView.setParameter`: there is one copy of a look's values, the
/// view's own, and `revision` is how SwiftUI hears that it moved.
@MainActor @Observable
final class Stage {
    @ObservationIgnored let view: LerpMetalView
    /// Shelf by shelf, the order the library shows and the arrows step through.
    let shaders: [LerpShader]
    /// The pictures on the library's cards, baked by `make ios`.
    @ObservationIgnored let stills = RotationThumbnails(
        searchURLs: [], recipe: .card, readOnlyDirectories: RotationThumbnails.bundledDirectories())
    private(set) var entry: LerpRotationEntry
    private(set) var isShuffling = false
    private(set) var isPlaying = true
    /// What a drag is moving, while it is moving it.
    private(set) var readout: [Readout] = []
    private var revision = 0

    @ObservationIgnored private let tilt = TiltViewer()
    @ObservationIgnored private var grabbed: [Grab] = []
    @ObservationIgnored private var pinched: Grab?
    @ObservationIgnored private var spin: Spin?

    struct Readout: Identifiable, Equatable {
        let label, value: String
        var id: String { label }
    }

    /// One parameter in hand: where it was picked up, and how far a drag
    /// across the short side of the screen takes it.
    private struct Grab {
        let param: LerpParam
        let start: Double
        let perSide: Double
        let horizontal: Bool
    }

    private static let lastLook = "lastLook"
    static let shuffleInterval: TimeInterval = 60

    init() {
        guard let view = LerpMetalView(frame: .zero) else { fatalError("no Metal device") }
        self.view = view
        let shaders = view.shaderLibrary.discover().inShelfOrder()
        self.shaders = shaders
        let saved = UserDefaults.standard.string(forKey: Self.lastLook).map(LerpRotationEntry.init(key:))
        let opening = saved.flatMap { shaders.rotationEntries().contains($0) ? $0 : nil }
            ?? RotationThumbnails.cards(for: shaders.filter { $0.name == "water" })[0].entry
        entry = opening
        view.config.extendedDynamicRange = true
        view.config.shuffleInterval = Self.shuffleInterval
        view.onLook = { [weak self] in self?.took($0) }
        view.onCompileError = { name, error in
            LerpMetalView.log.error("\(name, privacy: .public) did not compile: \(error, privacy: .public)")
        }
        view.play(opening, from: shaders)
        view.start()
    }

    private func took(_ look: LerpRotationEntry) {
        entry = look
        revision += 1
        letGo()
        UserDefaults.standard.set(look.key, forKey: Self.lastLook)
        let tilts = LerpViewer.isUsed(by: view.parameterValues)
        view.viewer = tilts ? { [tilt] in tilt.viewer } : nil
        tilts ? tilt.start(for: view) : tilt.stop()
    }

    // MARK: - Choosing

    var shader: LerpShader { shaders.named(entry.shader)! }

    /// The looks this screensaver comes with, as the Mac's gallery lists them.
    var looks: [LerpRotationEntry] { [shader].rotationEntries() }

    func play(_ look: LerpRotationEntry) {
        isShuffling = false
        view.play(look, from: shaders)
        resume()
    }

    func step(_ direction: Int) {
        guard let name = ShaderLibrary.step(in: shaders.map(\.name), after: entry.shader, offset: direction),
              let look = shaders.named(name).flatMap({ [$0].rotationEntries().first }) else { return }
        play(look)
    }

    func toggleShuffle() {
        isShuffling.toggle()
        if isShuffling {
            resume()
            view.playRotation()
        } else {
            view.play(entry, from: shaders)
        }
    }

    func togglePlaying() { isPlaying ? pause() : resume() }

    private func pause() {
        isPlaying = false
        view.stop()
    }

    private func resume() {
        guard !isPlaying else { return }
        isPlaying = true
        view.start()
    }

    // MARK: - Values

    /// As drawn: a drifting parameter at its place on its curve.
    func value(_ name: String) -> LerpParamValue? {
        _ = revision
        return view.liveParameterValues?[name]
    }

    func set(_ name: String, _ value: LerpParamValue) {
        guard view.setParameter(name, value) else { return }
        revision += 1
        if !isPlaying { view.renderOnce() }
    }

    var isChanged: Bool {
        _ = revision
        guard let now = view.parameterValues else { return false }
        return !now.rendersSameLook(as: shader.parameterValues(for: entry))
    }

    /// Whether anything moves by itself, so a panel showing it should too.
    var drifts: Bool {
        _ = revision
        return view.parameterValues?.activeAnimations.isEmpty == false
    }

    func reset() {
        spin = nil
        view.show(entry, of: shader)
        if !isPlaying { view.renderOnce() }
    }

    /// Somewhere new inside the look's own limits. Speed stays: it multiplies
    /// the clock, so moving it jumps the picture rather than changing it.
    func roll() {
        for param in shader.parameters where !Self.isCamera(param) && param.name != "speed" {
            switch param.type {
            case .float, .int:
                set(param.name, .scalar(.random(in: param.min...param.max)))
            case .color:
                let hue = Double.random(in: 0...1)
                set(param.name, .color(LerpColor(hue: hue, saturation: .random(in: 0.3...0.95),
                                                 brightness: .random(in: 0.15...1), alpha: 1).lerp))
            case .bool:
                break
            }
        }
    }

    static func isCamera(_ param: LerpParam) -> Bool {
        [LerpTurn.yawParameter, LerpTurn.pitchParameter, LerpTurn.magnifyParameter].contains(param.name)
    }

    // MARK: - Hands

    /// What one finger holds. A look with a camera turns under it. Any other
    /// gives it the first two things its author put a slider on: across for the
    /// first, up for the second.
    private func handles() -> [(param: LerpParam, perSide: Double, horizontal: Bool)] {
        let params = shader.parameters
        let turn = [(LerpTurn.yawParameter, true), (LerpTurn.pitchParameter, false)].compactMap { name, across in
            LerpTurn.parameter(name, in: params).map { ($0, LerpTurn.degreesPerShortSide, across) }
        }
        if !turn.isEmpty { return turn }
        let free = params.filter {
            $0.type == .float && !Self.isCamera($0) && !["speed", LerpViewer.gainParameter].contains($0.name)
        }
        return zip(free, [true, false]).map { ($0, $0.max - $0.min, $1) }
    }

    func grab() {
        spin = nil
        grabbed = handles().compactMap { handle in
            value(handle.param.name)?.scalarValue.map {
                Grab(param: handle.param, start: $0, perSide: handle.perSide, horizontal: handle.horizontal)
            }
        }
    }

    /// `moved` is the whole drag so far, in short sides, up positive.
    func drag(by moved: CGSize) {
        for grab in grabbed {
            let delta = (grab.horizontal ? moved.width : moved.height) * grab.perSide
            set(grab.param.name, .scalar(LerpTurn.moved(grab.param, from: grab.start, by: delta)))
        }
        if let first = grabbed.first, !Self.isCamera(first.param) { show(grabbed.map(\.param)) }
    }

    /// Fingers up, at `velocity` short sides a second. A turned scene keeps
    /// turning and comes to rest; a setting stays where it was put.
    func release(velocity: CGSize) {
        if let first = grabbed.first, Self.isCamera(first.param), hypot(velocity.width, velocity.height) > 0.3 {
            spin = Spin { [weak self] seconds in
                guard let self else { return }
                for grab in grabbed {
                    guard let now = value(grab.param.name)?.scalarValue else { continue }
                    let delta = (grab.horizontal ? velocity.width : velocity.height) * grab.perSide * seconds
                    set(grab.param.name, .scalar(LerpTurn.moved(grab.param, from: now, by: delta)))
                }
            }
        }
        readout = []
    }

    func pinch(began: Bool, scale: Double) {
        if began {
            let params = shader.parameters
            pinched = (LerpTurn.parameter(LerpTurn.magnifyParameter, in: params)
                ?? ["zoom", "scale", "size"].lazy.compactMap { LerpTurn.parameter($0, in: params) }.first)
                .flatMap { param in
                    value(param.name)?.scalarValue.map { Grab(param: param, start: $0, perSide: 0, horizontal: false) }
                }
        }
        guard let pinched, scale > 0 else { return }
        let stops = pinched.param.name == LerpTurn.magnifyParameter
        set(pinched.param.name, .scalar(stops ? pinched.start + log2(scale) : pinched.start * scale))
        if !stops { show([pinched.param]) }
    }

    func letGo() {
        grabbed = []
        pinched = nil
        spin = nil
        readout = []
    }

    func endPinch() {
        pinched = nil
        readout = []
    }

    private func show(_ params: [LerpParam]) {
        readout = params.compactMap { param in
            value(param.name)?.scalarValue.map {
                Readout(label: param.label, value: $0.formatted(.number.precision(.fractionLength(2))))
            }
        }
    }
}

/// A turn that keeps going after the hand leaves, slowing as it goes. `step`
/// is given the seconds of full-speed motion each frame is worth.
@MainActor
private final class Spin: NSObject {
    private static let settle = 0.45
    private let step: (Double) -> Void
    private var link: CADisplayLink?
    private var age = 0.0

    init(step: @escaping (Double) -> Void) {
        self.step = step
        super.init()
        let link = CADisplayLink(target: Relay(self), selector: #selector(Relay.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    deinit { MainActor.assumeIsolated { link?.invalidate() } }

    /// The link holds its target, so it is given one that does not hold us.
    private final class Relay: NSObject {
        weak var spin: Spin?
        init(_ spin: Spin) { self.spin = spin }
        @objc @MainActor func tick(_ link: CADisplayLink) { spin?.tick(link) }
    }

    private func tick(_ link: CADisplayLink) {
        let seconds = link.targetTimestamp - link.timestamp
        age += seconds
        step(seconds * exp(-age / Self.settle))
        if age > Self.settle * 7 {
            link.invalidate()
            self.link = nil
        }
    }
}

extension LerpColor {
    var lerp: SIMD4<Float> {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return SIMD4(Float(red), Float(green), Float(blue), Float(alpha))
    }
}
