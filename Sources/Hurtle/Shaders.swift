/// Compiled at launch, so the build needs no Metal toolchain step.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Vertex { packed_float3 pos; packed_float4 color; packed_float2 edge; packed_float2 st; float mode; };
struct Uniforms {
    float4x4 viewProj; float4x4 invViewProj;
    float4 camera; float4 fog; float4 skyTop; float4 skyLow; float4 accent;
    float4 ball;      // u, s, height, radius
    float4 ballColor; // rgb, pattern
    float4 stripe;
    float time; float world; float beat; float hue;
};
struct V2F { float4 pos [[position]]; float4 color; float2 edge; float2 st; float mode; float dist; float3 wpos; };

static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1,0)), f.x), mix(hash(i + float2(0,1)), hash(i + float2(1,1)), f.x), f.y);
}
static float fbm(float2 p) { return noise(p) * 0.6 + noise(p * 2.3) * 0.28 + noise(p * 5.1) * 0.12; }
static float3 hueShift(float3 c, float a) {
    const float3 k = float3(0.57735);
    return c * cos(a) + cross(k, c) * sin(a) + k * dot(k, c) * (1.0 - cos(a));
}

vertex V2F vs(uint id [[vertex_id]], const device Vertex* v [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    Vertex in = v[id];
    V2F o;
    float3 p = float3(in.pos);
    o.pos = u.viewProj * float4(p, 1);
    o.color = float4(in.color);
    o.edge = float2(in.edge);
    o.st = float2(in.st);
    o.mode = in.mode;
    o.wpos = p;
    o.dist = distance(p, u.camera.xyz);
    return o;
}

// mode: 0 flat, 1 floor, 2 solid with lit edges, 3 glow sprite, 4 boost strip, 5 ball, 6 ribbon
fragment float4 fs(V2F in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    int mode = int(in.mode + 0.5);
    float4 c = in.color;
    int world = int(u.world + 0.5);
    float pulse = pow(1.0 - fract(u.beat), 3.0);
    float fog = saturate((in.dist - 45.0) / 135.0);
    fog = fog * fog * (3.0 - 2.0 * fog);

    if (mode == 3) {
        float a = saturate(1.0 - length(in.st));
        return float4(c.rgb, c.a * a * a * (1.0 - fog));
    }
    if (mode == 6) {
        float across = saturate(1.0 - abs(in.st.y));
        return float4(c.rgb * (1.0 + across), c.a * saturate(in.st.x) * across * across);
    }
    if (mode == 0) {
        return float4(mix(c.rgb, u.fog.rgb, fog), c.a);
    }
    float e = max(0.0, min(in.edge.x, in.edge.y));
    float w = max(fwidth(e), 1e-4);

    if (mode == 1 || mode == 4) {
        float2 cell = in.st / 2.0;
        float2 g = abs(fract(cell - 0.5) - 0.5) / max(fwidth(cell), float2(1e-4));
        float grid = (1.0 - saturate(min(g.x, g.y))) * (1.0 - smoothstep(20.0, 90.0, in.dist));
        float3 base = c.rgb * 0.09;
        if (world == 1) base += float3(0.08, 0.14, 0.2) * fbm(in.st * 0.55) + pow(noise(in.st * 3.0), 14.0) * 0.7;
        else if (world == 2) base += float3(0.9, 0.18, 0.0) * smoothstep(0.64, 0.92, fbm(in.st * 0.4 + u.time * 0.12));
        else if (world == 4) base += c.rgb * 0.3 * pow(noise(in.st * 0.9 + float2(sin(u.time + in.st.y * 0.3), u.time * 0.6)), 3.0);
        else if (world == 6) base = c.rgb * (0.08 + 0.1 * fbm(float2(in.st.x * 4.0, in.st.y * 0.7 + sin(in.st.x * 2.0))));
        else if (world == 7) base += float3(0.05, 0.3, 0.12) * smoothstep(0.55, 0.85, fbm(in.st * 0.5));
        else if (world == 11) base += float3(1.0, 0.35, 0.05) * pow(noise(in.st * 0.35 - float2(0, u.time * 2.0)), 6.0);
        // soft reflection of the sky towards the horizon
        base += u.skyLow.rgb * smoothstep(8.0, 70.0, in.dist) * 0.35;
        float3 col = base + c.rgb * grid * 0.26;
        // a wave of light that runs up the road on every beat
        float wave = exp(-abs(fract(in.st.y / 48.0 - u.beat / 4.0) - 0.5) * 22.0);
        col += c.rgb * wave * 0.16;
        float rim = (1.0 - smoothstep(0.09, 0.09 + w * 1.5, e)) * saturate(0.1 / w);
        float glow = exp(-e * 2.8) * 0.42;
        col += c.rgb * glow * (0.85 + 0.35 * pulse) + mix(c.rgb, float3(1), 0.3) * rim * (1.15 + 0.6 * pulse);
        if (mode == 4) {
            float chevron = step(0.55, fract((in.st.y - abs(in.st.x) * 0.8) * 0.4 - u.time * 3.0));
            col = mix(col, float3(0.1, 1.4, 1.1), 0.12 + 0.6 * chevron);
        }
        // the ball lights the road and casts a shadow that shrinks as it rises
        float2 d = in.st - u.ball.xy;
        float r2 = dot(d, d);
        col += u.ballColor.rgb * exp(-r2 * 0.22) * 0.22;
        float shadow = saturate(1.0 - u.ball.z / 7.0);
        col *= 1.0 - 0.72 * shadow * (1.0 - smoothstep(0.25, 0.85, length(d)));
        c.rgb = col;
    } else if (mode == 2) {
        float rim = (1.0 - smoothstep(0.07, 0.07 + w * 1.5, e)) * clamp(0.11 / w, 0.12, 1.0);
        float3 face = c.rgb * (0.1 + 0.5 * exp(-e * 3.2));
        face += c.rgb * 0.08 * step(0.5, fract((in.st.x + in.st.y) * 1.4 - u.time * 0.6));
        c.rgb = face + mix(c.rgb, float3(1), 0.28) * rim * (1.0 + 0.35 * pulse);
    } else if (mode == 5) {
        // the ball: edge = (diffuse, rim), st = (longitude, latitude)
        int pattern = int(u.ballColor.a + 0.5);
        float3 col = u.ballColor.rgb, alt = u.stripe.rgb;
        float m = 0.0;
        if (pattern == 0) m = step(0.5, fract(in.st.x * 3.0));
        else if (pattern == 1) m = step(0.72, fract(in.st.x * 6.0 + abs(in.st.y - 0.5) * 2.0));
        else if (pattern == 2) m = step(0.5, fract(in.st.x * 4.0)) != step(0.5, fract(in.st.y * 4.0)) ? 1.0 : 0.0;
        else if (pattern == 3) m = 1.0 - step(0.17, length(float2((fract(in.st.x * 2.0) - 0.5) * 1.6, in.st.y - 0.5)));
        else if (pattern == 5) m = smoothstep(0.48, 0.62, fbm(float2(in.st.x * 9.0, in.st.y * 6.0) + u.time * 0.2));
        else if (pattern == 6) m = smoothstep(0.55, 0.9, fbm(float2(in.st.x * 7.0 + u.time * 0.15, in.st.y * 5.0))) + step(0.93, hash(floor(in.st * float2(40, 22))));
        float3 body = mix(col, alt, saturate(m));
        float diffuse = saturate(in.edge.x);
        float lit = 0.25 + 0.85 * diffuse;
        float3 shaded = body * lit;
        if (pattern == 5 || pattern == 6) shaded += alt * saturate(m) * 0.8;
        if (pattern == 4) {
            // mirror-like: reflect the sky and the road colours
            float band = noise(float2(in.st.x * 5.0, in.edge.y * 3.0));
            shaded = body * (0.18 + mix(u.skyLow.rgb * 1.8, u.accent.rgb, smoothstep(0.35, 0.75, band)) * 0.7 + diffuse * 0.5);
        }
        shaded += pow(diffuse, 30.0) * 0.9;
        shaded += u.accent.rgb * pow(saturate(in.edge.y), 3.5) * 0.6;
        c.rgb = shaded;
    }
    if (u.hue != 0.0 && mode != 5) c.rgb = max(float3(0), hueShift(c.rgb, u.hue + in.dist * 0.018));
    c.rgb = clamp(mix(c.rgb, u.fog.rgb, fog), 0.0, 6.0);
    return c;
}

struct Sky { float4 pos [[position]]; float2 ndc; };
vertex Sky skyVS(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2) * 2.0 - 1.0;
    return { float4(p, 1, 1), p };
}

