import Foundation
import simd

/// Fingers on the picture, whatever they are really on: a trackpad laid over
/// the whole screen, a touchscreen, or the pointer standing in for one finger.
/// Laid out in `LerpUniforms` as `touch[10]` then `touchMove[10]`.
///
/// A finger keeps its slot from landing until it has faded out after lifting,
/// so a look can hold something per finger; slots below `count` may be empty
/// (strength 0). `.none` is what every render gets unless a host opts in.
public struct LerpTouches: Equatable, Sendable {
    public static let capacity = 10

    /// xy where, 0…1 with y down (`lerpScreenUV`); z pressure, about 0.3 for a
    /// finger resting and 1 for a full press; w seconds since it landed.
    public internal(set) var place = [SIMD4<Float>](repeating: .zero, count: capacity)
    /// xy velocity in screens a second; z strength, 0…1: up as it lands, 1
    /// while it is down, away after it lifts; w 1 while down, 0 once lifted.
    public internal(set) var move = [SIMD4<Float>](repeating: .zero, count: capacity)
    /// One past the last slot in use.
    public internal(set) var count = 0

    public init() {}
    public static let none = LerpTouches()

    /// One steady finger, for a still.
    public init(at position: SIMD2<Float>, pressure: Float = 0.3) {
        place[0] = SIMD4(position.x, position.y, pressure, 1)
        move[0] = SIMD4(0, 0, 1, 1)
        count = 1
    }

    /// The finger that has been down longest.
    public var first: Int? {
        (0..<count).filter { move[$0].w > 0 }.max { place[$0].w < place[$1].w }
    }
}

/// Turns the contacts a host sees into `LerpTouches`: which finger is which,
/// how fast each is going, and the fade after it lifts. Pure in its inputs and
/// clock, so `LerpPreview --inputs-selftest` drives it without a trackpad.
public struct LerpTouchTracker {
    public struct Contact {
        public var id: AnyHashable
        /// 0…1, y down.
        public var position: SIMD2<Float>
        public var pressure: Float

        public init(id: AnyHashable, position: SIMD2<Float>, pressure: Float = 0.3) {
            self.id = id
            self.position = position
            self.pressure = pressure
        }
    }

    private struct Finger {
        var id: AnyHashable
        var position: SIMD2<Float>
        var velocity = SIMD2<Float>.zero
        var pressure: Float
        var landed: Double
        var seen: Double
        var lifted: Double?
    }

    static let attack = 0.06
    static let release = 0.4
    /// How quickly the velocity follows the finger, seconds.
    static let response = 0.04

    private var fingers = [Finger?](repeating: nil, count: LerpTouches.capacity)

    public init() {}

    public var isEmpty: Bool { fingers.allSatisfy { $0 == nil } }

    /// Every contact there is now. One that is missing has lifted.
    public mutating func update(_ contacts: [Contact], at now: Double) {
        for slot in fingers.indices {
            guard var finger = fingers[slot], finger.lifted == nil,
                  !contacts.contains(where: { $0.id == finger.id }) else { continue }
            finger.velocity = Self.settled(finger, at: now)
            finger.lifted = now
            fingers[slot] = finger
        }
        for contact in contacts {
            let position = simd_clamp(contact.position, .zero, .one)
            if let slot = fingers.firstIndex(where: { $0?.id == contact.id && $0?.lifted == nil }),
               var finger = fingers[slot] {
                let dt = now - finger.seen
                if dt > 0 {
                    let measured = (position - finger.position) / Float(max(dt, 1.0 / 500))
                    finger.velocity += (measured - finger.velocity) * Float(1 - exp(-dt / Self.response))
                    finger.seen = now
                }
                finger.position = position
                finger.pressure = contact.pressure
                fingers[slot] = finger
            } else if let slot = freeSlot(at: now) {
                fingers[slot] = Finger(id: contact.id, position: position, pressure: contact.pressure,
                                       landed: now, seen: now)
            }
        }
    }

    public mutating func touches(at now: Double) -> LerpTouches {
        var out = LerpTouches()
        for slot in fingers.indices {
            guard let finger = fingers[slot] else { continue }
            var strength = min(1, max(0, now - finger.landed) / Self.attack)
            if let lifted = finger.lifted { strength *= 1 - (now - lifted) / Self.release }
            guard strength > 0 || finger.lifted == nil else { fingers[slot] = nil; continue }
            let velocity = finger.lifted == nil ? Self.settled(finger, at: now) : finger.velocity
            out.place[slot] = SIMD4(finger.position.x, finger.position.y, finger.pressure,
                                    Float(max(0, now - finger.landed)))
            out.move[slot] = SIMD4(velocity.x, velocity.y, Float(max(0, strength)), finger.lifted == nil ? 1 : 0)
            out.count = slot + 1
        }
        return out
    }

