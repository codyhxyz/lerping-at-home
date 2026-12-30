import Foundation
import Metal
import simd

/// `LerpPreview --inputs-selftest`: touch and motion with no trackpad and no
/// sensor. The tracker and the filter are driven by hand on a made-up clock,
/// and the uniforms are read back by a shader, field by field.
enum InputsSelfTest {
    static func run() {
        checkTouch()
        checkMotion()
        checkSignals()
        checkUse()
        do { try checkMetal() } catch { PreviewMain.fail("inputs: \(error)") }
        print("inputs: finger slots, velocity, fade, lid, tilt, knock, signals, use and the Metal layout passed")
    }

    private static func check(_ ok: Bool, _ what: String) {
        if !ok { PreviewMain.fail("inputs: \(what)") }
    }

    private static func near(_ a: Float, _ b: Float, _ by: Float = 0.02) -> Bool { abs(a - b) <= by }

    private static func checkTouch() {
        var tracker = LerpTouchTracker()
        check(tracker.touches(at: 0) == .none, "nothing touching is .none")
        // Finger a crosses at half a screen a second; b lands beside it.
        for step in 0...30 {
            let t = Double(step) / 60
            var contacts = [LerpTouchTracker.Contact(id: "a", position: SIMD2(0.2 + 0.5 * Float(t), 0.5))]
            if step >= 15 { contacts.append(.init(id: "b", position: SIMD2(0.9, 0.1), pressure: 1)) }
            tracker.update(contacts, at: t)
        }
        var now = tracker.touches(at: 0.5)
        check(now.count == 2 && near(now.place[0].x, 0.45) && near(now.move[0].x, 0.5, 0.03) && near(now.move[0].y, 0),
              "a finger's place and speed: \(now.place[0]) \(now.move[0])")
        check(now.place[1].z == 1 && near(now.place[1].w, 0.25) && now.move[1].z == 1 && now.first == 0, "a second finger")
        // a lifts: b keeps its slot, a fades out of its own.
        tracker.update([.init(id: "b", position: SIMD2(0.9, 0.1))], at: 0.5)
        now = tracker.touches(at: 0.7)
        check(now.count == 2 && near(now.move[0].z, 0.5) && now.move[0].w == 0 && now.move[1].w == 1 && now.first == 1,
              "a lifted finger fades where it was: \(now.move[0])")
        check(near(now.move[0].x, 0.5, 0.03), "a flick keeps its speed as it fades")
        now = tracker.touches(at: 1.0)
        check(now.move[0].z == 0 && now.count == 2, "and is gone, with b still in slot 1")
        tracker.update([.init(id: "b", position: SIMD2(0.9, 0.1)), .init(id: "c", position: SIMD2(2, -1))], at: 1.1)
        now = tracker.touches(at: 1.2)
        check(now.place[0].x == 1 && now.place[0].y == 0 && now.place[0].w < 0.2, "a new finger takes the free slot, kept on the picture")
        tracker.update([], at: 1.2)
        check(tracker.touches(at: 2).count == 0 && tracker.isEmpty, "all up")
        // Held still, a finger that had been moving comes to rest.
        for step in 0...10 { tracker.update([.init(id: 1, position: SIMD2(0.03 * Float(step), 0.5))], at: 3 + Double(step) / 60) }
        check(tracker.touches(at: 3.5).move[0].x < 0.01, "a finger held still has no speed")
        // Twelve at once: ten are kept, none crash it.
        tracker.update((0..<12).map { .init(id: $0 + 100, position: .zero) }, at: 10)
        check(tracker.touches(at: 10.1).count == LerpTouches.capacity, "more fingers than slots")
    }

