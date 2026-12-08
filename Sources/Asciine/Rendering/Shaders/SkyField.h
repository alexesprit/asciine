#pragma once
#include <metal_stdlib>
using namespace metal;

struct CameraRay {
    float4 positionAndNear;
    float4 forwardAndFar;
    float4 firstCell;
    float4 stepX;
    float4 stepY;
};
static_assert(sizeof(CameraRay) == 80, "Match the Swift CameraRay layout");

struct SkyField {
    float4 skyLow;              // rgb = horizon color, w = enabled (> 0.5)
    float4 skyHigh;             // rgb = zenith color, w = horizon gradient power
    float4 horizonTint;         // rgb = horizon glow color, w = glow strength
    float4 cloudLayout;         // x = altitude, y = world scale, zw = cloud offset
    float4 cloudShape;          // x = coverage, y = density, z = horizon fade, w = shadow strength
    float4 cloudLitColor;       // rgb = lit cloud color, w = forward scatter strength
    float4 cloudShadowColor;    // rgb = shaded cloud underside color, w = unused
    float4 disk0DirAndCos;      // xyz = primary direction (Sun), w = cos(angularRadius)
    float4 disk0ColorAndGlow;   // rgb = primary disk color, w = halo softness (<= 0 disables)
    float4 disk1DirAndCos;      // xyz = secondary direction (Moon), w = cos(angularRadius)
    float4 disk1ColorAndPhase;  // rgb = secondary disk color, w = phase in [0, 1) (< 0 disables)
};
static_assert(sizeof(SkyField) == 176, "Match the Swift SkyField layout");

static inline float skyHash01(int x, int y) {
    uint h = uint(x) * 0x85EBCA6Bu ^ uint(y) * 0xC2B2AE35u;
    h ^= h >> 15;
    h *= 0x2C1B3C6Du;
    h ^= h >> 12;
    h *= 0x297A2D39u;
    h ^= h >> 15;
    return float(h >> 8) / 16777216.0f;
}

static inline float skyVNoise(float x, float y) {
    float xi = floor(x), yi = floor(y);
    float fx = x - xi, fy = y - yi;
    float u = fx * fx * (3.0f - 2.0f * fx);
    float v = fy * fy * (3.0f - 2.0f * fy);
    int ix = int(xi), iy = int(yi);
    float a = mix(skyHash01(ix, iy), skyHash01(ix + 1, iy), u);
    float b = mix(skyHash01(ix, iy + 1), skyHash01(ix + 1, iy + 1), u);
    return mix(a, b, v);
}

// Bandlimited 3-octave value-noise fBm with non-orthogonal rotations for natural cloud silhouettes.
static inline float skyCloudFBM(float2 uv) {
    float n0 = skyVNoise(uv.x, uv.y);
    // Rotate octave 2 by ~37 deg and scale by 2.07.
    float2 uv1 = float2(uv.x * 1.653f - uv.y * 1.246f, uv.x * 1.246f + uv.y * 1.653f) + float2(13.7f, -7.3f);
    float n1 = skyVNoise(uv1.x, uv1.y);
    // Rotate octave 3 by ~71 deg and scale by 4.19.
    float2 uv2 = float2(uv.x * 1.364f - uv.y * 3.962f, uv.x * 3.962f + uv.y * 1.364f) + float2(-29.1f, 19.4f);
    float n2 = skyVNoise(uv2.x, uv2.y);
    return 0.56f * n0 + 0.29f * n1 + 0.15f * n2;
}

static inline void cameraCellRay(uint2 p, constant CameraRay &cam, thread float3 &origin, thread float3 &dir) {
    float3 displacement = cam.firstCell.xyz + float(p.x) * cam.stepX.xyz + float(p.y) * cam.stepY.xyz;
    bool ortho = cam.firstCell.w != 0.0f;
    origin = cam.positionAndNear.xyz + (ortho ? displacement : float3(0.0f));
    dir = ortho ? cam.forwardAndFar.xyz : normalize(cam.forwardAndFar.xyz + displacement);
}

