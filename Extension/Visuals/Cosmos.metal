// Vektur Interstellar - "cosmos" display.
// Pass 1  scene      : nebula clouds (domain-warped fbm), flying star field, central star, orbiting planets
//                      (one per segment) and the engine's live particles drawn as comets.     -> HDR texture
// Pass 2  feedback   : previous frame zoomed / rotated / hue-drifted / softened and max-blended with the scene
//                      -> psychedelic "flying" trails at high DECAY / SPACE / SHIMMER / INFINITE.
// Pass 3  bright     : soft-knee bright pass at half resolution.
// Pass 4  blur x/y   : separable gaussian (run twice with growing radius) -> bloom.
// Pass 5  composite  : chromatic aberration, bloom, dreamy soft focus, hue rotation, ACES tone map, vignette, grain.
//
// Uniforms are a flat float4 array; the indices below must match CosmosRenderer.swift.
#include <metal_stdlib>
using namespace metal;

// ---- uniform layout
#define U_RES      0   // w, h, time, aspect
#define U_A        1   // density, starTravel, evolve, bloom
#define U_B        2   // trip, chromatic, hueAngle, feedback
#define U_C        3   // outLevel, inLevel, character, nebulaTime
#define U_D        4   // segPhase, segIndex, hasKey, sunY
#define U_E        5   // body, resonance, size, shimmer
#define U_F        6   // width, stretchN, freeze, calm
#define U_G        7   // planetCount, particleCount, dreamy, zoom
#define U_PLANET   8   // 8 x (x, y, radius, glow)
#define U_PCOLOR  16   // 8 x (r, g, b, ring)
#define U_PART    24   // 36 x (x, y, size, tail)
#define U_QCOLOR  60   // 36 x (r, g, b, alpha)
#define U_NEB     96   // 3 x nebula palette colours
#define U_COUNT   99

struct VOut {
    float4 pos [[position]];
    float2 uv;
};

vertex VOut cosmosVertex(uint vid [[vertex_id]]) {
    // one oversized triangle covering the screen
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

// ---- helpers
static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float a = hash21(i), b = hash21(i + float2(1, 0)), c = hash21(i + float2(0, 1)), d = hash21(i + float2(1, 1));
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float fbm(float2 p) {
    float v = 0.0, a = 0.5;
    const float2x2 m = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6));
    for (int i = 0; i < 5; i++) { v += a * vnoise(p); p = m * p; a *= 0.5; }
    return v;
}

static float3 hueRotate(float3 c, float a) {
    const float3 k = float3(0.57735027);
    float ca = cos(a);
    return c * ca + cross(k, c) * sin(a) + k * dot(k, c) * (1.0 - ca);
}

