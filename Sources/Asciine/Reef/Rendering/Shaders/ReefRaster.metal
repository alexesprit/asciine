#include "Reef.h"

static inline float4 detailQuadPosition(float2 cell, constant ResolveUniforms &u) {
    return float4(cell.x * 2.0f / float(u.width) - 1.0f,
                  1.0f - cell.y * 2.0f / float(u.height), 0.0f, 1.0f);
}

vertex SurfaceVaryings reef_surface_vertex(
    uint id [[vertex_id]], constant ResolveUniforms &u [[buffer(0)]],
    const device Surface *mesh [[buffer(1)]], constant float4x4 &projection [[buffer(2)]]) {
    Surface v = mesh[id];
    float4 clip = rasterClipPosition(projection * float4(v.positionAndLight.xyz, 1.0f), u.depth);
    return {clip, float4(v.parameterAndTag.xyz, v.positionAndLight.w), uint(v.parameterAndTag.w)};
}

fragment Attributes reef_surface_fragment(SurfaceVaryings v [[stage_in]]) {
    return {v.attributes, v.tag};
}

struct DetailVaryings {
    float4 position [[position]];
    float4 a [[flat]];
    float4 delta [[flat]];
    float3 parameter [[flat]];
    uint tag [[flat]];
    int steps [[flat]];
    float bias [[flat]];
};

vertex DetailVaryings reef_detail_vertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                         constant ResolveUniforms &u [[buffer(0)]],
                                         const device Detail *details [[buffer(1)]]) {
    Detail detail = details[id];
    float4 a = float4(reefView(detail.a.xyz, u), detail.a.w);
    float4 b = float4(reefView(detail.b.xyz, u), detail.b.w);
    // Bias is applied to samples after clipping the unbiased endpoints.
    if (detail.tag == 0 || !clipRasterSegmentPlane(a, b, u.depth.x, true)
        || !clipRasterSegmentPlane(a, b, u.depth.y, false)) {
        return {float4(2, 2, 0, 1), {}, {}, {}, 0, 1, 0};
    }
    a.xy = rasterPerspectiveCell(a.xyz, u.camera.w, u.grid.z, u.grid.xy);
    b.xy = rasterPerspectiveCell(b.xyz, u.camera.w, u.grid.z, u.grid.xy);
    a.z = 1.0f / a.z;
    b.z = 1.0f / b.z;
    float4 d = b - a;
    float span = max(abs(d.x), abs(d.y));
    if (!isfinite(span) || span > 16777216.0f) {
        return {float4(2, 2, 0, 1), a, d, detail.parameterAndBias.xyz, detail.tag, 1, detail.parameterAndBias.w};
    }
    int steps = max(int(ceil(span)), 1);
    uint tag = detail.tag;
    if (tag == 1) tag |= uint(strokeGlyph(d.x, d.y)) << 24;
    float3 param = detail.parameterAndBias.xyz;
    if ((tag & 255u) == 3) param.yz = strokeDirection(d.xy);

    // Cover the cell centres that could contain a stroke sample, including sub-cell strokes.
    // Major-axis padding is one cell; minor-axis padding also covers the slope of that extension.
    bool xMajor = abs(d.x) >= abs(d.y);
    float major = xMajor ? d.x : d.y;
    float minor = xMajor ? d.y : d.x;
    float2 end = corner >= 2 ? b.xy : a.xy;
    float along = (corner >= 2 ? 1.0f : -1.0f) * (major >= 0.0f ? 1.0f : -1.0f);
    float across = (corner & 1) != 0 ? 2.0f : -2.0f;
    if (span > 0.0f) across += along * minor / major;
    end += xMajor ? float2(along, across) : float2(across, along);
    return {detailQuadPosition(end, u), a, d, param, tag, steps, detail.parameterAndBias.w};
}

struct DetailFragment {
    float4 values [[color(0)]];
    uint tag [[color(1)]];
    float depth [[depth(any)]];
};

fragment DetailFragment reef_detail_fragment(DetailVaryings v [[stage_in]], constant float4 &depth [[buffer(0)]]) {
    float2 cell = floor(v.position.xy);
    bool xMajor = abs(v.delta.x) >= abs(v.delta.y);
    float major = xMajor ? v.delta.x : v.delta.y;
    float centre = xMajor ? v.position.x - v.a.x : v.position.y - v.a.y;
    // For spans over one cell, adjacent samples are at least half a cell apart.
    // Only samples near this cell on the major axis can cover it.
    int nearest = v.steps == 1 ? 0 : int(round(clamp(centre / major, 0.0f, 1.0f) * float(v.steps)));
    float4 best = float4(0, 0, depth.y, 0);
    for (int k = max(0, nearest - 2); k <= min(v.steps, nearest + 2); ++k) {
        float4 sample = v.a + v.delta * (float(k) / float(v.steps));
        if (!all(floor(sample.xy) == cell)) continue;
        float geometricDepth = max(1.0f / sample.z, depth.x);
        if (geometricDepth >= depth.y) continue;
        sample.z = clamp(geometricDepth + v.bias, 0.0f, as_type<float>(as_type<uint>(depth.y) - 1u));
        if (sample.z < best.z) best = sample;
    }
    if (best.z == depth.y) discard_fragment();
    return {float4(v.parameter, best.w), v.tag, rasterBiasedDepth(best.z, depth)};
}
