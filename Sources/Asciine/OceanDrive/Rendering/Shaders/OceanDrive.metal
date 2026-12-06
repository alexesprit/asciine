#include "Grid.h"
#include "CameraConstants.h"
#include "OceanDriveConstants.h"

#include "OceanDrivePalm.h"
#include "OceanDriveRain.h"

struct StreetVertex { float3 position, normal; float4 attributes; uint tag; int part; ushort twoSided, headlight; float paintFactor; };
struct VehiclePose { float3 origin; float3x3 rotation; };
struct CarDraw { VehiclePose pose; uint owner; float tailIntensity, lampGain; float3 paint; float4 headlightColor; };
vertex SurfaceVaryings oceanDrive_v2_vertex(uint i [[vertex_id]], constant float4x4 &matrix [[buffer(0)]],
                                        device const StreetVertex *vertices [[buffer(1)]], constant float4 &wind [[buffer(2)]],
                                        constant PalmPart *parts [[buffer(4)]],
                                        constant CarDraw &car [[buffer(5)]], constant float4 &light [[buffer(6)]],
                                        constant float4 &tint [[buffer(7)]], constant float4 &emission [[buffer(8)]]) {
    StreetVertex v = vertices[i];
    float3 n = v.normal;
    if (v.part >= 0) n = posePalm(v.position, n, parts[v.part], wind);
    if (car.owner != 0) {
        uint finish = v.tag & 255u;
        if (finish == OCEAN_TAIL_LAMP) {
            finish = OCEAN_NEON;
            v.attributes.w = car.tailIntensity;
        } else if (v.headlight) {
            v.attributes.w *= car.lampGain;
            if (car.headlightColor.w > 0) v.attributes.rgb = car.headlightColor.rgb;
        }
        v.tag = (car.owner << 8) | finish;
        if (v.paintFactor > 0) v.attributes.rgb = car.paint * v.paintFactor;
        v.position = car.pose.origin + car.pose.rotation * v.position;
        n = car.pose.rotation * v.normal;
    }
    uint finish = v.tag & 255u;
    if (finish == OCEAN_NEON) {
        v.attributes.w *= car.owner ? emission.y : emission.x;
    } else if (finish == OCEAN_CANOPY_LAMP) {
        v.tag = (v.tag & ~255u) | OCEAN_NEON;
        v.attributes.w = emission.z;
    } else if (finish == OCEAN_WINDOW) {
        v.attributes.w = tint.w;
    } else {
        float cosine = dot(n, light.xyz);
        v.attributes.w = light.w + 0.52f * (v.twoSided ? abs(cosine) : max(0.0f, cosine));
        v.attributes.rgb *= tint.rgb;
    }
    float4 p = matrix * float4(v.position, 1);
    // Hardware clips near crossings and interpolates reciprocal W.
    return {float4(p.xy, p.w - ASCIINE_NEAR_DISTANCE, p.w), v.attributes, v.tag};
}

struct StreetSample { float4 attributes [[color(0)]]; uint tag [[color(1)]]; float depth [[depth(any)]]; };
fragment StreetSample oceanDrive_v2_fragment(SurfaceVaryings v [[stage_in]]) {
    return {v.attributes, v.tag, 1.0f / (64.0f * v.position.w)};
}

struct RoadSpot { float4 positionAndRange, directionAndOuterCos, intensityAndInnerCos; };
struct RasterRoadLighting {
    float4 eyeAndExposure;
    float3 firstRay, stepX, stepY;
    uint lightCount;
    float crest, grade;
};
static_assert(sizeof(RasterRoadLighting) == 80 && sizeof(RoadSpot) == 48, "Match the Swift light buffers");

static float3 vehicleLightOnRoad(uint2 cell, float depth, float3 albedo,
                                 constant RasterRoadLighting &road, const device RoadSpot *spots) {
    float3 ray = road.firstRay + float(cell.x) * road.stepX + float(cell.y) * road.stepY;
    float3 point = road.eyeAndExposure.xyz + depth * ray;
    float3 normal = point.x > road.crest ? normalize(float3(road.grade, 1, 0)) : float3(0, 1, 0);
    float3 incoming = 0.0f;
    for (uint i = 0; i < road.lightCount; ++i) {
        RoadSpot spot = spots[i];
        float3 offset = spot.positionAndRange.xyz - point;
        float distanceSquared = dot(offset, offset);
        float rangeSquared = spot.positionAndRange.w * spot.positionAndRange.w;
        if (distanceSquared < 0.000004f || distanceSquared >= rangeSquared) continue;
        float3 toward = offset * rsqrt(distanceSquared);
        float cosine = dot(-toward, spot.directionAndOuterCos.xyz);
        if (cosine <= spot.directionAndOuterCos.w) continue;
        float cone = smoothstep(spot.directionAndOuterCos.w, spot.intensityAndInnerCos.w, cosine);
        float fade = 1.0f - distanceSquared / rangeSquared;
        float weight = max(0.0f, dot(normal, toward)) * cone * fade * fade / max(distanceSquared, 0.01f);
        incoming += spot.intensityAndInnerCos.rgb * weight;
    }
    float3 reflected = albedo * incoming;
    return reflected * (road.eyeAndExposure.w / (1.0f + max(reflected.r, max(reflected.g, reflected.b))));
}

