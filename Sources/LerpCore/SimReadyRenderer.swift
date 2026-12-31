import Foundation
import Metal
import simd

/// One object in a frame.
struct SimReadyInstance {
    var asset: Int
    /// One part of it, or nil for all of it.
    var part: Int?
    /// Object space to world: a rotation, a uniform scale and a move.
    var model: simd_float4x4
    /// Applied first, in object space: a part turning on its own axle.
    var local = matrix_identity_float4x4
    /// 0 whole … 1 every loose piece pulled clear of the rest.
    var explode: Float = 0
    /// Which of the frame's `layers` it is in, 0 nearest.
    var layer = 0
}

/// Everything the renderer draws a frame from. A scene is a function from
/// (time, seed, parameters) to one of these.
struct SimReadyFrame {
    var instances: [SimReadyInstance] = []

    var eye = SIMD3<Float>(0, 1, 2), target = SIMD3<Float>(), up = SIMD3<Float>(0, 1, 0)
    /// Vertical, radians, on any screen at least 1.25 wide for its height.
    var fov: Float = 0.5
    var near: Float = 0.01, far: Float = 40
    /// Distance in focus, and how many pixels of a 1000-pixel-high picture
    /// something infinitely far behind it blurs to.
    var focus: Float = 2, blur: Float = 0
    /// For things in the air, how many sheets they hang in, none reaching into
    /// the next: each is then put out of focus by itself and laid over those
    /// behind it. 0 for a picture blurred in one piece, floor and all.
    var layers = 0

    /// Towards the key light, its light, and how wide it is (tangent of half its angle).
    var light = simd_normalize(SIMD3<Float>(-0.45, 1, 0.35))
    var lightColor = SIMD3<Float>(2.75, 2.62, 2.45)
    var lightWidth: Float = 0.12
    var shadowCenter = SIMD3<Float>(), shadowRadius: Float = 1
    /// How far a corner darkens its neighbourhood, in metres.
    var occlusion: Float = 0.05

    /// 0 a bright studio, 1 a dark one with strip lights.
    var rig = 0
    /// The studio's light on matt surfaces, and in shiny ones. With the key light
    /// these add up to a lit floor being the colour it was given.
    var ambient: Float = 0.22, reflections: Float = 1

    /// nil for objects in the air.
    var floor: SIMD3<Float>? = SIMD3(0.6, 0.6, 0.6)
    var floorRoughness: Float = 0.45
    /// The floor becomes the background between these distances from the target.
    var fadeFrom: Float = 1, fadeTo: Float = 3
    var background = SIMD3<Float>(0.5, 0.5, 0.5)
}

/// Draws a `SimReadyFrame`: a shadow map, a depth and normal pass, soft shadow
/// and ambient occlusion from those, a 4x antialiased physically based pass lit
/// by a key light and a studio, then the lens.
final class SimReadyRenderer {
    /// Most pixels drawn, whatever the drawable: a 5K panel gets this filtered up.
    static let maxPixels: Float = 4_200_000
    static let shadowSize = 3072

    private let device: MTLDevice
    private let pipes: Pipelines
    private var width = 0, height = 0
    private var depth, normals, mask, maskScratch, resolved, soft, output, shadow: MTLTexture?
    private var multisampleColor, multisampleDepth: MTLTexture?
    /// Only for a frame in layers.
    private var multisampleCircle, circles, widest, reach, spreadBy, under: MTLTexture?
    private var instances: LerpBufferRing?
    private var instanceRoom = 0

    init?(device: MTLDevice) {
        guard let pipes = Pipelines.shared(for: device) else { return nil }
        self.device = device
        self.pipes = pipes
    }

    struct Instance {
        var model: simd_float4x4
        var local: simd_float4x4
        var extra: SIMD4<Float>     // explode, a hue for the segment view, 0, 0
    }

