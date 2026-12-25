/// Compiled at launch, so the build needs no Metal toolchain step.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Vertex { packed_float3 pos; packed_float4 color; packed_float2 edge; packed_float2 st; float mode; };
struct Uniforms {
    float4x4 viewProj; float4x4 invViewProj;
    float4 camera; float4 fog; float4 skyTop; float4 skyLow; float4 accent;
    float time; float world; float flash; float fade;
};
struct V2F { float4 pos [[position]]; float4 color; float2 edge; float2 st; float mode; float dist; };

static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1,0)), f.x), mix(hash(i + float2(0,1)), hash(i + float2(1,1)), f.x), f.y);
}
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
    o.dist = distance(p, u.camera.xyz);
    return o;
}

// mode: 0 flat, 1 floor, 2 solid with lit edges, 3 glow sprite, 4 boost strip, 5 ball
fragment float4 fs(V2F in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    int mode = int(in.mode + 0.5);
    float4 c = in.color;
    if (mode == 3) {
        float d = length(in.st);
        float a = saturate(1.0 - d);
        return float4(c.rgb, c.a * a * a);
    }
    float e = min(in.edge.x, in.edge.y);
    float w = fwidth(e);
    if (mode == 1 || mode == 4) {
        float2 g = abs(fract(in.st / 2.0 - 0.5) - 0.5) / max(fwidth(in.st / 2.0), float2(1e-4));
        float grid = 1.0 - saturate(min(g.x, g.y));
        float3 base = c.rgb * 0.16;
        int world = int(u.world + 0.5);
        if (world == 1) base += float3(0.10, 0.16, 0.22) * noise(in.st * 0.7);
        if (world == 2) base += float3(0.5, 0.12, 0.0) * smoothstep(0.62, 0.9, noise(in.st * 0.45 + u.time * 0.15));
        if (world == 4) base += c.rgb * 0.25 * pow(noise(in.st * 0.9 + float2(u.time, u.time * 0.6)), 3.0);
        if (world == 6) base = c.rgb * (0.14 + 0.08 * noise(float2(in.st.x * 6.0, in.st.y * 0.8)));
        float3 col = base + c.rgb * grid * 0.22;
        float rim = 1.0 - smoothstep(0.10, 0.10 + w * 1.5, e);
        float glow = exp(-e * 2.6) * 0.55;
        col += c.rgb * glow + mix(c.rgb, float3(1), 0.45) * rim;
        if (mode == 4) {
            float chevron = step(0.5, fract((in.st.y - abs(in.st.x) * 0.8) * 0.45 - u.time * 3.0));
            col = mix(col, float3(0.1, 1.0, 0.85), 0.25 + 0.55 * chevron);
        }
        c.rgb = col;
    } else if (mode == 2) {
        float rim = 1.0 - smoothstep(0.08, 0.08 + w * 1.5, e);
        c.rgb = c.rgb * (0.22 + 0.4 * exp(-e * 3.0)) + mix(c.rgb, float3(1), 0.3) * rim;
    } else if (mode == 5) {
        float band = step(0.5, fract(in.st.x * 3.0)) ;
        float light = 0.35 + 0.75 * saturate(in.edge.x);
        c.rgb = mix(c.rgb, float3(0.12, 0.05, 0.02), band * 0.75) * light + pow(saturate(in.edge.x), 12.0) * 0.6;
    }
    if (int(u.world + 0.5) == 8) c.rgb = hueShift(c.rgb, u.time * 0.5 + in.dist * 0.02);
    float fog = saturate((in.dist - 35.0) / 135.0);
    c.rgb = mix(c.rgb, u.fog.rgb, fog * fog * (3.0 - 2.0 * fog));
    c.rgb += u.flash * 0.6;
    return c;
}

struct Sky { float4 pos [[position]]; float2 ndc; };
vertex Sky skyVS(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2) * 2.0 - 1.0;
    return { float4(p, 1, 1), p };
}

