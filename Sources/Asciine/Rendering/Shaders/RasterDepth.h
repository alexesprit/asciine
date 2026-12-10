#pragma once

/// Replaces gridPosition.z (forward depth) with clip-space z. After division by w,
/// near maps to one and far to zero, before the surface viewport scales that range.
/// The parameter layout is defined by MetalRasterDepth.shaderParameters.
static inline float4 rasterClipPosition(float4 gridPosition, float4 params) {
    float z = gridPosition.z;
    gridPosition.z = params.w != 0.0f
        ? (params.y - z) / (params.y - params.x)
        : (params.y == 0.0f ? params.x : (params.y - z) * (params.x / (params.y - params.x)));
    return gridPosition;
}

/// Decodes a covered depth attachment value to forward depth in scene units.
static inline float rasterLinearDepth(float depth, float4 params) {
    if (depth > as_type<float>(as_type<uint>(params.z) + 1u)) {
        return params.x * ((1.0f - depth) / (1.0f - params.z));
    }
    if (depth >= params.z) return params.x;
    float z = depth / params.z;
    if (params.w != 0.0f) return params.y - z * (params.y - params.x);
    return params.y == 0.0f ? params.x / z : params.x * params.y / (params.x + z * (params.y - params.x));
}

/// Encodes an already biased forward depth. The detail viewport can use the reserved
/// upper interval for geometry between the eye and the near plane.
static inline float rasterBiasedDepth(float z, float4 params) {
    if (z < params.x) return 1.0f - (1.0f - params.z) * (z / params.x);
    float w = params.w != 0.0f ? 1.0f : z;
    return rasterClipPosition(float4(0.0f, 0.0f, z, w), params).z * (params.z / w);
}

static inline bool clipRasterSegmentPlane(thread float4 &a, thread float4 &b, float plane, bool near) {
    bool aInside = near ? a.z >= plane : a.z < plane;
    bool bInside = near ? b.z >= plane : b.z < plane;
    if (aInside != bInside) {
        float4 cut = mix(a, b, (plane - a.z) / (b.z - a.z));
        cut.z = plane;
        if (aInside) b = cut;
        else a = cut;
    }
    return aInside || bInside;
}

static inline float3 rasterViewPosition(float3 p, float3 eye, float3 right, float3 up, float3 forward) {
    float3 delta = p - eye;
    return float3(dot(delta, right), dot(delta, up), dot(delta, forward));
}

static inline float2 rasterPerspectiveCell(float3 view, float focal, float aspect, float2 center) {
    return center + (float2(view.x, -view.y) * (focal / view.z)) * float2(aspect, 1.0f);
}