    struct Uniforms {
        var viewProjection = matrix_identity_float4x4, view = matrix_identity_float4x4
        var inverse = matrix_identity_float4x4, lightMatrix = matrix_identity_float4x4
        var eye = SIMD4<Float>(), light = SIMD4<Float>(), lightColor = SIMD4<Float>()
        var floor = SIMD4<Float>(), background = SIMD4<Float>(), target = SIMD4<Float>()
        var size = SIMD4<Float>()       // w, h, focal px, near
        var numbers = SIMD4<Float>()    // floor roughness, fade from, fade to, occlusion
        var lens = SIMD4<Float>()       // focus, blur px, shadow radius, light width
        var sense = SIMD4<Float>()      // view, sweep position, near depth, far depth
        var room = SIMD4<Float>()       // ambient, rig, reflections, 0
        var layer = SIMD4<Float>()      // drawn in layers, 0, 0, 0
    }

    struct Object {
        var center: SIMD4<Float>        // xyz, radius
        var albedo: SIMD4<Float>        // rgb, roughness
        var numbers: SIMD4<Float>       // metallic, f0, uv scale
        var has: SIMD4<UInt32>          // albedo, normal, orm maps
    }

    /// Encodes the frame and returns the picture: linear light, alpha 1, or
    /// alpha 0 where a sensor view wrote colours meant to be shown as they are.
    func draw(_ frame: SimReadyFrame, cast: SimReadyCast, resolution: SIMD2<Float>, view mode: SIMD2<Float>,
              into commands: MTLCommandBuffer) -> MTLTexture? {
        let scale = min(1, sqrt(Self.maxPixels / max(1, resolution.x * resolution.y)))
        guard resize(max(8, Int((resolution.x * scale).rounded())), max(8, Int((resolution.y * scale).rounded()))),
              let depth, let normals, let mask, let maskScratch, let resolved, let soft, let output, let shadow,
              let multisampleColor, let multisampleDepth else { return nil }

        var u = uniforms(frame, mode: mode)
        // A sensor has no lens.
        let layers = u.lens.y > 0.5 && mode.x < 0.5 ? frame.layers : 0
        u.layer.x = Float(layers)

        // Instances sorted into runs one draw call can cover.
        struct Run { var layer: Int; var asset: Int; var part: Int?; var first: Int; var count: Int }
        let order = frame.instances.indices.sorted {
            let a = frame.instances[$0], b = frame.instances[$1]
            return (a.layer, a.asset, a.part ?? -1, $0) < (b.layer, b.asset, b.part ?? -1, $1)
        }
        let room = max(1, order.count)
        if instances == nil || instanceRoom < room {
            instanceRoom = room + room / 2
            instances = LerpBufferRing(device: device, length: instanceRoom * MemoryLayout<Instance>.stride, label: "simready.instances")
        }
        guard let buffer = instances?.next() else { return nil }
        let slots = buffer.contents().bindMemory(to: Instance.self, capacity: room)
        var runs: [Run] = []
        for (slot, i) in order.enumerated() {
            let it = frame.instances[i]
            let hue = (Float(it.asset) * 0.61803399 + Float(it.part ?? 0) * 0.27).truncatingRemainder(dividingBy: 1)
            slots[slot] = Instance(model: it.model, local: it.local, extra: SIMD4(it.explode, hue, 0, 0))
            if let last = runs.last, last.layer == it.layer, last.asset == it.asset, last.part == it.part {
                runs[runs.count - 1].count += 1
            } else {
                runs.append(Run(layer: it.layer, asset: it.asset, part: it.part, first: slot, count: 1))
            }
        }

        func drawObjects(_ e: MTLRenderCommandEncoder, shaded: Bool, layer: Int? = nil) {
            e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setVertexBuffer(buffer, offset: 0, index: 1)
            for run in runs where layer == nil || run.layer == layer {
                let asset = cast.assets[run.asset]
                e.setVertexBuffer(asset.vertices, offset: 0, index: 2)
                e.setVertexBuffer(asset.pieces, offset: 0, index: 3)
                for d in asset.head.draws where run.part == nil || run.part == d.part {
                    let m = asset.head.materials[d.material], maps = asset.maps[d.material]
                    let f = (m.ior - 1) / (m.ior + 1)
                    var object = Object(center: SIMD4(asset.center, asset.radius),
                                        albedo: SIMD4(m.albedo[0], m.albedo[1], m.albedo[2], m.roughness),
                                        numbers: SIMD4(m.metallic, f * f, m.scale[0], m.scale[1]),
                                        has: SIMD4(maps[0] == nil ? 0 : 1, maps[1] == nil ? 0 : 1, maps[2] == nil ? 0 : 1, 0))
                    e.setVertexBytes(&object, length: MemoryLayout<Object>.stride, index: 4)
                    if shaded {
                        e.setFragmentBytes(&object, length: MemoryLayout<Object>.stride, index: 1)
                        for (slot, map) in maps.enumerated() { e.setFragmentTexture(map ?? pipes.white, index: slot) }
                    }
                    e.drawIndexedPrimitives(type: .triangle, indexCount: d.count, indexType: .uint32,
                                            indexBuffer: asset.indices, indexBufferOffset: d.first * 4,
                                            instanceCount: run.count, baseVertex: 0, baseInstance: run.first)
                }
            }
        }

        // The key light's view.
        let shadowPass = MTLRenderPassDescriptor()
        shadowPass.depthAttachment.texture = shadow
        shadowPass.depthAttachment.loadAction = .clear
        shadowPass.depthAttachment.storeAction = .store
        shadowPass.depthAttachment.clearDepth = 1
        guard let s = commands.makeRenderCommandEncoder(descriptor: shadowPass) else { return nil }
        s.label = "simready shadow"
        s.setRenderPipelineState(pipes.shadow)
        s.setDepthStencilState(pipes.less)
        s.setDepthClipMode(.clamp)
        s.setDepthBias(0, slopeScale: 1.5, clamp: 0.01)
        drawObjects(s, shaded: false)
        s.endEncoding()

        // Depth and normals, reversed z.
        let pre = MTLRenderPassDescriptor()
        pre.colorAttachments[0].texture = normals
        pre.colorAttachments[0].loadAction = .clear
        pre.colorAttachments[0].storeAction = .store
        pre.depthAttachment.texture = depth
        pre.depthAttachment.loadAction = .clear
        pre.depthAttachment.storeAction = .store
        pre.depthAttachment.clearDepth = 0
        guard let p = commands.makeRenderCommandEncoder(descriptor: pre) else { return nil }
        p.label = "simready depth"
        p.setDepthStencilState(pipes.greater)
        p.setRenderPipelineState(pipes.depth)
        drawObjects(p, shaded: false)
        if u.floor.w > 0 {
            p.setRenderPipelineState(pipes.floorDepth)
            p.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        p.endEncoding()

        guard let c = commands.makeComputeCommandEncoder() else { return nil }
        c.label = "simready occlusion"
        func dispatch(_ pipe: MTLComputePipelineState) {
            c.setComputePipelineState(pipe)
            c.dispatchThreads(MTLSize(width: mask.width, height: mask.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        c.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        c.setTexture(depth, index: 0); c.setTexture(normals, index: 1); c.setTexture(shadow, index: 2); c.setTexture(mask, index: 3)
        dispatch(pipes.occlude)
        for (from, to, step) in [(mask, maskScratch, SIMD2<Int32>(1, 0)), (maskScratch, mask, SIMD2<Int32>(0, 1))] {
            var step = step
            c.setBytes(&step, length: 8, index: 1)
            c.setTexture(from, index: 1); c.setTexture(to, index: 3)
            dispatch(pipes.soften)
        }
        c.endEncoding()

        let rig = pipes.rigs[min(max(frame.rig, 0), pipes.rigs.count - 1)]
        if layers > 0 {
            return lay(layers, u, rig: rig, into: commands) { drawObjects($0, shaded: true, layer: $1) }
        }
        let main = MTLRenderPassDescriptor()
        main.colorAttachments[0].texture = multisampleColor
        main.colorAttachments[0].resolveTexture = resolved
        main.colorAttachments[0].loadAction = .clear
        main.colorAttachments[0].storeAction = .multisampleResolve
        main.depthAttachment.texture = multisampleDepth
        main.depthAttachment.loadAction = .clear
        main.depthAttachment.storeAction = .dontCare
        main.depthAttachment.clearDepth = 0
        guard let m = commands.makeRenderCommandEncoder(descriptor: main) else { return nil }
        m.label = "simready light"
        m.setDepthStencilState(pipes.greater)
        m.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        m.setFragmentTexture(mask, index: 3); m.setFragmentTexture(depth, index: 4)
        m.setFragmentTexture(rig.specular, index: 5); m.setFragmentTexture(rig.diffuse, index: 6)
        m.setRenderPipelineState(pipes.light)
        drawObjects(m, shaded: true)
        if u.floor.w > 0 {
            m.setRenderPipelineState(pipes.floor)
            m.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        m.setRenderPipelineState(pipes.backdrop)
        m.setDepthStencilState(pipes.backdropDepth)
        m.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        m.endEncoding()

        var blurred = u.lens.y > 0.5 && mode.x < 0.5
        if blurred, let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: resolved)
            blit.endEncoding()
        }
        guard let l = commands.makeComputeCommandEncoder() else { return nil }
        l.label = "simready lens"
        l.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        l.setBytes(&blurred, length: 1, index: 1)
        l.setTexture(resolved, index: 0); l.setTexture(depth, index: 1); l.setTexture(soft, index: 2)
        if blurred {
            l.setComputePipelineState(pipes.lens)
            l.dispatchThreads(MTLSize(width: soft.width, height: soft.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        l.setComputePipelineState(pipes.finish)
        l.setTexture(output, index: 2); l.setTexture(soft, index: 3)
        l.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        l.endEncoding()
        return output
    }

    /// The frame a sheet at a time, the farthest first: drawn on nothing, put
    /// out of focus by its own distance, and laid over those behind it.
    private func lay(_ layers: Int, _ given: Uniforms, rig: Rig, into commands: MTLCommandBuffer,
                     draw: (MTLRenderCommandEncoder, Int) -> Void) -> MTLTexture? {
        guard makeRoomForLayers(), let mask, let depth, let resolved, let soft, var to = output, let multisampleColor, let multisampleDepth,
              let multisampleCircle, let circles, let widest, let reach, let spreadBy, var from = under else { return nil }
        var u = given
        for layer in (0..<layers).reversed() {
            let pass = MTLRenderPassDescriptor()
            for (slot, many, one) in [(0, multisampleColor, resolved), (1, multisampleCircle, circles)] {
                let c = pass.colorAttachments[slot]!
                c.texture = many
                c.resolveTexture = one
                c.loadAction = .clear
                c.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                c.storeAction = .multisampleResolve
            }
            pass.depthAttachment.texture = multisampleDepth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
            pass.depthAttachment.clearDepth = 0
            guard let m = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            m.label = "simready sheet"
            m.setDepthStencilState(pipes.greater)
            m.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            m.setFragmentTexture(mask, index: 3); m.setFragmentTexture(depth, index: 4)
            m.setFragmentTexture(rig.specular, index: 5); m.setFragmentTexture(rig.diffuse, index: 6)
            m.setRenderPipelineState(pipes.sheet)
            draw(m, layer)
            m.endEncoding()

            guard let blit = commands.makeBlitCommandEncoder() else { return nil }
            blit.generateMipmaps(for: resolved)
            blit.generateMipmaps(for: circles)
            blit.endEncoding()

            guard let c = commands.makeComputeCommandEncoder() else { return nil }
            c.label = "simready depth of field"
            func run(_ pipe: MTLComputePipelineState, _ textures: [MTLTexture], over size: MTLTexture) {
                c.setComputePipelineState(pipe)
                c.setTextures(textures, range: 0..<textures.count)
                c.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1),
                                  threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            }
            var first = layer == layers - 1
            c.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            c.setBytes(&first, length: 1, index: 1)
            run(pipes.reach, [circles, resolved, widest], over: widest)
            run(pipes.widen, [widest, reach], over: reach)
            run(pipes.spread, [resolved, circles, reach, soft, spreadBy], over: soft)
            run(pipes.lay, [resolved, soft, spreadBy, from, to], over: to)
            c.endEncoding()
            swap(&from, &to)
        }
        return from
    }

    private func uniforms(_ f: SimReadyFrame, mode: SIMD2<Float>) -> Uniforms {
        let w = Float(width), h = Float(height)
        // A screen narrower than 5:4 keeps the width, so nothing is cut off.
        let focal = 0.5 * min(h, w / 1.25) / tan(f.fov / 2)
        let view = SplatData.lookAt(eye: f.eye, target: f.target, up: f.up)
        let n = f.near
        // Reversed z, no far plane: depth is near / distance.
        let projection = simd_float4x4(rows: [
            SIMD4(2 * focal / w, 0, 0, 0), SIMD4(0, 2 * focal / h, 0, 0), SIMD4(0, 0, 0, n), SIMD4(0, 0, -1, 0),
        ])
        let L = simd_normalize(f.light), r = f.shadowRadius
        let lightView = SplatData.lookAt(eye: f.shadowCenter + L * r * 2, target: f.shadowCenter,
                                         up: abs(L.y) > 0.98 ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0))
        let lightProjection = simd_float4x4(rows: [
            SIMD4(1 / r, 0, 0, 0), SIMD4(0, 1 / r, 0, 0), SIMD4(0, 0, -1 / (4 * r), 0), SIMD4(0, 0, 0, 1),
        ])
        var u = Uniforms()
        u.view = view
        u.viewProjection = projection * view
        u.inverse = view.inverse
        u.lightMatrix = lightProjection * lightView
        u.eye = SIMD4(f.eye, 1)
        u.light = SIMD4(L, 0)
        u.lightColor = SIMD4(f.lightColor, 0)
        let standing = f.eye.y / max(1e-4, simd_length(f.eye - f.target)) / 0.16
        u.floor = SIMD4(f.floor ?? .zero, f.floor == nil ? 0 : min(max(standing, 0), 1))
        u.background = SIMD4(f.background, 1)
        u.target = SIMD4(f.target, 0)
        u.size = SIMD4(w, h, focal, n)
        u.numbers = SIMD4(f.floorRoughness, f.fadeFrom, f.fadeTo, f.occlusion)
        u.lens = SIMD4(f.focus, f.blur * min(h, w / 1.25) / 1000, r, f.lightWidth)
        let reach = simd_length(f.eye - f.target)
        u.sense = SIMD4(mode.x, mode.y, reach * 0.6, reach * 1.6)
        u.room = SIMD4(f.ambient, Float(f.rig), f.reflections, 0)
        return u
    }

    private func resize(_ w: Int, _ h: Int) -> Bool {
        if w == width, h == height, output != nil { return true }
        func make(_ format: MTLPixelFormat, _ usage: MTLTextureUsage, w: Int = w, h: Int = h, samples: Int = 1,
                  mips: Bool = false) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = usage
            d.storageMode = samples > 1 ? .memoryless : .private
            if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
            if mips { d.mipmapLevelCount = 4 }
            return device.makeTexture(descriptor: d)
        }
        depth = make(.depth32Float, [.renderTarget, .shaderRead])
        normals = make(.rg16Snorm, [.renderTarget, .shaderRead])
        let half = (w: (w + 1) / 2, h: (h + 1) / 2)
        mask = make(.rg8Unorm, [.shaderRead, .shaderWrite], w: half.w, h: half.h)
        maskScratch = make(.rg8Unorm, [.shaderRead, .shaderWrite], w: half.w, h: half.h)
        soft = make(.rgba16Float, [.shaderRead, .shaderWrite], w: half.w, h: half.h)
        resolved = make(.rgba16Float, [.renderTarget, .shaderRead], mips: true)
        output = make(.rgba16Float, [.shaderRead, .shaderWrite])
        multisampleColor = make(.rgba16Float, .renderTarget, samples: 4)
        multisampleDepth = make(.depth32Float, .renderTarget, samples: 4)
        if shadow == nil { shadow = make(.depth32Float, [.renderTarget, .shaderRead], w: Self.shadowSize, h: Self.shadowSize) }
        (width, height) = (w, h)
        return output != nil && multisampleColor != nil && multisampleDepth != nil && shadow != nil
    }

    private func makeRoomForLayers() -> Bool {
        if under?.width == width, under?.height == height { return true }
        func make(_ format: MTLPixelFormat, _ usage: MTLTextureUsage, w: Int, h: Int, samples: Int = 1, levels: Int = 1) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = usage
            d.storageMode = samples > 1 ? .memoryless : .private
            if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
            d.mipmapLevelCount = levels
            return device.makeTexture(descriptor: d)
        }
        multisampleCircle = make(.r16Float, .renderTarget, w: width, h: height, samples: 4)
        circles = make(.r16Float, [.renderTarget, .shaderRead], w: width, h: height, levels: 4)
        widest = make(.r16Float, [.shaderRead, .shaderWrite], w: (width + 7) / 8, h: (height + 7) / 8)
        reach = make(.r16Float, [.shaderRead, .shaderWrite], w: (width + 7) / 8, h: (height + 7) / 8)
        spreadBy = make(.r16Float, [.shaderRead, .shaderWrite], w: (width + 1) / 2, h: (height + 1) / 2)
        under = make(.rgba16Float, [.shaderRead, .shaderWrite], w: width, h: height)
        return multisampleCircle != nil && circles != nil && widest != nil && reach != nil && spreadBy != nil && under != nil
    }

    // MARK: - Pipelines

    struct Rig { let specular: MTLTexture; let diffuse: MTLTexture }

    final class Pipelines {
        let shadow, depth, floorDepth, light, floor, backdrop, sheet: MTLRenderPipelineState
        let occlude, soften, lens, finish, reach, widen, spread, lay: MTLComputePipelineState
        let less, greater, backdropDepth: MTLDepthStencilState
        let white: MTLTexture
        let rigs: [Rig]

        private static let lock = NSLock()
        nonisolated(unsafe) private static var made: [UInt64: Pipelines] = [:]

        static func shared(for device: MTLDevice) -> Pipelines? {
            lock.lock(); defer { lock.unlock() }
            if let have = made[device.registryID] { return have }
            do {
                let pipes = try Pipelines(device)
                made[device.registryID] = pipes
                return pipes
            } catch {
                NSLog("Lerping: SimReady pipelines failed: %@", "\(error)")
                return nil
            }
        }

        private init(_ device: MTLDevice) throws {
            let library = try device.makeLibrary(source: SimReadyMetal.source, options: nil)
            func function(_ name: String) throws -> MTLFunction {
                guard let f = library.makeFunction(name: name) else { throw LerpSimReady.Broken("no \(name)") }
                return f
            }
            func render(_ vertex: String, _ fragment: String?, _ color: MTLPixelFormat?, _ second: MTLPixelFormat? = nil,
                        samples: Int = 1) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.label = "simready \(vertex)"
                d.vertexFunction = try function(vertex)
                d.fragmentFunction = try fragment.map(function)
                if let color { d.colorAttachments[0].pixelFormat = color }
                if let second { d.colorAttachments[1].pixelFormat = second }
                d.depthAttachmentPixelFormat = .depth32Float
                d.rasterSampleCount = samples
                return try device.makeRenderPipelineState(descriptor: d)
            }
            func compute(_ name: String) throws -> MTLComputePipelineState {
                try device.makeComputePipelineState(function: function(name))
            }
            shadow = try render("simShadowVertex", nil, nil)
            depth = try render("simVertex", "simDepthFragment", .rg16Snorm)
            floorDepth = try render("simFloorVertex", "simFloorDepthFragment", .rg16Snorm)
            light = try render("simVertex", "simLightFragment", .rgba16Float, samples: 4)
            floor = try render("simFloorVertex", "simFloorFragment", .rgba16Float, samples: 4)
            backdrop = try render("simBackdropVertex", "simBackdropFragment", .rgba16Float, samples: 4)
            sheet = try render("simVertex", "simSheetFragment", .rgba16Float, .r16Float, samples: 4)
            occlude = try compute("simOcclude")
            soften = try compute("simSoften")
            lens = try compute("simLens")
            finish = try compute("simFinish")
            reach = try compute("simReach")
            widen = try compute("simWiden")
            spread = try compute("simSpread")
            lay = try compute("simLay")
            func state(_ how: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
                let d = MTLDepthStencilDescriptor()
                d.depthCompareFunction = how
                d.isDepthWriteEnabled = write
                guard let s = device.makeDepthStencilState(descriptor: d) else { throw LerpSimReady.Broken("no depth state") }
                return s
            }
            less = try state(.less, write: true)
            greater = try state(.greater, write: true)
            backdropDepth = try state(.equal, write: false)     // where nothing was drawn: depth 0

            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            d.usage = .shaderRead
            d.storageMode = .shared
            guard let white = device.makeTexture(descriptor: d) else { throw LerpSimReady.Broken("no texture") }
            white.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 255, count: 4), bytesPerRow: 4)
            self.white = white

            // The studios, filtered once: a cube per roughness, and one for diffuse.
            guard let queue = device.makeCommandQueue(), let commands = queue.makeCommandBuffer(),
                  let c = commands.makeComputeCommandEncoder() else { throw LerpSimReady.Broken("no queue") }
            let filter = try compute("simStudio")
            c.setComputePipelineState(filter)
            func cube(_ size: Int, _ levels: Int) throws -> MTLTexture {
                let d = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba16Float, size: size, mipmapped: levels > 1)
                d.mipmapLevelCount = levels
                d.usage = [.shaderRead, .shaderWrite]
                d.storageMode = .private
                guard let t = device.makeTexture(descriptor: d) else { throw LerpSimReady.Broken("no cube") }
                return t
            }
            var rigs: [Rig] = []
            for rig in 0..<2 {
                let specular = try cube(256, 7), diffuse = try cube(16, 1)
                for level in 0...7 {
                    let last = level == 7
                    guard let face = (last ? diffuse : specular).makeTextureView(
                        pixelFormat: .rgba16Float, textureType: .type2DArray, levels: (last ? 0 : level)..<(last ? 1 : level + 1), slices: 0..<6)
                    else { throw LerpSimReady.Broken("no cube face") }
                    var how = SIMD4<Float>(last ? -1 : Float(level) / 6, Float(rig), Float(face.width), 0)
                    c.setTexture(face, index: 0)
                    c.setBytes(&how, length: 16, index: 0)
                    c.dispatchThreads(MTLSize(width: face.width, height: face.width, depth: 6),
                                      threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                }
                rigs.append(Rig(specular: specular, diffuse: diffuse))
            }
            c.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            if let error = commands.error { throw error }
            self.rigs = rigs
        }
    }
}