    private static func checkMotion() {
        var filter = LerpMotionFilter()
        check(filter.motion(at: 0) == .still, "no sensor is .still")
        // Flat on a desk with the lid at a right angle: the screen is upright.
        func settle(_ g: SIMD3<Float>, lid: Float?, from: Double, for seconds: Double) {
            for step in 0..<Int(seconds * 100) {
                let t = from + Double(step) / 100
                if let lid { filter.lid(lid, at: t) }
                filter.acceleration(g, at: t)
            }
        }
        settle(SIMD3(0, 0, -1), lid: 90, from: 0, for: 2)
        var m = filter.motion(at: 2)
        check(near(m.lid, 90) && near(m.lidTurn, 0) && simd_length(m.gravity - SIMD3(0, -1, 0)) < 0.02 && m.knock == 0, "upright: \(m)")
        // Opened to 120: the screen leans back 30 degrees, so gravity goes into it.
        settle(SIMD3(0, 0, -1), lid: 120, from: 2, for: 1)
        m = filter.motion(at: 3)
        check(near(m.gravity.y, -cos(.pi / 6)) && near(m.gravity.z, -sin(.pi / 6)), "leaning back: \(m.gravity)")
        check(m.lidTurn > 20 && m.lidTurn < 30, "the lid has just turned: \(m.lidTurn)")
        settle(SIMD3(0, 0, -1), lid: 120, from: 3, for: 60)
        check(abs(filter.motion(at: 63).lidTurn) < 0.5, "and rests where it is left")
        // The reading a Mac gave in a steep stand: its screen was near upright.
        settle(SIMD3(0.066, -0.770, -0.632), lid: 134, from: 63, for: 2)
        m = filter.motion(at: 65)
        check(near(m.gravity.y, -0.99, 0.03) && abs(m.gravity.z) < 0.15, "a real reading: \(m.gravity)")
        // Right edge down.
        settle(SIMD3(0.5, 0, -0.866), lid: 90, from: 65, for: 2)
        check(near(filter.motion(at: 67).gravity.x, 0.5), "leaning right")
        check(filter.motion(at: 67).knock < 0.05, "none of which was a knock")
        filter.acceleration(SIMD3(0.5, 0.1, -0.7), at: 67.01)
        let hit = filter.motion(at: 67.01).knock, later = filter.motion(at: 67.5).knock
        check(hit > 0.5 && later < 0.2 * hit, "a knock rings away: \(hit) \(later)")
        // M1: no lid sensor. Only the sideways lean is known.
        filter = LerpMotionFilter()
        settle(SIMD3(0.6, -0.5, -0.62), lid: nil, from: 0, for: 2)
        m = filter.motion(at: 2)
        check(m.lid == 0 && near(m.gravity.x, 0.6) && near(m.gravity.y, -0.8) && m.gravity.z == 0, "without a lid sensor: \(m)")
    }

    private static func checkSignals() {
        var motion = LerpMotion()
        var signals = LerpSignalValues(touches: LerpTouches(at: SIMD2(0.25, 0.1), pressure: 0.6), motion: motion)
        check(signals.scalar(for: "touch.x") == 0.25 && near(Float(signals.scalar(for: "touch.y") ?? 0), 0.9)
              && signals.scalar(for: "touch.down") == 1, "a finger as signals, y up")
        check(signals.scalar(for: "lid.angle") == nil && signals.scalar(for: "tilt.side") == 0, "no lid sensor is no signal")
        (motion.lid, motion.lidTurn, motion.knock, motion.gravity) = (110, -50, 0.5, SIMD3(0.3, -0.9, -0.3))
        signals = LerpSignalValues(touches: LerpTouches.none, motion: motion)
        check(signals.scalar(for: "lid.angle") == 110 && signals.scalar(for: "lid.turn") == -30
              && signals.scalar(for: "knock.level") == 0.5 && near(Float(signals.scalar(for: "tilt.back") ?? 0), 0.3), "motion as signals")
        check(signals.scalar(for: "touch.x") == nil && signals.scalar(for: "touch.down") == 0, "no finger, no place")
        check(LerpSignalValues().scalar(for: "touch.down") == nil, "no feed, no signal")
        check(LerpSignalValues.scalarNames.allSatisfy { LerpSignalValues.scalarDomain(for: $0) != nil }, "every signal has a domain")
    }

    private static func checkUse() {
        check(LerpInputUse(source: "return half4(lerpTouchGlow(u, uv, 0.2));") == .touch, "a touch look")
        check(LerpInputUse(source: "float a = u.lidAngle; if (u.touchCount > 0) {}") == [.touch, .motion], "both")
        check(LerpInputUse(source: "u.audioBeat + u.viewer.x + u.gravity") == [], "neither")
        let parsed = LerpParamParser.parse(source: """
            // lerp-param: a float 0 1 = 0.5
            // lerp-react: a <- lid.angle 0..1
            """)
        var values = LerpParameterValues(parsed.parameters)
        check(parsed.errors.isEmpty && LerpInputUse(params: values) == .motion, "a reaction uses its input")
        values.set("a", to: 0.2)
        check(LerpInputUse(params: values) == [], "and one held by hand does not")
    }

