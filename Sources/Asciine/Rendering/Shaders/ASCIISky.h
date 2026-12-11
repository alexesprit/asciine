#pragma once
#include "Grid.h"
#include "SkyField.h"

// Maps a physical SkyField sample at one character cell to an ASCII glyph and color.
// Keeps continuous atmospheric background separate: clear sky and flat overcast median
// cells return blank space so the presenter's atmospheric gradient shows through.
static inline Cell resolveSkyCell(float3 origin, float3 dir, constant SkyField &sky) {
    if (sky.skyLow.w <= 0.5f) return {' ', float3(0.0f)};

    SkyCloudSample cloud = skyCloudSample(origin, dir, sky);
    float coverage = sky.cloudShape.x;
    float density = sky.cloudShape.y;
    float deck = smoothstep(0.42f, 0.84f, coverage);

    // Scattered regime follows discrete cloud silhouettes; overcast smoothly transitions
    // to local structural relief around the continuous cloud-deck median (~0.50).
    float scatteredStrength = saturate(cloud.alpha * 1.18f);
    float absDev = abs(cloud.fbm - 0.50f);
    float overcastStrength = smoothstep(0.06f, 0.25f, absDev) * (0.35f + 0.65f * density) * cloud.horizonFade * 0.62f;
    float cloudProminence = mix(scatteredStrength, overcastStrength, deck);

    float3 cloudCol = float3(0.0f);
    if (cloudProminence > 0.001f || cloud.alpha > 0.001f) {
        float3 scatteredCol = skyCloudShadeColor(dir, cloud.shape, sky);
        float overcastShade = 1.0f - smoothstep(0.42f, 0.54f, cloud.fbm);
        float3 overcastCol = mix(sky.cloudShadowColor.rgb, sky.cloudLitColor.rgb, overcastShade);
        if (sky.cloudLitColor.w > 0.0f) {
            float sunAlign = max(0.0f, dot(dir, sky.disk0DirAndCos.xyz));
            float silver = pow(sunAlign, 6.0f) * sky.cloudLitColor.w * 0.5f * overcastShade;
            overcastCol += sky.cloudLitColor.rgb * silver;
        }
        cloudCol = mix(scatteredCol, overcastCol, deck);
    }

    // Physical cloud opacity attenuates celestial disks regardless of overcast ASCII sparsity.
    float skyClear = 1.0f - cloud.alpha;
    SkySolarSample solar = skySolarSample(dir, sky);
    float sunPeak = max(solar.color.r, max(solar.color.g, solar.color.b));
    float sunBody = solar.disc * skyClear;
    float sunHalo = max(0.0f, solar.halo * skyClear - 0.13f) * 1.15f;
    float sunStrength = sunPeak > 0.001f ? saturate((sunBody + sunHalo) * min(1.0f, sunPeak)) : 0.0f;

    SkyLunarSample lunar = skyLunarSample(dir, sky);
    float moonPeak = max(lunar.color.r, max(lunar.color.g, lunar.color.b));
    float moonBody = lunar.body * skyClear;
    float moonHalo = max(0.0f, lunar.halo * skyClear - 0.105f) * 1.35f;
    float moonStrength = moonPeak > 0.001f ? saturate((moonBody + moonHalo) * min(1.0f, moonPeak)) : 0.0f;

    bool useSun = sunStrength >= moonStrength;
    float diskStrength = useSun ? sunStrength : moonStrength;
    float diskBody = useSun ? sunBody : moonBody;
    float3 diskCol = useSun ? solar.color : lunar.color;

    // Ocean Drive supplies the production sky. Its rain and splash glyphs reserve
    // slash, backslash, vertical bar and apostrophe.
    constexpr char celestialRamp[] = ".:-=+*#@";
    constexpr char cloudRamp[] = ".,-~:=+*";

    if (diskStrength > 0.055f && (diskBody > 0.08f || diskStrength >= cloudProminence * 0.65f)) {
        float t = saturate((diskStrength - 0.055f) / 0.865f);
        uint idx = min(uint(t * 8.0f), 7u);
        float haloFade = diskBody > 0.08f ? 1.0f : (0.42f + 0.58f * t);
        float3 col = diskCol * haloFade;
        if (cloud.alpha > 0.01f) {
            col = mix(col, cloudCol, cloud.alpha * 0.55f);
        }
        return {uchar(celestialRamp[idx]), col};
    }

    if (cloudProminence > 0.10f) {
        float t = saturate((cloudProminence - 0.10f) / 0.80f);
        uint idx = min(uint(t * 8.0f), 7u);
        return {uchar(cloudRamp[idx]), cloudCol};
    }

    return {' ', float3(0.0f)};
}
