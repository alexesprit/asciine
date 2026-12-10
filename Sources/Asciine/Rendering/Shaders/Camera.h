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

// Perspective rays share an origin. Orthographic rays share a direction.
static inline void cameraCellRay(uint2 p, constant CameraRay &cam, thread float3 &origin, thread float3 &dir) {
    float3 displacement = cam.firstCell.xyz + float(p.x) * cam.stepX.xyz + float(p.y) * cam.stepY.xyz;
    bool ortho = cam.firstCell.w != 0.0f;
    origin = cam.positionAndNear.xyz + (ortho ? displacement : float3(0.0f));
    dir = ortho ? cam.forwardAndFar.xyz : normalize(cam.forwardAndFar.xyz + displacement);
}
