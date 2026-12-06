#pragma once
#include "Grid.h"

static inline uint oceanSplashAge(uint2 p, uint seed, uint2 splash) {
    float chance = 0.42f * sqrt(as_type<float>(splash.y)) * 256;
    uint h = p.x * 0x9E3779B9u ^ p.y * 0x85EBCA6Bu ^ seed;
    uint phase = splash.x + ((h >> 16) % 12);
    uint age = phase % 12;
    if (age >= 5) return age;
    h ^= (phase / 12) * 0xC2B2AE35u;
    h ^= h >> 16; h *= 0x7FEB352Du; h ^= h >> 15;
    return float(h & 255u) + 0.5f < chance ? age : 12;
}

static inline bool addOceanSplash(float3 beam, uint age,
                                  thread float3 &color, thread uchar &glyph) {
    if (max(beam.r, max(beam.g, beam.b)) <= 0.035f) return false;
    color += beam * (1.55f - float(age) * 0.23f);
    glyph = age < 2 ? ':' : 39;
    return true;
}

static inline bool addOceanRain(uint2 p, uint3 weather, uint count, constant float4 *births,
                                bool allowDistant, thread float3 &color, thread uchar &glyph) {
    bool added = false;
    for (uint j = 0; j < count; ++j) {
        float4 sample = births[j];
        uint slot = uint(int(sample.w));
        uint2 tile = weather.yz;
        uint2 q = p + (slot * uint2(11,7)) % tile;
        uint2 id = q / tile;
        uint h = id.x * 0x9E3779B9u ^ id.y * 0x85EBCA6Bu ^ slot * 0xC2B2AE35u ^ weather.x;
        h ^= h >> 16; h *= 0x7FEB352Du; h ^= h >> 15;
        float coverage = sample.y * (2 - sample.y);
        if (float(h & 255u) + 0.5f >= coverage * 256) continue;
        bool foreground = ((h >> 8) & 1u) == 0;
        if (!foreground && !allowDistant) continue;
        float size = float((h >> 8) & 63u) / 63 * (0.44f + 0.56f * sample.y);
        float age = sample.x - float((h >> 14) & 31u) / 128;
        float life = (0.72f + float((h >> 19) & 31u) / 64) / 1.8f;
        if (age <= 0 || age >= life) continue;
        float x = 0.20f + float(h >> 24) / 255 * 0.60f + sample.z;
        if (q.x % tile.x != uint(x * tile.x)) continue;
        float travel = age * (0.33f + 0.29f * size) * 1.8f;
        float y = 0.12f + float((h >> 13) & 15u) / 128 + travel;
        int k = int(y * tile.y) - int(q.y % tile.y);
        int tail = foreground ? 1 + int((h >> 10) & 1u) : int(size * size * 0.17f * tile.y);
        if (k < 0 || k > min(tail, int(travel * tile.y))) continue;
        float light = (0.50f + 0.29f * size + float(h >> 28) / 80) * min(1.0f, min(age, life - age) * 18);
        float3 tint = foreground ? float3(0.76f, 0.88f, 1.0f) : float3(0.22f, 0.27f, 0.34f);
        color += tint * (light / float(1 + k));
        added = true;
        glyph = sample.z < -0.012f ? '/' : (sample.z > 0.012f ? 92 : '|');
    }
    return added;
}