    private static func checkMetal() throws {
        var touches = LerpTouches()
        for i in 0..<LerpTouches.capacity {
            touches.place[i] = SIMD4(Float(i), 1, 2, 3)
            touches.move[i] = SIMD4(4, 5, 6, Float(i) + 7)
        }
        touches.count = 10
        var motion = LerpMotion()
        (motion.lid, motion.lidTurn, motion.knock, motion.gravity) = (11, 12, 13, SIMD3(14, 15, 16))
        // Red counts the fields that are where they should be.
        let source = """
            // lerp-param: tail color = (0.25, 0.5, 0.75)
            // lerp-param: last float 0 100 = 42
            fragment half4 lerpMain(float4 pos [[position]], constant LerpUniforms& u [[buffer(0)]]) {
                int ok = 0;
                for (int i = 0; i < 10; i++) {
                    ok += all(u.touch[i] == float4(i, 1, 2, 3));
                    ok += all(u.touchMove[i] == float4(4, 5, 6, i + 7));
                }
                ok += all(u.gravityDir == float4(14, 15, 16, 0));
                ok += u.touchCount == 10; ok += u.lidAngle == 11.0; ok += u.lidTurn == 12.0; ok += u.knock == 13.0;
                ok += all(u.tail.xyz == float3(0.25, 0.5, 0.75)); ok += u.last == 42.0;
                ok += u.viewer.x == 0.5; ok += u.audioBeat == 0.125;
                return half4(half(ok), 0, 0, 1);
            }
            """
        let bare = """
            fragment half4 lerpMain(float4 pos [[position]], constant LerpUniforms& u [[buffer(0)]]) {
                float2 uv = lerpUV(pos, u.resolution);
                float2 down = lerpDown(u);
                return half4(half(lerpTouchGlow(u, uv, 0.3)), half(length(lerpTouchDrag(u, uv, 0.3))), half(down.x), half(-down.y));
            }
            """
        let (renderer, library) = PreviewMain.makeLibrary([])
        func pixel(_ name: String, _ source: String, _ uniforms: LerpUniforms,
                   _ overrides: [String: LerpParamValue] = [:]) throws -> [Float] {
            let shader = LerpShader(name: name, source: source, isBuiltIn: false, url: nil)
            let pipeline = try library.pipeline(for: shader, pixelFormat: .rgba16Float)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .shared
            guard let target = renderer.device.makeTexture(descriptor: descriptor),
                  let buffer = renderer.encodePass(target: target, pipeline: pipeline, uniforms: uniforms,
                                                   params: shader.defaultParameterValues(),
                                                   signals: .init(overrides: overrides)) else { return [] }
            buffer.commit()
            buffer.waitUntilCompleted()
            var half = [Float16](repeating: 0, count: 4)
            target.getBytes(&half, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
            return half.map(Float.init)
        }
        let one = SIMD2<Float>(1, 1)
        let full = LerpUniforms(resolution: one, time: 0, seed: 0, audio: .init(beat: 0.125), viewer: .init(x: 0.5),
                                touches: touches, motion: motion)
        check(full.touches == touches && full.motion == motion, "uniforms give back what they were given")
        let count = try pixel("inputs-layout", source, full)
        check(count.first == 29, "fields in place: \(count.first ?? -1) of 29")
        let quiet = try pixel("inputs-quiet", bare, LerpUniforms(resolution: one, time: 0, seed: 0))
        check(quiet == [0, 0, 0, 1], "nothing touching, straight down: \(quiet)")
        let fixture = try pixel("inputs-quiet", bare, LerpUniforms(resolution: one, time: 0, seed: 0),
                                ["touch.x": .scalar(0.5), "touch.y": .scalar(0.5), "tilt.side": .scalar(0.6)])
        check(near(fixture[0], 1) && near(fixture[2], 0.6) && near(fixture[3], 0.8), "--signal reaches the uniforms: \(fixture)")
    }
}
