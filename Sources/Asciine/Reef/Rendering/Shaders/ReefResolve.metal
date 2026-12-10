#include "Reef.h"

struct Rim {
    bool edge;
    float x, y;
};

struct Neighborhood {
    depth2d<float, access::read> depth;
    texture2d<uint, access::read> tags;
    constant ResolveUniforms &u;
    int2 p;
    uint tag;

    float inside(int dx, int dy, float cutoff) const {
        int2 other = p + int2(dx, dy);
        if (other.x < 0 || other.y < 0 || other.x >= int(u.width) || other.y >= int(u.height)) return 1.0f;
        uint neighbor = tags.read(uint2(other)).x;
        if ((neighbor & 0xffffffu) == (tag & 0xffffffu)) return 1.0f;
        return neighbor != 0 && depth.read(uint2(other)) > cutoff ? 1.0f : 0.0f;
    }

    // CPU counterpart: CellBuffer.rim in ReefCPUResolve.swift.
    Rim rim() const {
        float z = rasterLinearDepth(depth.read(uint2(p)), u.depth);
        float cutoff = rasterBiasedDepth(max(0.0f, z - 0.02f), u.depth);
        float l = inside(-1, 0, cutoff), r = inside(1, 0, cutoff), u = inside(0, -1, cutoff), d = inside(0, 1, cutoff);
        bool edge = l == 0.0f || r == 0.0f;
        if (!edge) {
            if (u == 0.0f && d == 0.0f) return {false, 0.0f, 0.0f};
            if (u == 0.0f) edge = inside(0, 2, cutoff) == 1.0f && inside(0, 3, cutoff) == 1.0f;
            if (d == 0.0f) edge = inside(0, -2, cutoff) == 1.0f && inside(0, -3, cutoff) == 1.0f;
        }
        if (!edge) return {false, 0.0f, 0.0f};
        float ul = inside(-1, -1, cutoff), ur = inside(1, -1, cutoff), dl = inside(-1, 1, cutoff), dr = inside(1, 1, cutoff);
        return {true, (ur + 2.0f * r + dr) - (ul + 2.0f * l + dl),
                      (dl + 2.0f * d + dr) - (ul + 2.0f * u + ur)};
    }
};

uchar rimGlyph(Rim rim, bool rounded) {
    float tx = -rim.y, ty = rim.x;
    float ax = abs(tx), ay = abs(ty);
    if (ay < 0.42f * ax) return rim.y > 0.0f ? '-' : '_';
    if (ax < 0.42f * ay) return rounded ? (rim.x > 0.0f ? '(' : ')') : '|';
    return tx * ty < 0.0f ? '/' : '\\';
}

Cell waterBands(int2 p, float horizon, float time, float3 light) {
    int lane = p.x + p.y;
    if (lane % 3 == 0) {
        float band = noise(float(lane) * 0.042f + time * 0.025f, 3.7f);
        float intensity = max(0.0f, band - 0.56f) / 0.44f;
        intensity *= reefSmooth(horizon + 8.0f, horizon - 14.0f, float(p.y));
        if (intensity > 0.04f && hash01(lane, (p.y - int(time * 1.3f)) >> 2) < 0.5f) {
            return {'/', light * (0.22f + 0.7f * intensity)};
        }
    }
    return {0, float3(0.0f)};
}

Cell background(int2 p, constant ResolveUniforms &u) {
    float time = u.grid.w;
    float dr = float(p.y) + 0.5f - u.grid.y;
    float3 ray = u.forward.xyz + u.right.xyz * ((float(p.x) + 0.5f - u.grid.x) / (u.camera.w * u.grid.z))
        - u.up.xyz * (dr / u.camera.w);
    float distance = -u.camera.y / ray.y;
    if (ray.y < -0.000001f && distance >= u.depth.x && (p.x & 1) == 0) {
        float zd = distance;
        if (zd < 24.0f) {
            float wx = u.camera.x + ray.x * zd;
            float wz = u.camera.z + ray.z * zd;
            float b = 0.2f + 0.8f * noise(wx * 1.25f + time * 0.07f, wz * 1.25f - time * 0.05f);
            b *= reefSmooth(24.0f, 8.0f, zd);
            float ex = wx / (u.sand.w * 1.25f);
            b *= 0.15f + 0.85f * reefSmooth(0.45f, 1.25f, sqrt(ex * ex + wz * wz));
            if (b > 0.1f) return {uchar(b > 0.52f ? ':' : '.'), u.sand.rgb * (0.3f + 0.55f * b)};
        }
    }
    return waterBands(p, u.grid.y, time, u.light.rgb);
}

constant char bodyRamp[] = "-=+#@&%8BQ$";
constant char armRamp[] = ".:;io08";