fragment float4 skyFS(Sky in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    float4 far = u.invViewProj * float4(in.ndc, 1, 1);
    float3 d = normalize(far.xyz / far.w - u.camera.xyz);
    int world = int(u.world + 0.5);
    float t = u.time;
    float3 col = mix(u.skyLow.rgb, u.skyTop.rgb, saturate(d.y * 1.8 + 0.25));
    col = mix(col, u.fog.rgb, exp(-abs(d.y + 0.05) * 9.0));
    float2 ang = float2(atan2(d.x, -d.z), d.y);

    // stars
    if (world == 0 || world == 3 || world == 9 || world == 8) {
        float2 g = ang * 90.0;
        float h = hash(floor(g));
        if (h > 0.975) col += (1.0 - saturate(length(fract(g) - 0.5) * 3.0)) * (0.5 + 0.5 * sin(t * 2.0 + h * 90.0));
    }
    if (world == 0) {            // striped setting sun
        float r = length(float2(ang.x, ang.y - 0.07));
        if (r < 0.22 && (ang.y > 0.07 || fract(ang.y * 38.0) > 0.35))
            col = mix(float3(1.0, 0.2, 0.6), float3(1.0, 0.8, 0.2), saturate((ang.y + 0.1) * 3.0));
    } else if (world == 1) {     // aurora
        float a = noise(float2(ang.x * 3.0 + t * 0.12, t * 0.05)) * 0.35;
        float band = exp(-abs(d.y - 0.18 - a) * 14.0);
        col += float3(0.1, 0.9, 0.6) * band * (0.5 + 0.5 * noise(float2(ang.x * 25.0, t * 0.4)));
    } else if (world == 2) {     // furnace glow and smoke
        float s = noise(float2(ang.x * 4.0, d.y * 6.0 - t * 0.5));
        col += float3(0.9, 0.25, 0.02) * exp(-abs(d.y + 0.15) * 6.0) * (0.5 + s);
    } else if (world == 3) {     // planet
        float2 q = float2(ang.x + 0.5, ang.y - 0.22);
        float r = length(q);
        if (r < 0.3) col = float3(0.15, 0.35, 0.8) * (0.3 + noise(q * 14.0 + t * 0.03)) * saturate(0.6 - q.x * 2.5 + q.y);
        col += float3(0.3, 0.6, 1.0) * exp(-abs(r - 0.3) * 40.0) * 0.5;
    } else if (world == 4) {     // light shafts
        float ray = noise(float2(ang.x * 9.0 + sin(t * 0.3), t * 0.2));
        col += float3(0.05, 0.35, 0.4) * ray * saturate(d.y * 3.0 + 0.2);
    } else if (world == 5) {     // storm clouds
        float n = noise(ang * float2(4.0, 12.0) + float2(t * 0.35, 0)) * 0.65 + noise(ang * float2(11.0, 30.0) + float2(t * 0.6, 0)) * 0.35;
        col = mix(col, float3(0.3, 0.33, 0.45), smoothstep(0.45, 0.8, n));
    } else if (world == 6) {     // huge low sun and dunes
        float r = length(float2(ang.x - 0.3, ang.y - 0.08));
        col += float3(1.0, 0.6, 0.25) * (smoothstep(0.17, 0.16, r) + exp(-r * 5.0) * 0.4);
        if (d.y < 0.03 + 0.06 * noise(float2(ang.x * 5.0, 3.0)) - 0.07) col = float3(0.24, 0.11, 0.07);
    } else if (world == 7) {     // giant gear silhouettes
        for (int i = 0; i < 3; i++) {
            float2 q = ang - float2(float(i) * 0.75 - 0.8, 0.12 + 0.08 * float(i % 2));
            float a = atan2(q.y, q.x) + t * (i == 1 ? -0.25 : 0.18);
            float rad = 0.2 + 0.02 * step(0.5, fract(a * 2.228));
            float r = length(q);
            if (r < rad && r > 0.06) col = mix(col, float3(0.55, 0.38, 0.14), 0.35);
        }
    } else if (world == 8) {     // kaleidoscope
        float a = abs(fract(atan2(d.y, d.x) * 0.955 + t * 0.03) - 0.5);
        float r = acos(saturate(-d.z));
        col += hueShift(float3(0.35, 0.05, 0.2), t * 0.4 + r * 6.0) * step(0.5, fract(r * 7.0 - t * 0.5 + a * 2.0));
    } else if (world == 9) {     // slow rings into nothing
        float r = acos(saturate(-d.z));
        col += float3(0.12) * smoothstep(0.93, 1.0, sin(r * 40.0 - t * 1.5));
    }
    col += u.flash * 0.6;
    return float4(col, 1);
}
"""
