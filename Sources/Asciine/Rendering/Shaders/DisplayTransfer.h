#pragma once
#include <metal_stdlib>

template <typename T>
static inline T encodeSRGB(T color) {
    color = metal::saturate(color);
    return metal::select(1.055f * metal::pow(color, T(1.0f / 2.4f)) - 0.055f, 12.92f * color, color <= 0.0031308f);
}
