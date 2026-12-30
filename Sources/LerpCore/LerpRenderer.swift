import Foundation
import Metal
import QuartzCore

/// The fixed head of `struct LerpUniforms` in LerpPrelude.source
/// (`LerpParamLayout.headerSize` bytes). A shader's declared `// lerp-param:`
/// values are appended straight after it in the same fragment buffer 0
/// binding — see `LerpParamLayout`.
public struct LerpUniforms {
    public var resolution: SIMD2<Float>
    public var time: Float
    public var seed: Float
    /// Smoothed loudness of whatever the Mac is playing. Laid out flat as
    /// `audioLevel, audioBass, audioMid, audioTreble, audioBeat` after `seed`.
    /// Zero unless a host feeds it — see `LerpAudioLevels`.
    public var audio: LerpAudioLevels
    /// The watcher's head, for looks that draw the screen as a window. A
    /// `float4` at byte 48, after the audio levels. `.centered` unless a host
    /// feeds it — see `LerpViewer`.
    public var viewer: LerpViewer
    /// Fingers and the Mac's own movement, from byte 64. `.none` and `.still`
    /// unless a host feeds them — see `LerpTouches` and `LerpMotion`.
    private var touchPlace: Fingers
    private var touchMove: Fingers
    private var gravity: SIMD4<Float>
    private var touchCount: Int32
    private var lid: Float
    private var lidTurn: Float
    private var knock: Float

    typealias Finger = SIMD4<Float>
    typealias Fingers = (Finger, Finger, Finger, Finger, Finger, Finger, Finger, Finger, Finger, Finger)
    private static let noFingers: Fingers = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)

    /// The bytes the shader's `struct LerpUniforms` puts each input at.
    static var inputOffsetsMatchMetal: Bool {
        MemoryLayout<Self>.offset(of: \.touchPlace) == 64 && MemoryLayout<Self>.offset(of: \.touchMove) == 224
            && MemoryLayout<Self>.offset(of: \.gravity) == 384 && MemoryLayout<Self>.offset(of: \.touchCount) == 400
            && MemoryLayout<Self>.offset(of: \.knock) == 412
    }

    public var touches: LerpTouches {
        get {
            var out = LerpTouches()
            withUnsafeBytes(of: touchPlace) { out.place = Array($0.bindMemory(to: Finger.self)) }
            withUnsafeBytes(of: touchMove) { out.move = Array($0.bindMemory(to: Finger.self)) }
            out.count = Int(touchCount)
            return out
        }
        set {
            withUnsafeMutableBytes(of: &touchPlace) { to in newValue.place.withUnsafeBytes { to.copyMemory(from: $0) } }
            withUnsafeMutableBytes(of: &touchMove) { to in newValue.move.withUnsafeBytes { to.copyMemory(from: $0) } }
            touchCount = Int32(newValue.count)
        }
    }

    public var motion: LerpMotion {
        get {
            var out = LerpMotion()
            (out.lid, out.lidTurn, out.knock) = (lid, lidTurn, knock)
            out.gravity = SIMD3(gravity.x, gravity.y, gravity.z)
            return out
        }
        set {
            (lid, lidTurn, knock) = (newValue.lid, newValue.lidTurn, newValue.knock)
            gravity = SIMD4(newValue.gravity, 0)
        }
    }

    public init(resolution: SIMD2<Float>, time: Float, seed: Float,
                audio: LerpAudioLevels = .silent, viewer: LerpViewer = .centered,
                touches: LerpTouches = .none, motion: LerpMotion = .still) {
        (touchPlace, touchMove, touchCount) = (Self.noFingers, Self.noFingers, 0)
        (gravity, lid, lidTurn, knock) = (.zero, 0, 0, 0)
        self.resolution = resolution
        self.time = time
        self.seed = seed
        self.audio = audio
        self.viewer = viewer
        if touches.count > 0 { self.touches = touches }
        self.motion = motion
    }
}

/// Audio uniforms, each roughly 0…1. The saver and gallery are silent;
/// offscreen fixtures and the live playground may supply audio explicitly.
public struct LerpAudioLevels: Equatable, Sendable {
    public var level: Float
    public var bass: Float
    public var mid: Float
    public var treble: Float
    public var beat: Float

    public init(level: Float = 0, bass: Float = 0, mid: Float = 0, treble: Float = 0, beat: Float = 0) {
        self.level = level
        self.bass = bass
        self.mid = mid
        self.treble = treble
        self.beat = beat
    }

    public static let silent = LerpAudioLevels()
}

