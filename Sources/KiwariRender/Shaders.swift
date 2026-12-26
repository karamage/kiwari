/// Metal source, compiled at launch. Keeping it as text means the package builds
/// without Xcode's offline Metal compiler.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Vertex { float4 position; float4 normal; float4 color; };       // position.w = element, normal.w = roughness
struct Edge { float4 a; float4 b; };                                   // a.w = element
struct ElementStyle { float4 tint; float4 params; };                   // tint.a = strength, params.x = alpha, params.y = edge alpha
struct Uniforms {
    float4x4 viewProjection, inverseViewProjection, lightMatrix;
    float4 eye, sun, clip;            // clip: plane n·p <= d keeps
    float4 skyTop, skyHorizon, groundColor, edgeColor, pocheColor;
    float4 flags;                     // x shadows, y clay, z has clip, w ortho
    float4 viewport;                  // xy pixels, z edge width px, w ground height
    float4 sceneCenter;               // xyz, w radius
};

static float3 toneMap(float3 c) {
    c = max(c, 0.0);
    return saturate((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14));
}

// MARK: background

struct FullOut { float4 position [[position]]; float2 ndc; };
vertex FullOut fullVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2) * 2.0 - 1.0;
    return { float4(p, 0.999999, 1), p };
}
struct FragDepth { float4 color [[color(0)]]; float depth [[depth(any)]]; };

