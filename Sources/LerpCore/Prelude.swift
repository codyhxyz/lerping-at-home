import Foundation

/// The Metal source prelude prepended to every shader file (built-in and custom)
/// before runtime compilation. It defines the uniform block, the fullscreen-triangle
/// vertex function, and a small library of helpers shared by all shaders.
///
/// Custom shaders may use anything declared here. The only requirement for a shader
/// file is that it defines:
///
///     fragment half4 lerpMain(float4 pos [[position]],
///                            constant LerpUniforms& u [[buffer(0)]])
///
public enum LerpPrelude {
    private static let header = """
    #include <metal_stdlib>
    using namespace metal;

    #define PI     3.14159265358979323846
    #define TWO_PI 6.28318530718
    """

    /// `struct LerpUniforms` for a given parameter list. The fixed header
    /// (`LerpParamLayout.headerSize` bytes) is always the same fields; a
    /// shader's `// lerp-param:` declarations are appended as extra members,
    /// which is why reading a parameter needs no change to the `lerpMain`
    /// signature. The audio fields and then `viewer` were appended to the fixed
    /// head after the original three, so a shader that never names them
    /// compiles and renders exactly as before; they read 0 whenever the host is
    /// not capturing audio or tracking a head, which is everywhere but the
    /// playground. Touch and motion (`LerpTouch.swift`, `LerpMotion.swift`)
    /// follow them the same way.
    public static func uniformsStruct(parameters: [LerpParam] = []) -> String {
        var text = """
        struct LerpUniforms {
            float2 resolution; // drawable size in pixels
            float  time;       // seconds since the renderer started
            float  seed;       // random per-launch seed in [0, 1)
            float  audioLevel;  // smoothed system-audio loudness, ~0..1 (0 = off/silent)
            float  audioBass;   // ~20-250 Hz band, ~0..1
            float  audioMid;    // ~250-4000 Hz band, ~0..1
            float  audioTreble; // ~4-16 kHz band, ~0..1
            float  audioBeat;   // onset envelope, ~0..1
            float4 viewer;      // watcher's head, xyz (0 = centred); see lerpViewerRay
            float4 touch[10];     // fingers: xy where (lerpScreenUV), z pressure 0..1, w seconds down
            float4 touchMove[10]; // xy screens/s, z strength 0..1 (fades after lifting), w 1 while down
            float4 gravityDir;    // xyz gravity in screen axes, in g; (0,-1,0) = upright
            int    touchCount;    // loop i < touchCount; an empty slot has strength 0
            float  lidAngle;      // degrees between keys and screen (0 = no sensor)
            float  lidTurn;       // degrees the lid was just moved, easing back to 0
            float  knock;         // 0..1, jumps on a knock and rings away
        """
        if !parameters.isEmpty {
            text += "\n    // --- declared by `// lerp-param:` in the shader file ---\n"
            text += LerpParamLayout.mslFields(parameters)
        }
        return text + "\n};"
    }