/// Thin encoder: draws one fullscreen-triangle pass of the given pipeline into
/// any texture or drawable. Shared by the live view and the offscreen snapshot
/// path. Its one piece of state is the GPU cost meter, `gpuCost`.
public final class LerpRenderer {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    /// Per-look GPU time, summarised in the log once per look switch. Idle
    /// until a host calls `gpuCost.begin(look:)`. See `LerpGPUCost`.
    public let gpuCost = LerpGPUCost()

    public init?(device: MTLDevice? = nil) {
        guard let device = device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = queue
    }

    /// `params` carries the values for whatever the shader declared with
    /// `// lerp-param:`; they ride along in the same fragment buffer 0 binding,
    /// straight after the fixed uniform head. `data` is the optional
    /// `LerpDataProvider` the shader declared, binding fragment indices 1 and
    /// up. A shader with neither encodes byte-for-byte as it always did.
    ///
    /// Animated parameters (`// lerp-animate:`) are resolved here and nowhere
    /// else, from this frame's own `uniforms.time` and `uniforms.seed`: every
    /// host — the saver, the playground, `--snapshot`, the gallery stills, the
    /// crossfade's outgoing look — draws through this, so all of them agree on
    /// the value at a given (time, seed), and the data provider below is handed
    /// the same resolved values the fragment shader is.
    @discardableResult
    public func encodePass(target: MTLTexture,
                           pipeline: MTLRenderPipelineState,
                           uniforms: LerpUniforms,
                           params held: LerpParameterValues? = nil,
                           data: LerpDataProvider? = nil,
                           signals: LerpSignalValues = .init(),
                           reactionSmoothing: LerpReactionSmoothing? = nil) -> MTLCommandBuffer? {
        let signpost = LerpSignposts.frames.beginInterval("encode")
        defer { LerpSignposts.frames.endInterval("encode", signpost) }
        var uniforms = uniforms
        var signals = signals
        if let audio = signals.audio { uniforms.audio = audio }
        else if uniforms.audio != .silent { signals.audio = uniforms.audio }
        if !signals.overrides.isEmpty {
            uniforms.audio = signals.applyingAudioOverrides(to: uniforms.audio)
            uniforms.touches = signals.applyingTouchOverrides(to: uniforms.touches)
            uniforms.motion = signals.applyingMotionOverrides(to: uniforms.motion)
        }
        let params = held?.resolved(time: uniforms.time, seed: uniforms.seed)
            .reacting(to: signals, at: uniforms.time, smoothing: reactionSmoothing)
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return nil }
        gpuCost.attach(to: commandBuffer, width: target.width, height: target.height)
        // Compute work a provider needs finished before the fragment shader
        // reads it (`LerpGPUSimulation`). A no-op for every other provider, so
        // their command buffers are unchanged.
        data?.encodeCompute(into: commandBuffer, uniforms: uniforms, params: params)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            // The provider has already counted its compute steps as done;
            // run them, or its cached generation would describe bytes that
            // were never written.
            if data != nil { commandBuffer.commit() }
            return nil
        }
        encoder.setRenderPipelineState(pipeline)
        let headerSize = LerpParamLayout.headerSize
        if let tail = params?.packedTail, !tail.isEmpty {
            var block = [UInt8](repeating: 0, count: headerSize + tail.count)
            withUnsafeBytes(of: uniforms) { header in
                precondition(header.count == headerSize,
                             "LerpUniforms value bytes must exactly fill its ABI header")
                block.replaceSubrange(0..<headerSize, with: header)
            }
            block.replaceSubrange(headerSize..<block.count, with: tail)
            encoder.setFragmentBytes(block, length: block.count, index: 0)
        } else {
            var u = uniforms
            encoder.setFragmentBytes(&u, length: headerSize, index: 0)
        }
        data?.bind(to: encoder, uniforms: uniforms, params: params)
        LerpMinecraft.bindIfLoaded(to: encoder, device: device)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return commandBuffer
    }

    public func draw(drawable: CAMetalDrawable,
                     pipeline: MTLRenderPipelineState,
                     uniforms: LerpUniforms,
                     params: LerpParameterValues? = nil,
                     data: LerpDataProvider? = nil,
                     overlay: LerpCrossfade.Overlay? = nil,
                     signals: LerpSignalValues = .init(),
                     reactionSmoothing: LerpReactionSmoothing? = nil) {
        guard let commandBuffer = encodePass(target: drawable.texture,
                                             pipeline: pipeline,
                                             uniforms: uniforms,
                                             params: params,
                                             data: data, signals: signals,
                                             reactionSmoothing: reactionSmoothing) else { return }
        // Mid-crossfade only: the outgoing look, laid over the finished frame.
        if let overlay { LerpCrossfade.encode(overlay, onto: drawable.texture, in: commandBuffer) }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
