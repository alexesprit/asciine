#include "OceanDrivePalm.h"

struct TraceVertex { float3 position, normal; };

kernel void pose_trace_palms(const device TraceVertex *rest [[buffer(0)]],
                             device TraceVertex *posed [[buffer(1)]],
                             const device PalmPart *parts [[buffer(2)]],
                             constant float4 &wind [[buffer(3)]],
                             uint i [[thread_position_in_grid]]) {
    TraceVertex source = rest[i];
    PalmPart part = parts[i];
    float3 normal = part.inverseHeight < 0 ? source.normal : posePalm(source.position, source.normal, part, wind);
    posed[i] = {source.position, normal};
}

#include "OceanDriveRain.h"
#include "OceanDriveConstants.h"

kernel void trace_ocean_overlay(texture2d<float, access::read_write> cells [[texture(0)]],
                               texture2d<float, access::read> attributes [[texture(1)]],
                               texture2d<uint, access::read> tags [[texture(2)]],
                               constant uint4 &weather [[buffer(0)]],
                               constant float4 *births [[buffer(1)]],
                               constant uint4 &traffic [[buffer(2)]],
                               uint2 p [[thread_position_in_grid]]) {
    if (any(p >= uint2(cells.get_width(), cells.get_height()))) return;
    uint tag = tags.read(p).x;
    uint finish = tag & 255;
    float night = as_type<float>(traffic.y);
    if (night > 0.0f && (tag >> 8) >= traffic.x && finish != OCEAN_NEON) {
        float4 cell = cells.read(p);
        // Lift vehicle strokes in the night palette without feeding color back into the tracer.
        bool glass = finish == 4u;
        float3 lift = glass ? float3(0.06f, 0.08f, 0.11f) : float3(0.14f, 0.18f, 0.24f);
        cell.rgb = packRGB(cell.rgb * (1.0f + 0.35f * night) + night * lift);
        uint glyph = uint(round(cell.a * 255.0f)) + 32;
        if (night > 0.5f && !glass && (glyph == '.' || glyph == ':' || glyph == '-'))
            cell.a = float('=' - 32) / 255.0f;
        cells.write(cell, p);
        return;
    }
    if (!weather.w || (finish != 0 && finish != 2u)) return;
    float4 surface = finish == 0 ? float4(0) : attributes.read(p);
    // Rain is composited over the displayed road color after tone mapping.
    Cell cell = {' ', traffic.z ? cells.read(p).rgb : surface.rgb * surface.w};
    if (addOceanRain(p, weather.xyz, weather.w, births, cell.color, cell.glyph))
        cells.write(float4(packRGB(cell.color), float(cell.glyph - 32) / 255.0f), p);
}