struct SkyCloudSample {
    float alpha;
    float shape;
    float fbm;
    float horizonFade;
};

struct SkySolarSample {
    float disc;
    float halo;
    float3 color;
};

struct SkyLunarSample {
    float body;
    float halo;
    float3 color;
};

static inline SkyCloudSample skyCloudSample(float3 origin, float3 dir, constant SkyField &sky) {
    float coverage = sky.cloudShape.x;
    float density = sky.cloudShape.y;
    float height = sky.cloudLayout.x - origin.y;
    if (coverage <= 0.001f || density <= 0.001f || height <= 0.0f || dir.y <= 0.005f) {
        return {0.0f, 0.0f, 0.5f, 0.0f};
    }
    float t = min(height / max(dir.y, 0.005f), 2400.0f);
    float2 worldXZ = origin.xz + dir.xz * t + sky.cloudLayout.zw;
    float2 uv = worldXZ * sky.cloudLayout.y;
    // Mild low-frequency warp softens rectilinear grid artifacts without adding high-frequency flicker.
    float warp = skyVNoise(uv.x * 0.55f + 5.2f, uv.y * 0.55f - 3.8f) - 0.5f;
    float fbm = skyCloudFBM(uv + float2(warp * 0.45f, -warp * 0.35f));
    float threshold = mix(0.84f, 0.14f, coverage);
    float softness = mix(0.16f, 0.32f, coverage);
    float shape = smoothstep(threshold - softness, threshold + softness, fbm);
    float horizonFade = smoothstep(0.015f, max(0.04f, sky.cloudShape.z), dir.y);
    float alpha = saturate(shape * (0.28f + 0.72f * density) * horizonFade);
    return {alpha, shape, fbm, horizonFade};
}

static inline float2 skyCloudDensity(float3 origin, float3 dir, constant SkyField &sky) {
    SkyCloudSample s = skyCloudSample(origin, dir, sky);
    return float2(s.alpha, s.shape);
}

static inline float3 skyCloudShadeColor(float3 dir, float shape, constant SkyField &sky) {
    float density = sky.cloudShape.y;
    float shade = saturate(0.24f + 0.76f * (1.0f - shape * (0.45f + 0.45f * density)));
    float3 cloudCol = mix(sky.cloudShadowColor.rgb, sky.cloudLitColor.rgb, shade);
    // Subtle forward-scattering silver lining near primary light direction.
    if (sky.cloudLitColor.w > 0.0f) {
        float sunAlign = max(0.0f, dot(dir, sky.disk0DirAndCos.xyz));
        float silver = pow(sunAlign, 6.0f) * sky.cloudLitColor.w * (1.0f - 0.5f * shape);
        cloudCol += sky.cloudLitColor.rgb * silver;
    }
    return cloudCol;
}

static inline float skyCloudTransmittance(float3 point, float3 lightDir, constant SkyField &sky) {
    float strength = sky.cloudShape.w;
    if (sky.skyLow.w <= 0.5f || strength <= 0.001f) return 1.0f;
    float2 cloud = skyCloudDensity(point, lightDir, sky);
    return 1.0f - saturate(cloud.x * strength);
}

static inline SkySolarSample skySolarSample(float3 dir, constant SkyField &sky) {
    float horizonClip = smoothstep(-0.02f, 0.03f, dir.y);
    if (horizonClip <= 0.0f || sky.disk0ColorAndGlow.w <= 0.0f || !any(sky.disk0ColorAndGlow.rgb > 0.0f)) {
        return {0.0f, 0.0f, float3(0.0f)};
    }
    float3 d0 = sky.disk0DirAndCos.xyz;
    float cosAngle = dot(dir, d0);
    if (cosAngle <= 0.0f) return {0.0f, 0.0f, float3(0.0f)};
    float sinR = sqrt(max(1e-6f, 1.0f - sky.disk0DirAndCos.w * sky.disk0DirAndCos.w));
    float3 perp = dir - d0 * cosAngle;
    float r = length(perp) / sinR;
    float disc = (1.0f - smoothstep(0.68f, 1.08f, r)) * horizonClip;
    float halo = exp(-r * r * 0.22f) * sky.disk0ColorAndGlow.w * horizonClip;
    return {disc, halo, sky.disk0ColorAndGlow.rgb};
}