struct WetFootprint { float4 ellipse; float4 color; };
kernel void oceanDrive_resolve(texture2d<float, access::write> cells [[texture(0)]],
                             texture2d<float, access::write> glow [[texture(1)]],
                             texture2d<float, access::read> attrs [[texture(2)]],
                             texture2d<uint, access::read> tags [[texture(3)]],
                             constant uint4 &weather [[buffer(0)]], constant WetFootprint *lights [[buffer(1)]],
                             constant float &wetness [[buffer(2)]], constant uint &count [[buffer(3)]],
                             constant float4 *births [[buffer(4)]], constant RasterRoadLighting &road [[buffer(5)]],
                             const device RoadSpot *spots [[buffer(6)]], depth2d<float, access::read> depth [[texture(4)]],
                             uint2 p [[thread_position_in_grid]]) {
    if (any(p >= uint2(cells.get_width(), cells.get_height()))) return;
    float4 a = attrs.read(p);
    uint finish = tags.read(p).x & 255u;
    constexpr char ramp[] = ".:-=+*#%@";
    uchar glyph = ' ';
    switch (finish) {
        case 0: break;
        case 2: glyph = '.'; break;
        case 4: glyph = ':'; break;
        case 5: glyph = '#'; break;
        case 6: glyph = '@'; break;
        case 8: glyph = '='; break;
        default: glyph = ramp[uint(saturate(a.w) * 8.0f)];
    }
    float3 color = finish ? a.rgb * a.w : float3(0);
    if (road.lightCount && finish == 2u) {
        float3 reflected = vehicleLightOnRoad(p, 64.0f * depth.read(p), a.rgb, road, spots);
        color += reflected;
        float peak = max(reflected.r, max(reflected.g, reflected.b));
        glyph = ramp[uint(saturate(peak / 0.85f) * 7)];
    }
    if (wetness > 0 && finish == 2u) {
        float3 reflected(0);
        float ripple = float((p.y * 0x85EBCA6Bu ^ p.y * p.y * 0x27D4EB2Du) >> 24) / 255;
        for (uint i = 0; i < weather.w; ++i) {
            float4 e = lights[i].ellipse;
            float2 d = (float2(p) + 0.5f - e.xy) * e.zw;
            float weight = max(0.0f, 1.0f - dot(d, d));
            if (lights[i].color.w > 0) {
                if (d.y <= -0.22f || d.y >= 1 || (d.y >= 0.15f && ripple <= 0.18f)) continue;
                float across = abs(d.x + (ripple - 0.5f) * 0.65f);
                float band = saturate((0.6f + ripple * 0.75f - across) * 2);
                weight = band * min(1 + d.y / 0.22f, 1 - d.y) * (0.85f + 0.5f * ripple);
            }
            reflected += lights[i].color.rgb * weight;
        }
        float grain = float((p.x * 13u ^ p.y * 83u ^ p.x * p.y) & 7u) / 7.0f;
        color = color * (1 - 0.34f * wetness) + reflected * (wetness * (0.22f + grain * 0.67f));
        if (wetness * max(reflected.r, max(reflected.g, reflected.b)) > 0.13f) glyph = grain > 0.55f ? '=' : '-';
    }
    if (finish == 0u || finish == 2u) {
        addOceanRain(p, weather.xyz, count, births, color, glyph);
    }
    writeGlyph({glyph, color}, p, cells);
    bool emissive = finish == OCEAN_WINDOW || finish == OCEAN_NEON;
    float weight = emissive ? smoothstep(OCEAN_BLOOM_THRESHOLD, 1.0f, max(color.r, max(color.g, color.b))) : 0.0f;
    glow.write(float4(color * weight, 0), p);
}
