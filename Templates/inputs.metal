// Inputs — draws everything a look can be touched and moved by.
// Fingers are rings with a tail the way they are going; the line is the lid;
// the water finds its own level; a knock flashes the edge.
// lerp-param: ring  float 0.04 0.3 = 0.12 "Ring size"
// lerp-param: water color = #1B6E8C "Water"

fragment half4 lerpMain(float4 pos [[position]], constant LerpUniforms& u [[buffer(0)]]) {
    float2 uv = lerpUV(pos, u.resolution);
    float px = 2.0 / min(u.resolution.x, u.resolution.y);
    float3 color = float3(0.025, 0.03, 0.05);

    // Water: level across gravity, and rocked by a finger dragged through it.
    float2 down = lerpDown(u);
    float2 along = float2(-down.y, down.x);
    float2 drag = lerpTouchDrag(u, uv, 0.35);
    float wave = 0.02 * sin(9.0 * dot(uv, along) + 1.6 * u.time) + 0.05 * clamp(dot(drag, -down), -1.0, 1.0);
    float depth = dot(uv, down) - 0.45 + wave + 0.12 * u.knock * sin(30.0 * length(uv) - 24.0 * u.time);
    color = mix(color, u.water.rgb * (1.0 - 0.45 * saturate(depth)), smoothstep(-px, px, depth));

    // The lid, seen from the side: the keyboard is flat and the screen turns.
    if (u.lidAngle > 0.0) {
        float a = u.lidAngle * PI / 180.0;
        float2 hinge = float2(0.0, 0.55), p = uv - hinge;
        float2 keys = float2(-1.0, 0.0), lid = float2(-cos(a), sin(a));
        float d = min(length(p - keys * clamp(dot(p, keys), 0.0, 0.3)), length(p - lid * clamp(dot(p, lid), 0.0, 0.3)));
        color = mix(color, float3(0.95, 0.8, 0.45) + 0.03 * abs(u.lidTurn), smoothstep(0.008 + px, 0.008, d));
    }

    for (int i = 0; i < u.touchCount; i++) {
        float2 at = lerpTouchUV(u, i), d = uv - at, v = 0.15 * lerpTouchVelocity(u, i);
        float r = u.ring * (0.7 + u.touch[i].z);
        float circle = smoothstep(0.008 + px, 0.008, abs(length(d) - r));
        float tail = smoothstep(0.02, 0.0, length(d - v * saturate(dot(d, v) / max(dot(v, v), 1e-5))));
        float3 hue = 0.55 + 0.45 * cos(TWO_PI * (float(i) / 10.0 + float3(0.0, 0.33, 0.67)));
        color += u.touchMove[i].z * hue * (circle + 0.6 * tail + 0.25 * exp(-dot(d, d) / (r * r)));
    }

    float2 edge = 1.0 - abs(pos.xy / u.resolution * 2.0 - 1.0);
    color += u.knock * float3(1.0, 0.55, 0.3) * smoothstep(0.12, 0.0, min(edge.x, edge.y));
    return half4(half3(lerpDither(color, pos)), 1.0h);
}
