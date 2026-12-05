// swift-format-ignore
let gridShaderSource = #"""
#include <metal_stdlib>
using namespace metal;
#pragma clang fp contract(off)

struct Cell {
    uchar glyph;
    float3 color;
};

float ink(uchar glyph) {
    switch (glyph) {
        case 0: case ' ': return 0.0f;
        case '.': case ',': case 39: case 96: return 0.3f;
        case '-': case '_': case ':': case ';': case '/': case '\\': case '|':
        case '(': case ')': case '+': case '=': case '*': return 0.6f;
        default: return 1.0f;
    }
}

float3 packRGB(float3 color) {
    return float3(uchar3(saturate(color) * 255.0f)) / 255.0f;
}

void writeGlyph(Cell cell, uint2 p, texture2d<float, access::write> cells) {
    uchar g = cell.glyph;
    float index = g > 32 && g < 127 ? float(g - 32) : 0.0f;
    cells.write(float4(packRGB(cell.color), index / 255.0f), p);
}

void storeCell(Cell cell, uint2 p, texture2d<float, access::write> cells,
               texture2d<float, access::write> glow) {
    writeGlyph(cell, p, cells);
    glow.write(float4(cell.color * ink(cell.glyph), 0.0f), p);
}

struct SurfaceVaryings {
    float4 position [[position]];
    float4 attributes [[center_no_perspective]];
    uint tag [[flat]];
};

struct Attributes {
    float4 values [[color(0)]];
    uint tag [[color(1)]];
};

kernel void grid_hud(
    constant uint2 &layout [[buffer(0)]],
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
    if (g != 255) writeGlyph({g, float3(0.50f, 0.55f, 0.63f)}, p + uint2(4, 2), cells);
}

kernel void grid_blur(
    constant int2 &step [[buffer(0)]],
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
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
    if (step.y < 0) col = packRGB(col);
    dst.write(float4(col, 1.0f), p);
}
"""#
