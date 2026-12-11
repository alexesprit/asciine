#pragma once
#include <metal_stdlib>
using namespace metal;

// Mirrors the Swift CameraRay in Camera.swift. Near and far are forward depths.
struct CameraRay {
    float4 positionAndNear;
    float4 forwardAndFar;
    float4 firstCell;
    float4 stepX;
    float4 stepY;
};
static_assert(sizeof(CameraRay) == 80, "Match the Swift CameraRay layout");

/// Constructs a world-space ray through an integer cell index at its center.
/// Perspective rays share the eye. Orthographic rays use the supplied unit forward vector.
static inline void cameraCellRay(uint2 p, constant CameraRay &cam, thread float3 &origin, thread float3 &dir) {
    float3 displacement = cam.firstCell.xyz + float(p.x) * cam.stepX.xyz + float(p.y) * cam.stepY.xyz;
    bool ortho = cam.firstCell.w != 0.0f;
    origin = cam.positionAndNear.xyz + (ortho ? displacement : float3(0.0f));
    dir = ortho ? cam.forwardAndFar.xyz : normalize(cam.forwardAndFar.xyz + displacement);
}

/// Reconstructs a world point at an integer cell index sampled at its center.
/// Forward depth is measured along the camera axis in scene units. Perspective
/// scales the cell-plane displacement by depth. Orthographic shifts the origin.
static float3 cameraWorldPointAtForwardDepth(uint2 p, float depth, constant CameraRay &camera) {
    float3 displacement = camera.firstCell.xyz + float(p.x) * camera.stepX.xyz + float(p.y) * camera.stepY.xyz;
    return camera.positionAndNear.xyz + depth * camera.forwardAndFar.xyz
        + displacement * (camera.firstCell.w != 0.0f ? 1.0f : depth);
}
