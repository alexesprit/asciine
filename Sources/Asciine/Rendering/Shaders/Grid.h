#pragma once
#include <metal_stdlib>
using namespace metal;
#pragma clang fp contract(off)

// Slot reserved for the presenter’s atlas selection flag in scene resolve and post-resolve kernels.
#define GRID_EXPLICIT_GLYPH_BUFFER 7

#include "GridConstants.h"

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

// When true (HDR/EDR mode) packRGB preserves the full unclamped value so
// extended-range radiance survives to the float cells/glow textures and the
// final EDR composite. When false it reproduces the historical RGBA8 clamp and
// quantization byte-for-byte for the SDR path.
constant bool hdrCells [[function_constant(GRID_HDR_CELLS_FUNCTION_CONSTANT)]];

static inline float3 packRGB(float3 color) {
    if (hdrCells) return color;
    return float3(uchar3(saturate(color) * 255.0f)) / 255.0f;
}

static inline float glyphIndex(uchar glyph, uint atlasFlag = 0) {
    return glyph > 32 && glyph < 127 ? float(uint(glyph - 32) | atlasFlag) / 255.0f : 0.0f;
}

static inline void writeGlyph(Cell cell, uint2 p, texture2d<float, access::write> cells, uint atlasFlag = 0) {
    // Same packed cell format as ASCIIGridTextures and CPUGrid.pack in Swift.
    cells.write(float4(packRGB(cell.color), glyphIndex(cell.glyph, atlasFlag)), p);
}

static inline void storeCell(Cell cell, uint2 p, texture2d<float, access::write> cells,
               texture2d<float, access::write> glow, uint atlasFlag = 0) {
    writeGlyph(cell, p, cells, atlasFlag);
    glow.write(float4(cell.color * ink(cell.glyph), 0.0f), p);
}

struct SurfaceVaryings {
    float4 position [[position]];
    // Reef and Spheres preserve affine surface attributes. Ocean Drive uses StreetVaryings.
    float4 attributes [[center_no_perspective]];
    uint tag [[flat]];
};

struct Attributes {
    float4 values [[color(0)]];
    uint tag [[color(1)]];
};
