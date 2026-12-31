// Engine — a V12 with its pulleys turning, coming apart along the lines it
// went together on, every bolt by itself, and closing up again.
//
// Objects: NVIDIA SimReady Assets, CC BY 4.0,
// https://huggingface.co/datasets/nvidia/simready-assets. Packed by `make simready`.
//
// lerp-category: SimReady
// lerp-requires: simready
// lerp-data: simready:engine
//
// lerp-param: engine     int 0 1        = 0     "Engine (V12, V8)"
// lerp-param: apart      float 0 1.2    = 1     "How far apart"
// lerp-param: period     float 16 200   = 52    "Cycle (s)"
// lerp-param: orbit      float 20 300   = 80    "Orbit (s)"
// lerp-param: revs       float 0 5      = 1     "Pulley speed"
// lerp-param: speed      float 0.1 3    = 1     "Speed"
// lerp-param: blur       float 0 40     = 8     "Depth of field"
// lerp-param: exposure   float 0.3 2    = 1     "Exposure"
// lerp-param: rig        int 0 1        = 1     "Studio (0 bright, 1 dark)"
// lerp-param: background color          = (0.05, 0.055, 0.065) "Background"
// lerp-param: view       int 0 4        = 0     "Sensor (1 depth, 2 normals, 3 objects, 4 sweep)"
// lerp-param: parallax   float 0 2      = 1     "Head parallax"
// lerp-param: yaw        float -180 180 = 0     "Turn"
// lerp-param: pitch      float -25 40   = 0     "Tilt"
// lerp-param: magnify    float -0.5 1   = 0     "Zoom"
//
// lerp-preset: "V12"       engine=0
// lerp-preset: "V8"        engine=1
// lerp-preset: "Showroom"  rig=0, background=(0.80, 0.81, 0.83)
// lerp-preset: "Robot's eye" engine=1, view=4

fragment half4 lerpMain(float4 pos [[position]],
                        constant LerpUniforms& u [[buffer(0)]],
                        texture2d<half> scene [[texture(1)]]) {
    float3 color = lerpSimReady(scene, pos.xy, u.resolution, u.exposure);
    return half4(half3(lerpDither(color, pos)), 1.0h);
}
