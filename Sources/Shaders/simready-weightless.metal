// Weightless — the same objects with nothing holding them down, drifting past.
//
// Objects: NVIDIA SimReady Assets, CC BY 4.0,
// https://huggingface.co/datasets/nvidia/simready-assets. Packed by `make simready`.
//
// lerp-category: SimReady
// lerp-requires: simready
// lerp-data: simready:weightless
//
// lerp-param: set        int 0 4        = 0     "Objects (bakery, orchard, workshop, studio, marbles)"
// lerp-param: crowd      float 0.5 1.3  = 1     "Crowd"
// lerp-param: speed      float 0 4      = 1     "Speed"
// lerp-param: blur       float 0 60     = 28    "Depth of field"
// lerp-param: exposure   float 0.3 2    = 1     "Exposure"
// lerp-param: rig        int 0 1        = 0     "Studio (0 bright, 1 dark)"
// lerp-param: background color          = (0.55, 0.74, 0.90) "Background"
// lerp-param: view       int 0 4        = 0     "Sensor (1 depth, 2 normals, 3 objects, 4 sweep)"
// lerp-param: parallax   float 0 2      = 1     "Head parallax"
// lerp-param: yaw        float -180 180 = 0     "Turn"
// lerp-param: pitch      float -25 40   = 0     "Tilt"
// lerp-param: magnify    float -0.5 1   = 0     "Zoom"
//
// lerp-preset: "Bakery"    set=0
// lerp-preset: "Orchard"   set=1, background=(0.96, 0.80, 0.62)
// lerp-preset: "Workshop"  set=2, background=(0.86, 0.45, 0.30)
// lerp-preset: "Studio"    set=3, background=(0.92, 0.90, 0.86)
// lerp-preset: "Marbles"   set=4, rig=1, background=(0.02, 0.02, 0.03)

fragment half4 lerpMain(float4 pos [[position]],
                        constant LerpUniforms& u [[buffer(0)]],
                        texture2d<half> scene [[texture(1)]]) {
    float3 color = lerpSimReady(scene, pos.xy, u.resolution, u.exposure);
    return half4(half3(lerpDither(color, pos)), 1.0h);
}
