#pragma once
#include "Grid.h"
#include "CameraConstants.h"

struct ResolveUniforms {
    uint width, height, countStatus, unused;
    float4 camera;   // x, y, z, focal
    float4 grid;     // cx, cy, aspect, time
    float4 sand;     // w holds the anemone radius
    float4 light, anemone, anemoneTip;
    float4 right, up, forward;
    float4 keyDirection, sideDirection, colorGain;
};

static inline float reefSmooth(float a, float b, float x) {
    float t = saturate((x - a) / (b - a));
    return t * t * (3.0f - 2.0f * t);
}

constant float rasterFar = 64.0f;

// Clip-space w = 1 keeps depth and material parameters affine in cell space,
// as in the CPU rasterizer. Depth is scaled by a power of two within the scene's range.
static inline float3 project(float3 p, constant ResolveUniforms &u) {
    float3 d = p - u.camera.xyz;
    float z = max(dot(d, u.forward.xyz), ASCIINE_NEAR_DISTANCE);
    float k = u.camera.w / z;
    return float3(u.grid.x + dot(d, u.right.xyz) * k * u.grid.z,
                  u.grid.y - dot(d, u.up.xyz) * k, z);
}

struct Surface {
    float4 positionAndLight, parameterAndTag;
};

struct Detail {
    float4 a, b, parameterAndBias;
    uint tag;
};

constant float profileS[] = {0, 0.02, 0.06, 0.12, 0.20, 0.30, 0.42, 0.55, 0.68, 0.80, 0.90, 1.0};
constant float profileH[] = {0, 0.074, 0.124, 0.168, 0.206, 0.236, 0.248, 0.236, 0.194, 0.132, 0.086, 0.070};
static inline float halfHeight(float s) {
    if (s <= 0.0f) return 0.0f;
    if (s >= 1.0f) return profileH[11];
    int i = 1;
    while (profileS[i] < s) ++i;
    return mix(profileH[i - 1], profileH[i], (s - profileS[i - 1]) / (profileS[i] - profileS[i - 1]));
}

static inline uchar strokeGlyph(float dx, float dy) {
    float ax = abs(dx), ay = abs(dy);
    if (ay < 0.42f * ax) return '-';
    if (ax < 0.42f * ay) return '|';
    return dx * dy < 0.0f ? '/' : '\\';
}

static inline float2 strokeDirection(float2 delta) {
    return delta / max(length(delta), 1e-4f);
}

static inline float hash01(int x, int y) {
    uint h = uint(x) * 0x85EBCA6Bu ^ uint(y) * 0xC2B2AE35u;
    h ^= h >> 15;
    h *= 0x2C1B3C6Du;
    h ^= h >> 12;
    h *= 0x297A2D39u;
    h ^= h >> 15;
    return float(h >> 8) / 16777216.0f;
}

static inline float noise(float x, float y) {
    float xi = floor(x), yi = floor(y);
    float fx = x - xi, fy = y - yi;
    float u = fx * fx * (3.0f - 2.0f * fx);
    float v = fy * fy * (3.0f - 2.0f * fy);
    int ix = int(xi), iy = int(yi);
    float a = mix(hash01(ix, iy), hash01(ix + 1, iy), u);
    float b = mix(hash01(ix, iy + 1), hash01(ix + 1, iy + 1), u);
    return mix(a, b, v);
}
