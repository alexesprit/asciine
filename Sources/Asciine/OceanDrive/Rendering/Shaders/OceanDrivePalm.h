#pragma once
#include "Grid.h"

struct StreetVertex { float3 position; float4 attributes; uint tag; };

struct PalmFace { float3 normal; int part; uint twoSided; };
struct PalmPart { float4 pivotAndPhase, axisAndPhase; float inverseHeight; };

// Evaluate the Ocean Drive rig in world space for both Metal rendering techniques.
float3 posePalm(thread StreetVertex &v, PalmFace face, constant PalmPart &part, float4 wind) {
    float3 normal = face.normal;
    float t = wind.x;
    float strength = wind.y * smoothstep(0.0f, 2.0f, t);
    float phase = part.pivotAndPhase.w;
    float3 drift = strength * (0.10f + 0.027f * sin(0.68f * t + phase)) * float3(wind.z, 0, wind.w);
    float3 relative = v.position - part.pivotAndPhase.xyz;
    if (part.inverseHeight > 0.0f) {
        float3 slope = drift * part.inverseHeight;
        v.position += slope * relative.y;
        // Inverse transpose of the Y-dependent horizontal shear.
        normal.y -= dot(slope, normal);
    } else {
        float frondPhase = part.axisAndPhase.w;
        float response = dot(float3(wind.z, 0, wind.w), cross(float3(0,1,0), part.axisAndPhase.xyz));
        float angle = strength * response * (0.038f + 0.045f * sin(0.94f * t + frondPhase) + 0.018f * sin(1.39f * t + 2 * frondPhase));
        float halfCos;
        float3 q = part.axisAndPhase.xyz * sincos(0.5f * angle, halfCos);
        // Quaternion rotation minus identity, matching the CPU rest-position offset.
        v.position += drift + 2 * cross(q, cross(q, relative) + halfCos * relative);
        normal += 2 * cross(q, cross(q, normal) + halfCos * normal);
    }
    return normalize(normal);
}