static float stars(float2 ang, float density, float t) {
    float2 g = ang * density;
    float h = hash(floor(g));
    if (h < 0.972) return 0.0;
    float2 f = fract(g) - 0.5;
    return saturate(1.0 - length(f) * 3.0) * (0.6 + 0.4 * sin(t * 2.0 + h * 90.0)) * 1.4;
}

fragment float4 skyFS(Sky in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    float4 far = u.invViewProj * float4(in.ndc, 1, 1);
    float3 d = normalize(far.xyz / far.w - u.camera.xyz);
    int world = int(u.world + 0.5);
    float t = u.time;
    float pulse = pow(1.0 - fract(u.beat), 2.0);
    float3 col = mix(u.skyLow.rgb, u.skyTop.rgb, saturate(d.y * 1.8 + 0.25));
    col = mix(col, u.fog.rgb, exp(-abs(d.y + 0.05) * 9.0));
    float2 ang = float2(atan2(d.x, -d.z), d.y);

    if (world == 0 || world == 3 || world == 10 || world == 9) col += stars(ang, 80.0, t) + stars(ang + 3.1, 150.0, t * 1.3) * 0.5;

    if (world == 0) {            // striped setting sun and a wire horizon
        float r = length(float2(ang.x, ang.y - 0.07));
        col += float3(1.0, 0.15, 0.55) * exp(-r * 6.0) * (0.5 + 0.15 * pulse);
        if (r < 0.22 && (ang.y > 0.07 || fract(ang.y * 38.0 - t * 0.2) > 0.35))
            col = mix(float3(0.95, 0.12, 0.5), float3(1.05, 0.68, 0.12), saturate((ang.y + 0.1) * 3.0));
        float ridge = -0.06 + 0.09 * abs(noise(float2(ang.x * 7.0, 2.0)) - 0.5);
        if (ang.y < ridge) col = float3(0.05, 0.0, 0.12) + float3(0.6, 0.1, 0.9) * exp(-(ridge - ang.y) * 140.0);
    } else if (world == 1) {     // aurora curtains
        for (int i = 0; i < 2; i++) {
            float fi = float(i);
            float a = fbm(float2(ang.x * 2.5 + t * 0.1 + fi * 5.0, t * 0.04)) * 0.4;
            float band = exp(-abs(d.y - 0.1 - a - fi * 0.12) * 11.0);
            float rays = 0.4 + 0.6 * noise(float2(ang.x * 30.0 + fi * 9.0, t * 0.5));
            col += mix(float3(0.1, 1.0, 0.55), float3(0.45, 0.3, 1.0), fi) * band * rays * 0.7;
        }
        col += stars(ang, 110.0, t) * saturate(d.y * 4.0) * 0.6;
    } else if (world == 2) {     // furnace glow, smoke and sparks
        float s = fbm(float2(ang.x * 4.0, d.y * 6.0 - t * 0.45));
        col += float3(1.1, 0.3, 0.02) * exp(-abs(d.y + 0.15) * 6.0) * (0.3 + s);
        col *= 0.65 + 0.7 * fbm(float2(ang.x * 2.0 - t * 0.08, d.y * 4.0 - t * 0.2));
        col += float3(1.6, 0.6, 0.1) * stars(ang * float2(1, 1) - float2(0, t * 0.08), 60.0, t * 3.0) * saturate(0.5 - d.y);
    } else if (world == 3) {     // planet with a ring
        float2 q = float2(ang.x + 0.5, ang.y - 0.22);
        float r = length(q);
        if (r < 0.3) col = mix(float3(0.05, 0.15, 0.5), float3(0.2, 0.7, 0.5), smoothstep(0.45, 0.6, fbm(q * 9.0 + t * 0.02))) * saturate(0.55 - q.x * 2.8 + q.y);
        col += float3(0.3, 0.6, 1.2) * exp(-abs(r - 0.3) * 34.0) * 0.6;
        float ring = length(float2(q.x, (q.y + q.x * 0.35) * 4.2));
        if (ring > 0.4 && ring < 0.56 && !(r < 0.3 && q.y > -q.x * 0.35)) col += float3(0.5, 0.42, 0.35) * (0.4 + 0.6 * noise(float2(ring * 90.0, 0.0)));
    } else if (world == 4) {     // light shafts and caustics
        float ray = noise(float2(ang.x * 9.0 + sin(t * 0.3), t * 0.2)) * noise(float2(ang.x * 23.0 - t * 0.15, 1.0));
        col += float3(0.08, 0.75, 0.85) * ray * saturate(d.y * 3.0 + 0.3);
        col += float3(0.05, 0.3, 0.35) * pow(noise(ang * 14.0 + float2(t * 0.4, t * 0.25)), 4.0) * saturate(d.y * 4.0);
    } else if (world == 5) {     // rolling storm clouds
        float n = fbm(ang * float2(4.0, 12.0) + float2(t * 0.3, 0));
        float n2 = fbm(ang * float2(9.0, 24.0) + float2(t * 0.7, 3));
        col = mix(col, float3(0.26, 0.3, 0.44), smoothstep(0.42, 0.75, n));
        col = mix(col, float3(0.04, 0.05, 0.1), smoothstep(0.55, 0.8, n2) * 0.7);
    } else if (world == 6) {     // vast low sun over dunes
        float r = length(float2(ang.x - 0.3, ang.y - 0.08));
        col += float3(0.8, 0.45, 0.16) * smoothstep(0.17, 0.165, r) + float3(1.0, 0.5, 0.2) * exp(-r * 5.0) * 0.55;
        for (int i = 0; i < 2; i++) {
            float fi = float(i);
            float ridge = -0.02 - fi * 0.08 + 0.09 * noise(float2(ang.x * (3.0 + fi * 2.0) + fi * 7.0, 3.0));
            if (d.y < ridge) col = mix(float3(0.42, 0.18, 0.12), float3(0.18, 0.07, 0.07), fi) + float3(0.8, 0.4, 0.15) * exp(-(ridge - d.y) * 90.0) * 0.3;
        }
    } else if (world == 7) {     // canopy and fireflies
        float canopy = fbm(float2(ang.x * 7.0, d.y * 9.0)) + d.y * 1.2;
        col = mix(col, float3(0.0, 0.04, 0.03), smoothstep(0.75, 0.82, canopy));
        col += float3(0.1, 0.8, 0.5) * exp(-abs(d.y - 0.02) * 8.0) * fbm(float2(ang.x * 3.0 + t * 0.05, t * 0.1)) * 0.5;
        col += float3(1.2, 1.5, 0.4) * stars(ang + float2(sin(t * 0.3) * 0.02, t * 0.006), 45.0, t * 2.0);
    } else if (world == 8) {     // giant gears
        for (int i = 0; i < 4; i++) {
            float2 q = ang - float2(float(i) * 0.62 - 0.95, 0.12 + 0.1 * float(i % 2));
            float a = atan2(q.y, q.x) + t * (i % 2 == 1 ? -0.25 : 0.18);
            float rad = 0.19 + 0.022 * smoothstep(-0.2, 0.2, sin(a * 14.0));
            float r = length(q);
            float inside = smoothstep(rad, rad - 0.004, r) * smoothstep(0.05, 0.054, r);
            float spokes = r < 0.13 && r > 0.07 ? step(0.0, sin(a * 5.0)) : 1.0;
            col = mix(col, float3(0.5, 0.34, 0.12) * (0.6 + r * 2.0), inside * spokes * 0.45);
        }
    } else if (world == 9) {     // kaleidoscope
        float a = abs(fract(atan2(d.y, d.x) * 0.955 + t * 0.03) - 0.5);
        float r = acos(saturate(-d.z));
        col += hueShift(float3(0.42, 0.06, 0.25), t * 0.4 + r * 6.0) * step(0.5, fract(r * 7.0 - t * 0.5 + a * 2.0)) * (0.75 + 0.25 * pulse);
    } else if (world == 10) {    // slow rings into nothing
        float r = acos(saturate(-d.z));
        col += float3(0.2) * smoothstep(0.95, 1.0, sin(r * 40.0 - t * 1.5)) * (0.6 + pulse);
    } else {                     // supernova
        float2 q = float2(ang.x, ang.y - 0.1);
        float r = length(q), a = atan2(q.y, q.x);
        float corona = fbm(float2(a * 5.0, r * 8.0 - t * 0.9));
        col += float3(1.3, 0.9, 0.5) * smoothstep(0.11, 0.09, r);
        col += float3(1.4, 0.45, 0.1) * exp(-r * 5.5) * (0.5 + corona) * (1.0 + 0.25 * pulse);
        col += float3(0.6, 0.15, 0.5) * pow(noise(float2(a * 17.0, 0.5 + t * 0.15)), 4.0) * exp(-r * 1.8);
        col += stars(ang, 90.0, t) * 0.8;
    }
    return float4(col, 1);
}

