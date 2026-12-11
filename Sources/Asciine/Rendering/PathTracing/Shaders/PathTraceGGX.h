#ifndef ASCIINE_PATH_TRACE_GGX_H
#define ASCIINE_PATH_TRACE_GGX_H

struct GGXEvaluation {
    float3 weight;
    float pdf;

    float3 projectedScatter() const { return weight * pdf; }
};

struct GGXSample {
    float3 direction;
    float3 weight;
    // Inverse steradians for a finite continuation, zero for a weighted delta.
    float pdf;
    bool valid;
};

// Directions point away from the surface and are unit world-space vectors.
// The shading frame supplies projected solid angle; geometry clips its support.
static bool ggxAboveSurface(float3 direction, float3 normal, float3 geometry) {
    return all(isfinite(direction)) && all(isfinite(normal)) && all(isfinite(geometry))
        && dot(normal, direction) > 0.0f && dot(geometry, direction) > 0.0f;
}

static float3 ggxNormalize(float3 v) {
    // Scale before squaring so near-opposite directions can still define a facet.
    float scale = max(abs(v.x), max(abs(v.y), abs(v.z)));
    return scale > 0.0f ? normalize(v / scale) : float3(0.0f);
}

static float3 ggxFresnel(float3 f0, float cosine) {
    float x = 1.0f - saturate(cosine);
    float x2 = x * x;
    return f0 + (1.0f - f0) * (x2 * x2 * x);
}

static float ggxDistribution(float alpha, float3 normal, float3 facet, float cosine) {
    float3 transverse = cross(normal, facet);
    float axis = alpha * cosine;
    float denominator = dot(transverse, transverse) + axis * axis;
    float ratio = alpha / denominator;
    return ratio * ratio / M_PI_F;
}

// Smith q = c * (1 + 2 Lambda). The cross product gives the tangential length
// without subtracting nearly equal numbers near the normal.
static float ggxSmithQ(float alpha, float3 normal, float3 direction, float cosine) {
    float3 transverse = alpha * cross(normal, direction);
    return sqrt(cosine * cosine + dot(transverse, transverse));
}

static GGXEvaluation ggxEvaluateFacet(float4 lobe, float3 normal, float3 view, float3 toward, float3 facet,
                                     float facetCosine) {
    float ch = saturate(dot(normal, facet));
    if (!(ch > 0.0f)) return {};
    float co = saturate(dot(normal, view));
    float ci = saturate(dot(normal, toward));
    float qo = ggxSmithQ(lobe.w, normal, view, co);
    float qi = ggxSmithQ(lobe.w, normal, toward, ci);
    // The visible-normal density includes o·h. The reflection Jacobian cancels
    // that factor and contributes 1/4, leaving D / [2(c_o + q_o)].
    float viewSum = co + qo;
    float pdf = ggxDistribution(lobe.w, normal, facet, ch) / (2.0f * viewSum);
    // G2 / G1 with height correlation. Scale the cosines before multiplying
    // to keep the ratio well defined when both directions approach grazing.
    float scale = max(co, ci);
    float o = co / scale, i = ci / scale;
    float ratio = (i * viewSum) / (i * qo + o * qi);
    if (!(pdf > 0.0f) || !isfinite(pdf) || !isfinite(ratio)) return {};
    float3 weight = ggxFresnel(lobe.xyz, facetCosine) * min(ratio, 1.0f);
    return {weight, pdf};
}

// Transverse direction rounding is amplified by 1/|view + toward| when
// reconstructing the facet. The peak angular log-D slope is proportional to
// (1 - alpha²)/alpha. Use the same symmetric Float32 support for both proposals.
static bool ggxResolvedPair(float alpha, float halfChord) {
    return alpha * halfChord >= (32.0f * FLT_EPSILON) * (1.0f - alpha * alpha);
}

static GGXEvaluation evaluateGGX(float4 lobe, float3 normal, float3 geometry, float3 view, float3 toward) {
    if (!(lobe.w > 0.0f) || !all(isfinite(lobe)) || !ggxAboveSurface(view, normal, geometry)
        || !ggxAboveSurface(toward, normal, geometry)) return {};
    float3 sum = view + toward;
    // For unit directions the half-chord is o·h. Near opposition it avoids
    // testing the sign of a cancellation-dominated dot with the rounded facet.
    float halfChord = 0.5f * length(sum);
    if (!ggxResolvedPair(lobe.w, halfChord)) return {};
    return ggxEvaluateFacet(lobe, normal, view, toward, ggxNormalize(sum), halfChord);
}

// Heitz's 2018 projected-disk construction in the stretched view frame.
static float3 sampleGGXVisibleNormal(float alpha, float3 view, float2 uniform) {
    float3 stretched = normalize(float3(alpha * view.xy, view.z));
    float3 t1 = any(stretched.xy != 0.0f)
        ? ggxNormalize(float3(-stretched.y, stretched.x, 0.0f)) : float3(1, 0, 0);
    float3 t2 = cross(stretched, t1);
    float radius = sqrt(uniform.x);
    float angle = 2.0f * M_PI_F * uniform.y;
    float x = radius * cos(angle);
    float s = 0.5f * (1.0f + stretched.z);
    float y = (1.0f - s) * sqrt(max(0.0f, 1.0f - x * x)) + s * radius * sin(angle);
    float z = sqrt(max(0.0f, 1.0f - x * x - y * y));
    float3 m = x * t1 + y * t2 + z * stretched;
    return ggxNormalize(float3(alpha * m.xy, max(0.0f, m.z)));
}

static GGXSample sampleGGX(float4 lobe, float3 normal, float3 geometry, float3 view, float2 uniform) {
    if (lobe.w < 0.0f || !all(isfinite(lobe)) || !ggxAboveSurface(view, normal, geometry)) return {};
    if (lobe.w == 0.0f) {
        float cosine = dot(normal, view);
        float3 toward = reflect(-view, normal);
        if (!ggxAboveSurface(toward, normal, geometry)) return {};
        return {toward, ggxFresnel(lobe.xyz, cosine), 0.0f, true};
    }
    float3 axis = abs(normal.y) < 0.99f ? float3(0, 1, 0) : float3(1, 0, 0);
    float3 tangent = normalize(cross(axis, normal));
    float3 bitangent = cross(normal, tangent);
    float3 localView(dot(tangent, view), dot(bitangent, view), dot(normal, view));
    float3 localFacet = sampleGGXVisibleNormal(lobe.w, localView, uniform);
    float3 facet = ggxNormalize(localFacet.x * tangent + localFacet.y * bitangent + localFacet.z * normal);
    float facetCosine = dot(view, facet);
    if (!(facetCosine > 0.0f)) return {};
    float3 toward = normalize(fma(float3(2.0f * facetCosine), facet, -view));
    // A clipped reflection is a null event in the original sample denominator.
    if (!ggxAboveSurface(toward, normal, geometry) || !ggxResolvedPair(lobe.w, 0.5f * length(view + toward))) return {};
    GGXEvaluation evaluation = ggxEvaluateFacet(lobe, normal, view, toward, facet, facetCosine);
    return {toward, evaluation.weight, evaluation.pdf, evaluation.pdf > 0.0f};
}

#endif
