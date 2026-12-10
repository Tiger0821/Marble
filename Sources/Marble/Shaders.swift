/// Metal shaders, compiled at runtime so the package builds with plain `swift build`.
///
/// Three passes per frame:
///  1. scene     – the photo's height field drawn as a real 3D mesh, turned toward the cursor
///                 and relit; writes lit luminance + coverage to an offscreen texture.
///  2. field     – a low-res feedback texture remembering where the cursor swept
///                 (energy + direction), decaying over time.
///  3. composite – ordered (Bayer) dithering of the scene; where the field is active the
///                 engraving dissolves into drifting particles. Monochrome output.
enum Shaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

constexpr sampler linS(coord::normalized, filter::linear, address::clamp_to_edge);

// ------------------------------------------------------------------ shared ---
struct FullOut { float4 position [[position]]; float2 uv; };

vertex FullOut fullscreenVert(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    FullOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);          // top-left origin
    return o;
}

static inline uint pcg(uint v) {
    uint state = v * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}
static inline float hash2(float2 p, uint seed) {
    int2 i = int2(floor(p));
    uint h = pcg(uint(i.x) + pcg(uint(i.y) + pcg(seed)));
    return float(h) * (1.0 / 4294967296.0);
}
static inline float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float a = hash2(i, 7u);
    float b = hash2(i + float2(1.0, 0.0), 7u);
    float c = hash2(i + float2(0.0, 1.0), 7u);
    float d = hash2(i + float2(1.0, 1.0), 7u);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