struct Post { float4 pos [[position]]; float2 uv; };
vertex Post postVS(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    return { float4(p * 2.0 - 1.0, 0, 1), float2(p.x, 1.0 - p.y) };
}
constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

// Shrink for bloom; `threshold` > 0 on the first step keeps only what glows.
fragment float4 downFS(Post in [[stage_in]], texture2d<float> src [[texture(0)]], constant float& threshold [[buffer(0)]]) {
    float2 px = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = (src.sample(linearClamp, in.uv + px * float2(-1, -1)).rgb + src.sample(linearClamp, in.uv + px * float2(1, -1)).rgb
              + src.sample(linearClamp, in.uv + px * float2(-1, 1)).rgb + src.sample(linearClamp, in.uv + px * float2(1, 1)).rgb) * 0.25;
    if (threshold > 0.0) {
        float l = max(c.r, max(c.g, c.b));
        c *= smoothstep(threshold, threshold + 0.6, l);
    }
    return float4(c, 1);
}
// Grow back, adding each level onto the one above.
fragment float4 upFS(Post in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    float2 px = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = src.sample(linearClamp, in.uv).rgb * 4.0;
    c += (src.sample(linearClamp, in.uv + float2(px.x, 0)).rgb + src.sample(linearClamp, in.uv - float2(px.x, 0)).rgb
        + src.sample(linearClamp, in.uv + float2(0, px.y)).rgb + src.sample(linearClamp, in.uv - float2(0, px.y)).rgb) * 2.0;
    c += src.sample(linearClamp, in.uv + px).rgb + src.sample(linearClamp, in.uv - px).rgb
       + src.sample(linearClamp, in.uv + float2(px.x, -px.y)).rgb + src.sample(linearClamp, in.uv + float2(-px.x, px.y)).rgb;
    return float4(c / 16.0, 1);
}

