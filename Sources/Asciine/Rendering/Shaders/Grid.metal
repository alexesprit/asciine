#include "Grid.h"

#ifndef ASCIINE_TRACE_GRID
kernel void grid_hud(
    constant uint4 &layout [[buffer(0)]],
    const device uchar *text [[buffer(1)]],
    device atomic_uint *count [[buffer(2)]],
    texture2d<float, access::write> cells [[texture(0)]],
    uint2 p [[thread_position_in_grid]]) {
    uint width = cells.get_width() - 5;
    if (p.x >= width || p.y >= layout.y) return;
    uint prefixLength = layout.x;
    uchar g = text[p.y * width + p.x];
    if (p.y == 0 && prefixLength != 0 && p.x >= prefixLength) {
        uint n = atomic_load_explicit(count, memory_order_relaxed);
        uint divisor = 1;
        while (n / divisor >= 10) divisor *= 10;
        uint digit = p.x - prefixLength;
        while (digit > 0 && divisor > 0) {
            divisor /= 10;
            --digit;
        }
        if (divisor > 0) g = uchar('0' + n / divisor % 10);
    }
    if (g != 255) writeGlyph({g, float3(0.50f, 0.55f, 0.63f)}, p + uint2(4, 2), cells, layout.z);
}

#endif

kernel void grid_blur(
    constant int2 &step [[buffer(0)]],
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant uint &clampFinal [[buffer(2)]],
    uint2 p [[thread_position_in_grid]]) {
    uint2 size = uint2(src.get_width(), src.get_height());
    if (any(p >= size)) return;
    int radius = max(abs(step.x), abs(step.y));
    int2 direction = int2(step.x != 0, step.y != 0);
    float3 sum = float3(0.0f);
    for (int k = -radius; k <= radius; ++k) {
        int2 tap = clamp(int2(p) + k * direction, int2(0), int2(size) - 1);
        sum += src.read(uint2(tap)).rgb;
    }
    float3 col = sum * (1.0f / float(2 * radius + 1));
    if (step.y < 0) {
        // HDR/EDR passthrough, but at zero intensity the glow saturates exactly
        // where the SDR path would (historical RGBA8 pack clamps in SDR mode).
        if (hdrCells) {
            if (clampFinal != 0u) col = saturate(col);
        } else {
            col = packRGB(col);
        }
    }
    dst.write(float4(col, 1.0f), p);
}
