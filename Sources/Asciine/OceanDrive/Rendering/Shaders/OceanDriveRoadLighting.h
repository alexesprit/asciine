#pragma once

struct RoadSpot { float4 positionAndRange, directionAndOuterCos, intensityAndInnerCos; };
// Mirrors OceanDriveRoadLighting.swift. OceanDriveGPU.bindResolve supplies buffer 5.
struct RasterRoadLighting {
    float4 eyeAndExposure;
    float3 firstRay, stepX, stepY;
    uint lightCount;
    float crest, grade;
    uint headlightCount;
};
static_assert(sizeof(RasterRoadLighting) == 80 && sizeof(RoadSpot) == 48, "Match the Swift light buffers");
static_assert(__builtin_offsetof(RasterRoadLighting, headlightCount) == 76, "Match the Swift headlight count");

// CPU counterpart: RasterRoadLighting.reflectedLight.
static float3 vehicleLightOnRoad(uint2 cell, float depth, float3 albedo,
                                 constant RasterRoadLighting &road, const device RoadSpot *spots, uint lightCount) {
    float3 ray = road.firstRay + float(cell.x) * road.stepX + float(cell.y) * road.stepY;
    float3 point = road.eyeAndExposure.xyz + depth * ray;
    float3 normal = point.x > road.crest ? normalize(float3(road.grade, 1, 0)) : float3(0, 1, 0);
    float3 incoming = 0.0f;
    for (uint i = 0; i < lightCount; ++i) {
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