Cell body(float3 p, float l, Neighborhood neighbors) {
    float s = 0.5f - p.x;
    float v = clamp(p.y / max(halfHeight(s), 1e-3f), -1.0f, 1.0f);
    float ex = p.x - (0.5f - 0.09f), ey = p.y - 0.055f;
    float ed = sqrt(ex * ex + ey * ey);
    if (ed < 0.044f * 0.5f) return {'@', float3(74, 64, 124) / 255.0f};
    if (ed < 0.044f) return {'0', (float3(255, 236, 170) / 255.0f) * min(1.0f, 0.6f + 0.6f * l)};
    float3 dark = float3(104, 80, 148) / 255.0f;
    if (s < 0.036f && abs(p.y - (-0.010f - 0.35f * s)) < 0.010f) return {'_', dark * (0.5f + 0.5f * l)};

    float d1 = abs(s - (0.222f - 0.030f * v)) - 0.046f;
    float d2 = abs(s - (0.535f - 0.045f * (1.0f - v * v))) - (0.058f + 0.012f * v);
    float d3 = abs(s - 0.885f) - 0.030f;
    float d = min(d1, min(d2, d3));
    if (d >= 0.0f && d < 0.011f) return {'|', dark * (0.45f + 0.5f * l)};

    float3 base = float3(250, 248, 240) / 255.0f;
    if (d >= 0.0f) {
        base = mix(float3(230, 72, 20) / 255.0f, float3(255, 126, 26) / 255.0f, reefSmooth(-1.4f, 0.2f, v));
        base = mix(base, float3(255, 172, 62) / 255.0f, reefSmooth(0.17f, 0.02f, s) * 0.8f);
    }
    if (l < 0.5f) {
        Rim e = neighbors.rim();
        if (e.edge) return {rimGlyph(e, true), base * (0.3f + 0.6f * l)};
    }
    return {uchar(bodyRamp[min(int(pow(saturate(l), 0.85f) * 11.0f), 10)]), base * (0.36f + 0.7f * l)};
}

Cell arm(float3 p, float l, Rim e, constant ResolveUniforms &u) {
    if (e.edge) {
        uchar g = abs(e.x) + abs(e.y) < 0.5f ? strokeGlyph(p.y, p.z) : rimGlyph(e, false);
        float lb = max(l, 0.17f);
        return {g, mix(u.anemone.rgb, u.anemoneTip.rgb, reefSmooth(0.15f, 0.7f, lb)) * (0.3f + 0.7f * lb)};
    }
    if (l < 0.09f) return {0, float3(0.0f)};
    uchar g = uchar(armRamp[min(int(pow(saturate(l), 0.8f) * 7.0f), 6)]);
    return {g, mix(u.anemone.rgb, u.anemoneTip.rgb, reefSmooth(0.1f, 0.65f, l)) * (0.3f + 0.72f * l)};
}

kernel void reef_resolve(
    constant ResolveUniforms &u [[buffer(0)]],
    device atomic_uint *count [[buffer(1)]],
    constant uint &atlasFlag [[buffer(GRID_EXPLICIT_GLYPH_BUFFER)]],
    texture2d<float, access::write> cells [[texture(0)]],
    texture2d<float, access::write> glow [[texture(1)]],
    texture2d<float, access::read> attributes [[texture(2)]],
    texture2d<uint, access::read> tags [[texture(3)]],
    depth2d<float, access::read> depth [[texture(4)]],
    uint2 p [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]]) {
    uint visible = 0;
    if (p.x < u.width && p.y < u.height) {
        uint tag = tags.read(p).x, material = tag & 255u;
        float4 v = material == 0 ? float4(0.0f) : attributes.read(p);
        Neighborhood neighbors = {depth, tags, u, int2(p), tag};
        Cell cell = {0, float3(0.0f)};
        switch (material) {
            case 0: cell = background(int2(p), u); break;
            case 1: cell = {uchar(tag >> 24), v.xyz}; break;
            case 2: cell = body(v.xyz, v.w, neighbors); break;
            case 3: cell = arm(v.xyz, v.w, neighbors.rim(), u); break;
            case 4:
                cell = {uchar(armRamp[min(int(saturate(v.w) * 7.0f), 6)]), v.xyz * (0.18f + 0.43f * v.w)};
                break;
        }
        cell.color *= u.colorGain.rgb;
        storeCell(cell, p, cells, glow, material == 1u && v.w > 0.0f ? atlasFlag : 0u);
        visible = uint(material != 0 && (material != 3 || cell.glyph != 0));
    }
    if (u.countStatus != 0) {
        uint total = simd_sum(visible);
        if (lane == 0 && total != 0) atomic_fetch_add_explicit(count, total, memory_order_relaxed);
    }
}

// These distant bands are part of the ASCII backdrop.
kernel void reef_trace_backdrop(
    texture2d<float, access::write> cells [[texture(0)]],
    texture2d<uint, access::read> tags [[texture(2)]],
    constant float2 &horizonAndTime [[buffer(0)]],
    constant float3 &light [[buffer(1)]],
    uint2 p [[thread_position_in_grid]]) {
    if (p.x >= cells.get_width() || p.y >= cells.get_height() || tags.read(p).r != 0) return;
    Cell cell = waterBands(int2(p), horizonAndTime.x, horizonAndTime.y, light);
    if (cell.glyph) writeGlyph(cell, p, cells);
}
