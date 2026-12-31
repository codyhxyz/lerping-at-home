// Rubik's Cube — twenty-seven cubelets that scramble themselves, think for a
// moment, and turn their way back.
//
// Objects: NVIDIA SimReady Assets, CC BY 4.0,
// https://huggingface.co/datasets/nvidia/simready-assets. Packed by `make simready`.
//
// lerp-category: SimReady
// lerp-requires: simready
// lerp-data: simready:cube
//
// lerp-param: cubes      int 1 60       = 1     "Cubes"
// lerp-param: speed      float 0.1 3    = 1     "Speed"
// lerp-param: blur       float 0 40     = 10    "Depth of field"
// lerp-param: exposure   float 0.3 2    = 1     "Exposure"
// lerp-param: rig        int 0 1        = 0     "Studio (0 bright, 1 dark)"
// lerp-param: floor      color          = (0.70, 0.78, 0.84) "Floor"
// lerp-param: background color          = (0.70, 0.78, 0.84) "Background"
// lerp-param: view       int 0 4        = 0     "Sensor (1 depth, 2 normals, 3 objects, 4 sweep)"
// lerp-param: parallax   float 0 2      = 1     "Head parallax"
// lerp-param: yaw        float -180 180 = 0     "Turn"
// lerp-param: pitch      float -25 40   = 0     "Tilt"
// lerp-param: magnify    float -0.5 1   = 0     "Zoom"
//
// lerp-preset: "One cube"  cubes=1
// lerp-preset: "Forty cubes" cubes=40, floor=(0.92, 0.78, 0.52), background=(0.92, 0.78, 0.52), blur=6

fragment half4 lerpMain(float4 pos [[position]],
                        constant LerpUniforms& u [[buffer(0)]],
                        texture2d<half> scene [[texture(1)]]) {
    float3 color = lerpSimReady(scene, pos.xy, u.resolution, u.exposure);
    return half4(half3(lerpDither(color, pos)), 1.0h);
}