    private static let functions = """
    // Fullscreen triangle — no vertex buffer needed.
    vertex float4 lerpVertex(uint vid [[vertex_id]]) {
        float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        return float4(p[vid], 0.0, 1.0);
    }

    // Centered, aspect-corrected UV: [-1, 1] on the short axis, y pointing up.
    static inline float2 lerpUV(float4 pos, float2 res) {
        float2 p = float2(pos.x, res.y - pos.y);
        return (2.0 * p - res) / min(res.x, res.y);
    }

    // Plain 0..1 UV per axis, y pointing down (like CSS).
    static inline float2 lerpScreenUV(float4 pos, float2 res) {
        return pos.xy / res;
    }

    // GLSL-style mod (floors, unlike fmod which truncates).
    static inline float  glmod (float  x, float y) { return x - y * floor(x / y); }
    static inline float2 glmod2(float2 x, float y) { return x - y * floor(x / y); }
    static inline float3 glmod3(float3 x, float y) { return x - y * floor(x / y); }

    static inline float2 rotate(float2 uv, float th) {
        float c = cos(th), s = sin(th);
        return float2x2(float2(c, s), float2(-s, c)) * uv;
    }

    // Procedural hashes (from paper-design/shaders, Apache-2.0).
    static inline float hash11(float p) {
        p = fract(p * 0.3183099) + 0.1;
        p *= p + 19.19;
        return fract(p * p);
    }
    static inline float hash21(float2 p) {
        p = fract(p * float2(0.3183099, 0.3678794)) + 0.1;
        p += dot(p, p + 19.19);
        return fract(p.x * p.y);
    }
    static inline float2 hash22(float2 p) {
        p = fract(p * float2(0.3183099, 0.3678794)) + 0.1;
        p += dot(p, p.yx + 19.19);
        return fract(float2(p.x * p.y, p.x + p.y));
    }

    static inline float valueNoise(float2 st) {
        float2 i = floor(st);
        float2 f = fract(st);
        float a = hash21(i);
        float b = hash21(i + float2(1.0, 0.0));
        float c = hash21(i + float2(0.0, 1.0));
        float d = hash21(i + float2(1.0, 1.0));
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    static inline float3 lerpGrainOverlay(float3 color, float2 grainUV, float amount) {
        float overlay = valueNoise(rotate(grainUV, 1.0) + 3.0);
        overlay = mix(overlay, valueNoise(rotate(grainUV, 2.0) - 1.0), 0.5);
        overlay = pow(overlay, 1.3);

        float value = overlay * 2.0 - 1.0;
        float3 overlayColor = float3(step(0.0, value));
        float strength = pow(amount * abs(value), 0.8);
        return mix(color, overlayColor, 0.35 * strength);
    }

    // 2D simplex noise (Ashima/paper-design port), returns roughly [-1, 1].
    static inline float3 lerpPermute(float3 x) { return glmod3(((x * 34.0) + 1.0) * x, 289.0); }
    static inline float snoise(float2 v) {
        const float4 C = float4(0.211324865405187, 0.366025403784439,
                                -0.577350269189626, 0.024390243902439);
        float2 i = floor(v + dot(v, C.yy));
        float2 x0 = v - i + dot(i, C.xx);
        float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
        float4 x12 = x0.xyxy + C.xxzz;
        x12.xy -= i1;
        i = glmod2(i, 289.0);
        float3 p = lerpPermute(lerpPermute(i.y + float3(0.0, i1.y, 1.0)) + i.x + float3(0.0, i1.x, 1.0));
        float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
        m = m * m;
        m = m * m;
        float3 x = 2.0 * fract(p * C.www) - 1.0;
        float3 h = abs(x) - 0.5;
        float3 ox = floor(x + 0.5);
        float3 a0 = x - ox;
        m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
        float3 g;
        g.x = a0.x * x0.x + h.x * x0.y;
        g.yz = a0.yz * x12.xz + h.yz * x12.yw;
        return 130.0 * dot(m, g);
    }

    // Breaks up gradient banding with a tiny screen-space dither
    // (from paper-design/shaders, Apache-2.0).
    static inline float3 lerpDither(float3 color, float4 pos) {
        return color + 1.0 / 256.0 *
            (fract(sin(dot(0.014 * pos.xy, float2(12.9898, 78.233))) * 43758.5453123) - 0.5);
    }
    """

    /// The prelude every shader gets, with no `#line` directive. Use `source`
    /// (or `source(parameters:extra:)`) rather than this — they add the
    /// `#line 1` marker that keeps Metal's diagnostics pointing at the shader
    /// file's own lines.
    public static var helpers: String { helpers(parameters: []) }

    public static func helpers(parameters: [LerpParam]) -> String {
        header + "\n\n" + uniformsStruct(parameters: parameters) + "\n\n" + functions
            + "\n\n" + LerpViewer.metalSource + "\n\n" + LerpTurn.metalSource
            + "\n\n" + LerpInputSource.metal
    }

    /// The standard prelude: helpers plus the `#line 1` marker.
    public static var source: String { source(parameters: [], extra: "") }

    /// The prelude with a data provider's MSL declarations spliced in between
    /// the helpers and the `#line 1` marker, so shader line numbers still match
    /// the file no matter how much the provider declares.
    public static func source(extra: String) -> String { source(parameters: [], extra: extra) }

    /// The prelude for one shader: its declared parameters folded into
    /// `LerpUniforms`, then its data provider's declarations, then `#line 1`.
    /// Both additions land *above* the marker, so a compile error still reports
    /// the shader file's own line numbers however much is generated.
    public static func source(parameters: [LerpParam], extra: String) -> String {
        let middle = extra.isEmpty ? "" : "\n" + extra + "\n"
        return helpers(parameters: parameters) + "\n" + middle + "\n#line 1\n"
    }
}
