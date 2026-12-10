#include <metal_stdlib>
#include "DisplayTransfer.h"
using namespace metal;

struct Uniforms {
    float ox, oy;      // top-left corner of the grid, pixels
    float cw, ch;      // cell size, pixels
    float gw, gh;      // grid size, cells
    float rw, rh;      // target size, pixels
    float4 gradientTop, gradientBottom, surfaceBacking;
    float4 hdrParams;  // x = HDR gain, y = reserved display headroom (unused), z = raster highlight gain, w reserved
};

// sRGB OETF without the SDR clamp: monotonic for all positive linear values, so
// it maps extended-range linear light above reference white while keeping the
// standard transfer at and below 1.0. Linear-light scenes only.
static float3 encodeExtendedSRGB(float3 color) {
    return select(1.055f * pow(color, float3(1.0f / 2.4f)) - 0.055f, 12.92f * color, color <= 0.0031308f);
}

struct VOut { float4 pos [[position]]; };

vertex VOut ascii_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

static float3 decodeSRGB(float3 color) {
    return select(pow((color + 0.055f) / 1.055f, float3(2.4f)), color / 12.92f, color <= 0.04045f);
}

template <bool scalar>
static float4 composite(VOut in, constant Uniforms &u,
                        texture2d<float> cells, texture2d<float> atlas, texture2d<float> glow,
                        texture2d<uint, access::read> coverage) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float2 frag = in.pos.xy;
    float2 uv = frag / float2(u.rw, u.rh);

    float2 px = frag - float2(u.ox, u.oy);
    float2 cf = px / float2(u.cw, u.ch);
    float3 halo = glow.sample(lin, cf / float2(u.gw, u.gh)).rgb;
    int2 ci = int2(floor(cf));
    bool inGrid = all(ci >= int2(0)) && all(ci < int2(u.gw, u.gh));
    bool covered = inGrid && !is_null_texture(coverage) && coverage.read(uint2(ci)).r != 0;

    // Continuous atmospheric / deep-water backdrop gradient with subtle vignette.
    float3 col = mix(u.gradientTop.rgb, u.gradientBottom.rgb, smoothstep(0.0, 0.9, uv.y));
    float2 v = uv - float2(0.5, 0.42);
    col *= 1.0 - 0.55 * dot(v, v);
    uint presentationFlags = uint(u.gradientBottom.w);
    bool linearLight = (presentationFlags & 1u) != 0;
    bool additiveUncovered = (presentationFlags & 2u) != 0 && !is_null_texture(coverage) && !covered;
    bool hdrOutput = (presentationFlags & 4u) != 0;
    // Raster scales only the extension above SDR white. Trace resolve has
    // already applied its gain, so its raster gain is one.
    if (hdrOutput && u.hdrParams.z != 1.0f)
        halo = min(halo, 1.0f) + u.hdrParams.z * max(halo - 1.0f, 0.0f);
    // The background and backing are authored in display space.
    if (linearLight) col = decodeSRGB(col);
    if (u.surfaceBacking.a > 0 && covered) {
        float3 backing = linearLight ? decodeSRGB(u.surfaceBacking.rgb) : u.surfaceBacking.rgb;
        col = mix(col, backing, u.surfaceBacking.a);
    }
    float3 backdrop = col;
    col += halo * u.gradientTop.w;

    if (inGrid) {
        float4 c = cells.read(uint2(ci));
        if (hdrOutput && u.hdrParams.z != 1.0f)
            c.rgb = min(c.rgb, 1.0f) + u.hdrParams.z * max(c.rgb - 1.0f, 0.0f);
        int gi = int(c.a * 255.0 + 0.5);
        if (gi > 0) {
            int2 lp = int2(floor(px)) - ci * int2(int(u.cw), int(u.ch));
            if (scalar && (gi & 128)) {
                gi &= 127;
                lp.y += int(u.ch);
            }
            float a = atlas.read(uint2(gi * int(u.cw) + lp.x, lp.y)).r;
            col = mix(col, c.rgb, a);
            // Restore displaced backdrop while preserving the existing glow weighting.
            if (additiveUncovered) col += backdrop * a;
        }
    }
    if (hdrOutput) {
        // HDR/EDR presentation keeps the exact SDR composite math (display-space
        // blending, scene-authored linearLight) and only changes the surface
        // semantics: values above 1 flow through to the float target. At zero
        // intensity the payload is clamped to [0,1], reproducing the SDR surface
        // storage clamp; linear-light scenes encode with the unsaturated OETF.
        if (u.hdrParams.x <= 0.0f) col = min(col, float3(1.0f));
        return float4(linearLight ? encodeExtendedSRGB(col) : col, 1.0);
    }
    return float4(linearLight ? encodeSRGB(col) : col, 1.0);
}

fragment float4 ascii_fragment(VOut in [[stage_in]],
                               constant Uniforms &u [[buffer(0)]],
                               texture2d<float> cells [[texture(0)]],
                               texture2d<float> atlas [[texture(1)]],
                               texture2d<float> glow [[texture(2)]],
                               texture2d<uint, access::read> coverage [[texture(3)]]) {
    return composite<false>(in, u, cells, atlas, glow, coverage);
}

fragment float4 scalar_fragment(VOut in [[stage_in]],
                                constant Uniforms &u [[buffer(0)]],
                                texture2d<float> cells [[texture(0)]],
                                texture2d<float> atlas [[texture(1)]],
                                texture2d<float> glow [[texture(2)]],
                                texture2d<uint, access::read> coverage [[texture(3)]]) {
    return composite<true>(in, u, cells, atlas, glow, coverage);
}
