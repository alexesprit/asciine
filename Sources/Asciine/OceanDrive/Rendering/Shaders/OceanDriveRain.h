#pragma once
#include "Grid.h"

static inline bool addOceanRain(uint2 p, uint3 weather, uint count, constant float4 *births,
                                thread float3 &color, thread uchar &glyph) {
    bool added = false;
    for (uint j = 0; j < count; ++j) {
        float4 sample = births[j];
        uint slot = uint(int(sample.w));
        uint2 tile = weather.yz;
        uint2 q = p + (slot * uint2(11,7)) % tile;
        uint2 id = q / tile;
        uint h = id.x * 0x9E3779B9u ^ id.y * 0x85EBCA6Bu ^ slot * 0xC2B2AE35u ^ weather.x;
        h ^= h >> 16; h *= 0x7FEB352Du; h ^= h >> 15;
        if (float(h & 255u) + 0.5f >= sample.y * 256) continue;
        float size = float((h >> 8) & 63u) / 63 * (0.44f + 0.56f * sample.y);
        float age = sample.x - float((h >> 14) & 31u) / 128;
        float life = 0.72f + float((h >> 19) & 31u) / 64;
        if (age <= 0 || age >= life) continue;
        float x = 0.20f + float(h >> 24) / 255 * 0.60f + sample.z;
        float y = 0.12f + float((h >> 13) & 15u) / 128 + age * (0.33f + 0.29f * size);
        int k = int(y * tile.y) - int(q.y % tile.y);
        if (q.x % tile.x != uint(x * tile.x) || k < 0 || k > int(min(size * size * 0.17f, age * (0.33f + 0.29f * size)) * tile.y)) continue;
        float light = (0.50f + 0.29f * size + float(h >> 28) / 80) * min(1.0f, min(age, life - age) * 10);
        color += float3(0.22f, 0.27f, 0.34f) * (light / float(1 + k));
        added = true;
        glyph = sample.z < -0.012f ? '/' : (sample.z > 0.012f ? 92 : '|');
    }
    return added;
}
