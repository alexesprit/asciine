#include <metal_stdlib>
using namespace metal;
#include "PathTraceGGX.h"

struct Input { float4 lobe, normal, geometry, view, toward, uniform; };
struct Output { float4 direction, weight, evaluation, distribution; };

kernel void probeGGX(const device Input *input [[buffer(0)]], device Output *output [[buffer(1)]],
                     uint id [[thread_position_in_grid]]) {
    Input x = input[id];
    GGXSample sample = sampleGGX(x.lobe, x.normal.xyz, x.geometry.xyz, x.view.xyz, x.uniform.xy);
    GGXEvaluation evaluation = evaluateGGX(x.lobe, x.normal.xyz, x.geometry.xyz, x.view.xyz, x.toward.xyz);
    float ch = dot(x.normal.xyz, x.toward.xyz);
    float distribution = x.lobe.w > 0.0f && ch > 0.0f
        ? ggxDistribution(x.lobe.w, x.normal.xyz, x.toward.xyz, ch) : 0.0f;
    output[id] = {float4(sample.direction, sample.pdf), float4(sample.weight, float(sample.valid)),
                  float4(evaluation.projectedScatter(), evaluation.pdf), float4(distribution)};
}
