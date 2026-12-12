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

static float3 ggxTriangleOffset(AreaLight light, float3 origin, float2 barycentric) {
    return fma(barycentric.y, light.c - light.a,
               fma(barycentric.x, light.b - light.a, light.a - origin));
}

struct GGXEmitterEndpoint {
    float distance;
    bool reachableByContinuation;
    float3 normal;
};

static float ggxEndpointExtent(AreaLight light, float3 origin) {
    float3 extent = max(max(abs(light.a), abs(light.b)), max(abs(light.c), abs(origin)));
    return max(extent.x, max(extent.y, extent.z));
}

// Allow Float32 rounding in the world-space triangle and ray reconstruction.
constant float ggxEndpointRelativeError = 16.0f * FLT_EPSILON;

static bool ggxEndpointMatchesRay(AreaLight light, ray connection, float distance, float2 uv) {
    if (!isfinite(distance) || distance <= 0.0f
        || !all(isfinite(uv)) || any(uv < 0.0f) || uv.x + uv.y > 1.0f + 4.0f * FLT_EPSILON) return false;
    float3 residual = fma(-connection.direction, distance, ggxTriangleOffset(light, connection.origin, uv));
    float tolerance = ggxEndpointRelativeError * (distance + ggxEndpointExtent(light, connection.origin));
    return all(abs(residual) <= tolerance);
}

static float ggxEmitterQueryLimit(AreaLight light, ray connection) {
    float3 origin = connection.origin;
    float radius = max(distance(light.a, origin), max(distance(light.b, origin), distance(light.c, origin)));
    // A barycentric point is bounded by the farthest vertex. Allow for the
    // simplex-edge slack and rounding. The accepted three-axis residual has
    // length <= 2 * tolerance. Solve t*|direction| <= radius + 2*tolerance(t)
    // for t so this query reaches every endpoint admitted by validation.
    float error = 2.0f * ggxEndpointRelativeError;
    float limit = (radius * (1.0f + 16.0f * FLT_EPSILON) + error * ggxEndpointExtent(light, origin))
        / (length(connection.direction) - error);
    return limit * (1.0f + 4.0f * FLT_EPSILON);
}

/// The sampled receiver-relative ray targets one point on a planar triangle.
/// A noncoplanar ray can meet that primitive at only one point. Validate the
/// first hit's triangle coordinates against the ray, then use the reported
/// hit distance for both proposal densities. Comparing to the sampled span
/// is ill-conditioned at grazing incidence.
static GGXEmitterEndpoint ggxEmitterEndpoint(ray shadow, AreaLight light, Material emitter, uint emitterIndex, bool continues,
                                              instance_acceleration_structure scene, Meshes meshes,
                                              thread uint &shadowCount) {
    shadow.max_distance = continues ? secondaryRange : ggxEmitterQueryLimit(light, shadow);
    intersector<triangle_data, instancing> query;
    query.assume_geometry_type(geometry_type::triangle);
    shadowCount++;
    auto endpoint = query.intersect(shadow, scene, 0xff);
    bool reachable = continues && endpoint.type != intersection_type::none;
    if (continues && !reachable) {
        // Ask the same capped query as continuation to decide range overlap,
        // including Metal's behavior at exactly the range boundary.
        shadow.max_distance = ggxEmitterQueryLimit(light, shadow);
        if (shadow.max_distance > secondaryRange) {
            shadowCount++;
            endpoint = query.intersect(shadow, scene, 0xff);
        }
    }
    if (endpoint.type == intersection_type::none) return {};
    Geometry instance = meshes.instances[endpoint.instance_id];
    uint face = instance.offsets.z + endpoint.primitive_id;
    if (meshes.faces[face].areaLightIndex != emitterIndex
        || !ggxEndpointMatchesRay(light, shadow, endpoint.distance, endpoint.triangle_barycentric_coord)) return {};
    // Use the same instance-space winding and normal transformation as the
    // continuation hit. The prepared world vertices can round differently.
    const device Vertex *vertices = meshes.vertices + instance.offsets.x;
    const device uint *indices = meshes.indices + instance.offsets.y + 3 * endpoint.primitive_id;
    float3 normal = surfaceGeometricNormal(vertices[indices[0]].position, vertices[indices[1]].position,
                                           vertices[indices[2]].position, instance.normal);
    if (emitter.twoSided && dot(normal, shadow.direction) > 0.0f) normal = -normal;
    return {endpoint.distance, reachable, normal};
}

constant float minimumAreaDistanceSquared = 0.000004f;

static float ggxLightPDF(AreaLight light, uint mass, uint bins, float3 normal, float3 direction, float distance) {
    float d2 = distance * distance;
    float cosine = dot(normal, -direction);
    if (!mass || !bins || d2 < minimumAreaDistanceSquared || !(cosine > 0.0f)) return 0.0f;
    return areaLightSolidAnglePDF(light, mass, d2, cosine, bins);
}