static inline SkyLunarSample skyLunarSample(float3 dir, constant SkyField &sky) {
    float horizonClip = smoothstep(-0.02f, 0.03f, dir.y);
    if (horizonClip <= 0.0f || sky.disk1ColorAndPhase.w < 0.0f || !any(sky.disk1ColorAndPhase.rgb > 0.0f)) {
        return {0.0f, 0.0f, float3(0.0f)};
    }
    float3 d1 = sky.disk1DirAndCos.xyz;
    float cosAngle = dot(dir, d1);
    if (cosAngle <= 0.0f) return {0.0f, 0.0f, float3(0.0f)};
    float sinR = sqrt(max(1e-6f, 1.0f - sky.disk1DirAndCos.w * sky.disk1DirAndCos.w));
    float3 upRef = abs(d1.y) < 0.99f ? float3(0.0f, 1.0f, 0.0f) : float3(1.0f, 0.0f, 0.0f);
    float3 tangent = normalize(cross(upRef, d1));
    float3 bitangent = cross(d1, tangent);
    float3 perp = dir - d1 * cosAngle;
    float2 local = float2(dot(perp, tangent), dot(perp, bitangent)) / sinR;
    float r2 = dot(local, local);
    float phi = sky.disk1ColorAndPhase.w * 6.28318530718f;
    float litFraction = 0.5f * (1.0f - cos(phi));
    float litGate = smoothstep(0.005f, 0.04f, litFraction);
    float body = 0.0f;
    if (r2 < 1.15f && litGate > 0.0f) {
        float edge = 1.0f - smoothstep(0.80f, 1.05f, sqrt(r2));
        float z = sqrt(max(0.0f, 1.0f - min(r2, 1.0f)));
        float3 sphereN = float3(local.x, local.y, z);
        float3 phaseL = normalize(float3(sin(phi), 0.10f * sin(phi), -cos(phi)));
        float phaseLit = smoothstep(-0.06f, 0.18f, dot(sphereN, phaseL)) * litGate;
        float mare = 0.86f + 0.14f * skyVNoise(local.x * 2.6f + 4.1f, local.y * 2.6f - 2.3f);
        float earthshine = 0.008f * smoothstep(0.02f, 0.15f, litFraction);
        body = (earthshine + (1.0f - earthshine) * phaseLit) * mare * edge * horizonClip;
    }
    float halo = exp(-r2 * 0.28f) * 0.24f * litFraction * horizonClip;
    return {body, halo, sky.disk1ColorAndPhase.rgb};
}

static inline float3 skyDiskContribution(float3 dir, constant SkyField &sky) {
    SkySolarSample solar = skySolarSample(dir, sky);
    SkyLunarSample lunar = skyLunarSample(dir, sky);
    return solar.color * (solar.disc + solar.halo) + lunar.color * (lunar.body + lunar.halo);
}

static inline float3 sampleSkyField(float3 origin, float3 dir, constant SkyField &sky, bool includeDisks) {
    float up = saturate(dir.y);
    float gradPower = max(0.05f, sky.skyHigh.w);
    float3 col = mix(sky.skyLow.rgb, sky.skyHigh.rgb, pow(up, gradPower));
    float horizonBand = pow(max(0.0f, 1.0f - up), 4.0f) * sky.horizonTint.w;
    col += sky.horizonTint.rgb * horizonBand;
    if (dir.y < 0.0f) {
        col *= 1.0f - 0.35f * saturate(-dir.y);
    }

    if (includeDisks) {
        col += skyDiskContribution(dir, sky);
    }

    SkyCloudSample cloud = skyCloudSample(origin, dir, sky);
    if (cloud.alpha > 0.001f) {
        float3 cloudCol = skyCloudShadeColor(dir, cloud.shape, sky);
        col = mix(col, cloudCol, cloud.alpha);
    }
    return max(float3(0.0f), col);
}
