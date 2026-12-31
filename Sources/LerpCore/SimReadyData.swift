import Foundation
import Metal
import simd

/// NVIDIA's SimReady objects — meshes with real materials, masses and
/// friction — as looks. A look opts in with
///
///     // lerp-requires: simready
///     // lerp-data: simready:<scene>
///
/// where `<scene>` is one of `SimReadyScenes`. The engine draws one fullscreen
/// fragment function, so the scene is drawn here, in `encodeCompute`, into a
/// texture the look's own fragment develops with `lerpSimReady`.
///
/// **Purity.** A scene is a function of `(time, seed, params)`: the physics in
/// `spill` was simulated ahead of time (`simready-convert.py bake`) and is read
/// back, never stepped.
public final class SimReadyData: LerpDataProvider {
    private let device: MTLDevice
    private let scene: SimReadyScene
    private var renderer: SimReadyRenderer?
    private var picture: MTLTexture?
    private lazy var black: MTLTexture? = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        let t = device.makeTexture(descriptor: d)
        t?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt16](repeating: 0, count: 4), bytesPerRow: 8)
        return t
    }()

    public init?(device: MTLDevice, spec: String) {
        let parts = spec.split(separator: ":").map(String.init)
        guard parts.count == 2, parts[0] == "simready", let scene = SimReadyScenes.make(parts[1]) else { return nil }
        self.device = device
        self.scene = scene
    }

    public var metalPrelude: String { SimReadyMetal.lookPrelude }

    public func bind(to encoder: MTLRenderCommandEncoder, uniforms: LerpUniforms) {
        encoder.setFragmentTexture(picture ?? black, index: 1)
    }

    public func encodeCompute(into commandBuffer: MTLCommandBuffer, uniforms: LerpUniforms, params: LerpParameterValues?) {
        picture = nil
        if renderer == nil { renderer = SimReadyRenderer(device: device) }
        let moment = SimReadyMoment(uniforms: uniforms, params: params)
        guard let renderer, let cast = SimReadyCast.of(scene.cast(moment), device: device) else { return }
        var frame = scene.frame(moment, cast: cast)
        moment.hold(&frame)
        let view = SIMD2(moment.number("view", 0), moment.time * 0.03)
        picture = renderer.draw(frame, cast: cast, resolution: uniforms.resolution, view: view, into: commandBuffer)
    }
}

/// What a scene is told: when it is, and where the sliders are.
struct SimReadyMoment {
    let time: Float, seed: Float
    let aspect: Float
    private let viewer: LerpViewer
    private let params: LerpParameterValues?

    init(uniforms: LerpUniforms, params: LerpParameterValues?) {
        time = max(0, uniforms.time) * Float(params?["speed"]?.scalarValue ?? 1)
        seed = uniforms.seed
        aspect = uniforms.resolution.x / max(1, uniforms.resolution.y)
        viewer = uniforms.viewer
        self.params = params
    }

    func number(_ name: String, _ fallback: Float) -> Float { params?[name]?.scalarValue.map { Float($0) } ?? fallback }
    func choice(_ name: String, of count: Int) -> Int { min(max(Int(number(name, 0).rounded()), 0), count - 1) }

    /// A colour parameter as linear light.
    func color(_ name: String, _ fallback: SIMD3<Float>) -> SIMD3<Float> {
        guard case let .color(c)? = params?[name] else { return fallback }
        func open(_ v: Double) -> Float { Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) }
        return SIMD3(open(Double(c.x)), open(Double(c.y)), open(Double(c.z)))
    }

    /// The hand on the picture (`LerpTurn`), then the head in front of it.
    func hold(_ f: inout SimReadyFrame) {
        var fwd = simd_normalize(f.target - f.eye)
        var right = simd_normalize(simd_cross(fwd, f.up))
        LerpTurn.orbit(yaw: number(LerpTurn.yawParameter, 0), pitch: number(LerpTurn.pitchParameter, 0),
                       magnify: number(LerpTurn.magnifyParameter, 0), pivot: f.target, up: f.up,
                       eye: &f.eye, right: &right, fwd: &fwd)
        let reach = simd_length(f.target - f.eye), up = simd_cross(right, fwd)
        f.focus *= reach / max(1e-4, simd_length(f.target - f.eye))
        f.up = up
        if viewer != .centered {
            let e = SIMD3(viewer.offset.x, viewer.offset.y, viewer.offset.z) * reach * LerpViewer.gain(in: params) * 0.6
            f.eye += right * e.x + up * e.y + fwd * e.z
        }
    }

    /// A repeatable number in 0..<1 for item `i`, stream `k`, and this launch.
    func random(_ i: Int, _ k: Int) -> Float { Self.random(i, k, salt: UInt32(seed * 65536)) }

    static func random(_ i: Int, _ k: Int, salt: UInt32 = 0) -> Float {
        var x = UInt32(truncatingIfNeeded: i) &* 0x9E37_79B1 ^ UInt32(truncatingIfNeeded: k) &* 0x85EB_CA77 ^ salt &* 0xC2B2_AE3D
        x ^= x >> 15; x = x &* 0x2C1B_3C6D; x ^= x >> 12; x = x &* 0x297A_2D39; x ^= x >> 15
        return Float(x >> 8) / Float(1 << 24)
    }
}
