#pragma once
#include <metal_stdlib>

/// Mirrors SpotLight.swift. OceanDriveGPU.bindResolve uploads buffer 6.
/// PathTracer.encode uploads buffer 11 for path_trace_v3.
struct SpotLight {
    metal::float4 positionAndRange;
    metal::float4 directionAndOuterCos;
    metal::float4 intensityAndInnerCos;
};
static_assert(sizeof(SpotLight) == 48
    && __builtin_offsetof(SpotLight, positionAndRange) == 0
    && __builtin_offsetof(SpotLight, directionAndOuterCos) == 16
    && __builtin_offsetof(SpotLight, intensityAndInnerCos) == 32, "Match the Swift spotlight record");