static float shadowAt(float3 p, float3 n, constant Uniforms &u, depth2d<float> map) {
    if (u.flags.x < 0.5) return 1.0;
    // Surfaces the sun only grazes need more room, or they shadow themselves in streaks.
    float graze = 1.0 - max(dot(n, u.sun.xyz), 0.0);
    float4 l = u.lightMatrix * float4(p + n * (0.03 + 0.12 * graze * graze), 1);
    float2 uv = l.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0)) return 1.0;
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float sum = 0;
    float a = fract(sin(dot(p.xy + p.z, float2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
    for (int i = 0; i < 12; i++) {
        float r = sqrt((i + 0.5) / 12.0) * 1.6 / 1024.0, t = i * 2.399963 + a * 0.35;
        sum += map.sample_compare(s, uv + r * float2(cos(t), sin(t)), l.z - 0.0009);
    }
    return sum / 12.0;
}

fragment FragDepth backgroundFragment(FullOut in [[stage_in]], constant Uniforms &u [[buffer(0)]], depth2d<float> shadow [[texture(0)]]) {
    float4 n4 = u.inverseViewProjection * float4(in.ndc, 0, 1), f4 = u.inverseViewProjection * float4(in.ndc, 1, 1);
    float3 o = n4.xyz / n4.w, d = normalize(f4.xyz / f4.w - o);
    float t01 = u.flags.w > 0.5 ? 0.0 : saturate(d.z * 1.6);
    float3 c = mix(u.skyHorizon.rgb, u.skyTop.rgb, pow(t01, 0.7));
    FragDepth out; out.depth = 0.999999;
    float t = (u.viewport.w - o.z) / d.z;
    if (u.groundColor.a > 0.5 && t > 0 && abs(d.z) > 1e-4) {
        float3 p = o + d * t;
        bool cut = u.flags.z > 0.5 && dot(p, u.clip.xyz) > u.clip.w;
        float dist = length(p.xy - u.sceneCenter.xy) / u.sceneCenter.w;
        float fade = 1.0 - smoothstep(0.7, 3.2, dist);
        if (!cut) {
            float sh = shadowAt(p, float3(0, 0, 1), u, shadow);
            float2 g = abs(fract(p.xy - 0.5) - 0.5) / fwidth(p.xy), g5 = abs(fract(p.xy / 5 - 0.5) - 0.5) / fwidth(p.xy / 5);
            float line = (1 - saturate(min(g.x, g.y))) * 0.05 + (1 - saturate(min(g5.x, g5.y))) * 0.07;
            float3 ground = u.groundColor.rgb * mix(0.62, 1.0, sh) * (1 - line);
            c = mix(c, ground, fade);
            float4 q = u.viewProjection * float4(p, 1);
            if (fade > 0) out.depth = clamp(q.z / q.w, 0.0, 0.999999);
        }
    }
    out.color = float4(c, 1);
    return out;
}

// MARK: surfaces

struct SurfaceOut { float4 position [[position]]; float3 world; float3 normal; float4 color; float rough; uint element [[flat]]; };
vertex SurfaceOut surfaceVertex(uint id [[vertex_id]], const device Vertex *v [[buffer(1)]], constant Uniforms &u [[buffer(0)]]) {
    SurfaceOut o;
    o.world = v[id].position.xyz;
    o.position = u.viewProjection * float4(o.world, 1);
    o.normal = v[id].normal.xyz; o.color = v[id].color; o.rough = v[id].normal.w; o.element = uint(v[id].position.w);
    return o;
}
fragment float4 surfaceFragment(SurfaceOut in [[stage_in]], bool front [[front_facing]], constant Uniforms &u [[buffer(0)]],
                                const device ElementStyle *styles [[buffer(2)]], depth2d<float> shadow [[texture(0)]]) {
    if (u.flags.z > 0.5 && dot(in.world, u.clip.xyz) > u.clip.w) discard_fragment();
    ElementStyle st = styles[in.element];
    if (st.params.x < 0.004) discard_fragment();
    float3 n = normalize(in.normal);
    float3 v = u.flags.w > 0.5 ? -normalize(u.sceneCenter.xyz - u.eye.xyz) : normalize(u.eye.xyz - in.world);
    if (dot(n, v) < 0) n = -n;
    float3 base = in.color.rgb;
    if (u.flags.y > 0.5) base = mix(float3(0.80), float3(dot(base, float3(0.33))), 0.12);
    base = mix(base, st.tint.rgb, st.tint.a);
    float ndl = max(dot(n, u.sun.xyz), 0.0);
    float sh = ndl > 0 ? shadowAt(in.world, n, u, shadow) * smoothstep(0.0, 0.08, ndl) : 0.0;
    float3 ambient = mix(float3(0.34, 0.33, 0.31), float3(0.52, 0.56, 0.62), n.z * 0.5 + 0.5);
    ambient *= 0.93 + 0.07 * n.x;
    float3 c = base * (ambient + float3(1.0, 0.95, 0.86) * (0.95 * ndl * sh));
    float3 h = normalize(u.sun.xyz + v);
    float gloss = 1.0 - in.rough;
    c += gloss * (pow(max(dot(n, h), 0.0), 60.0) * sh * 0.7 + pow(1.0 - max(dot(n, v), 0.0), 4.0) * 0.35 * u.skyTop.rgb);
    float a = in.color.a * st.params.x;
    if (in.color.a < 0.9) a = mix(a, 1.0, pow(1.0 - max(dot(n, v), 0.0), 3.0) * 0.6) ;
    return float4(c, a);
}

// MARK: section caps

// Counts how many solids contain each pixel of the cutting plane (stencil), then fills those pixels.
vertex SurfaceOut capCountVertex(uint id [[vertex_id]], const device Vertex *v [[buffer(1)]], constant Uniforms &u [[buffer(0)]], const device ElementStyle *styles [[buffer(2)]]) {
    SurfaceOut o = {}; o.world = v[id].position.xyz; o.element = uint(v[id].position.w);
    o.position = u.viewProjection * float4(o.world, 1);
    if (styles[o.element].params.x < 0.5) o.position = float4(0, 0, -10, 1);
    return o;
}
fragment void capCountFragment(SurfaceOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    if (dot(in.world, u.clip.xyz) > u.clip.w) discard_fragment();
}
struct CapOut { float4 position [[position]]; };
vertex CapOut capVertex(uint id [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
    float3 n = u.clip.xyz, t = abs(n.z) < 0.9 ? normalize(cross(n, float3(0, 0, 1))) : float3(1, 0, 0), b = cross(n, t);
    float3 c = u.sceneCenter.xyz; c -= n * (dot(c, n) - u.clip.w);
    float2 q = float2(id == 1 || id == 3 || id == 4 ? 1 : -1, id == 2 || id == 4 || id == 5 ? 1 : -1) * u.sceneCenter.w * 6;
    return { u.viewProjection * float4(c + t * q.x + b * q.y, 1) };
}
fragment float4 capFragment(constant Uniforms &u [[buffer(0)]]) { return float4(u.pocheColor.rgb, 1); }

// MARK: edges

struct EdgeOut { float4 position [[position]]; float3 world; float4 color; float across; };
vertex EdgeOut edgeVertex(uint id [[vertex_id]], uint inst [[instance_id]], const device Edge *e [[buffer(1)]], constant Uniforms &u [[buffer(0)]],
                          const device ElementStyle *styles [[buffer(2)]]) {
    Edge g = e[inst];
    ElementStyle st = styles[uint(g.a.w)];
    float4 a = u.viewProjection * float4(g.a.xyz, 1), b = u.viewProjection * float4(g.b.xyz, 1);
    // Clip to the near plane before the perspective divide.
    const float w0 = 0.01;
    if (a.w < w0 && b.w >= w0) a = mix(a, b, (w0 - a.w) / (b.w - a.w));
    if (b.w < w0 && a.w >= w0) b = mix(b, a, (w0 - b.w) / (a.w - b.w));
    float2 pa = a.xy / a.w * u.viewport.xy, pb = b.xy / b.w * u.viewport.xy;
    float2 d = pb - pa; float l = length(d); d = l > 1e-4 ? d / l : float2(1, 0);
    bool end = id == 1 || id == 3 || id == 4; float side = (id == 0 || id == 1 || id == 3) ? -1.0 : 1.0;
    float width = u.viewport.z * (st.tint.a > 0.3 ? 1.8 : 1.0);
    float4 p = end ? b : a;
    p.xy += float2(-d.y, d.x) * side * (width + 1.0) / u.viewport.xy * p.w;
    p.z -= (u.flags.w > 0.5 ? 0.00025 : 0.00006) * p.w;
    EdgeOut o; o.position = p; o.world = end ? g.b.xyz : g.a.xyz; o.across = side * (width + 1.0);
    o.color = float4(mix(u.edgeColor.rgb, st.tint.rgb * 0.8, st.tint.a > 0.3 ? 0.9 : 0.0), u.edgeColor.a * st.params.y);
    if (a.w < w0 && b.w < w0) o.position = float4(0, 0, -10, 1);
    return o;
}
fragment float4 edgeFragment(EdgeOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    if (u.flags.z > 0.5 && dot(in.world, u.clip.xyz) > u.clip.w + 0.002) discard_fragment();
    float a = in.color.a * saturate(u.viewport.z + 1.0 - abs(in.across));
    return float4(in.color.rgb, a);
}

struct ShadowOut { float4 position [[position]]; float clip [[clip_distance]]; };
vertex ShadowOut shadowVertex(uint id [[vertex_id]], const device Vertex *v [[buffer(1)]], constant Uniforms &u [[buffer(0)]], const device ElementStyle *styles [[buffer(2)]]) {
    float3 p = v[id].position.xyz;
    if (styles[uint(v[id].position.w)].params.x < 0.5) return { float4(0, 0, -10, 1), -1 };
    return { u.lightMatrix * float4(p, 1), u.flags.z > 0.5 ? u.clip.w + 0.05 - dot(p, u.clip.xyz) : 1 };
}
"""

let pathTracerSource = """
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

struct Vertex { float4 position; float4 normal; float4 color; };
struct PTUniforms {
    float4x4 inverseViewProjection;
    float4 sun, skyTop, skyHorizon, ground, clip;   // sun.w = angular radius, ground.w = height, clip valid when xyz != 0
    uint width, height, frame, bounces, solidTriangles;
};
struct Rng { uint s; };
static uint pcg(thread Rng &r) { uint x = r.s; r.s = x * 747796405u + 2891336453u; uint w = ((x >> ((x >> 28u) + 4u)) ^ x) * 277803737u; return (w >> 22u) ^ w; }
static float rnd(thread Rng &r) { return float(pcg(r)) * 2.3283064365386963e-10; }

static float3 sky(float3 d, constant PTUniforms &u) {
    float t = pow(saturate(d.z), 0.55);
    float glow = pow(max(dot(d, u.sun.xyz), 0.0), 24.0) * 0.35;
    return mix(u.skyHorizon.rgb, u.skyTop.rgb, t) * 1.05 + float3(1.0, 0.8, 0.55) * glow;
}
// Distance at which a ray leaves the kept side of the section plane.
static float leaves(float3 o, float3 d, constant PTUniforms &u) {
    float k = dot(d, u.clip.xyz);
    return any(u.clip.xyz != 0) && k > 1e-6 ? max(0.0, (u.clip.w - dot(o, u.clip.xyz)) / k) + 1e-3 : INFINITY;
}
static float3x3 basis(float3 n) {
    float3 t = abs(n.z) < 0.9 ? normalize(cross(n, float3(0, 0, 1))) : float3(1, 0, 0);
    return float3x3(t, cross(n, t), n);
}

kernel void pathTrace(uint2 px [[thread_position_in_grid]], constant PTUniforms &u [[buffer(0)]], const device Vertex *verts [[buffer(1)]],
                      device float4 *accum [[buffer(2)]], primitive_acceleration_structure scene [[buffer(3)]],
                      device float4 *guide [[buffer(4)]], device float4 *albedo [[buffer(5)]]) {
    if (px.x >= u.width || px.y >= u.height) return;
    uint index = px.y * u.width + px.x;
    Rng rng { index * 1973u + u.frame * 9277u + 26699u }; pcg(rng); pcg(rng);
    float2 j = float2(rnd(rng), rnd(rng));
    float2 ndc = (float2(px) + j) / float2(u.width, u.height) * 2 - 1; ndc.y = -ndc.y;
    float4 a = u.inverseViewProjection * float4(ndc, 0, 1), b = u.inverseViewProjection * float4(ndc, 1, 1);
    float3 o = a.xyz / a.w, d = normalize(b.xyz / b.w - o);
    if (any(u.clip.xyz != 0)) {
        // Start behind the section plane.
        float s = dot(o, u.clip.xyz) - u.clip.w, k = dot(d, u.clip.xyz);
        if (s > 0) { if (k < 0) o += d * (s / -k); else { accum[index] += float4(sky(d, u), 1); return; } }
    }
    intersector<triangle_data> isect; isect.assume_geometry_type(geometry_type::triangle); isect.force_opacity(forced_opacity::opaque);
    bool onPlane = false;
    if (any(u.clip.xyz != 0)) onPlane = abs(dot(o, u.clip.xyz) - u.clip.w) < 1e-3;
    float3 light = 0, through = 1; bool first = true; float travelled = 0;
    float3x3 sunBasis = basis(u.sun.xyz);
    for (uint bounce = 0, glassHits = 0; bounce < u.bounces; ) {
        if (bounce > 0 || glassHits > 0) onPlane = false;
        ray r(o, d, 0.0005, 1e5);
        auto hit = isect.intersect(r, scene);
        float t = hit.type == intersection_type::none || hit.distance > leaves(o, d, u) ? 1e6 : hit.distance;
        float tg = d.z < -1e-5 ? (u.ground.w - o.z) / d.z : 1e6;
        float3 n, base; float rough = 1, alpha = 1;
        if (tg > 0.0005 && tg < t && tg < 1e5) {
            t = tg; n = float3(0, 0, 1);
            float fade = smoothstep(25.0, 160.0, t);
            base = u.ground.rgb;
            if (rnd(rng) < fade) { if (first) albedo[index] += float4(1, 1, 1, 1); light += through * u.skyHorizon.rgb * 1.02; break; }
        } else if (t > 9e5) { if (first) albedo[index] += float4(1, 1, 1, 1); light += through * min(sky(d, u), 4.0); break; }
        else {
            const device Vertex &v = verts[hit.primitive_id * 3];
            n = v.normal.xyz; base = v.color.rgb; rough = v.normal.w; alpha = v.color.a;
            // Leaving a solid we never entered: the section plane starts inside it.
            if (onPlane && alpha > 0.9 && dot(n, d) > 0) { t = 0; n = u.clip.xyz; rough = 1; if (hit.primitive_id < u.solidTriangles) base = 0.06; }
        }
        float3 p = o + d * t; travelled += t;
        if (dot(n, d) > 0) n = -n;
        if (first && alpha >= 0.9) { guide[index] += float4(n, travelled); albedo[index] += float4(base, 1); first = false; }
        float cosv = max(-dot(n, d), 0.0), f0 = 0.04, fres = f0 + (1 - f0) * pow(1 - cosv, 5.0);
        if (alpha < 0.9) {
            if (rnd(rng) < fres) { d = reflect(d, n); o = p + n * 0.001; bounce++; }
            else { through *= mix(float3(1), base, 0.35); o = p - n * 0.001; }
            if (++glassHits > 12) break;
            continue;
        }
        if (rough < 0.8 && rnd(rng) < fres * (1 - rough) * 1.6) {
            float ph = rnd(rng) * 6.2831853, q = rnd(rng), al = rough * rough, ct = sqrt((1 - q) / (1 + (al * al - 1) * q)), stt = sqrt(max(0.0, 1 - ct * ct));
            float3 h = basis(n) * float3(cos(ph) * stt, sin(ph) * stt, ct);
            d = reflect(d, h); if (dot(d, n) <= 0) break;
            o = p + n * 0.001; bounce++; continue;
        }
        through *= base;
        // Sun, sampled over its disc for soft shadow edges. Glass lets most of it through.
        float ph = rnd(rng) * 6.2831853, rad = sqrt(rnd(rng)) * u.sun.w;
        float3 l = normalize(sunBasis * float3(cos(ph) * rad, sin(ph) * rad, 1));
        float ndl = dot(n, l);
        if (ndl > 0 && l.z > 0) {
            float3 so = p + n * 0.001, pass = 1; 
            for (int k = 0; k < 6; k++) {
                auto s = isect.intersect(ray(so, l, 0.0005, 1e5), scene);
                if (s.type == intersection_type::none || s.distance > leaves(so, l, u)) break;
                float4 col = verts[s.primitive_id * 3].color;
                if (col.a > 0.9) { pass = 0; break; }
                pass *= mix(float3(1), col.rgb, 0.3) * 0.94; so += l * (s.distance + 0.001);
            }
            light += through * pass * ndl * float3(3.1, 2.85, 2.45);
        }
        float m = max(through.x, max(through.y, through.z));
        if (bounce > 2) { if (rnd(rng) > m) break; through /= m; }
        float r1 = rnd(rng) * 6.2831853, r2 = rnd(rng), s2 = sqrt(r2);
        d = normalize(basis(n) * float3(cos(r1) * s2, sin(r1) * s2, sqrt(1 - r2)));
        o = p + n * 0.001; bounce++;
    }
    accum[index] += float4(min(light, 12.0), 1);
}

// Edge-avoiding à-trous filter on irradiance (colour with albedo divided out), guided
// by averaged normals and depth, so surfaces get smooth and outlines stay sharp.
kernel void denoise(uint2 px [[thread_position_in_grid]], constant PTUniforms &u [[buffer(0)]], constant int &step [[buffer(1)]],
                    const device float4 *src [[buffer(2)]], device float4 *dst [[buffer(3)]], const device float4 *guide [[buffer(4)]]) {
    if (px.x >= u.width || px.y >= u.height) return;
    uint index = px.y * u.width + px.x;
    float4 g = guide[index]; float3 c = src[index].rgb;
    if (g.w <= 0 || length(g.xyz) < 0.1) { dst[index] = src[index]; return; }
    const float k[3] = { 0.375, 0.25, 0.0625 };
    float3 sum = 0; float total = 0;
    float lc = dot(c, float3(0.3, 0.6, 0.1));
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
        int2 q = int2(px) + int2(x, y) * step;
        if (q.x < 0 || q.y < 0 || q.x >= int(u.width) || q.y >= int(u.height)) continue;
        uint j = q.y * u.width + q.x; float4 h = guide[j]; float3 e = src[j].rgb;
        if (h.w <= 0) continue;
        float wn = pow(max(dot(normalize(g.xyz), normalize(h.xyz + 1e-5)), 0.0), 64.0);
        float wd = exp(-abs(g.w - h.w) / (0.012 * g.w * float(step) + 0.01));
        float le = dot(e, float3(0.3, 0.6, 0.1));
        float wl = exp(-abs(le - lc) / (src[index].w * 4.0 / sqrt(float(step)) + 0.02 + 0.10 * lc));
        float w = k[abs(x)] * k[abs(y)] * wn * wd * wl;
        sum += e * w; total += w;
    }
    dst[index] = float4(total > 0 ? sum / total : c, src[index].w);
}
"""
