// Spill — they pour in, land the way things of their weight land, lie there a
// while, and then gravity lets go of them one at a time. Each keeps its own
// mass, friction and bounce; MuJoCo dropped them ahead of time.
//
// Objects: NVIDIA SimReady Assets, CC BY 4.0,
// https://huggingface.co/datasets/nvidia/simready-assets. Packed by `make simready`.
//
// lerp-category: SimReady
// lerp-requires: simready
// lerp-data: simready:spill
//
// lerp-param: set        int 0 3        = 0     "Objects (marbles, bakery, orchard, workshop)"
// lerp-param: speed      float 0.1 2    = 1     "Speed"
// lerp-param: blur       float 0 40     = 14    "Depth of field"
// lerp-param: exposure   float 0.3 2    = 1     "Exposure"
// lerp-param: rig        int 0 1        = 0     "Studio (0 bright, 1 dark)"
// lerp-param: floor      color          = (0.86, 0.84, 0.81) "Floor"
// lerp-param: background color          = (0.86, 0.84, 0.81) "Background"
// lerp-param: view       int 0 4        = 0     "Sensor (1 depth, 2 normals, 3 objects, 4 sweep)"
// lerp-param: parallax   float 0 2      = 1     "Head parallax"
// lerp-param: yaw        float -180 180 = 0     "Turn"
// lerp-param: pitch      float -25 40   = 0     "Tilt"
// lerp-param: magnify    float -0.5 1   = 0     "Zoom"
//
// lerp-preset: "Marbles"   set=0
// lerp-preset: "Bakery"    set=1, floor=(0.93, 0.68, 0.70), background=(0.95, 0.74, 0.75)
// lerp-preset: "Orchard"   set=2, floor=(0.42, 0.60, 0.52), background=(0.50, 0.68, 0.60)
// lerp-preset: "Workshop"  set=3, floor=(0.20, 0.22, 0.25), background=(0.16, 0.18, 0.21), rig=1
// lerp-preset: "Robot's eye" set=2, view=4, floor=(0.42, 0.60, 0.52), background=(0.50, 0.68, 0.60)

fragment half4 lerpMain(float4 pos [[position]],
                        constant LerpUniforms& u [[buffer(0)]],
                        texture2d<half> scene [[texture(1)]]) {
    float3 color = lerpSimReady(scene, pos.xy, u.resolution, u.exposure);
    return half4(half3(lerpDither(color, pos)), 1.0h);
}