static float2 rot2(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

// ---- pass 1: scene
fragment float4 cosmosScene(VOut in [[stage_in]], constant float4 *U [[buffer(0)]]) {
    const float t = U[U_RES].z;
    const float aspect = U[U_RES].w;
    float2 p = (in.uv - 0.5) * float2(aspect, 1.0);
    p.y = -p.y;                                    // y up

    const float density = U[U_A].x, travel = U[U_A].y, evolve = U[U_A].z;
    const float outL = U[U_C].x, nebT = U[U_C].w;
    const float sunY = U[U_D].w;
    const float body = U[U_E].x, shimmer = U[U_E].w;
    const float zoom = U[U_G].w;
    const float3 c1 = U[U_NEB].rgb, c2 = U[U_NEB + 1].rgb, c3 = U[U_NEB + 2].rgb;
    const float2 sun = float2(0.0, sunY);

    // deep space
    float3 col = mix(float3(0.004, 0.005, 0.016), c1 * 0.07, smoothstep(1.3, 0.0, length(p - sun)));

    // nebula clouds: slowly swirling, drawn toward the viewer as we "fly"
    float2 q = rot2(p - sun, nebT * 0.015) * (1.35 - 0.2 * zoom) + sun;
    float2 w = float2(fbm(q * 1.3 + float2(nebT * 0.030, 0.0)), fbm(q * 1.3 - float2(0.0, nebT * 0.025) + 5.2));
    float n = fbm(q * 2.0 + w * (1.5 + evolve * 1.5) + float2(nebT * 0.010, 0.0));
    float n2 = fbm(q * 3.4 - w * 1.2 + 9.1);
    float cloud = smoothstep(0.32, 0.95, n) * (0.35 + body * 0.65);
    float3 neb = mix(c1, c2, smoothstep(0.30, 0.80, n2));
    neb = mix(neb, c3, smoothstep(0.55, 1.0, n * n2 * 1.9));
    col += neb * cloud * (0.55 + 0.9 * outL);
    col *= 1.0 - smoothstep(0.55, 0.85, fbm(q * 4.0 + 13.0)) * 0.35;    // dust lanes

    // flying star field: 4 depth layers that zoom out from the sun
    for (int i = 0; i < 4; i++) {
        float z = fract(float(i) * 0.25 + travel * 0.12);
        float scale = mix(16.0, 0.7, z);
        float fade = smoothstep(0.0, 0.25, z) * smoothstep(1.0, 0.82, z);
        float2 g = (p - sun) * scale + float2(float(i) * 37.1, float(i) * 91.7);
        float2 id = floor(g);
        float2 f = fract(g) - 0.5;
        float h = hash21(id);
        if (h > 1.0 - (0.22 + density * 0.6)) {
            float2 off = (float2(hash21(id + 3.1), hash21(id + 7.7)) - 0.5) * 0.7;
            float ds = length(f - off) / scale;                  // distance in screen units
            float rc = 0.0012 + 0.0035 * z * z;                  // stars grow as they fly past
            float tw = 0.65 + 0.35 * sin(t * (2.0 + h * 5.0) + h * 40.0);
            float star = smoothstep(rc, rc * 0.15, ds) + 0.000012 / (ds * ds + 0.00002) * 0.12;
            float3 sc = mix(float3(0.70, 0.82, 1.0), float3(1.0, 0.86, 0.70), hash21(id + 1.3));
            col += sc * star * tw * fade * (0.45 + h) * (1.0 + shimmer * 0.6);
        }
    }

    // central star - breathes with the output level
    float rs = length(p - sun);
    col += c3 * (0.006 + outL * 0.025 + shimmer * 0.006) / (rs * rs + 0.002) * 0.08;

    // orbit guides
    const int pc = int(U[U_G].x);
    for (int i = 0; i < 8; i++) {
        if (i >= pc) break;
        float4 P = U[U_PLANET + i];
        float orbitR = length((P.xy - sun) * float2(1.0, 1.0 / 0.32));
        float e = length((p - sun) * float2(1.0, 1.0 / 0.32));
        col += float3(0.25, 0.35, 0.55) * 0.05 * smoothstep(0.006, 0.0, abs(e - orbitR)) * (1.0 - U[U_B].x * 0.7);
    }

    // planets (sorted back to front on the CPU)
    for (int i = 0; i < 8; i++) {
        if (i >= pc) break;
        float4 P = U[U_PLANET + i];
        float4 C = U[U_PCOLOR + i];
        float2 d = p - P.xy;
        float rad = P.z;
        float dl = length(d);
        // ring (back half), behind the planet
        float2 rd = rot2(d, -0.35); rd.y *= 3.4;
        float rr = length(rd) / rad;
        float ringMask = smoothstep(1.35, 1.45, rr) * smoothstep(2.25, 2.05, rr) * (0.55 + 0.45 * sin(rr * 38.0));
        float3 ringCol = C.rgb * 1.3 * ringMask * C.w;
        if (rd.y > 0.0) col += ringCol * 0.7;
        // body
        if (dl < rad) {
            float2 nxy = d / rad;
            float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
            float3 nrm = float3(nxy, nz);
            float3 L = normalize(float3(sun - P.xy, 0.55));
            float diff = max(0.0, dot(nrm, L));
            float bands = fbm(float2(nxy.y * 5.0 + float(i) * 3.7, nxy.x * 1.4 + t * 0.04));
            float3 surf = C.rgb * (0.5 + 0.7 * bands);
            float3 pcol = surf * (0.06 + 1.15 * diff);
            pcol += C.rgb * pow(1.0 - nz, 3.0) * (0.6 + P.w);              // atmosphere rim
            float a = smoothstep(1.0, 0.96, dl / rad);
            col = mix(col, pcol, a);
        }
        // ring front half over the planet
        if (rd.y <= 0.0) col += ringCol;
        // halo: the planet of the playing segment glows
        col += C.rgb * P.w * 0.012 / (abs(dl - rad) + 0.012) * smoothstep(rad * 3.5, rad, dl);
    }

    // particles = the engine's live grains, as comets flying outwards
    const int qc = int(U[U_G].y);
    for (int i = 0; i < 36; i++) {
        if (i >= qc) break;
        float4 Q = U[U_PART + i];
        if (Q.z <= 0.0) continue;
        float4 K = U[U_QCOLOR + i];
        float2 d = p - Q.xy;
        float2 dir = normalize(Q.xy - sun + float2(1e-4, 0.0));
        float along = dot(d, dir), across = dot(d, float2(-dir.y, dir.x));
        float a2 = along < 0.0 ? along / (1.0 + Q.w * 30.0) : along;     // tail points back to the sun
        float dd = a2 * a2 + across * across;
        col += K.rgb * Q.z * (0.00002 / (dd + 0.00003) + 0.45 * exp(-dd * 14000.0)) * K.a;
    }

    return float4(col, 1.0);
}

// ---- pass 2: feedback (trails)
fragment float4 cosmosFeedback(VOut in [[stage_in]],
                               texture2d<float> scene [[texture(0)]],
                               texture2d<float> prev [[texture(1)]],
                               sampler s [[sampler(0)]],
                               constant float4 *U [[buffer(0)]]) {
    const float trip = U[U_B].x, feedback = U[U_B].w;
    const float evolve = U[U_A].z, calm = U[U_F].w;
    const float dreamy = U[U_G].z, zoom = U[U_G].w;
    const float2 centre = float2(0.5, 0.5 - U[U_D].w);      // sun position in uv

    float2 c = in.uv - centre;
    float k = 1.0 - (0.004 + 0.018 * zoom) * (0.3 + feedback);  // zoom in = flying forward
    float2 pc = rot2(c, 0.0025 * (0.3 + evolve) * trip) * k + centre;

    float2 px = (1.0 + 3.0 * dreamy) / float2(prev.get_width(), prev.get_height());
    float3 pv = 0.5 * prev.sample(s, pc).rgb
              + 0.125 * (prev.sample(s, pc + float2(px.x, 0)).rgb + prev.sample(s, pc - float2(px.x, 0)).rgb
                       + prev.sample(s, pc + float2(0, px.y)).rgb + prev.sample(s, pc - float2(0, px.y)).rgb);
    pv = hueRotate(pv, 0.035 * trip * (1.0 - 0.85 * calm));

    float3 cur = scene.sample(s, in.uv).rgb;
    float3 o = max(cur, pv * feedback);
    return float4(min(o, float3(48.0)), 1.0);
}

// ---- pass 3: bright pass
fragment float4 cosmosBright(VOut in [[stage_in]],
                             texture2d<float> src [[texture(0)]],
                             sampler s [[sampler(0)]],
                             constant float4 *U [[buffer(0)]]) {
    float3 c = src.sample(s, in.uv).rgb;
    float l = dot(c, float3(0.2126, 0.7152, 0.0722));
    float thr = mix(0.95, 0.22, U[U_A].w);
    float wgt = smoothstep(thr * 0.6, thr * 1.6, l);
    return float4(c * wgt, 1.0);
}

// ---- pass 4: separable blur. dir = (x step, y step, radius scale, unused)
fragment float4 cosmosBlur(VOut in [[stage_in]],
                           texture2d<float> src [[texture(0)]],
                           sampler s [[sampler(0)]],
                           constant float4 &dir [[buffer(0)]]) {
    float2 texel = dir.xy / float2(src.get_width(), src.get_height()) * dir.z;
    float wts[5] = {0.227027, 0.1945946, 0.1216216, 0.054054, 0.016216};
    float3 acc = src.sample(s, in.uv).rgb * wts[0];
    for (int i = 1; i < 5; i++) {
        float2 o = texel * float(i);
        acc += (src.sample(s, in.uv + o).rgb + src.sample(s, in.uv - o).rgb) * wts[i];
    }
    return float4(acc, 1.0);
}

// ---- pass 5: composite to screen (drawable is sRGB, so we output linear)
fragment float4 cosmosComposite(VOut in [[stage_in]],
                                texture2d<float> scene [[texture(0)]],
                                texture2d<float> bloom [[texture(1)]],
                                sampler s [[sampler(0)]],
                                constant float4 *U [[buffer(0)]]) {
    const float2 uv = in.uv;
    const float2 c = uv - 0.5;
    const float trip = U[U_B].x, ca = U[U_B].y, hue = U[U_B].z;
    const float bloomAmt = U[U_A].w, dreamy = U[U_G].z;

    float r2 = dot(c, c);
    float2 off = c * ca * (0.5 + r2 * 2.5) * 0.03;
    float3 col = float3(scene.sample(s, uv + off).r, scene.sample(s, uv).g, scene.sample(s, uv - off).b);
    float3 bl = float3(bloom.sample(s, uv + off * 1.6).r, bloom.sample(s, uv).g, bloom.sample(s, uv - off * 1.6).b);

    col += bl * (0.35 + 1.7 * bloomAmt);
    col = mix(col, col * 0.55 + bl * 1.5, saturate(dreamy * 0.65));   // soft-focus dream glow
    col = hueRotate(col, hue);
    float l = dot(col, float3(0.2126, 0.7152, 0.0722));
    col = max(float3(0.0), mix(float3(l), col, 1.0 + trip * 0.45));    // more saturated when tripping

    col = (col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14);   // ACES fit
    col *= 1.0 - smoothstep(0.18, 0.75, r2) * 0.55;                        // vignette
    float g = fract(sin(dot(uv * U[U_RES].xy + U[U_RES].z, float2(12.9898, 78.233))) * 43758.5453);
    col += (g - 0.5) * 0.01;
    return float4(saturate(col), 1.0);
}
