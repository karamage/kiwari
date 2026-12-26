/// Metal source, compiled at launch. Keeping it as text means the package builds
/// without Xcode's offline Metal compiler.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;
""" + materialSource + """


static float3 toneMap(float3 c) {
    c = max(c, 0.0);
    return saturate((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14));
}
struct Vertex { float4 position; float4 normal; float4 color; };       // position.w = element, normal.w = roughness + pattern
struct Edge { float4 a; float4 b; };                                   // a.w = element
// tint.a = strength; params: x alpha, y edge alpha, z how far it has risen, w the height it rises from.
// motion: xy pivot and z angle when w = 1, xy offset when w = 0.
struct ElementStyle { float4 tint; float4 params; float4 motion; };
struct Uniforms {
    float4x4 viewProjection, inverseViewProjection, lightMatrix;
    float4 eye, sun, clip;            // clip: plane n·p <= d keeps
    float4 skyTop, skyHorizon, groundColor, edgeColor, pocheColor;
    float4 flags;                     // x shadows, y clay, z has clip, w ortho
    float4 viewport;                  // xy pixels, z edge width px, w ground height
    float4 sceneCenter;               // xyz, w radius
    float4 probeLow, probeSpacing;    // light field in metres; probeLow.w = how much of it to use
    float4 look;                      // x lifelike surfaces, y exposure, z garden and sky rather than a studio
};

/// Where an element's point is while it rises from the plan or swings open.
static float3 placed(float3 p, const device ElementStyle &s) {
    if (s.motion.w > 0.5) {
        float c = cos(s.motion.z), k = sin(s.motion.z); float2 d = p.xy - s.motion.xy;
        p.xy = s.motion.xy + float2(c * d.x - k * d.y, k * d.x + c * d.y);
    } else p.xy += s.motion.xy;
    p.z = s.params.w + (p.z - s.params.w) * s.params.z;
    return p;
}
static float3 turned(float3 n, const device ElementStyle &s) {
    if (s.motion.w < 0.5) return n;
    float c = cos(s.motion.z), k = sin(s.motion.z);
    return float3(c * n.x - k * n.y, k * n.x + c * n.y, n.z);
}
/// Lifelike shading. Eyes adapt: dim rooms are lifted and the garden outside is held back.
static float3 exposed(float3 base, float3 ambient, float3 sun, constant Uniforms &u) {
    float e = u.look.y * pow(max(dot(ambient, float3(0.3, 0.6, 0.1)), 0.03), -0.72);
    return toneMap(base * (ambient + sun) * e);
}
/// Light arriving at a surface, from the probes around it. Probes inside walls carry no weight.
static float3 fieldLight(float3 p, float3 n, float3 fallback, constant Uniforms &u, texture3d<float> t) {
    if (u.probeLow.w <= 0) return fallback;
    float3 size = float3(t.get_width(), t.get_height(), t.get_depth() / 6);
    float3 q = clamp((p + n * 0.13 - u.probeLow.xyz) / u.probeSpacing.xyz, 0.5, size - 0.5);
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    float4 sum = 0; float3 w = n * n;
    // In a tight corner every probe nearby may be inside a wall: then look further out.
    for (int step = 0; step < 3 && sum.a < 0.1; step++) {
        for (int a = 0; a < 3; a++) {
            int f = a * 2 + (n[a] < 0 ? 1 : 0);
            sum += w[a] * t.sample(s, float3(q.xy / size.xy, (q.z + f * size.z) / (size.z * 6)));
        }
        q = clamp(q + n * 0.6, 0.5, size - 0.5);
    }
    // A little lamp light, or rooms without windows would be black.
    float3 found = sum.a > 1e-3 ? sum.rgb / sum.a : float3(0.12);
    return mix(fallback, found + float3(0.050, 0.044, 0.036), u.probeLow.w);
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
    if (any(uv < 0.0) || any(uv > 1.0) || l.z > 1.0) return 1.0;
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
    bool real = u.look.x > 0.5;
    const float3 studio = float3(0.89, 0.86, 0.79);
    if (real) c = mix(studio, scenery(d, u.sun.xyz), u.look.z);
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
            if (real) {
                float rough = 1;
                float3 g0 = pattern(5, p, float3(0, 0, 1), float3(0.17, 0.22, 0.11), max(length(fwidth(p.xy)), 0.002), rough);
                ground = exposed(g0, skyAmbient(float3(0, 0, 1)), sunColor * (max(u.sun.z, 0.0) * sh), u);
                ground = mix(studio * mix(0.80, 1.0, sh), ground, u.look.z);
                fade = 1.0 - smoothstep(20.0, 90.0, length(p.xy - u.eye.xy));
            }
            c = mix(c, ground, fade);
            float4 q = u.viewProjection * float4(p, 1);
            if (fade > 0) out.depth = clamp(q.z / q.w, 0.0, 0.999999);
        }
    }
    out.color = float4(c, 1);
    return out;
}