static inline float fbm(float2 p) {
    float s = 0.0, a = 0.5;
    for (int k = 0; k < 4; k++) { s += a * vnoise(p); p = p * 2.03 + float2(17.1, 9.7); a *= 0.5; }
    return s / 0.9375;
}
constant float kBayer[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
static inline float bayer4(float2 cell) {
    int2 c = int2(cell) & 3;
    return (kBayer[c.y * 4 + c.x] + 0.5) / 16.0;
}

// ------------------------------------------------------------------- scene ---
struct SceneU {
    float4 rect;    // bust image top-left x, y (px), height (px), aspect (w/h)
    float4 view;    // target width, height (px), camera distance, relief depth scale
    float4 rot;     // yaw, pitch, shoulder share of the turn, unused
    float4 pivot;   // head u, head v, neck v, pivot depth
    float4 light;   // key light xyz, relight amount
    float4 tone;    // black point, white point, gamma, side fade width (uv)
    float4 shade;   // 3D model only: unseen albedo head, body; form light; rim light
};

struct SceneOut {
    float4 position [[position]];
    float2 uv;
    float2 ang;     // effective yaw / pitch at this vertex
};

static inline float3 turn(float3 p, float yaw, float pitch) {
    float cp = cos(pitch), sp = sin(pitch);
    p = float3(p.x, p.y * cp - p.z * sp, p.y * sp + p.z * cp);
    float cy = cos(yaw), sy = sin(yaw);
    return float3(p.x * cy + p.z * sy, p.y, -p.x * sy + p.z * cy);
}

vertex SceneOut sceneVert(uint vid [[vertex_id]],
                          const device float2* grid [[buffer(0)]],
                          constant SceneU& u [[buffer(1)]],
                          texture2d<float> relief [[texture(0)]]) {
    float2 uv = grid[vid];
    float4 r = relief.sample(linS, uv, level(0.0));
    float aspect = u.rect.w;
    float D = u.view.z;

    // Model space in image-height units, origin at the head; +y up, +z toward the viewer.
    float3 p = float3((uv.x - u.pivot.x) * aspect, u.pivot.y - uv.y, r.g * u.view.w - u.pivot.w);
    // Undo perspective magnification at rest so the photo lines up exactly when facing us.
    p.xy *= (D - p.z) / D;

    // The head turns fully; the shoulders only follow part of the way.
    float headW = 1.0 - smoothstep(u.pivot.z - 0.05, u.pivot.z + 0.12, uv.y);
    float yaw = u.rot.x * mix(u.rot.z, 1.0, headW);
    float pitch = u.rot.y * mix(0.15, 1.0, headW);
    float3 q = turn(p, yaw, pitch);

    float persp = D / (D - q.z);
    float2 s = q.xy * persp;
    float2 px = u.rect.xy + float2(u.pivot.x * aspect + s.x, u.pivot.y - s.y) * u.rect.z;
    float2 ndc = float2(px.x / u.view.x * 2.0 - 1.0, 1.0 - px.y / u.view.y * 2.0);
    float w = (D - q.z) / D;
    float z = clamp(0.5 - q.z * 0.5, 0.0, 1.0);

    SceneOut o;
    o.position = float4(ndc * w, z * w, w);
    o.uv = uv;
    o.ang = float2(yaw, pitch);
    return o;
}

fragment float4 sceneFrag(SceneOut in [[stage_in]],
                          constant SceneU& u [[buffer(1)]],
                          texture2d<float> relief [[texture(0)]],
                          texture2d<float> normals [[texture(1)]]) {
    float4 r = relief.sample(linS, in.uv);
    if (r.b < 0.5) discard_fragment();
    // A single photo has nothing behind its silhouette: when a steep edge turns toward us
    // its few pixels get smeared across the screen. Measure that magnification (screen area
    // per texel versus at rest) and drop the worst of it.
    float2 ux = dfdx(in.uv), uy = dfdy(in.uv);
    float J = abs(ux.x * uy.y - ux.y * uy.x);
    float J0 = 1.0 / (u.rect.z * u.rect.z * u.rect.w);
    float stretch = J0 / max(J, 1e-14);
    if (stretch > 6.0) discard_fragment();
    float smeared = smoothstep(1.3, 3.2, stretch);   // thinned out in the composite
    float3 n0 = normalize(normals.sample(linS, in.uv).xyz * 2.0 - 1.0);
    float3 n1 = turn(n0, in.ang.x, in.ang.y);
    float3 L = normalize(u.light.xyz);
    // The photo carries its own lighting; shade only by how much each surface turned.
    float delta = dot(n1, L) - dot(n0, L);
    float l = pow(smoothstep(u.tone.x, u.tone.y, r.r), u.tone.z);
    l = clamp(l * (1.0 + u.light.w * delta) + u.light.w * 0.15 * delta, 0.0, 1.0);
    // Soften the vertical cut where the photo ends at its left/right edge.
    l *= smoothstep(0.0, u.tone.w, min(in.uv.x, 1.0 - in.uv.x));
    return float4(l, r.g, smeared, 1.0);
}

// ---------------------------------------------------------- real 3D model ---
// A full mesh fitted to the photo offline (BustModel). Seen straight on it shows exactly the
// photo; as it turns, surfaces the photo never saw are shaded like sculpture instead of
// stretching photo pixels across them.
struct ModelV {
    float4 pos;     // u, v (photo projection), depth (image heights), seen by the photo 0/1
    float4 nrm;     // normal (x right, y up, z toward the photo's camera)
};

struct ModelOut {
    float4 position [[position]];
    float2 uv;
    float2 ang;
    float3 n0;
    float seen;
    float body;
};

vertex ModelOut modelVert(uint vid [[vertex_id]],
                          const device ModelV* verts [[buffer(0)]],
                          constant SceneU& u [[buffer(1)]]) {
    ModelV m = verts[vid];
    float2 uv = m.pos.xy;
    float aspect = u.rect.w;
    float D = u.view.z;
    float3 p = float3((uv.x - u.pivot.x) * aspect, u.pivot.y - uv.y, m.pos.z * u.view.w - u.pivot.w);
    p.xy *= (D - p.z) / D;
    float headW = 1.0 - smoothstep(u.pivot.z - 0.05, u.pivot.z + 0.12, uv.y);
    float yaw = u.rot.x * mix(u.rot.z, 1.0, headW);
    float pitch = u.rot.y * mix(0.15, 1.0, headW);
    float3 q = turn(p, yaw, pitch);
    float persp = D / (D - q.z);
    float2 s = q.xy * persp;
    float2 px = u.rect.xy + float2(u.pivot.x * aspect + s.x, u.pivot.y - s.y) * u.rect.z;
    float2 ndc = float2(px.x / u.view.x * 2.0 - 1.0, 1.0 - px.y / u.view.y * 2.0);
    float w = (D - q.z) / D;
    float z = clamp(0.5 - q.z * 0.25, 0.0, 1.0);
    ModelOut o;
    o.position = float4(ndc * w, z * w, w);
    o.uv = uv;
    o.ang = float2(yaw, pitch);
    o.n0 = m.nrm.xyz;
    o.seen = m.pos.w;
    o.body = smoothstep(u.pivot.z - 0.02, u.pivot.z + 0.1, uv.y);
    return o;
}

fragment float4 modelFrag(ModelOut in [[stage_in]],
                          constant SceneU& u [[buffer(1)]],
                          texture2d<float> relief [[texture(0)]],
                          texture2d<float> normals [[texture(1)]]) {
    float4 r = relief.sample(linS, in.uv);              // lum, depth, mask, unseen albedo
    float3 n0 = normalize(in.n0);
    // Photo pixels are used where the photo saw this surface and they aren't being
    // magnified on screen (screen area per photo texel versus at rest).
    float2 ux = dfdx(in.uv), uy = dfdy(in.uv);
    float J = abs(ux.x * uy.y - ux.y * uy.x);
    float J0 = 1.0 / (u.rect.z * u.rect.z * u.rect.w);
    float stretch = J0 / max(J, 1e-14);
    float seen = smoothstep(0.35, 0.8, in.seen) * smoothstep(0.25, 0.6, r.b) * (1.0 - smoothstep(1.35, 2.4, stretch));

    float3 n1 = turn(n0, in.ang.x, in.ang.y);
    float3 L = normalize(u.light.xyz);
    float delta = dot(n1, L) - dot(n0, L);
    float lp = pow(smoothstep(u.tone.x, u.tone.y, r.r), u.tone.z);
    lp = clamp(lp * (1.0 + u.light.w * delta) + u.light.w * 0.15 * delta, 0.0, 1.0);

    float albedo = mix(r.a, mix(u.shade.x, u.shade.y, in.body), smoothstep(0.6, 0.1, in.seen));
    float lf = clamp(albedo * (0.40 + 0.85 * max(0.0, dot(n1, L))), 0.0, 1.0);
    float l = mix(lf, lp, seen);

    float3 top = normalize(float3(-0.3, 0.5, 0.8));
    l += (1.0 - l) * pow(max(0.0, dot(n1, top)), 2.0) * u.shade.z * mix(0.12, 1.0, in.body);
    l += (1.0 - l) * pow(1.0 - clamp(abs(n1.z), 0.0, 1.0), 3.0) * u.shade.w * step(0.0, n1.z);
    l *= smoothstep(0.0, u.tone.w, min(in.uv.x, 1.0 - in.uv.x));
    return float4(l, 0.0, 0.0, 1.0);
}

// ------------------------------------------------------------------- field ---
struct FieldU {
    float4 ptr;      // smoothed cursor uv now (xy), one frame ago (zw)
    float4 stroke;   // direction × confidence (xy), strength, radius (height units)
    float4 params;   // decay, fade, drift, soften
    float4 texel;    // 1/w, 1/h, target aspect, unused
};

fragment float4 fieldFrag(FullOut in [[stage_in]],
                          constant FieldU& u [[buffer(0)]],
                          texture2d<float> prev [[texture(0)]]) {
    float2 uv = in.uv;
    float2 asp = float2(u.texel.z, 1.0);

    // Advect the wake along its own direction, diffuse a little, and decay.
    float2 dHere = prev.sample(linS, uv).gb * 2.0 - 1.0;
    float2 src = uv - dHere / asp * u.params.z;
    float4 c = prev.sample(linS, src);
    float4 around = (prev.sample(linS, src + float2(u.texel.x, 0.0)) +
                     prev.sample(linS, src - float2(u.texel.x, 0.0)) +
                     prev.sample(linS, src + float2(0.0, u.texel.y)) +
                     prev.sample(linS, src - float2(0.0, u.texel.y))) * 0.25;
    c = mix(c, around, u.params.w);
    float energy = max(c.r * u.params.x - u.params.y, 0.0);
    float2 dir = c.gb * 2.0 - 1.0;

    // Stamp a soft capsule along the segment the cursor covered this frame.
    float2 pa = (uv - u.ptr.zw) * asp;
    float2 ba = (u.ptr.xy - u.ptr.zw) * asp;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0.0, 1.0);
    float2 q = (pa - ba * h) / u.stroke.w;
    float stamp = exp(-dot(q, q) * 2.0) * u.stroke.z;

    energy = max(energy, stamp);
    dir = mix(dir, u.stroke.xy, clamp(stamp * 1.6, 0.0, 1.0));
    return float4(energy, dir * 0.5 + 0.5, 1.0);
}

