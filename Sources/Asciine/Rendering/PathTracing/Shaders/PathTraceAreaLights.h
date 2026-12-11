// Emitted radiance and both MIS strategies for emissive triangle transport.
// TraceAreaLights.prepare in Swift builds the integer CDF searched here.
// This factor modulates radiance, not intensity. Geometric cosines stay in transport/PDFs.
static float angularEmission(Material material, float3 normal, float3 tangent, float3 outgoing) {
    if (dot(normal, outgoing) <= 0.0f) return 0.0f;
    tangent = normalize(tangent - normal * dot(normal, tangent));
    float4 lobe = material.emissionLobe;
    float3 axis = lobe.x * normal + lobe.y * tangent;
    float3 transverse = lobe.x * tangent - lobe.y * normal;
    float alignment = max(0.0f, dot(outgoing, axis));
    float across = dot(outgoing, transverse);
    return material.emissionTangent.w * pow(alignment, lobe.z) * exp(-lobe.w * across * across);
}

static float3 emission(Material material, constant Lighting &lighting, float2 instanceGains,
                       float3 normal, float3 tangent, float3 outgoing) {
    if (!material.emissionChannel) return float3(0.0f);
    float3 emitted = material.pigment * lighting.emissionScale[material.emissionChannel - 1];
    if (material.instanceEmission) emitted *= instanceGains[material.instanceEmission - 1];
    return material.emissionTangent.w > 0.0f ? emitted * angularEmission(material, normal, tangent, outgoing) : emitted;
}

static float3 hitEmission(Hit hit, ray incoming, constant Lighting &lighting, Meshes meshes) {
    Material material = meshes.materials[hit.material];
    Geometry instance = meshes.instances[hit.slot];
    return emission(material, lighting, instance.emissionGains, hit.geometricNormal,
                    instance.linear * material.emissionTangent.xyz, -incoming.direction);
}

static uint lightMass(const device AreaLight *lights, uint index) {
    return lights[index].cumulative - (index ? lights[index - 1].cumulative : 0u);
}

static float emitterCosine(AreaLight light, Material emitter, float3 toward) {
    float cosine = dot(normalize(cross(light.b - light.a, light.c - light.a)), -toward);
    return emitter.twoSided ? abs(cosine) : cosine;
}

/// Converts triangle selection mass times uniform-area density to inverse steradians.
/// The inputs use world-space distance squared and a positive emitter cosine.
static float areaLightSolidAnglePDF(AreaLight light, uint mass, float distanceSquared, float lightCos, uint bins) {
    return (float(mass) / float(bins)) * (distanceSquared / (light.area * lightCos));
}

// From the BSDF launch origin, the nominated primitive must be the closest hit
// at the sampled distance. The allowance covers float rounding of world-space
// points, ray direction and intersection distance, including transformed emitters.
static bool visibleGGXEmitter(float3 origin, float3 direction, float span, uint emitterIndex,
                              instance_acceleration_structure scene, Meshes meshes, thread uint &shadowCount) {
    float3 extent = max(abs(origin), abs(origin + span * direction));
    float scale = max(span, max(extent.x, max(extent.y, extent.z)));
    float tolerance = (8.0f * FLT_EPSILON) * scale;
    ray shadow;
    shadow.origin = origin;
    shadow.direction = direction;
    shadow.min_distance = 0.0f;
    shadow.max_distance = span + tolerance;
    intersector<triangle_data, instancing> query;
    query.assume_geometry_type(geometry_type::triangle);
    shadowCount++;
    auto endpoint = query.intersect(shadow, scene, 0xff);
    if (endpoint.type == intersection_type::none || abs(endpoint.distance - span) > tolerance) return false;
    uint face = meshes.instances[endpoint.instance_id].offsets.z + endpoint.primitive_id;
    return meshes.faces[face].areaLightIndex == emitterIndex;
}

constant float minimumAreaDistanceSquared = 0.000004f;

