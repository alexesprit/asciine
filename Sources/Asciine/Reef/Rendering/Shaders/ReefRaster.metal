#include "Reef.h"

float4 clipPosition(float3 cell, constant ResolveUniforms &u) {
    return float4(cell.x * 2.0f / float(u.width) - 1.0f,
                  1.0f - cell.y * 2.0f / float(u.height), cell.z / rasterFar, 1.0f);
}

vertex SurfaceVaryings reef_surface_vertex(uint id [[vertex_id]], constant ResolveUniforms &u [[buffer(0)]],
                                           const device Surface *mesh [[buffer(1)]]) {
    Surface v = mesh[id];
    uint tag = uint(v.parameterAndTag.w);
    return {clipPosition(project(v.positionAndLight.xyz, u), u),
            float4(v.parameterAndTag.xyz, v.positionAndLight.w), tag};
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
};

vertex DetailVaryings reef_detail_vertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                         constant ResolveUniforms &u [[buffer(0)]],
                                         const device Detail *details [[buffer(1)]]) {
    Detail detail = details[id];
    if (detail.tag == 0) return {float4(2, 2, 0, 1), {}, {}, {}, 0, 1};
    float4 a = float4(project(detail.a.xyz, u), detail.a.w);
    float4 b = float4(project(detail.b.xyz, u), detail.b.w);
    a.z += detail.parameterAndBias.w;
    b.z += detail.parameterAndBias.w;
    float4 d = b - a;
    float span = max(abs(d.x), abs(d.y));
    if (!isfinite(span) || span > 4000.0f) {
        return {float4(2, 2, 0, 1), a, d, detail.parameterAndBias.xyz, detail.tag, 1};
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
    return {clipPosition(float3(end, 0.0f), u), a, d, param, tag, steps};
}

struct DetailFragment {
    float4 values [[color(0)]];
    uint tag [[color(1)]];
    float depth [[depth(any)]];
};

fragment DetailFragment reef_detail_fragment(DetailVaryings v [[stage_in]]) {
    float2 cell = floor(v.position.xy);
    bool xMajor = abs(v.delta.x) >= abs(v.delta.y);
    float major = xMajor ? v.delta.x : v.delta.y;
    float centre = xMajor ? v.position.x - v.a.x : v.position.y - v.a.y;
    // For spans over one cell, adjacent samples are at least half a cell apart.
    // Only samples near this cell on the major axis can cover it.
    int nearest = v.steps == 1 ? 0 : int(round(clamp(centre / major, 0.0f, 1.0f) * float(v.steps)));
    float4 best = float4(0, 0, rasterFar, 0);
    for (int k = max(0, nearest - 2); k <= min(v.steps, nearest + 2); ++k) {
        float4 sample = v.a + v.delta * (float(k) / float(v.steps));
        if (all(floor(sample.xy) == cell) && sample.z < best.z) best = sample;
    }
    if (best.z == rasterFar) discard_fragment();
    return {float4(v.parameter, best.w), v.tag, best.z / rasterFar};
}