// ------------------------------------------------------------------ morph ---
// Switching pictures: tiles of the old picture fly to their places in the new one (Morph.swift).
// Each tile is a small square of luminance drawn into the scene texture, which the composite
// then dithers like any frame.
struct TileOut { float4 position [[position]]; float lum; };

vertex TileOut tileVert(uint vid [[vertex_id]], uint iid [[instance_id]],
                        const device float4* tiles [[buffer(0)]],
                        constant float4& grid [[buffer(1)]]) {   // tile px, scene w, scene h, scale
    float4 t = tiles[iid];                                        // x, y (tiles), lum, unused
    float2 corner = float2(float(vid & 1u), float((vid >> 1u) & 1u)) - 0.5;
    float2 px = (t.xy + corner * grid.w) * grid.x;
    TileOut o;
    o.position = float4(px.x / grid.y * 2.0 - 1.0, 1.0 - px.y / grid.z * 2.0, 0.0, 1.0);
    o.lum = t.z;
    return o;
}

fragment float4 tileFrag(TileOut in [[stage_in]]) {
    return float4(in.lum, 0.0, 0.0, 1.0);
}

// --------------------------------------------------------------- composite ---
struct CompU {
    float4 res;      // width, height (px), dither cell (px), particle size (px)
    float4 timing;   // time, reveal 0→1, motion scale, ink mode (1 = dark dots on light paper)
    float4 bg;
    float4 hi;
    float4 mid;
    float4 distort;  // displacement (height units), noise frequency, noise strength, density loss
    float4 density;  // particle density, ground fade length, ground fade strength, shadow floor
    float4 revealC;  // reveal centre uv (xy), unused, ring life (s)
    float4 bursts[8];// click shockwaves: x, y (px), age (s), strength
};

