#ifndef ASCIINE_PATH_TRACE_DIFFUSE_GGX_H
#define ASCIINE_PATH_TRACE_DIFFUSE_GGX_H

struct GGXMaterialEvaluation {
    float3 projectedScatter;
    float pdf;
};

static bool hasGGXReflection(Material material) {
    return usesGGX && (material.mode == ggxMaterial || material.mode == diffuseGGXMaterial);
}

static float3 diffuseGGXPigment(Material material) {
    return material.mode == diffuseGGXMaterial ? material.pigment * (1.0f - material.ggx.xyz) : float3(0.0f);
}

static float diffuseGGXAttenuation(float cosine) {
    // 1 - (1 - cosine/2)^5, factored to preserve small positive grazing contributions.
    float t = 0.5f * cosine;
    float x = 1.0f - t, x2 = x * x;
    return t * (1.0f + x + x2 + x2 * x + x2 * x2);
}

struct DiffuseGGXProbabilities {
    float diffuse;
    float specular;
};

static DiffuseGGXProbabilities diffuseGGXProbabilities(float3 pigment, float3 f0, float outgoingAttenuation) {
    constexpr float3 luma = float3(0.2126f, 0.7152f, 0.0722f);
    float diffuse = dot(luma, pigment * outgoingAttenuation);
    float specular = dot(luma, 1.0f - (1.0f - f0) * outgoingAttenuation);
    if (!(diffuse > 0.0f)) return {0.0f, specular > 0.0f ? 1.0f : 0.0f};
    if (!(specular > 0.0f)) return {1.0f, 0.0f};
    // Use the nearest probability the 24-bit RNG can realize, with at least one
    // bin per positive lobe. The finite PDF and delta weight use the same masses.
    constexpr float bins = 16777216.0f;
    float count = clamp(round(bins * (diffuse / (diffuse + specular))), 1.0f, bins - 1.0f);
    return {count / bins, (bins - count) / bins};
}

static GGXMaterialEvaluation evaluateGGXMaterial(Material material, Hit hit, float3 view, float3 toward) {
    GGXEvaluation specular = evaluateGGX(material.ggx, hit.normal, hit.geometricNormal, view, toward);
    float3 pigment = diffuseGGXPigment(material);
    float3 projectedSpecular = specular.projectedScatter();
    if (!any(pigment > 0.0f)) return {projectedSpecular, specular.pdf};
    // Both lobes require the same hemispheres. The finite GGX pair-resolution
    // cutoff only clips the specular term and its PDF.
    if (!ggxAboveSurface(view, hit.normal, hit.geometricNormal)
        || !ggxAboveSurface(toward, hit.normal, hit.geometricNormal)) return {};
    float co = saturate(dot(hit.normal, view)), ci = saturate(dot(hit.normal, toward));
    float ao = diffuseGGXAttenuation(co), ai = diffuseGGXAttenuation(ci);
    DiffuseGGXProbabilities p = diffuseGGXProbabilities(pigment, material.ggx.xyz, ao);
    // The clipped VNDF PDF integrates to at most one and GGX clamps G2/G1 to one.
    // For unit directions, o·h = |o+i|/2 >= co/2, which bounds Schlick by
    // r = 1 - (1-F0) A(co). The delta has o·h = co and obeys the same bound.
    // The cosine-weighted integral of A(ci)/pi is 23/28. Thus diffuse integrates
    // to surface pigment * (1-r) or less after clipping, and total energy <= 1 per channel.
    float3 projectedDiffuse = pigment * ((28.0f / (23.0f * M_PI_F)) * ao * ai * ci);
    return {projectedDiffuse + projectedSpecular, p.diffuse * (ci / M_PI_F) + p.specular * specular.pdf};
}

static GGXSample drawGGX(float4 lobe, Hit hit, float3 view, thread uint &state) {
    float2 uniform = 0.0f;
    if (lobe.w > 0.0f) {
        uniform.x = random(state);
        uniform.y = random(state);
    }
    return sampleGGX(lobe, hit.normal, hit.geometricNormal, view, uniform);
}

static GGXSample sampleGGXMaterial(Material material, Hit hit, float3 view, thread uint &state) {
    float3 pigment = diffuseGGXPigment(material);
    if (!any(pigment > 0.0f)) return drawGGX(material.ggx, hit, view, state);
    if (!ggxAboveSurface(view, hit.normal, hit.geometricNormal)) return {};
    float ao = diffuseGGXAttenuation(saturate(dot(hit.normal, view)));
    DiffuseGGXProbabilities p = diffuseGGXProbabilities(pigment, material.ggx.xyz, ao);
    if (!(p.diffuse + p.specular > 0.0f)) return {};
    float3 toward;
    if (p.diffuse == 1.0f || (p.diffuse > 0.0f && random(state) < p.diffuse)) {
        toward = cosineDirection(hit.normal, state);
    } else {
        GGXSample specular = drawGGX(material.ggx, hit, view, state);
        if (!specular.valid) return {}; // A clipped proposal keeps its original sample denominator.
        if (material.ggx.w == 0.0f) return {specular.direction, specular.weight / p.specular, 0.0f, true};
        toward = specular.direction;
    }
    GGXMaterialEvaluation evaluation = evaluateGGXMaterial(material, hit, view, toward);
    if (!(evaluation.pdf > 0.0f) || !isfinite(evaluation.pdf)) return {};
    return {toward, evaluation.projectedScatter / evaluation.pdf, evaluation.pdf, true};
}

#endif
