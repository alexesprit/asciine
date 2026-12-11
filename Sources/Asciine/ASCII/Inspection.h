#pragma once
#include "RasterDepth.h"

struct InspectionUniforms {
    float4 grid;         // backing-pixel origin.xy and cell size.zw
    float4 dimensions;   // cell count.xy
    float4 options;      // linear source, exposure gain, depth limit, show normals
    float4 depthMapping; // MetalRasterDepth.shaderParameters
};
static_assert(sizeof(InspectionUniforms) == 64, "Inspection uniforms");

constant float4 inspectionBackground = float4(0.12f, 0.12f, 0.12f, 1.0f);
constant float4 inspectionInvalid = float4(0.24f, 0.08f, 0.24f, 1.0f);

static bool inspectionCell(VOut in, constant InspectionUniforms &u, thread uint2 &cell) {
    int2 index = int2(floor((in.pos.xy - u.grid.xy) / u.grid.zw));
    if (any(index < 0) || any(index >= int2(u.dimensions.xy))) return false;
    cell = uint2(index);
    return true;
}

fragment float4 inspect_packed(VOut in [[stage_in]], constant InspectionUniforms &u [[buffer(0)]],
                               texture2d<float, access::read> packed [[texture(0)]]) {
    uint2 cell;
    if (!inspectionCell(in, u, cell)) return inspectionBackground;
    float3 rgb = packed.read(cell).rgb;
    return float4(u.options.x != 0 ? encodeSRGB(rgb) : saturate(rgb), 1.0f);
}

fragment float4 inspect_coverage(VOut in [[stage_in]], constant InspectionUniforms &u [[buffer(0)]],
                                 texture2d<uint, access::read> tags [[texture(0)]]) {
    uint2 cell;
    if (!inspectionCell(in, u, cell)) return inspectionBackground;
    return float4(float3(tags.read(cell).r != 0 ? 1.0f : 0.0f), 1.0f);
}

static float4 inspectDepth(float depth, float limit) {
    return float4(float3(1.0f - saturate(depth / limit)), 1.0f);
}

fragment float4 inspect_raster_depth(VOut in [[stage_in]], constant InspectionUniforms &u [[buffer(0)]],
                                     depth2d<float, access::read> depth [[texture(0)]],
                                     texture2d<uint, access::read> tags [[texture(1)]]) {
    uint2 cell;
    if (!inspectionCell(in, u, cell)) return inspectionBackground;
    if (tags.read(cell).r == 0) return inspectionInvalid;
    return inspectDepth(rasterLinearDepth(depth.read(cell), u.depthMapping), u.options.z);
}

fragment float4 inspect_trace_guide(VOut in [[stage_in]], constant InspectionUniforms &u [[buffer(0)]],
                                     texture2d<float, access::read> guide [[texture(0)]],
                                     texture2d<uint, access::read> tags [[texture(1)]]) {
    uint2 cell;
    if (!inspectionCell(in, u, cell)) return inspectionBackground;
    if (tags.read(cell).r == 0) return inspectionInvalid;
    float4 hit = guide.read(cell);
    // ASCII's fast-math mode assumes finite floats. Check the exponent bits
    // explicitly so malformed guide values still take the invalid-cell path.
    uint4 magnitude = as_type<uint4>(hit) & 0x7fffffffu;
    if (magnitude.w >= 0x7f800000u || hit.w <= 0.0f) return inspectionInvalid;
    if (u.options.w == 0) return inspectDepth(hit.w, u.options.z);
    if (any(magnitude.xyz >= 0x7f800000u) || all(magnitude.xyz == 0u)) return inspectionInvalid;
    return float4(saturate(hit.xyz * 0.5f + 0.5f), 1.0f);
}

fragment float4 inspect_radiance(VOut in [[stage_in]], constant InspectionUniforms &u [[buffer(0)]],
                                 texture2d<float, access::read> attributes [[texture(0)]]) {
    uint2 cell;
    if (!inspectionCell(in, u, cell)) return inspectionBackground;
    float4 packed = attributes.read(cell);
    // Both trace attribute planes store surface radiance as RGB times W.
    float3 exposed = max(packed.rgb * packed.w, 0.0f) * u.options.y;
    // A common shoulder preserves the ratios between color channels.
    float peak = max(exposed.r, max(exposed.g, exposed.b));
    return float4(encodeSRGB(exposed / (1.0f + peak)), 1.0f);
}