fragment float4 compositeFrag(FullOut in [[stage_in]],
                              constant CompU& u [[buffer(0)]],
                              texture2d<float> scene [[texture(0)]],
                              texture2d<float> field [[texture(1)]]) {
    float2 frag = in.position.xy;
    float2 res = u.res.xy;
    float2 uv = frag / res;
    float aspect = res.x / res.y;
    float2 toUv = float2(1.0 / aspect, 1.0);       // height units → uv
    float ink = u.timing.w;

    float4 f = field.sample(linS, uv);
    float disturbed = smoothstep(0.02, 0.8, f.r);
    float2 dir = f.gb * 2.0 - 1.0;

    float life = u.revealC.w;
    for (int i = 0; i < 8; i++) {
        float4 b = u.bursts[i];
        if (b.w <= 0.0 || b.z >= life) continue;
        float2 d = (frag - b.xy) / res.y;
        float dist = length(d);
        float radius = 0.04 + b.z * 0.55;
        float width = 0.045 + b.z * 0.06;
        float x = (dist - radius) / width;
        // Snappy 40 ms attack, and the ring is fully gone before its slot is reused.
        float env = smoothstep(0.0, 0.04, b.z) * (1.0 - smoothstep(life * 0.6, life, b.z));
        float ring = exp(-x * x) * b.w * exp(-b.z * 1.7) * env;
        if (ring > 0.002) {
            disturbed = max(disturbed, ring);
            dir = mix(dir, d / max(dist, 1e-4), clamp(ring * 1.5, 0.0, 1.0));
        }
    }

    float reveal = u.timing.y;
    float ground = mix(1.0, smoothstep(0.0, u.density.y, 1.0 - uv.y), u.density.z);
    float2 cell = floor(frag / u.res.z);
    float2 cellUv = (cell + 0.5) * u.res.z / res;

    // Calm fast path: plain ordered dither.
    if (disturbed < 0.004 && reveal >= 1.0) {
        float4 sc = scene.sample(linS, cellUv);
        if (sc.a < 0.5) return float4(u.bg.rgb, 1.0);
        float v = mix(u.density.w, 1.0, mix(sc.r, 1.0 - sc.r, ink)) * (1.0 - sc.b);
        float on = step(bayer4(cell), v * ground);
        float3 col = mix(u.mid.rgb, u.hi.rgb, smoothstep(0.08, 0.5, v));
        return float4(mix(u.bg.rgb, col, on), 1.0);
    }

    // Layered turbulence that streams with the stroke.
    float2 np = float2(uv.x * aspect, uv.y) * u.distort.y;
    float t = u.timing.x * 0.4 * u.timing.z;
    float n1 = fbm(float2(np.x * 0.7 - t * 2.0 * dir.x, np.y * 1.8 - t * 2.0 * dir.y + t * 0.5));
    float n2 = fbm(float2(np.x * 1.3 + 31.0 + t, np.y * 2.6 - t));
    float2 turb = float2(n1, n2) - 0.5;

    // Intro: the bust condenses out of loose particles, face first.
    float rd = length((uv - u.revealC.xy) * float2(aspect, 1.0));
    float settle = clamp(reveal * 3.2 - rd * 1.1 - n2 * 0.5, 0.0, 1.0);
    float loose = 1.0 - smoothstep(0.35, 1.0, settle);
    float amount = max(disturbed, loose);

    // Structured layer: the engraving leans into the stroke.
    float2 smear = (dir * (0.025 + 0.03 * n1) + turb * u.distort.z * 0.6) * disturbed;
    float4 sS = scene.sample(linS, cellUv - smear * toUv);
    float vS = mix(u.density.w, 1.0, mix(sS.r, 1.0 - sS.r, ink)) * (1.0 - sS.b);
    float onS = step(bayer4(cell), vS * ground) * step(0.5, sS.a);

    // Particle layer: fine grid, each particle samples the bust from a displaced spot.
    // Every particle keeps one fixed identity (it used to hop to a new random one ~26×/s,
    // which read as TV static under fast clicks). Streaming now comes from a smooth drift
    // along the wake on each particle's own cycle, faded out before it wraps around.
    float2 pcell = floor(frag / u.res.w);
    float h1 = hash2(pcell, 1u);
    float h2 = hash2(pcell, 2u);
    float h3 = hash2(pcell, 3u);
    float h4 = hash2(pcell, 5u);
    float cyc = fract(u.timing.x * u.timing.z * (0.5 + 0.6 * h4) + h1 * 7.0);
    float flow = cyc * (0.03 + 0.06 * h4) * disturbed;
    float fade = mix(1.0, smoothstep(0.0, 0.12, cyc) * (1.0 - smoothstep(0.82, 1.0, cyc)), disturbed);

    float reach = h1 * h1;                       // most stay close, a few fly far
    float2 offset = (dir * (reach * u.distort.x + flow) + turb * 2.0 * u.distort.z) * disturbed;
    offset += float2((h1 - 0.5) * 0.20, (h2 - 0.5) * 0.08) * loose;
    float2 pUv = (pcell + 0.5) * u.res.w / res - offset * toUv;
    float4 sP = scene.sample(linS, pUv);
    float vP = mix(sP.r, 1.0 - sP.r, ink) * (1.0 - sP.b);
    float lumP = (vP * 0.85 + 0.15) * sP.a * ground * fade;
    float thin = 1.0 - u.distort.w * disturbed * disturbed;
    float dens = u.density.x * thin * (0.6 + 0.8 * n1) * mix(1.0, 0.75, loose);
    float onP = (lumP * dens > h2) ? 1.0 : 0.0;

    // Per-particle choice between the two regimes: a stippled edge, never a soft blend.
    float isP = (amount * 1.35 > h3) ? 1.0 : 0.0;
    float on = mix(onS, onP, isP);
    float v = mix(vS, vP, isP);
    on *= (smoothstep(0.0, 0.45, settle) > hash2(pcell, 4u)) ? 1.0 : 0.0;

    float3 col = mix(u.mid.rgb, u.hi.rgb, smoothstep(0.08, 0.5, v));
    return float4(mix(u.bg.rgb, col, on), 1.0);
}
"""#
}
