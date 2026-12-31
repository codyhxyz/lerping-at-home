/// The SimReady kit's Metal source (`SimReadyRenderer` encodes it).
enum SimReadyMetal {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4x4 viewProjection, view, inverse, lightMatrix;
        float4 eye, light, lightColor, floor, background, target;
        float4 size;     // w, h, focal px, near
        float4 numbers;  // floor roughness, fade from, fade to, occlusion radius
        float4 lens;     // focus, blur px, shadow radius, light width
        float4 sense;    // view, sweep position, near, far
        float4 room;     // ambient, rig, reflections
        float4 layer;    // drawn in layers
    };
    struct Vertex { packed_float3 p; packed_short2 n; packed_float2 uv; ushort piece; ushort part; };
    struct Instance { float4x4 model, local; float4 extra; };
    struct Object { float4 center, albedo, numbers; uint4 has; };

    static float3 unfold(float2 e) {
        float3 n = float3(e, 1.0 - abs(e.x) - abs(e.y));
        float t = saturate(-n.z);
        n.xy += select(float2(t), float2(-t), n.xy >= 0.0);
        return normalize(n);
    }
    static float2 fold(float3 n) {
        n /= abs(n.x) + abs(n.y) + abs(n.z);
        return n.z >= 0.0 ? n.xy : (1.0 - abs(n.yx)) * select(float2(-1.0), float2(1.0), n.xy >= 0.0);
    }

    // Each loose piece leaves along the line from the middle of the object
    // through its own, outermost first and the small ones farthest.
    static float3 pulled(float4 piece, constant Object& o, float amount) {
        if (amount <= 0.0) return float3(0.0);
        float3 d = piece.xyz - o.center.xyz;
        float r = length(d) / o.center.w;
        float small = 1.0 - saturate(piece.w / o.center.w * 1.6);
        float start = 0.45 * (1.0 - saturate(r));
        float e = saturate((amount - start) / 0.55);
        e = e * e * (3.0 - 2.0 * e);
        float3 dir = r > 1e-3 ? d / (r * o.center.w) : float3(0.0, 1.0, 0.0);
        return dir * o.center.w * e * (0.25 + 0.55 * r + 0.75 * small * r);
    }

    struct Placed { float3 world, normal; };
    static Placed place(Vertex v, constant Instance& it, constant Object& o, device const float4* pieces) {
        float3 p = (it.local * float4(float3(v.p), 1.0)).xyz + pulled(pieces[v.piece], o, it.extra.x);
        float3 n = unfold(max(float2(short2(v.n)) / 32767.0, -1.0));
        n = float3x3(it.local[0].xyz, it.local[1].xyz, it.local[2].xyz) * n;
        n = float3x3(it.model[0].xyz, it.model[1].xyz, it.model[2].xyz) * n;
        return { (it.model * float4(p, 1.0)).xyz, normalize(n) };
    }

    struct Out {
        float4 position [[position]];
        float3 world;
        float3 normal;
        float2 uv;
        float  hue [[flat]];
    };

    vertex Out simVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                         constant Uniforms& u [[buffer(0)]], constant Instance* its [[buffer(1)]],
                         device const Vertex* vs [[buffer(2)]], device const float4* pieces [[buffer(3)]],
                         constant Object& o [[buffer(4)]]) {
        Vertex v = vs[vid];
        Placed at = place(v, its[iid], o, pieces);
        Out out;
        out.world = at.world;
        out.normal = at.normal;
        out.position = u.viewProjection * float4(at.world, 1.0);
        out.uv = float2(v.uv) * o.numbers.zw;
        out.hue = its[iid].extra.y;
        return out;
    }
    vertex float4 simShadowVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant Uniforms& u [[buffer(0)]], constant Instance* its [[buffer(1)]],
                                  device const Vertex* vs [[buffer(2)]], device const float4* pieces [[buffer(3)]],
                                  constant Object& o [[buffer(4)]]) {
        return u.lightMatrix * float4(place(vs[vid], its[iid], o, pieces).world, 1.0);
    }
    fragment float2 simDepthFragment(Out in [[stage_in]]) { return fold(normalize(in.normal)); }

    vertex Out simFloorVertex(uint vid [[vertex_id]], constant Uniforms& u [[buffer(0)]]) {
        float2 c = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
        Out out;
        out.world = float3(u.target.x + c.x * u.numbers.z * 1.5, 0.0, u.target.z + c.y * u.numbers.z * 1.5);
        out.normal = float3(0.0, 1.0, 0.0);
        out.position = u.viewProjection * float4(out.world, 1.0);
        out.uv = out.world.xz;
        out.hue = -1.0;
        return out;
    }
    fragment float2 simFloorDepthFragment(Out in [[stage_in]]) { return fold(float3(0.0, 1.0, 0.0)); }

    // ---- the studio -------------------------------------------------------

    // A softbox: light through a rectangle at `at`, facing the middle.
    static float softbox(float3 d, float3 at, float2 half_, float soft) {
        float3 f = normalize(at);
        float3 r = normalize(cross(abs(f.y) > 0.95 ? float3(0, 0, 1) : float3(0, 1, 0), f));
        float3 up = cross(f, r);
        float z = dot(d, f);
        if (z <= 0.0) return 0.0;
        float2 p = float2(dot(d, r), dot(d, up)) / z * length(at);
        float2 q = smoothstep(half_ + soft, half_ - soft, abs(p));
        return q.x * q.y * (0.75 + 0.25 * cos(p.x * 0.7) * cos(p.y * 0.7));
    }
    static float3 studio(float3 d, int rig) {
        float up = d.y * 0.5 + 0.5;
        if (rig == 0) {
            float3 c = mix(float3(0.42, 0.40, 0.38), float3(0.80, 0.84, 0.90), smoothstep(0.35, 0.9, up));
            c += float3(15.0, 14.6, 14.0) * softbox(d, float3(-0.9, 2.4, 0.9), float2(1.3, 0.9), 0.12);
            c += float3(7.0, 7.4, 8.2) * softbox(d, float3(2.8, 1.2, 0.4), float2(0.35, 1.4), 0.10);
            c += float3(4.0, 3.8, 3.4) * softbox(d, float3(-2.6, 0.7, -1.8), float2(0.5, 1.2), 0.15);
            return c;
        }
        float3 c = mix(float3(0.020, 0.020, 0.024), float3(0.06, 0.07, 0.09), smoothstep(0.3, 1.0, up));
        c += float3(16.0, 15.4, 14.4) * softbox(d, float3(-1.2, 2.6, 0.8), float2(1.1, 0.6), 0.10);
        c += float3(9.0, 11.0, 14.0) * softbox(d, float3(2.6, 0.9, -1.6), float2(0.22, 1.6), 0.06);
        c += float3(13.0, 8.6, 5.0) * softbox(d, float3(-2.7, 0.6, -1.5), float2(0.18, 1.5), 0.06);
        c += float3(0.8, 0.8, 0.85) * softbox(d, float3(0.3, 0.5, 3.0), float2(1.6, 0.5), 0.3);
        return c;
    }
    static float2 hammersley(uint i, uint n) { return float2((float(i) + 0.5) / float(n), float(reverse_bits(i)) * 2.3283064365386963e-10); }

    kernel void simStudio(texture2d_array<float, access::write> out [[texture(0)]],
                          constant float4& how [[buffer(0)]], uint3 id [[thread_position_in_grid]]) {
        float2 p = (float2(id.xy) + 0.5) / how.z * 2.0 - 1.0;
        float3 n;
        switch (id.z) {
            case 0: n = float3(1, -p.y, -p.x); break;
            case 1: n = float3(-1, -p.y, p.x); break;
            case 2: n = float3(p.x, 1, p.y); break;
            case 3: n = float3(p.x, -1, -p.y); break;
            case 4: n = float3(p.x, -p.y, 1); break;
            default: n = float3(-p.x, -p.y, -1); break;
        }
        n = normalize(n);
        float3 t = normalize(cross(abs(n.y) > 0.9 ? float3(1, 0, 0) : float3(0, 1, 0), n)), b = cross(n, t);
        bool diffuse = how.x < 0.0;
        float a = max(how.x * how.x, 0.002);
        uint count = how.x == 0.0 ? 1 : 1024;
        float3 sum = 0.0; float weight = 0.0;
        for (uint i = 0; i < count; i++) {
            float2 e = hammersley(i, count);
            float phi = 6.2831853 * e.x;
            float c = diffuse ? sqrt(1.0 - e.y) : sqrt((1.0 - e.y) / (1.0 + (a * a - 1.0) * e.y));
            float s = sqrt(max(0.0, 1.0 - c * c));
            float3 h = t * (cos(phi) * s) + b * (sin(phi) * s) + n * c;
            if (count == 1) h = n;
            float3 l = diffuse ? h : reflect(-n, h);
            float w = diffuse ? 1.0 : saturate(dot(n, l));
            sum += studio(l, int(how.y)) * w; weight += w;
        }
        out.write(float4(sum / max(weight, 1e-4), 1.0), id.xy, id.z);
    }

    // ---- shadow and occlusion ---------------------------------------------

    static float noise(float2 p) { return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715)))); }

    static float3 viewAt(float2 px, float depth, constant Uniforms& u) {
        float z = u.size.w / depth;
        return float3((px.x - 0.5 * u.size.x) / u.size.z * z, (0.5 * u.size.y - px.y) / u.size.z * z, -z);
    }

    static float shade(float3 world, float3 n, float spin, constant Uniforms& u, depth2d<float> map) {
        constexpr sampler point(filter::nearest, address::clamp_to_edge);
        constexpr sampler compare(filter::linear, address::clamp_to_edge, compare_func::less_equal);
        float facing = dot(n, u.light.xyz);
        if (facing <= 0.0) return 0.0;
        float texel = 2.0 * u.lens.z / float(map.get_width());
        float4 q = u.lightMatrix * float4(world + n * texel * (1.0 + 2.0 * (1.0 - facing)), 1.0);
        float2 uv = q.xy * float2(0.5, -0.5) + 0.5;
        if (any(uv < 0.0) || any(uv > 1.0)) return 1.0;
        float toUV = 0.5 / u.lens.z, depthToWorld = 4.0 * u.lens.z;
        float search = clamp(u.lens.w * u.lens.z * 0.5 * toUV, 2.0 / map.get_width(), 0.05);
        float blockers = 0.0, found = 0.0;
        for (int i = 0; i < 10; i++) {
            float r = sqrt((float(i) + 0.5) / 10.0), a = float(i) * 2.39996323 + spin;
            float2 o = float2(cos(a), sin(a)) * r * search;
            float d = map.sample(point, uv + o);
            // The bias grows with the reach, so a tilted surface does not block itself.
            if (d < q.z - 0.0004 - r * search * 0.6 * sqrt(1.0 - facing * facing) / max(facing, 0.2)) { blockers += d; found += 1.0; }
        }
        if (found == 0.0) return 1.0;
        float gap = (q.z - blockers / found) * depthToWorld;
        float wide = clamp(gap * u.lens.w * toUV, 1.2 / map.get_width(), search);
        float lit = 0.0;
        for (int i = 0; i < 14; i++) {
            float r = sqrt((float(i) + 0.5) / 14.0), a = float(i) * 2.39996323 + spin;
            float2 o = float2(cos(a), sin(a)) * r * wide;
            lit += map.sample_compare(compare, uv + o, q.z - 0.0003 - r * wide * 0.6 * sqrt(1.0 - facing * facing) / max(facing, 0.2));
        }
        return lit / 14.0;
    }

    kernel void simOcclude(constant Uniforms& u [[buffer(0)]],
                           depth2d<float> depth [[texture(0)]], texture2d<float> normals [[texture(1)]],
                           depth2d<float> map [[texture(2)]], texture2d<float, access::write> out [[texture(3)]],
                           uint2 cell [[thread_position_in_grid]]) {
        // Everything here is soft, so one pixel in four stands for its neighbours;
        // `maskAt` spreads it back out along the edges.
        uint2 id = cell * 2;
        float d = depth.read(id);
        if (d <= 0.0) { out.write(float4(1.0), cell); return; }
        float2 px = float2(id) + 0.5;
        float3 p = viewAt(px, d, u);
        float3 wn = unfold(normals.read(id).xy);
        float3 n = normalize((u.view * float4(wn, 0.0)).xyz);
        float3 v = normalize(-p);
        float jitter = noise(float2(cell));

        // Horizon-based ambient occlusion (GTAO), three slices.
        float reach = min(u.numbers.w * u.size.z / -p.z, 0.25 * u.size.y);
        float open = 0.0;
        if (reach > 1.5) {
            for (int s = 0; s < 3; s++) {
                float phi = (float(s) + jitter) * 3.14159265 / 3.0;
                float2 dir = float2(cos(phi), sin(phi));
                float3 slice = float3(dir.x, -dir.y, 0.0);
                float3 ortho = slice - dot(slice, v) * v;
                float3 axis = normalize(cross(ortho, v));
                float3 pn = n - axis * dot(n, axis);
                float len = length(pn);
                float gamma = sign(dot(ortho, pn)) * acos(clamp(dot(pn, v) / max(len, 1e-4), -1.0, 1.0));
                float2 horizon = float2(-1.0);
                for (int side = 0; side < 2; side++) {
                    float way = side == 0 ? -1.0 : 1.0;
                    for (int k = 0; k < 5; k++) {
                        float f = (float(k) + fract(jitter * 7.13 + float(s) * 0.37)) / 5.0;
                        float2 at = px + dir * way * max(f * f * reach, float(k) + 1.0);
                        if (any(at < 0.0) || at.x >= u.size.x || at.y >= u.size.y) break;
                        float dd = depth.read(uint2(at));
                        if (dd <= 0.0) continue;
                        float3 w = viewAt(floor(at) + 0.5, dd, u) - p;
                        float far = length(w);
                        float fall = saturate(1.0 - far / u.numbers.w);
                        horizon[side] = max(horizon[side], mix(-1.0, dot(w / max(far, 1e-6), v), sqrt(fall)));
                    }
                }
                float h0 = gamma + max(-acos(horizon.x) - gamma, -1.5707963);
                float h1 = gamma + min(acos(horizon.y) - gamma, 1.5707963);
                float cg = cos(gamma), sg = sin(gamma);
                open += len * 0.25 * ((cg + 2.0 * h0 * sg - cos(2.0 * h0 - gamma)) + (cg + 2.0 * h1 * sg - cos(2.0 * h1 - gamma)));
            }
            open = saturate(open / 3.0);
        } else {
            open = 1.0;
        }
        float3 world = (u.inverse * float4(p, 1.0)).xyz;
        out.write(float4(open, shade(world, wn, jitter * 6.2831853, u, map), 0.0, 1.0), cell);
    }

    kernel void simSoften(constant Uniforms& u [[buffer(0)]], constant int2& step [[buffer(1)]],
                          depth2d<float> depth [[texture(0)]], texture2d<float> from [[texture(1)]],
                          texture2d<float, access::write> to [[texture(3)]], uint2 cell [[thread_position_in_grid]]) {
        float d = depth.read(cell * 2);
        if (d <= 0.0) { to.write(float4(1.0), cell); return; }
        float z = 1.0 / d;
        // How depth runs along this line, so a floor seen edge-on still blurs.
        int2 id = int2(cell), last = (int2(u.size.xy) - 1) / 2;
        float za = 1.0 / max(depth.read(uint2(clamp(id - step, 0, last)) * 2), 1e-6), zb = 1.0 / max(depth.read(uint2(clamp(id + step, 0, last)) * 2), 1e-6);
        float slope = abs(zb - z) < abs(z - za) ? zb - z : z - za;
        float2 sum = 0.0; float weight = 0.0;
        for (int i = -4; i <= 4; i++) {
            int2 at = clamp(id + step * i, 0, last);
            float dd = depth.read(uint2(at) * 2);
            if (dd <= 0.0) continue;
            float off = abs(1.0 / dd - z - slope * float(i)) / z;
            float w = exp(-float(i * i) / 10.0) * saturate(1.0 - off * 160.0);
            sum += from.read(uint2(at)).xy * w; weight += w;
        }
        to.write(float4(sum / max(weight, 1e-4), 0.0, 1.0), cell);
    }

    // ---- light -------------------------------------------------------------

    // The softened mask for this surface, from the four samples round it that
    // are at its own depth: at an edge some belong to the other side.
    static float2 maskAt(float4 pos, texture2d<float> mask, depth2d<float> depth, constant Uniforms& u) {
        float2 at = (pos.xy - 0.5) * 0.5;
        int2 base = int2(floor(at)), last = (int2(u.size.xy) - 1) / 2;
        float2 f = at - float2(base), sum = 0.0;
        float weight = 0.0, nearest = 1e9;
        // Its depth runs on in a line from here, however steep it stands.
        float2 along = float2(dfdx(pos.z), dfdy(pos.z));
        for (int i = 0; i < 4; i++) {
            int2 o = int2(i & 1, i >> 1), cell = clamp(base + o, 0, last);
            float off = abs(depth.read(uint2(cell) * 2) - pos.z - dot(along, float2(cell * 2) + 0.5 - pos.xy)) / pos.z;
            nearest = min(nearest, off);
            float2 side = mix(1.0 - f, f, float2(o));
            float w = (side.x * side.y + 0.02) / (1e-5 + off * off);
            sum += mask.read(uint2(cell)).xy * w; weight += w;
        }
        // In a layer, a surface that something nearer hides has none of its own.
        return u.layer.x > 0.0 ? mix(sum / weight, float2(1.0), smoothstep(0.1, 0.2, nearest)) : sum / weight;
    }

    struct Surface { float3 albedo; float roughness, metallic, f0; float3 n; float ao; };

    static float3 lit(Surface s, float3 world, float2 mask, constant Uniforms& u,
                      texturecube<float> specular, texturecube<float> diffuse) {
        constexpr sampler smooth(filter::linear, mip_filter::linear);
        float3 v = normalize(u.eye.xyz - world), n = s.n, l = u.light.xyz;
        float nv = max(dot(n, v), 1e-3);
        float ao = min(mask.x, s.ao);
        float3 f0 = mix(float3(s.f0), s.albedo, s.metallic);
        float3 body = s.albedo * (1.0 - s.metallic);

        // Key light: GGX, the lobe widened by the size of the lamp.
        float a = max(s.roughness * s.roughness, 0.004);
        float wide = saturate(a + u.lens.w * 0.35);
        float3 h = normalize(l + v);
        float nl = saturate(dot(n, l)), nh = saturate(dot(n, h)), vh = saturate(dot(v, h));
        float dd = nh * nh * (wide * wide - 1.0) + 1.0;
        float D = a * a / (3.14159265 * dd * dd) * (a * a > 0.0 ? 1.0 : 0.0);
        float V = 0.5 / max(nl * sqrt(nv * nv * (1.0 - a * a) + a * a) + nv * sqrt(nl * nl * (1.0 - a * a) + a * a), 1e-4);
        float3 F = f0 + (1.0 - f0) * pow(1.0 - vh, 5.0);
        float3 color = (body / 3.14159265 * (1.0 - F) + D * V * F) * u.lightColor.rgb * nl * mask.y;

        // The room. Occluded light bounces, and takes the colour of what it is in.
        float3 bounce = max(float3(ao), ((2.0404 * s.albedo - 0.3324) * ao + (-4.7951 * s.albedo + 0.6417)) * ao * ao
                                        + ((2.7552 * s.albedo + 0.6903) * ao));
        bounce = min(bounce, 1.0);
        float3 room = diffuse.sample(smooth, n).rgb;
        // What the lit floor throws back up.
        float below = saturate(0.5 - 0.5 * n.y);
        room = mix(room, u.floor.rgb / max(u.room.x, 0.05), below * 0.7 * u.floor.a);
        float3 r = reflect(-v, n);
        float3 seen = specular.sample(smooth, r, level(sqrt(saturate(s.roughness)) * sqrt(saturate(s.roughness)) * 6.0)).rgb;
        if (u.floor.a > 0.0) seen = mix(seen, u.floor.rgb, smoothstep(0.1, -0.25, r.y) * 0.85 * u.floor.a);
        const float4 c0 = float4(-1.0, -0.0275, -0.572, 0.022), c1 = float4(1.0, 0.0425, 1.04, -0.04);
        float4 k = s.roughness * c0 + c1;
        float a004 = min(k.x * k.x, exp2(-9.28 * nv)) * k.x + k.y;
        float2 ab = float2(-1.04, 1.04) * a004 + k.zw;
        float shut = saturate(pow(nv + ao, exp2(-16.0 * s.roughness - 1.0)) - 1.0 + ao);
        color += body * room * bounce * u.room.x + seen * (f0 * ab.x + ab.y) * shut * u.room.z;
        return color;
    }

    static float3 hue(float h) { return saturate(abs(fract(h + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0); }

    // What a robot's camera is given beside the picture: distance, facing and
    // which object is which. View 4 is all of them, sweeping across.
    static float4 sensed(float3 color, Out in, float3 n, constant Uniforms& u) {
        int view = int(u.sense.x + 0.5);
        // Resolved through this curve, a highlight cannot swallow its edge.
        float4 plain = float4(color / (1.0 + max(color.r, max(color.g, color.b))), 1.0);
        if (view == 0) return plain;
        float edge = 1e9;
        if (view == 4) {
            float x = in.position.x / u.size.x;
            float s = fract(x * 0.75 + (in.position.y / u.size.y - 0.5) * 0.06 - u.sense.y) * 4.0;
            view = int(s);
            float f = fract(s);
            edge = min(f, 1.0 - f) / 3.0 * u.size.x;
            if (view == 0 && edge > 1.5) return plain;
        }
        float3 c;
        if (view == 1) {
            float z = saturate((distance(in.world, u.eye.xyz) - u.sense.z) / (u.sense.w - u.sense.z));
            c = mix(float3(0.98, 0.96, 0.86), mix(float3(0.46, 0.73, 0.0), float3(0.02, 0.05, 0.09), smoothstep(0.35, 0.95, z)), smoothstep(0.0, 0.45, z));
        } else if (view == 2) {
            float3 vn = (u.view * float4(n, 0.0)).xyz;
            c = vn * 0.5 + 0.5;
        } else {
            c = in.hue < 0.0 ? float3(0.09, 0.10, 0.12) : mix(float3(0.95), hue(in.hue), 0.72) * (0.72 + 0.28 * saturate(dot(n, normalize(u.eye.xyz - in.world))));
        }
        if (edge < 1.5) c = float3(1.0);
        return float4(c * 0.5, 0.0);
    }

    static float4 surfaced(Out in, bool front, constant Uniforms& u, constant Object& o,
                           texture2d<float> albedoMap, texture2d<float> normalMap, texture2d<float> ormMap,
                           texture2d<float> mask, depth2d<float> depth, texturecube<float> specular, texturecube<float> diffuse) {
        constexpr sampler maps(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
        Surface s;
        float3 v = normalize(u.eye.xyz - in.world);
        float3 g = normalize(in.normal);
        if (dot(g, v) < 0.0 && !front) g = -g;
        s.albedo = o.has.x ? albedoMap.sample(maps, in.uv).rgb : o.albedo.rgb;
        float3 orm = o.has.z ? ormMap.sample(maps, in.uv).rgb : float3(1.0, o.albedo.a, o.numbers.x);
        s.ao = orm.r; s.roughness = clamp(orm.g, 0.045, 1.0); s.metallic = orm.b; s.f0 = o.numbers.y;
        s.n = g;
        if (o.has.y) {
            float2 e = normalMap.sample(maps, in.uv).ra * 2.0 - 1.0;
            float3 t = float3(e, sqrt(saturate(1.0 - dot(e, e))));
            float3 px = dfdx(in.world), py = dfdy(in.world);
            float2 ux = dfdx(in.uv), uy = dfdy(in.uv);
            float3 a = cross(py, g), b = cross(g, px);
            // UVs here run down the image; the maps' green runs up it.
            float3 T = a * ux.x + b * uy.x, B = -(a * ux.y + b * uy.y);
            float big = max(dot(T, T), dot(B, B));
            if (big > 0.0) s.n = normalize((T * t.x + B * t.y) / sqrt(big) + g * t.z);
        }
        // Detail finer than a pixel becomes roughness instead of sparkle.
        float3 nx = dfdx(s.n), ny = dfdy(s.n);
        float vary = min(0.25 * (dot(nx, nx) + dot(ny, ny)), 0.18);
        float a = s.roughness * s.roughness;
        s.roughness = sqrt(sqrt(saturate(a * a + vary)));
        float3 color = lit(s, in.world, maskAt(in.position, mask, depth, u), u, specular, diffuse);
        return sensed(color, in, s.n, u);
    }
    fragment float4 simLightFragment(Out in [[stage_in]], bool front [[front_facing]],
                                     constant Uniforms& u [[buffer(0)]], constant Object& o [[buffer(1)]],
                                     texture2d<float> albedoMap [[texture(0)]], texture2d<float> normalMap [[texture(1)]],
                                     texture2d<float> ormMap [[texture(2)]], texture2d<float> mask [[texture(3)]],
                                     depth2d<float> depth [[texture(4)]],
                                     texturecube<float> specular [[texture(5)]], texturecube<float> diffuse [[texture(6)]]) {
        return surfaced(in, front, u, o, albedoMap, normalMap, ormMap, mask, depth, specular, diffuse);
    }

    fragment float4 simFloorFragment(Out in [[stage_in]], constant Uniforms& u [[buffer(0)]],
                                     texture2d<float> mask [[texture(3)]], depth2d<float> depth [[texture(4)]],
                                     texturecube<float> specular [[texture(5)]], texturecube<float> diffuse [[texture(6)]]) {
        Surface s;
        s.albedo = u.floor.rgb; s.roughness = u.numbers.x; s.metallic = 0.0; s.f0 = 0.04; s.ao = 1.0;
        s.n = float3(0.0, 1.0, 0.0);
        float3 color = lit(s, in.world, maskAt(in.position, mask, depth, u), u, specular, diffuse);
        float far = distance(in.world.xz, u.target.xz);
        color = mix(color, u.background.rgb, smoothstep(u.numbers.y, u.numbers.z, far));
        // It goes as the camera comes down to it, and is not there from below.
        color = mix(u.background.rgb, color, u.floor.a);
        return sensed(color, in, s.n, u);
    }

    struct Backdrop { float4 position [[position]]; };
    vertex Backdrop simBackdropVertex(uint vid [[vertex_id]]) {
        return { float4(float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0, 0.0, 1.0) };
    }
    fragment float4 simBackdropFragment(Backdrop b [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
        Out in;
        in.position = b.position; in.hue = -1.0; in.uv = 0.0;
        in.world = u.eye.xyz + 1000.0; in.normal = 0.0;
        return sensed(u.background.rgb, in, normalize(u.inverse[2].xyz), u);
    }

    // ---- the lens ------------------------------------------------------------

    static float4 opened(float4 c) {
        return c.a > 0.999 ? float4(c.rgb / max(1.0 - max(c.r, max(c.g, c.b)), 0.004), 1.0)
                           : float4(mix(c.rgb * 2.0, c.rgb / max(1.0 - max(c.r, max(c.g, c.b)), 0.004), c.a), c.a);
    }
    static float circle(float d, constant Uniforms& u) {
        float z = d <= 0.0 ? 1e4 : u.size.w / d;
        return clamp(u.lens.y * (1.0 - u.lens.x / z), -u.lens.y * 1.5, u.lens.y * 1.5);
    }

    kernel void simLens(constant Uniforms& u [[buffer(0)]], texture2d<float> from [[texture(0)]],
                        depth2d<float> depth [[texture(1)]], texture2d<float, access::write> to [[texture(2)]],
                        uint2 cell [[thread_position_in_grid]]) {
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
        // At half size: what comes out is blurred, or `simFinish` does not use it.
        // Alpha is how much of it is spread from something nearer.
        uint2 id = cell * 2;
        float4 here = from.read(id);
        float most = u.lens.y * 1.5;
        float mine = circle(depth.read(id), u);
        float2 px = float2(id) + 0.5;
        // How far to look: a blurred thing in front reaches over sharp ones.
        float wide = abs(mine);
        for (int i = 0; i < 8; i++) {
            float a = float(i) * 0.78539816 + 0.39;
            float2 at = px + float2(cos(a), sin(a)) * most * (i & 1 ? 0.9 : 0.45);
            float c = circle(depth.read(uint2(clamp(at, float2(0.0), u.size.xy - 1.0))), u);
            if (c < 0.0) wide = max(wide, -c);
        }
        if (wide < 0.6) { to.write(float4(opened(here).rgb, 0.0), cell); return; }
        const int taps = 40;
        float spin = noise(float2(cell)) * 2.39996323;
        float detail = clamp(log2(wide / 5.0), 0.0, 3.0);
        // Two layers: what is nearer than this pixel lies over it by how much of
        // the spread of each sample reaches here, and the rest is averaged.
        float each = wide * wide / float(taps);
        float w0 = min(1.0, each / max(mine * mine, 0.25));
        float4 sum = opened(here) * w0, over = 0.0; float weight = w0, cover = 0.0;
        for (int i = 0; i < taps; i++) {
            float r = sqrt((float(i) + 0.5) / float(taps)) * wide, a = float(i) * 2.39996323 + spin;
            float2 at = px + float2(cos(a), sin(a)) * r;
            float c = circle(depth.read(uint2(clamp(at, float2(0.0), u.size.xy - 1.0))), u);
            bool nearer = c < mine - 1.0;
            // Something behind this pixel cannot blur over it wider than it is itself.
            float size = nearer ? abs(c) : min(abs(c), abs(mine) + 0.5);
            float w = smoothstep(r - 1.0, r + 1.0, size + 0.5) * min(1.0, each / max(size * size, 0.25));
            float4 light = opened(from.sample(smooth, at / u.size.xy, level(detail))) * w;
            if (nearer) { over += light; cover += w; } else { sum += light; weight += w; }
        }
        sum = mix(sum / max(weight, 1e-4), over / max(cover, 1e-4), saturate(cover));
        to.write(float4(sum.rgb, saturate(cover)), cell);
    }

    // ---- depth of field, a layer at a time ------------------------------------

    // Things in the air are drawn in sheets, the farthest first, each on nothing.
    // A sheet spreads by its own distance from what is in focus and is laid over
    // those behind it, so what is out of focus lets through what it is in front
    // of, and what is sharp keeps its edge.
    struct Sheet { float4 color [[color(0)]]; float2 circle [[color(1)]]; };
    fragment Sheet simSheetFragment(Out in [[stage_in]], bool front [[front_facing]],
                                    constant Uniforms& u [[buffer(0)]], constant Object& o [[buffer(1)]],
                                    texture2d<float> albedoMap [[texture(0)]], texture2d<float> normalMap [[texture(1)]],
                                    texture2d<float> ormMap [[texture(2)]], texture2d<float> mask [[texture(3)]],
                                    depth2d<float> depth [[texture(4)]],
                                    texturecube<float> specular [[texture(5)]], texturecube<float> diffuse [[texture(6)]]) {
        float c = abs(circle(in.position.z, u));
        return { surfaced(in, front, u, o, albedoMap, normalMap, ormMap, mask, depth, specular, diffuse), float2(c, 0.0) };
    }

    // Light let out of the curve it was resolved through, still times its cover.
    static float4 spread(float4 c) {
        if (c.a <= 1e-4) return float4(0.0);
        float3 plain = c.rgb / c.a;
        return float4(plain / max(1.0 - max(plain.r, max(plain.g, plain.b)), 0.004) * c.a, c.a);
    }

    // The widest circle in each tile of eight pixels.
    kernel void simReach(texture2d<float> circles [[texture(0)]], texture2d<float> sheet [[texture(1)]],
                         texture2d<float, access::write> to [[texture(2)]], uint2 cell [[thread_position_in_grid]]) {
        uint2 last = uint2(circles.get_width(), circles.get_height()) - 1;
        float most = 0.0;
        for (uint y = 0; y < 8; y += 2) for (uint x = 0; x < 8; x += 2) {
            uint2 at = min(cell * 8 + uint2(x, y), last);
            float a = sheet.read(at).a;
            if (a > 0.01) most = max(most, circles.read(at).x / a);
        }
        to.write(float4(most), cell);
    }

    // The widest that gets as far as this tile.
    kernel void simWiden(constant Uniforms& u [[buffer(0)]], texture2d<float> from [[texture(0)]],
                         texture2d<float, access::write> to [[texture(1)]], uint2 cell [[thread_position_in_grid]]) {
        int most = int(ceil(u.lens.y * 1.5 / 8.0));
        int2 end = int2(from.get_width(), from.get_height()) - 1;
        float wide = 0.0;
        for (int y = -most; y <= most; y++) for (int x = -most; x <= most; x++) {
            int2 at = int2(cell) + int2(x, y);
            if (any(at < 0) || any(at > end)) continue;
            float c = from.read(uint2(at)).x;
            if (c > length(max(abs(float2(x, y)) - 1.0, 0.0)) * 8.0) wide = max(wide, c);
        }
        to.write(float4(wide), cell);
    }

    kernel void simSpread(constant Uniforms& u [[buffer(0)]], texture2d<float> sheet [[texture(0)]],
                          texture2d<float> circles [[texture(1)]], texture2d<float> reach [[texture(2)]],
                          texture2d<float, access::write> to [[texture(3)]], texture2d<float, access::write> how [[texture(4)]],
                          uint2 cell [[thread_position_in_grid]]) {
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float2 px = float2(cell * 2) + 0.5;
        float wide = reach.read(min(uint2(px / 8.0), uint2(reach.get_width(), reach.get_height()) - 1)).x;
        if (wide < 0.6) { to.write(float4(0.0), cell); how.write(float4(0.0), cell); return; }
        const int taps = 48;
        float spin = noise(float2(cell)) * 6.2831853;
        float detail = clamp(log2(wide / 5.0), 0.0, 3.0);
        // The edge of a disc is two pixels wide, and adds a fifth of one to its area.
        float each = (wide + 1.0) * (wide + 1.0) / float(taps);
        float4 sum = 0.0;
        float circle = 0.0, weight = 0.0;
        for (int i = 0; i < taps; i++) {
            float r = sqrt((float(i) + 0.5) / float(taps)) * (wide + 1.0), a = float(i) * 2.39996323 + spin;
            float2 uv = (px + float2(cos(a), sin(a)) * r) / u.size.xy;
            float4 light = sheet.sample(smooth, uv, level(detail));
            if (light.a <= 1e-3) continue;
            float c = max(circles.sample(smooth, uv, level(detail)).x / light.a, 1.0);
            // Every sample is a disc of light as wide as its circle, and as thin as it is wide.
            float w = smoothstep(c + 1.0, c - 1.0, r) * each / (c * c + 0.2);
            sum += spread(light) * w;
            circle += c * light.a * w; weight += light.a * w;
        }
        // How far what is here has spread, which runs on smoothly where `wide` jumps.
        how.write(float4(circle / max(weight, 1e-4)), cell);
        // More than all of it is a circle that changes across the disc.
        to.write(sum / max(1.0, sum.a), cell);
    }

    // A sheet over what is behind it: sharp as it was drawn, or spread.
    kernel void simLay(constant Uniforms& u [[buffer(0)]], constant bool& first [[buffer(1)]],
                       texture2d<float> sheet [[texture(0)]], texture2d<float> soft [[texture(1)]],
                       texture2d<float> how [[texture(2)]], texture2d<float, access::read> behind [[texture(3)]],
                       texture2d<float, access::write> to [[texture(4)]], uint2 id [[thread_position_in_grid]]) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float3 back = first ? u.background.rgb : behind.read(id).rgb;
        float2 uv = (float2(id) + 0.5) / u.size.xy, texel = 1.0 / float2(soft.get_width(), soft.get_height());
        float wide = how.sample(smooth, uv).x;
        float k = smoothstep(0.7, 1.8, wide);
        float4 over = spread(sheet.read(id));
        if (k > 0.0) {
            // The tent takes out the pattern the samples were turned by.
            float4 sum = soft.sample(smooth, uv) * 4.0;
            float2 step = texel * clamp(wide * 0.2, 0.75, 1.5);
            for (int i = 0; i < 4; i++) {
                float2 side = float2(i & 1 ? 1.0 : -1.0, i & 2 ? 1.0 : -1.0);
                sum += soft.sample(smooth, uv + side * step) + soft.sample(smooth, uv + (i & 1 ? float2(side.y, 0.0) : float2(0.0, side.y)) * step * 1.4) * 2.0;
            }
            over = mix(over, sum / 16.0, k);
        }
        to.write(float4(over.rgb + back * (1.0 - over.a), 1.0), id);
    }

    // The sharp picture where it is sharp, the blurred one where it is not.
    kernel void simFinish(constant Uniforms& u [[buffer(0)]], constant bool& blurred [[buffer(1)]],
                          texture2d<float> from [[texture(0)]], depth2d<float> depth [[texture(1)]],
                          texture2d<float, access::write> to [[texture(2)]], texture2d<float> soft [[texture(3)]],
                          uint2 id [[thread_position_in_grid]]) {
        float4 here = opened(from.read(id));
        if (!blurred) { to.write(here, id); return; }
        float mine = circle(depth.read(id), u);
        float2 at = float2(id) * 0.5;
        int2 base = int2(round(at)), last = (int2(u.size.xy) - 1) / 2;
        float3 sum = 0.0; float weight = 0.0, cover = 0.0, all = 0.0;
        for (int i = 0; i < 9; i++) {
            int2 o = base + int2(i % 3, i / 3) - 1, cell = clamp(o, 0, last);
            float2 d = float2(o) - at;
            float w = exp(-0.9 * dot(d, d));
            float4 s = soft.read(uint2(cell));
            cover += s.a * w; all += w;
            // A sample from something sharper than this would bring its edge along.
            float near = circle(depth.read(uint2(cell) * 2), u);
            w /= (0.05 + max(0.0, abs(mine) - abs(near)) * (1.0 - s.a));
            sum += s.rgb * w; weight += w;
        }
        float k = max(smoothstep(0.6, 2.0, abs(mine)), smoothstep(0.0, 0.25, cover / all));
        to.write(float4(mix(here.rgb, sum / weight, k), 1.0), id);
    }
    """

    /// What a look is given to finish the picture with.
    static let lookPrelude = """
    // ---- SimReady (SimReadyData.swift) ------------------------------------------
    // texture(1): the scene drawn this frame, linear light, possibly at a lower
    // resolution than the drawable. lerpSimReady() develops it for the screen.
    static inline float3 lerpSimReady(texture2d<half> scene, float2 px, float2 res, float exposure) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float4 c = float4(scene.sample(s, px / res));
        // sRGB primaries to the display's P3.
        const float3x3 m = float3x3(float3(0.8225, 0.0332, 0.0171), float3(0.1774, 0.9669, 0.0724), float3(0.0, 0.0, 0.9108));
        float3 x = max(m * c.rgb, 0.0) * exposure;
        // Straight through the middle, a shoulder from 0.7 up, highlights towards white.
        float peak = max(x.r, max(x.g, x.b));
        float held = peak < 0.7 ? peak : 0.7 + 0.3 * (1.0 - exp(-(peak - 0.7) / 0.3 * 0.75));
        float3 y = x * (held / max(peak, 1e-5));
        y = mix(y, float3(held), 0.55 * smoothstep(0.8, 6.0, peak));
        float2 q = (px - 0.5 * res) / length(res);
        y *= 1.0 - 0.35 * dot(q, q) * 2.0;
        y = select(1.055 * pow(max(y, 1e-6), 1.0 / 2.4) - 0.055, y * 12.92, y <= 0.0031308);
        return mix(saturate(c.rgb), y, c.a);
    }
    """
}
