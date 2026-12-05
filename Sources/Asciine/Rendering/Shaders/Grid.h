#pragma once
#include <metal_stdlib>
using namespace metal;
#pragma clang fp contract(off)

struct Cell {
    uchar glyph;
    float3 color;
};

static inline float ink(uchar glyph) {
    switch (glyph) {
        case 0: case ' ': return 0.0f;
        case '.': case ',': case 39: case 96: return 0.3f;
        case '-': case '_': case ':': case ';': case '/': case '\\': case '|':
        case '(': case ')': case '+': case '=': case '*': return 0.6f;
        default: return 1.0f;
    }
}

static inline float3 packRGB(float3 color) {
    return float3(uchar3(saturate(color) * 255.0f)) / 255.0f;
}

static inline void writeGlyph(Cell cell, uint2 p, texture2d<float, access::write> cells) {
    uchar g = cell.glyph;
    float index = g > 32 && g < 127 ? float(g - 32) : 0.0f;
    cells.write(float4(packRGB(cell.color), index / 255.0f), p);
}

static inline void storeCell(Cell cell, uint2 p, texture2d<float, access::write> cells,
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