    /// A finger held still sends nothing, so its last velocity is let go of.
    private static func settled(_ finger: Finger, at now: Double) -> SIMD2<Float> {
        let quiet = now - finger.seen - 1.0 / 30
        return quiet > 0 ? finger.velocity * Float(exp(-quiet / response)) : finger.velocity
    }

    private func freeSlot(at now: Double) -> Int? {
        fingers.firstIndex { $0 == nil || $0?.lifted.map { now - $0 >= Self.release } == true }
            // All ten in use: the one that lifted first makes way.
            ?? fingers.indices.filter { fingers[$0]?.lifted != nil }
                .min { fingers[$0]!.lifted! < fingers[$1]!.lifted! }
    }
}

/// Which live inputs a look reads, so a host runs only those.
public struct LerpInputUse: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let touch = LerpInputUse(rawValue: 1)
    public static let motion = LerpInputUse(rawValue: 2)

    /// Read off the source, so there is nothing to declare: a look uses touch
    /// because it says `u.touch…` or `lerpTouch…`.
    init(source: String) {
        func mentions(_ pattern: String) -> Bool { source.range(of: pattern, options: .regularExpression) != nil }
        self = []
        if mentions(#"\.touch(Move|Count)?\b|\blerpTouch"#) { insert(.touch) }
        if mentions(#"\.(lidAngle|lidTurn|gravityDir|knock)\b|\blerpDown"#) { insert(.motion) }
    }

    /// The signals a parameter's `// lerp-react:` follows.
    init(params: LerpParameterValues?) {
        self = []
        guard let params else { return }
        // Asked every frame: the reaction first, since few parameters have one.
        for param in params.parameters {
            guard let reaction = param.reaction, params.isReacting(param.name) else { continue }
            switch reaction.signal.split(separator: ".").first {
            case "touch": insert(.touch)
            case "lid", "tilt", "knock": insert(.motion)
            default: break
            }
        }
    }
}

enum LerpInputSource {
    /// Spliced into the prelude after `struct LerpUniforms`.
    static let metal = """
    // Live input: see "Touch and motion" in PORTING.md. With nothing touching
    // and no sensor, the touch helpers return 0 and lerpDown is straight down.

    // Where finger i is, in lerpUV's space.
    static inline float2 lerpTouchUV(constant LerpUniforms& u, int i) {
        float2 p = float2(u.touch[i].x, 1.0 - u.touch[i].y) * u.resolution;
        return (2.0 * p - u.resolution) / min(u.resolution.x, u.resolution.y);
    }

    // How fast finger i is going, in lerpUV units a second.
    static inline float2 lerpTouchVelocity(constant LerpUniforms& u, int i) {
        return float2(u.touchMove[i].x, -u.touchMove[i].y) * 2.0 * u.resolution / min(u.resolution.x, u.resolution.y);
    }

    // 1 under a finger, falling to 0 about 2.5 radii away. A press widens it.
    static inline float lerpTouchGlow(constant LerpUniforms& u, float2 uv, float radius) {
        float sum = 0.0;
        for (int i = 0; i < u.touchCount; i++) {
            float2 d = uv - lerpTouchUV(u, i);
            float r = radius * (0.8 + 0.6 * u.touch[i].z);
            sum += u.touchMove[i].z * exp(-dot(d, d) / (r * r));
        }
        return min(sum, 1.0);
    }

    // The way the fingers are dragging this point, in lerpUV units a second.
    static inline float2 lerpTouchDrag(constant LerpUniforms& u, float2 uv, float radius) {
        float2 sum = 0.0;
        for (int i = 0; i < u.touchCount; i++) {
            float2 d = uv - lerpTouchUV(u, i);
            sum += u.touchMove[i].z * exp(-dot(d, d) / (radius * radius)) * lerpTouchVelocity(u, i);
        }
        return sum;
    }

    // Which way is down on the glass, in lerpUV's axes: (0, -1) until the Mac
    // is leaned to one side.
    static inline float2 lerpDown(constant LerpUniforms& u) {
        return normalize(u.gravityDir.xy + float2(0.0, -1e-4));
    }
    """
}