static float3 sampleGGXAreaLight(Material material, Hit hit, ray r, AreaLight light, uint index, float2 uv,
                                bool continues, instance_acceleration_structure scene, Meshes meshes,
                                constant Lighting &lighting, thread uint &shadowCount) {
    float3 point = r.origin + r.direction * hit.distance;
    float3 origin = point + secondaryBias * hit.geometricNormal;
    float3 offset = ggxTriangleOffset(light, origin, uv);
    float d2 = dot(offset, offset);
    if (!(d2 > 0.0f) || !isfinite(d2)) return 0.0f;
    float3 direction = offset * rsqrt(d2);
    Material emitter = meshes.materials[light.material];
    GGXMaterialEvaluation scatter = evaluateGGXMaterial(material, hit, -r.direction, direction);
    if (!(scatter.pdf > 0.0f) && !any(scatter.projectedScatter > 0.0f)) return 0.0f;
    ray connection = secondaryRay(point, hit.geometricNormal, direction);
    GGXEmitterEndpoint endpoint = ggxEmitterEndpoint(
        connection, light, emitter, index + 1, continues, scene, meshes, shadowCount);
    float pLight = ggxLightPDF(light, lightMass(meshes.lights, index), lighting.lightBins,
                              endpoint.normal, direction, endpoint.distance);
    if (!(pLight > 0.0f)) return 0.0f;
    float3 emitted = emission(emitter, lighting, float2(light.gain), endpoint.normal, light.emissionTangent, -direction);
    if (usesMedium) {
        float3 target = origin + direction * endpoint.distance;
        emitted *= waterTransmittance(point, target, distance(point, target), *meshes.medium);
    }
    // S/(pL+pB) is the light proposal's S/pL times its balance weight.
    // A terminal vertex has no competing proposal.
    return emitted * (scatter.projectedScatter / (pLight + (endpoint.reachableByContinuation ? scatter.pdf : 0.0f)));
}

/// Estimates next-event radiance from one emissive triangle. Eligible calls advance
/// the RNG three times, including the light-selection draw when primaryPick overrides it.
static float3 sampleAreaLight(Hit hit, ray r, instance_acceleration_structure scene, Meshes meshes,
                          constant Lighting &lighting, uint primaryPick, bool continues, thread uint &state,
                          thread uint &shadowCount, bool inClearVolume = false) {
    Material material = meshes.materials[hit.material];
    if (!lighting.lightBins || (usesDielectrics && material.indexOfRefraction > 0.0f))
        return float3(0.0f);
    bool ggx = hasGGXReflection(material);
    if (ggx && material.ggx.w == 0.0f && !any(diffuseGGXPigment(material) > 0.0f)) return float3(0.0f);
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
    if (ggx) return sampleGGXAreaLight(material, hit, r, light, lo, float2(u * (1.0f - v), u * v),
                                       continues, scene, meshes, lighting, shadowCount);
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
    if (lightCos <= 0.0f || surfaceCos <= 0.0f
        || !visibleSource(point, hit.geometricNormal, direction, target, scene, shadowCount))
        return float3(0.0f);
    uint mass = lightMass(meshes.lights, lo);
    float3 emitted = emission(emitter, lighting, float2(light.gain),
                              normalize(cross(light.b - light.a, light.c - light.a)), light.emissionTangent, -direction);
    if (usesMedium && !inClearVolume) emitted *= waterTransmittance(point, target, distance(point, target), *meshes.medium);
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
    bool ggx = hasGGXReflection(receiver);
    if (ggx ? sampledPDF == 0.0f : legacySpecular && receiver.mode != variableGlossMaterial) return 1.0f;
    AreaLight light = meshes.lights[index];
    if (ggx) {
        if (!ggxEndpointMatchesRay(light, bounce, hit.distance, hit.emitterBarycentric)) return 1.0f;
        float pLight = ggxLightPDF(light, mass, lighting.lightBins, hit.geometricNormal, bounce.direction, hit.distance);
        return sampledPDF / (pLight + sampledPDF);
    }
    float lightCos = emitterCosine(light, meshes.materials[light.material], bounce.direction);
    float distanceSquared = hit.distance * hit.distance;
    if (lightCos <= 0.0f || distanceSquared < minimumAreaDistanceSquared) return 1.0f;
    float lightDensity = areaLightSolidAnglePDF(light, mass, distanceSquared, lightCos, lighting.lightBins);
    float2 bsdf = bsdfPDF(receiver, previous, incoming, bounce.direction, lighting);
    return (bsdf.x + bsdf.y) / (lightDensity + bsdf.x + bsdf.y);
}