// MARK: surfaces

struct SurfaceOut { float4 position [[position]]; float3 world; float3 normal; float4 color; float rough; uint element [[flat]]; int pattern [[flat]]; float3 rest; float3 restNormal [[flat]]; };
vertex SurfaceOut surfaceVertex(uint id [[vertex_id]], const device Vertex *v [[buffer(1)]], constant Uniforms &u [[buffer(0)]], const device ElementStyle *styles [[buffer(2)]]) {
    SurfaceOut o;
    o.element = uint(v[id].position.w);
    o.rest = v[id].position.xyz; o.restNormal = v[id].normal.xyz;
    o.world = placed(o.rest, styles[o.element]);
    o.position = u.viewProjection * float4(o.world, 1);
    o.normal = turned(o.restNormal, styles[o.element]); o.color = v[id].color; o.rough = fract(v[id].normal.w); o.pattern = int(v[id].normal.w);
    return o;
}
fragment float4 surfaceFragment(SurfaceOut in [[stage_in]], bool front [[front_facing]], constant Uniforms &u [[buffer(0)]],
                                const device ElementStyle *styles [[buffer(2)]], depth2d<float> shadow [[texture(0)]], texture3d<float> field [[texture(1)]]) {
    float px = max(length(fwidth(in.rest)), 0.0004);
    if (u.flags.z > 0.5 && dot(in.world, u.clip.xyz) > u.clip.w) discard_fragment();
    ElementStyle st = styles[in.element];
    if (st.params.x < 0.004) discard_fragment();
    float3 n = normalize(in.normal);
    float3 v = u.flags.w > 0.5 ? -normalize(u.sceneCenter.xyz - u.eye.xyz) : normalize(u.eye.xyz - in.world);
    if (dot(n, v) < 0) n = -n;
    float3 base = in.color.rgb;
    if (u.look.x > 0.5) {
        bool leaf = in.pattern == 7;
        if (leaf && leafGap(in.rest)) discard_fragment();
        float rough = in.rough;
        base = pattern(in.pattern, in.rest, in.restNormal, base, px, rough);
        base = mix(base, st.tint.rgb, st.tint.a * 0.45);
        if (leaf) n = normalize(n + 0.9 * (float3(noise3(in.rest * 11), noise3(in.rest * 11 + 7), noise3(in.rest * 11 + 13)) - 0.5));
        float facing = dot(n, u.sun.xyz), lit = leaf ? 0.35 + 0.65 * saturate(facing) : max(facing, 0.0);
        float s = lit > 0 ? shadowAt(in.world, normalize(in.normal), u, shadow) * (leaf ? 1.0 : smoothstep(0.0, 0.08, facing)) : 0.0;
        float3 around = fieldLight(in.world, n, skyAmbient(n), u, field);
        float edge = pow(1.0 - max(dot(n, v), 0.0), 5.0);
        if (in.color.a < 0.9) {
            // A window: clear in front, a mirror of the sky at a slant.
            bool water = in.pattern == 12;
            float3 r = scenery(reflect(-v, n), u.sun.xyz);
            return float4(mix(r, st.tint.rgb, st.tint.a * 0.5), max(water ? 0.45 + 0.5 * edge : 0.035 + 0.5 * edge, st.tint.a * 0.4) * st.params.x);
        }
        float3 c = exposed(base, around, sunColor * (lit * s), u);
        // Soft sheen of floors and worktops, as bright as their surroundings.
        float gloss = 1.0 - rough;
        c += gloss * (0.05 + 0.55 * edge) * toneMap(around * u.look.y * pow(max(dot(around, float3(0.33)), 0.03), -0.72));
        c += gloss * pow(max(dot(n, normalize(u.sun.xyz + v)), 0.0), 90.0) * s * 0.5;
        return float4(c, st.params.x);
    }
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
    SurfaceOut o = {}; o.element = uint(v[id].position.w); o.world = placed(v[id].position.xyz, styles[o.element]);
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
fragment float4 capFragment(constant Uniforms &u [[buffer(0)]]) { return float4(u.look.x > 0.5 ? float3(0.80, 0.77, 0.71) : u.pocheColor.rgb, 1); }

// MARK: edges

struct EdgeOut { float4 position [[position]]; float3 world; float4 color; float across; };
vertex EdgeOut edgeVertex(uint id [[vertex_id]], uint inst [[instance_id]], const device Edge *e [[buffer(1)]], constant Uniforms &u [[buffer(0)]],
                          const device ElementStyle *styles [[buffer(2)]]) {
    Edge g = e[inst];
    ElementStyle st = styles[uint(g.a.w)];
    g.a.xyz = placed(g.a.xyz, styles[uint(g.a.w)]); g.b.xyz = placed(g.b.xyz, styles[uint(g.a.w)]);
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

struct ShadowOut { float4 position [[position]]; float clip [[clip_distance]]; float3 rest; int pattern [[flat]]; };
vertex ShadowOut shadowVertex(uint id [[vertex_id]], const device Vertex *v [[buffer(1)]], constant Uniforms &u [[buffer(0)]], const device ElementStyle *styles [[buffer(2)]]) {
    const device ElementStyle &st = styles[uint(v[id].position.w)];
    float3 p = placed(v[id].position.xyz, st);
    int kind = u.look.x > 0.5 ? int(v[id].normal.w) : 0;
    if (st.params.x < 0.5) return { float4(0, 0, -10, 1), -1, p, 0 };
    return { u.lightMatrix * float4(p, 1), u.flags.z > 0.5 ? u.clip.w + 0.05 - dot(p, u.clip.xyz) : 1, v[id].position.xyz, kind };
}
struct ShadowIn { float4 position [[position]]; float3 rest; int pattern [[flat]]; };
// Sunlight falls through foliage in spots.
fragment void shadowFragment(ShadowIn in [[stage_in]]) { if (in.pattern == 7 && leafGap(in.rest)) discard_fragment(); }
"""

let pathTracerSource = """
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;
""" + materialSource + """

struct Vertex { float4 position; float4 normal; float4 color; };
struct PTUniforms {
    float4x4 inverseViewProjection;
    float4 sun, skyTop, skyHorizon, ground, clip;   // sun.w = angular radius, ground.w = height, clip valid when xyz != 0
    uint width, height, frame, bounces, solidTriangles, textures;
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
            n = v.normal.xyz; base = v.color.rgb; rough = fract(v.normal.w); alpha = v.color.a;
            if (u.textures) base = pattern(int(v.normal.w), o + d * t, n, base, max(0.0005, (travelled + t) * 0.0012), rough);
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

struct FieldUniforms { float4 low, spacing; uint slices, first, rays; };

// Light arriving at a grid of points from six sides, for walking through rooms in real time.
// Every probe uses the same directions, so neighbours agree and nothing flickers.
kernel void lightField(uint3 g [[thread_position_in_grid]], constant PTUniforms &u [[buffer(0)]], const device Vertex *verts [[buffer(1)]],
                       constant FieldUniforms &f [[buffer(2)]], primitive_acceleration_structure scene [[buffer(3)]], texture3d<float, access::write> out [[texture(0)]]) {
    uint3 cell = uint3(g.xy, g.z + f.first);
    float3 origin = f.low.xyz + (float3(cell) + 0.5) * f.spacing.xyz;
    intersector<triangle_data> isect; isect.assume_geometry_type(geometry_type::triangle); isect.force_opacity(forced_opacity::opaque);
    float3 sum[6] = { 0, 0, 0, 0, 0, 0 }; float weight[6] = { 0, 0, 0, 0, 0, 0 }; uint inside = 0;
    for (uint i = 0; i < f.rays; i++) {
        Rng rng { i * 7919u + 17u }; pcg(rng); pcg(rng);
        float z = 1 - 2 * (i + 0.5) / f.rays, s = sqrt(max(0.0, 1 - z * z)), a = i * 2.3999632;
        float3 first = float3(cos(a) * s, sin(a) * s, z), o = origin, d = first, light = 0, through = 1;
        for (uint bounce = 0, panes = 0; bounce < 4;) {
            auto hit = isect.intersect(ray(o, d, 0.0005, 1e4), scene);
            float t = hit.type == intersection_type::none ? 1e6 : hit.distance, tg = d.z < -1e-5 ? (u.ground.w - o.z) / d.z : 1e6;
            float3 n = float3(0, 0, 1), base = u.ground.rgb;
            if (tg > 0.0005 && tg < t) t = tg;
            else if (t > 9e5) { light += through * min(sky(d, u), 3.0); break; }
            else {
                const device Vertex &v = verts[hit.primitive_id * 3];
                if (v.color.a < 0.9) { through *= 0.95; o += d * (t + 0.001); if (++panes > 12) break; continue; }
                n = v.normal.xyz;
                // Coloured floors tint the walls less than the arithmetic says; eyes balance white.
                base = mix(v.color.rgb, float3(dot(v.color.rgb, float3(0.3, 0.6, 0.1))), 0.55);
                if (dot(n, d) > 0) { if (bounce == 0) inside++; break; }
            }
            float3 p = o + d * t + n * 0.002; through *= base;
            float ndl = dot(n, u.sun.xyz);
            if (ndl > 0) {
                float3 so = p; float pass = 1;
                for (int k = 0; k < 6; k++) {
                    auto b = isect.intersect(ray(so, u.sun.xyz, 0.0005, 1e4), scene);
                    if (b.type == intersection_type::none) break;
                    if (verts[b.primitive_id * 3].color.a > 0.9) { pass = 0; break; }
                    pass *= 0.92; so += u.sun.xyz * (b.distance + 0.001);
                }
                light += through * pass * ndl * float3(3.1, 2.85, 2.45);
            }
            float r1 = rnd(rng) * 6.2831853, r2 = rnd(rng), s2 = sqrt(r2);
            d = normalize(basis(n) * float3(cos(r1) * s2, sin(r1) * s2, sqrt(1 - r2))); o = p; bounce++;
        }
        for (int k = 0; k < 6; k++) { float w = max(0.0, first[k / 2] * (k % 2 ? -1.0 : 1.0)); sum[k] += light * w; weight[k] += w; }
    }
    // A probe that sees the back of things is inside a wall.
    float ok = inside * 5 < f.rays ? 1 : 0;
    for (int k = 0; k < 6; k++) out.write(float4(sum[k] / max(weight[k], 1e-4) * ok, ok), uint3(cell.xy, cell.z + k * f.slices));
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

/// Surface patterns and scenery, computed from the position so that models need no texture files.
let materialSource = """

static float hash2(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
static float hash3(float3 p) { p = fract(p * float3(0.1031, 0.1030, 0.0973)); p += dot(p, p.yzx + 33.33); return fract((p.x + p.y) * p.z); }
static float noise2(float2 p) {
    float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    return mix(mix(hash2(i), hash2(i + float2(1, 0)), f.x), mix(hash2(i + float2(0, 1)), hash2(i + 1), f.x), f.y);
}
static float noise3(float3 p) {
    float3 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    float a = mix(mix(hash3(i), hash3(i + float3(1, 0, 0)), f.x), mix(hash3(i + float3(0, 1, 0)), hash3(i + float3(1, 1, 0)), f.x), f.y);
    float b = mix(mix(hash3(i + float3(0, 0, 1)), hash3(i + float3(1, 0, 1)), f.x), mix(hash3(i + float3(0, 1, 1)), hash3(i + 1), f.x), f.y);
    return mix(a, b, f.z);
}
static bool leafGap(float3 p) { return noise3(p * 13) * 0.6 + noise3(p * 31) * 0.4 < 0.47; }
/// How much of a line `w` wide at distance `d` a pixel `px` wide shows.
static float seam(float d, float w, float px) { return (1 - smoothstep(w * 0.5, w * 0.5 + px, d)) * w / (w + px); }
static float edgeOf(float x, float size) { float f = fract(x / size); return min(f, 1 - f) * size; }

/// Colour of a material at a point. `px` is the size of a pixel there in metres; finer detail fades out.
static float3 pattern(int kind, float3 p, float3 n, float3 base, float px, thread float &rough) {
    bool flat = abs(n.z) > 0.6;
    float2 q = flat ? p.xy : float2(abs(n.x) > abs(n.y) ? p.y : p.x, p.z);
    switch (kind) {
    case 1: case 13: { // floorboards, deck
        float w = kind == 1 ? 0.15 : 0.12, l = kind == 1 ? 1.82 : 3.64;
        float row = floor(q.y / w), x = q.x + hash2(float2(row, 3)) * l, board = hash2(float2(row, floor(x / l)));
        float grain = noise2(float2(x * 2.2 + board * 50, q.y * 55)) * 0.6 + noise2(float2(x * 9 + board * 90, q.y * 190)) * 0.4;
        float k = 1 - smoothstep(0.004, 0.05, px);
        float line = max(seam(edgeOf(q.y, w), kind == 1 ? 0.002 : 0.007, px), seam(edgeOf(x, l), 0.002, px));
        rough = kind == 1 ? 0.55 : 0.8;
        float3 c = base * float3(0.93, 0.86, 0.78) * (0.84 + 0.26 * board) * mix(1.0, 0.80 + 0.4 * grain, k);
        return c * (1 - (kind == 1 ? 0.55 : 0.8) * line);
    }
    case 2: { // wooden things, grain along x, or upright on faces
        float2 g = flat ? q : q.yx;
        float grain = noise2(float2(g.x * 1.8, g.y * 42)) * 0.65 + noise2(float2(g.x * 7, g.y * 160)) * 0.35;
        return base * mix(1.0, 0.76 + 0.48 * grain, 1 - smoothstep(0.006, 0.06, px));
    }
    case 3: { // tatami: rush runs the other way on every second mat
        float2 m = floor(q / 0.91); bool turn = fmod(abs(m.x + m.y), 2.0) > 0.5;
        float a = turn ? q.x : q.y, weave = 0.5 + 0.5 * sin(a * 6.2831853 / 0.0075);
        float line = max(seam(edgeOf(q.x, 0.91), 0.004, px), seam(edgeOf(q.y, 0.91), 0.004, px));
        return base * (turn ? 0.94 : 1.03) * mix(1.0, 0.88 + 0.2 * weave, 1 - smoothstep(0.001, 0.004, px)) * (0.95 + 0.1 * noise2(q * 9)) * (1 - 0.45 * line);
    }
    case 4: { // tiles
        float line = max(seam(edgeOf(q.x, 0.3), 0.004, px), seam(edgeOf(q.y, 0.3), 0.004, px));
        return base * (0.95 + 0.08 * hash2(floor(q / 0.3))) * (1 - 0.3 * line);
    }
    case 5: { // grass
        float k = 1 - smoothstep(0.02, 0.2, px);
        float blades = noise2(q * float2(70, 95)) * 0.6 + noise2(q * 210) * 0.4;
        float patch = noise2(q * 0.6) * 0.5 + noise2(q * 2.7) * 0.5;
        return mix(base * float3(0.62, 0.72, 0.46), base * float3(0.80, 0.84, 0.56), patch) * mix(1.0, 0.55 + 0.9 * blades, k) * 0.8;
    }
    case 6: return base * mix(1.0, 0.62 + 0.7 * (noise2(q * 60) * 0.6 + noise2(q * 150) * 0.4), 1 - smoothstep(0.01, 0.08, px)); // gravel
    case 7: return base * mix(float3(0.34, 0.44, 0.28), float3(0.95, 1.05, 0.55), noise3(p * 9)); // foliage
    case 8: { // cloth
        float weave = (0.5 + 0.5 * sin(q.x * 2200)) * (0.5 + 0.5 * sin(q.y * 2200));
        return base * mix(1.0, 0.86 + 0.4 * weave, 1 - smoothstep(0.0006, 0.002, px)) * (0.93 + 0.14 * noise2(q * 26));
    }
    case 9: return base * (0.975 + 0.05 * mix(0.5, noise2(q * 60), 1 - smoothstep(0.005, 0.03, px))); // plaster
    case 10: return base * (0.84 + 0.2 * noise2(q * 3.1) + 0.12 * noise2(q * 37)); // stone, concrete
    case 11: { // bricks
        float row = floor(q.y / 0.075), x = q.x + (fmod(abs(row), 2.0) > 0.5 ? 0.11 : 0.0);
        float line = max(seam(edgeOf(q.y, 0.075), 0.01, px), seam(edgeOf(x, 0.22), 0.01, px));
        return mix(base * (0.8 + 0.4 * hash2(float2(row, floor(x / 0.22)))), float3(0.55, 0.53, 0.49), line * 0.8);
    }
    }
    return base;
}

constant float3 sunColor = float3(3.1, 2.8, 2.35);
/// Daylight on an open surface.
static float3 skyAmbient(float3 n) { return mix(float3(0.62, 0.62, 0.52), float3(0.92, 1.0, 1.12), n.z * 0.5 + 0.5); }
/// Sky with thin clouds over a line of distant trees, already exposed.
static float3 scenery(float3 d, float3 sun) {
    float up = saturate(d.z);
    float3 c = mix(float3(0.74, 0.84, 0.90), float3(0.22, 0.42, 0.70), pow(up, 0.55));
    float2 k = d.xy / max(d.z + 0.12, 0.05);
    float cloud = noise2(k * 1.3) * 0.5 + noise2(k * 2.9 + 4) * 0.3 + noise2(k * 6.1 + 9) * 0.2;
    c = mix(c, float3(0.93, 0.95, 0.96), smoothstep(0.48, 0.82, cloud) * 0.75 * smoothstep(0.02, 0.25, up));
    c += float3(0.5, 0.42, 0.28) * pow(max(dot(d, sun), 0.0), 40.0) * smoothstep(-0.02, 0.1, sun.z);
    float a = atan2(d.y, d.x), e = d.z / max(length(d.xy), 1e-3);
    for (int i = 0; i < 2; i++) {
        float f = i == 0 ? 9 : 17, h = (i == 0 ? 0.13 : 0.085) * (0.55 + 0.6 * noise2(float2(a * f, i * 9)) + 0.25 * noise2(float2(a * f * 5, i * 5)) + 0.1 * noise2(float2(a * f * 21, 2)));
        float shade = 0.7 + 0.6 * noise2(float2(a * f * 7, e * 90)) * noise2(float2(a * f * 23, e * 260));
        float3 trees = (i == 0 ? float3(0.27, 0.37, 0.30) : float3(0.15, 0.23, 0.11)) * shade;
        c = mix(c, trees, 1 - smoothstep(h - 0.006, h + 0.004, e));
    }
    return c;
}
"""
