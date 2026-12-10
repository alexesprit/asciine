// Surface scattering directions, lobe probabilities and solid-angle PDFs.
/// Draws a cosine-weighted direction about a unit normal using two random samples.
static float3 cosineDirection(float3 normal, thread uint &state) {
    float radius = sqrt(random(state));
    float theta = 6.28318530718f * random(state);
    float3 axis = abs(normal.y) < 0.99f ? float3(0, 1, 0) : float3(1, 0, 0);
    float3 tangent = normalize(cross(axis, normal));
    return tangent * (radius * cos(theta)) + cross(normal, tangent) * (radius * sin(theta))
        + normal * sqrt(1.0f - radius * radius);
}

static float3 mirrorDirection(Hit hit, float3 incoming) {
    float3 direction = reflect(incoming, hit.normal);
    return dot(direction, hit.geometricNormal) > 0.0f ? direction : reflect(incoming, hit.geometricNormal);
}

static float reflectionProbability(Material m, Hit hit, ray r, constant Lighting &lighting) {
    if (!m.variableGloss) return m.reflectivity;
    float grazing = 1.0f - saturate(dot(hit.normal, -r.direction));
    // Schlick-style approximation with an authored normal-incidence reflectance.
    float fresnel = 0.035f + 0.965f * grazing * grazing * grazing * grazing * grazing;
    return lighting.glossCoverage * fresnel;
}

static float3 diffusePigment(Material m, constant Lighting &lighting) {
    return m.variableGloss ? m.pigment * (1.0f - lighting.glossDarkening * lighting.glossCoverage) : m.pigment;
}

static float thinTransmission(Material material) {
    return usesThinTransmission ? float(material.thinTransmission) / 65535.0f : 0.0f;
}

// A smoothly shaded lobe must still face the same side of the triangle.
static float signedDiffuseCosine(Hit hit, float3 direction) {
    float shading = dot(hit.normal, direction);
    float geometry = dot(hit.geometricNormal, direction);
    return ((shading > 0.0f && geometry > 0.0f) || (shading < 0.0f && geometry < 0.0f)) ? shading : 0.0f;
}

static float diffuseSideWeight(float cosine, float transmission) {
    return cosine > 0.0f ? 1.0f - transmission : transmission;
}

static float glossExponent(constant Lighting &lighting) {
    float roughness = mix(lighting.dryRoughness, lighting.glossRoughness, lighting.glossCoverage);
    return 2.0f / (roughness * roughness) - 2.0f;
}

static float3 glossyDirection(float3 axis, float exponent, thread uint &state) {
    float z = pow(random(state), 1.0f / (exponent + 1.0f));
    float radius = sqrt(max(0.0f, 1.0f - z * z));
    float theta = 2.0f * M_PI_F * random(state);
    float3 tangent = normalize(cross(abs(axis.y) < 0.99f ? float3(0, 1, 0) : float3(1, 0, 0), axis));
    return tangent * (radius * cos(theta)) + cross(axis, tangent) * (radius * sin(theta)) + axis * z;
}

// Both terms include the probability of choosing their lobe. An ideal mirror has no finite density.
static float2 bsdfPDF(Material material, Hit hit, ray r, float3 toward, constant Lighting &lighting) {
    float cosine = max(0.0f, dot(hit.normal, toward));
    float reflection = reflectionProbability(material, hit, r, lighting);
    float transmission = thinTransmission(material);
    float diffuseCosine = cosine;
    if (transmission > 0.0f) {
        float signedCosine = signedDiffuseCosine(hit, toward);
        diffuseCosine = abs(signedCosine) * diffuseSideWeight(signedCosine, transmission);
    }
    float diffuse = (1.0f - reflection) * diffuseCosine / M_PI_F;
    float glossy = 0.0f;
    if (material.variableGloss && reflection > 0.0f && cosine > 0.0f) {
        float alignment = dot(mirrorDirection(hit, r.direction), toward);
        if (alignment > 0.0f) {
            float exponent = glossExponent(lighting);
            glossy = reflection * (exponent + 1.0f) * pow(alignment, exponent) / (2.0f * M_PI_F);
        }
    }
    return float2(diffuse, glossy);
}

static float glossWeight(Hit hit, ray r, float3 toward) {
    float cosIn = saturate(dot(-r.direction, hit.normal));
    float cosOut = saturate(dot(toward, hit.normal));
    return cosOut / max(0.000001f, max(cosIn, cosOut));
}

static float dielectricReflectance(float from, float to, float cosine, float cosineT) {
    float s = (from * cosine - to * cosineT) / (from * cosine + to * cosineT);
    float p = (to * cosine - from * cosineT) / (to * cosine + from * cosineT);
    return 0.5f * (s * s + p * p);
}

/// Samples the exact unpolarized Fresnel probability for an ideal interface.
/// Total internal reflection consumes no random sample. The caller applies the
/// radiance-mode squared index ratio when transmitted is true.
static float3 dielectricDirection(float3 incoming, float3 normal, float from, float to,
                                  thread uint &state, thread bool &transmitted) {
    float eta = from / to;
    float cosine = saturate(-dot(incoming, normal));
    float sineT2 = eta * eta * (1.0f - cosine * cosine);
    transmitted = false;
    if (sineT2 >= 1.0f) return reflect(incoming, normal);
    float cosineT = sqrt(1.0f - sineT2);
    if (random(state) < dielectricReflectance(from, to, cosine, cosineT)) return reflect(incoming, normal);
    transmitted = true;
    return normalize(eta * incoming + (eta * cosine - cosineT) * normal);
}
