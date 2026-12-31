// Flat Lay — everything squared up on a sheet of paper, seen from straight
// above. Now and then one of them lifts, turns once, and is put back.
//
// Objects: NVIDIA SimReady Assets, CC BY 4.0,
// https://huggingface.co/datasets/nvidia/simready-assets. Packed by `make simready`.
//
// lerp-category: SimReady
// lerp-requires: simready
// lerp-data: simready:flat-lay
//
// lerp-param: set        int 0 3        = 0     "Objects (workshop, bakery, orchard, studio)"
// lerp-param: across     float 2 9      = 5.4   "Objects down the screen"
// lerp-param: turns      float 0 1      = 1     "Turning"
// lerp-param: speed      float 0 3      = 1     "Speed"
// lerp-param: exposure   float 0.3 2    = 1     "Exposure"
// lerp-param: rig        int 0 1        = 0     "Studio (0 bright, 1 dark)"
// lerp-param: floor      color          = (0.93, 0.76, 0.30) "Paper"
// lerp-param: view       int 0 4        = 0     "Sensor (1 depth, 2 normals, 3 objects, 4 sweep)"
// lerp-param: magnify    float -0.5 1   = 0     "Zoom"
//
// lerp-preset: "Workshop"  set=0
// lerp-preset: "Bakery"    set=1, floor=(0.62, 0.82, 0.84)
// lerp-preset: "Orchard"   set=2, floor=(0.94, 0.62, 0.52)
// lerp-preset: "Studio"    set=3, floor=(0.27, 0.42, 0.62)

fragment half4 lerpMain(float4 pos [[position]],
                        constant LerpUniforms& u [[buffer(0)]],
                        texture2d<half> scene [[texture(1)]]) {
    float3 color = lerpSimReady(scene, pos.xy, u.resolution, u.exposure);
    return half4(half3(lerpDither(color, pos)), 1.0h);
}