/// Estimates next-event radiance from one emissive triangle. Eligible calls advance
/// the RNG three times, including the light-selection draw when primaryPick overrides it.
static float3 sampleAreaLight(Hit hit, ray r, instance_acceleration_structure scene, Meshes meshes,
                          constant Lighting &lighting, uint primaryPick, bool continues, thread uint &state,
                          thread uint &shadowCount, bool inClearVolume = false) {
    Material material = meshes.materials[hit.material];
    if (!lighting.lightBins || (usesDielectrics && material.indexOfRefraction > 0.0f))
        return float3(0.0f);
    bool ggx = usesGGX && material.mode == ggxMaterial;
    if (ggx && material.ggx.w == 0.0f) return float3(0.0f);
    uint pick = uint(random(state) * float(lighting.lightBins));
    if (primaryPick != randomLightPick) pick = primaryPick;
    uint lo = 0, hi = lighting.lightCount - 1;
    while (lo < hi) {
        uint mid = (lo + hi) / 2;
        if (pick < meshes.lights[mid].cumulative) hi = mid;
        else lo = mid + 1;
    }
    AreaLight light = meshes.lights[lo];
    // The square root makes the sampled point uniform over the triangle's area.
    float u = sqrt(random(state)), v = random(state);
    float3 target = mix(light.a, mix(light.b, light.c, v), u);
    float3 point = r.origin + r.direction * hit.distance;
    float transmission = thinTransmission(material);
    // Sample about the same offset origin as the BSDF ray so both PDFs use the same measure.
    float side = transmission > 0.0f && dot(target - point, hit.geometricNormal) < 0.0f ? -1.0f : 1.0f;
    float3 origin = multipleImportance ? point + (secondaryBias * side) * hit.geometricNormal : point;
    float3 offset = target - origin;
    float distanceSquared = dot(offset, offset);
    if (distanceSquared < minimumAreaDistanceSquared) return float3(0.0f);
    float3 direction = offset * rsqrt(distanceSquared);
    float signedCosine = signedDiffuseCosine(hit, direction);
    float surfaceCos = abs(signedCosine) * diffuseSideWeight(signedCosine, transmission);
    Material emitter = meshes.materials[light.material];
    float lightCos = emitterCosine(light, emitter, direction);
    if (lightCos <= 0.0f) return float3(0.0f);
    GGXEvaluation ggxScatter = {};
    if (ggx) {
        ggxScatter = evaluateGGX(material.ggx, hit.normal, hit.geometricNormal, -r.direction, direction);
        if (!(ggxScatter.pdf > 0.0f)
            || !visibleGGXEmitter(origin, direction, sqrt(distanceSquared), lo + 1, scene, meshes, shadowCount))
            return float3(0.0f);
    } else {
        if (surfaceCos <= 0.0f
            || !visibleSource(point, hit.geometricNormal, direction, target, scene, shadowCount))
            return float3(0.0f);
    }
    uint mass = lightMass(meshes.lights, lo);
    float3 emitted = emission(emitter, lighting, float2(light.gain),
                              normalize(cross(light.b - light.a, light.c - light.a)), light.emissionTangent, -direction);
    if (usesMedium && !inClearVolume) emitted *= waterTransmittance(point, target, distance(point, target), *meshes.medium);
    if (ggx) {
        float lightPDF = areaLightSolidAnglePDF(light, mass, distanceSquared, lightCos, lighting.lightBins);
        bool overlaps = continues && distanceSquared <= secondaryRange * secondaryRange;
        // A terminal vertex and light connections beyond the bounce range have only p_L.
        return emitted * (ggxScatter.projectedScatter() / (lightPDF + (overlaps ? ggxScatter.pdf : 0.0f)));
    }
    float3 pigment = diffusePigment(material, lighting);
    if (multipleImportance) {
        // The balance weight uses the light PDF and both finite BSDF lobe densities.
        float pdf = areaLightSolidAnglePDF(light, mass, distanceSquared, lightCos, lighting.lightBins);
        if (continues && distanceSquared <= secondaryRange * secondaryRange) {
            float2 bsdf = bsdfPDF(material, hit, r, direction, lighting);
            float3 scatter = pigment * bsdf.x + bsdf.y * glossWeight(hit, r, direction);
            return emitted * scatter / (pdf + bsdf.x + bsdf.y);
        }
        return emitted * pigment
            * ((1.0f - reflectionProbability(material, hit, r, lighting)) * surfaceCos / (M_PI_F * pdf));
    }
    float inverseAreaPDF = light.area * float(lighting.lightBins) / float(mass);
    return emitted * pigment
        * (inverseAreaPDF * surfaceCos * lightCos * (1.0f - reflectionProbability(material, hit, r, lighting))
           / (M_PI_F * distanceSquared));
}

static float emitterHitMISWeight(Hit hit, Hit previous, ray incoming, ray bounce, bool legacySpecular, float sampledPDF,
                              constant Lighting &lighting, Meshes meshes) {
    if (!lighting.lightBins || !hit.areaLightIndex) return 1.0f;
    uint index = hit.areaLightIndex - 1;
    uint mass = lightMass(meshes.lights, index);
    if (!mass) return 1.0f;
    if (!multipleImportance) return legacySpecular ? 1.0f : 0.0f;
    Material receiver = meshes.materials[previous.material];
    bool ggx = usesGGX && receiver.mode == ggxMaterial;
    if (ggx ? sampledPDF == 0.0f : legacySpecular && receiver.mode != variableGlossMaterial) return 1.0f;
    AreaLight light = meshes.lights[index];
    float lightCos = emitterCosine(light, meshes.materials[light.material], bounce.direction);
    float distanceSquared = hit.distance * hit.distance;
    if (lightCos <= 0.0f || distanceSquared < minimumAreaDistanceSquared) return 1.0f;
    float lightDensity = areaLightSolidAnglePDF(light, mass, distanceSquared, lightCos, lighting.lightBins);
    if (ggx) return sampledPDF / (lightDensity + sampledPDF);
    float2 bsdf = bsdfPDF(receiver, previous, incoming, bounce.direction, lighting);
    return (bsdf.x + bsdf.y) / (lightDensity + bsdf.x + bsdf.y);
}