struct Grade { float bloom; float chroma; float speed; float flash; float time; float desaturate; float slow; float aspect; float4 tint; };

fragment float4 compositeFS(Post in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> bloom [[texture(1)]], constant Grade& g [[buffer(0)]]) {
    float2 q = in.uv - 0.5;
    float r2 = dot(q, q);
    float3 c;
    if (g.chroma > 0.001) {
        float2 off = q * g.chroma * r2 * 0.09;
        c = float3(scene.sample(linearClamp, in.uv + off).r, scene.sample(linearClamp, in.uv).g, scene.sample(linearClamp, in.uv - off).b);
    } else {
        c = scene.sample(linearClamp, in.uv).rgb;
    }
    if (g.bloom > 0.0) c += bloom.sample(linearClamp, in.uv).rgb * g.bloom;
    if (g.speed > 0.001) {
        float a = atan2(q.y, q.x * g.aspect);
        float cell = floor(a * 36.0);
        float line = step(0.86, hash(float2(cell, floor(g.time * 14.0))));
        float thin = 1.0 - abs(fract(a * 36.0) - 0.5) * 2.0;
        c += float3(0.8, 0.9, 1.0) * line * thin * smoothstep(0.12, 0.45, r2) * g.speed * 0.35;
    }
    // filmic shoulder: keeps colours rich while letting bright things glow
    float3 x = c * 0.95;
    c = mix(x, (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.62);
    c = mix(c, float3(dot(c, float3(0.299, 0.587, 0.114))), g.desaturate);
    c = mix(c, c * float3(0.75, 0.95, 1.2) + float3(0.0, 0.015, 0.05), g.slow);
    c *= 1.0 - r2 * 0.62;
    c += g.tint.rgb * g.tint.a * smoothstep(0.08, 0.5, r2);
    c += g.flash;
    c += (hash(in.uv * 913.0 + fract(g.time)) - 0.5) / 160.0;
    return float4(c, 1);
}
"""
