#include "ASCIISky.h"
#include "DisplayTransfer.h"
#include <metal_raytracing>
using namespace raytracing;

constant uint mode [[function_constant(0)]];
constant bool progressive [[function_constant(1)]];
constant bool pathTracing = mode == 4;
constant bool reflectionHistory [[function_constant(6)]];
constant bool usesTemporal [[function_constant(7)]];
constant bool freshOnly [[function_constant(8)]];
constant bool temporalDiagnostics [[function_constant(9)]];
constant uint deformingVertexBase [[function_constant(10)]];
constant bool hasDeformationHistory = deformingVertexBase != 0xffffffffu;
constant bool stratifyLights [[function_constant(11)]];
constant bool multipleImportance [[function_constant(12)]];
constant bool usesMedium [[function_constant(15)]];
constant bool usesDielectrics [[function_constant(16)]];
constant bool usesThinTransmission [[function_constant(17)]];
constant bool usesScattering [[function_constant(18)]];
constant bool usesSurfaceWaves [[function_constant(19)]];
constant bool readsMedium = usesMedium || usesDielectrics || usesSurfaceWaves;
constant float secondaryRange = 64.0f;


struct Sampling {
    uint samples, bounces, seed, firstSample, history;
};

struct Vertex {
    float3 position;
    float3 normal;
};

struct Hit {
    uint tag, material, slot;
    float distance;
    float3 normal;
    float3 geometricNormal;
    float diffuse;
    uint areaLightIndex;
    bool frontFacing;
};

struct DeformingHit { uint primitive; float u, v; };
static_assert(sizeof(DeformingHit) == 12, "Match the host deforming input stride");

struct Material {
    float3 pigment;
    float reflectivity;
    uchar glyph, emissionChannel, instanceEmission, twoSided, variableGloss, highlightGlyph;
    ushort thinTransmission;
    float indexOfRefraction;
    float4 emissionTangent, emissionLobe;
};

struct Lighting {
    float3 direction, skyLow, skyHigh, directional;
    float4 emissionScale;
    float diagnosticAmbient, bloomThreshold;
    uint lightCount, emissionTransport;
    float glossCoverage, glossRoughness, dryRoughness, glossDarkening;
    uint spotCount;
    float toneCompression;
    uint exportedSpotlightCount;
    uint lightBins;
    float3 secondaryDirection, secondaryDirectional;
};

static_assert(sizeof(Material) == 64 && sizeof(Lighting) == 160, "Match the Swift trace uniforms");
static_assert(__builtin_offsetof(Material, thinTransmission) == 26, "Match Swift thin transmission");
static_assert(__builtin_offsetof(Material, indexOfRefraction) == 28, "Match Swift material IOR");
static_assert(__builtin_offsetof(Lighting, lightBins) == 124, "Match the Swift light CDF size");
static_assert(__builtin_offsetof(Lighting, exportedSpotlightCount) == 120, "Match the Swift spotlight export count");
static_assert(__builtin_offsetof(Lighting, secondaryDirection) == 128, "Match the Swift secondary light direction");
static_assert(__builtin_offsetof(Lighting, secondaryDirectional) == 144, "Match the Swift secondary light radiance");

struct Atmosphere {
    float4 hazeColorAndDensity;     // rgb = linear in-scatter color, w = exponential density
    float4 hazeMaxAndEmissionKeep;  // x = max haze opacity, y = emissive transmission preservation
};
static_assert(sizeof(Atmosphere) == 32, "Match the Swift trace atmosphere uniforms");

struct SpotLight { float4 positionAndRange, directionAndOuterCos, intensityAndInnerCos; };
struct AreaLight { float3 a, b, c; float area; uint material; float gain; uint cumulative; float3 emissionTangent; };
static_assert(sizeof(AreaLight) == 80 && __builtin_offsetof(AreaLight, cumulative) == 60,
              "Match the Swift area light");
constant uint randomLightPick = 0xffffffffu;

struct Face { uint tag, material, areaLightIndex; };
struct Geometry { uint4 offsets; float3x3 normal; uint4 identity; float2 emissionGains; float3x3 linear; };
static_assert(__builtin_offsetof(Material, emissionTangent) == 32, "Match directional emission uniforms");
static_assert(__builtin_offsetof(Geometry, linear) == 96, "Match directional emission instance transform");
static_assert(sizeof(Geometry) == 144, "Match the Swift trace geometry");
struct Medium {
    float3 absorption;
    float boundaryY, distantLightDistance, refractiveIndex, scattering;
};
static_assert(sizeof(Medium) == 32 && __builtin_offsetof(Medium, boundaryY) == 16
                  && __builtin_offsetof(Medium, refractiveIndex) == 24
                  && __builtin_offsetof(Medium, scattering) == 28,
              "Match Swift TraceMedium");

static float wetLength(float3 from, float3 to, float distance, float boundaryY) {
    float a = from.y - boundaryY, b = to.y - boundaryY;
    bool wetA = a < 0.0f, wetB = b < 0.0f;
    if (wetA == wetB) return wetA ? distance : 0.0f;
    return distance * (abs(wetA ? a : b) / (abs(a) + abs(b)));
}

static float3 waterTransmittance(float3 from, float3 to, float distance, constant Medium &medium) {
    float3 extinction = usesScattering ? medium.absorption + medium.scattering : medium.absorption;
    return exp(-extinction * wetLength(from, to, distance, medium.boundaryY));
}

static float3 distantTransmittance(float3 from, float3 direction, constant Medium &medium) {
    float d = medium.distantLightDistance;
    return waterTransmittance(from, from + direction * d, d, medium);
}

struct Meshes {
    const device Vertex *vertices;
    const device uint *indices;
    const device Face *faces;
    const device Geometry *instances;
    const device Material *materials;
    const device AreaLight *lights;
    const device SpotLight *spots;
    constant Medium *medium;
};

static Hit surface(ray r, instance_acceleration_structure scene, Meshes meshes, float3 light,
                   thread DeformingHit *correspondence = nullptr) {
    intersector<triangle_data, instancing> query;
    query.assume_geometry_type(geometry_type::triangle);
    auto hit = query.intersect(r, scene, 0xff);
    if (hit.type == intersection_type::none) return {};
    Geometry instance = meshes.instances[hit.instance_id];
    Face face = meshes.faces[instance.offsets.z + hit.primitive_id];
    const device Vertex *vertices = meshes.vertices + instance.offsets.x;
    const device uint *indices = meshes.indices + instance.offsets.y + hit.primitive_id * 3;
    Vertex a = vertices[indices[0]], b = vertices[indices[1]], c = vertices[indices[2]];
    float2 uv = hit.triangle_barycentric_coord;
    if (hasDeformationHistory && correspondence) *correspondence = {hit.primitive_id, uv.x, uv.y};
    float3 weights = float3(1.0f - uv.x - uv.y, uv);
    float3 normal = normalize(instance.normal * (a.normal * weights.x + b.normal * weights.y + c.normal * weights.z));
    float3 geometric = normalize(instance.normal * cross(b.position - a.position, c.position - a.position));
    // The raster shader clamps the vertex light before the rasterizer interpolates it.
    float3 vertexLight = saturate(float3(dot(instance.normal * a.normal, light),
                                         dot(instance.normal * b.normal, light),
                                         dot(instance.normal * c.normal, light)));
    uint material = face.material + instance.offsets.w;
    float diffuse = dot(weights, vertexLight);
    bool back = dot(r.direction, geometric) > 0.0f;
    if (meshes.materials[material].twoSided || (usesDielectrics && meshes.materials[material].indexOfRefraction > 0.0f)) {
        if (back) {
            normal = -normal;
            geometric = -geometric;
        }
        diffuse = abs(dot(normal, light));
    }
    return {face.tag | instance.identity.x, material, hit.instance_id, hit.distance, normal, geometric, diffuse, face.areaLightIndex, !back};
}

static ray secondaryRay(float3 point, float3 normal, float3 direction, float bias = 0.002f) {
    ray r;
    r.origin = point + (dot(direction, normal) < 0.0f ? -normal : normal) * bias;
    r.direction = direction;
    r.min_distance = 0.0f;
    r.max_distance = secondaryRange;
    return r;
}

static uint blocker(ray shadow, instance_acceleration_structure scene, Meshes meshes) {
    intersector<triangle_data, instancing> query;
    query.assume_geometry_type(geometry_type::triangle);
    query.accept_any_intersection(true);
    auto hit = query.intersect(shadow, scene, 0xff);
    if (hit.type == intersection_type::none) return 0;
    Geometry instance = meshes.instances[hit.instance_id];
    uint tag = meshes.faces[instance.offsets.z + hit.primitive_id].tag;
    return (tag | instance.identity.x) >> 8;
}

static uint hash(uint n) {
    n ^= n >> 16;
    n *= 0x7feb352du;
    n ^= n >> 15;
    n *= 0x846ca68bu;
    return n ^ (n >> 16);
}

static uint packBlocker(uint occluder1, uint occluder2) {
    return (occluder1 & 0xFFFFu) | ((occluder2 & 0xFFFFu) << 16);
}

static float effectBlocker(uint occluder1, uint occluder2) {
    if (occluder2 == 0u) return float(occluder1);
    if (occluder1 == 0u) return float(occluder2);
    return float((hash(occluder1 ^ hash(occluder2)) & 0xFFFFFFu) | 1u);
}

static uint blocker(float3 point, float3 normal, float3 light, instance_acceleration_structure scene, Meshes meshes) {
    return blocker(secondaryRay(point, normal, light), scene, meshes);
}

static float direct(Hit hit, ray r, constant Lighting &lighting, instance_acceleration_structure scene, Meshes meshes,
                    thread uint &occluder, thread bool &shadowRay) {
    float3 light = lighting.direction;
    bool primaryActive = any(lighting.directional > 0.0f);
    bool primaryShadow = primaryActive && mode >= 2 && hit.tag && hit.diffuse > 0.0f && dot(hit.geometricNormal, light) > 0.0f;
    uint occ1 = primaryShadow ? blocker(r.origin + r.direction * hit.distance, hit.geometricNormal, light, scene, meshes) : 0;
    float total = lighting.diagnosticAmbient + (primaryActive && !occ1 ? lighting.directional.r * hit.diffuse : 0.0f);
    bool secondaryActive = any(lighting.secondaryDirectional > 0.0f);
    float cos2 = 0.0f;
    if (secondaryActive) {
        float c = dot(hit.normal, lighting.secondaryDirection);
        cos2 = meshes.materials[hit.material].twoSided ? abs(c) : max(0.0f, c);
    }
    bool secondaryShadow = secondaryActive && mode >= 2 && hit.tag && cos2 > 0.0f && dot(hit.geometricNormal, lighting.secondaryDirection) > 0.0f;
    uint occ2 = secondaryShadow ? blocker(r.origin + r.direction * hit.distance, hit.geometricNormal, lighting.secondaryDirection, scene, meshes) : 0;
    if (secondaryActive && !occ2) total += lighting.secondaryDirectional.r * cos2;
    shadowRay = primaryShadow || secondaryShadow;
    occluder = occ2 == 0u ? occ1 : (occ1 == 0u ? occ2 : ((hash(occ1 ^ hash(occ2)) & 0xFFFFFFu) | 1u));
    return total;
}

static float3 environment(float3 origin, float3 direction, constant Lighting &lighting,
                          constant SkyField &sky, bool includeDisks) {
    if (sky.skyLow.w > 0.5f) {
        return sampleSkyField(origin, direction, sky, includeDisks);
    }
    return mix(lighting.skyLow, lighting.skyHigh, saturate(direction.y));
}

static float4 resolveInput(float3 radiance, float3 pigment) {
    constexpr float3 luma = float3(0.2126f, 0.7152f, 0.0722f);
    float illumination = max(0.001f, saturate(dot(radiance, luma) / max(0.000001f, dot(pigment, luma))));
    return float4(radiance / illumination, illumination);
}

static float random(thread uint &state) {
    state = hash(state + 0x9e3779b9u);
    return float(state >> 8) * (1.0f / 16777216.0f);
}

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

static ray finiteShadowRay(float3 point, float3 normal, float3 direction, float3 target) {
    ray shadow = secondaryRay(point, normal, direction, min(0.002f, 0.5f * distance(point, target)));
    float3 segment = target - shadow.origin;
    float span = length(segment);
    shadow.max_distance = max(0.0f, span - 0.001f);
    if (shadow.max_distance > 0.0f) shadow.direction = segment / span;
    return shadow;
}

static bool visibleSource(float3 point, float3 normal, float3 direction, float3 target,
                          instance_acceleration_structure scene, thread uint &shadowCount) {
    ray shadow = finiteShadowRay(point, normal, direction, target);
    if (shadow.max_distance <= 0.0f) return true;
    intersector<triangle_data, instancing> query;
    query.assume_geometry_type(geometry_type::triangle);
    query.accept_any_intersection(true);
    shadowCount++;
    return query.intersect(shadow, scene, 0xff).type == intersection_type::none;
}

static float dielectricReflectance(float from, float to, float cosine, float cosineT) {
    float s = (from * cosine - to * cosineT) / (from * cosine + to * cosineT);
    float p = (to * cosine - from * cosineT) / (to * cosine + from * cosineT);
    return 0.5f * (s * s + p * p);
}

struct SurfaceWaves { float4 modes[3]; };
static_assert(sizeof(SurfaceWaves) == 48, "Match the Swift wave packet");
struct WaveEntry {
    float3 point, rayInWater;
    float flux;
};

static WaveEntry waveEntry(float2 xz, float3 light, constant Medium &medium, constant SurfaceWaves &waves) {
    float h = medium.boundaryY;
    float2 slope = 0.0f;
    for (uint i = 0; i < 3; ++i) {
        float4 mode = waves.modes[i];
        float phase = dot(xz, mode.xy) + mode.w;
        h += mode.z * sin(phase);
        slope += mode.xy * (mode.z * cos(phase));
    }
    float3 normal = normalize(float3(-slope.x, 1.0f, -slope.y));
    float cosine = dot(light, normal);
    float eta = 1.0f / medium.refractiveIndex;
    float sineT2 = eta * eta * (1.0f - cosine * cosine);
    if (cosine <= 0.0f || sineT2 >= 1.0f) return {};
    float cosineT = sqrt(1.0f - sineT2);
    float3 refracted = -eta * light + (eta * cosine - cosineT) * normal;
    float flux = (light.y - dot(light.xz, slope)) * (1.0f - dielectricReflectance(1.0f, medium.refractiveIndex, cosine, cosineT));
    return {float3(xz.x, h, xz.y), refracted, flux};
}

static bool waveProjection(WaveEntry entry, float y, thread float2 &xz) {
    if (!(entry.rayInWater.y < -0.05f && entry.point.y > y)) return false;
    xz = entry.point.xz + entry.rayInWater.xz * ((y - entry.point.y) / entry.rayInWater.y);
    return all(isfinite(xz));
}

struct FocusedLight {
    float3 irradiance;
    float weight;
};

// Connect one directional ray through a gently curved sheet. Fade toward the
// broad key on grazing, deep or poorly conditioned paths where roots can fold.
static FocusedLight focusDirectional(Hit hit, ray view, constant Lighting &lighting, constant SurfaceWaves &waves,
                                     instance_acceleration_structure scene, Meshes meshes,
                                     thread uint &occluder, thread uint &shadowCount) {
    Material material = meshes.materials[hit.material];
    if ((usesDielectrics && material.indexOfRefraction > 0.0f) || !any(lighting.directional > 0.0f)) return {};
    constant Medium &medium = *meshes.medium;
    float3 point = view.origin + view.direction * hit.distance;
    float3 light = lighting.direction;
    float depth = medium.boundaryY - point.y;
    float amplitude = waves.modes[0].z + waves.modes[1].z + waves.modes[2].z;
    float weight = smoothstep(0.55f, 0.75f, light.y) * smoothstep(amplitude, amplitude + 0.05f, depth)
        * (1.0f - smoothstep(2.0f, 3.0f, depth));
    if (weight <= 0.0f) return {};
    float2 planar = -light.xz / medium.refractiveIndex;
    float vertical2 = 1.0f - dot(planar, planar);
    if (vertical2 < 0.0025f) return {};
    float2 entryXZ = point.xz - planar * (depth * rsqrt(vertical2));
    WaveEntry entry;
    float determinant = 1.0f, strain = 0.0f;
    constexpr float step = 0.004f;
    for (uint i = 0; i < 5; ++i) {
        entry = waveEntry(entryXZ, light, medium, waves);
        float2 center, x, z;
        if (!waveProjection(entry, point.y, center)
            || !waveProjection(waveEntry(entryXZ + float2(step, 0), light, medium, waves), point.y, x)
            || !waveProjection(waveEntry(entryXZ + float2(0, step), light, medium, waves), point.y, z)) return {};
        x = (x - center) / step;
        z = (z - center) / step;
        determinant = x.x * z.y - x.y * z.x;
        strain = length(float4(x - float2(1, 0), z - float2(0, 1)));
        if (!(determinant > 0.1f && strain < 0.85f)) return {};
        float2 residual = center - point.xz;
        if (length(residual) <= 0.002f) break;
        if (i == 4) return {};
        entryXZ -= clamp(float2(residual.x * z.y - residual.y * z.x, x.x * residual.y - x.y * residual.x)
                         / determinant, -0.22f, 0.22f);
    }
    weight *= 1.0f - smoothstep(0.45f, 0.85f, strain);
    float3 toward = -entry.rayInWater;
    float cosine = signedDiffuseCosine(hit, toward);
    float response = abs(cosine) * diffuseSideWeight(cosine, thinTransmission(material));
    if (response <= 0.0f) return {float3(0.0f), weight};
    ray shadow = finiteShadowRay(point, hit.geometricNormal, toward, entry.point);
    if (shadow.max_distance > 0.0f) {
        ++shadowCount;
        occluder = blocker(shadow, scene, meshes);
    }
    if (occluder) return {float3(0.0f), weight};
    float gain = min(3.0f, entry.flux / (determinant * toward.y));
    float3 irradiance = lighting.directional * (gain * response);
    if (usesMedium)
        irradiance *= waterTransmittance(point, entry.point, distance(point, entry.point), medium);
    return {irradiance, weight};
}

static float3 directionalIrradiance(Hit hit, float3 point, float3 light, float3 radiance,
                                    float transmission, constant SkyField &sky, instance_acceleration_structure scene,
                                    Meshes meshes, bool inClearVolume, thread uint &occluder, thread uint &shadowCount) {
    if (!any(radiance > 0.0f)) return 0.0f;
    float cosine = signedDiffuseCosine(hit, light);
    float weight = diffuseSideWeight(cosine, transmission);
    if (cosine == 0.0f || weight <= 0.0f) return 0.0f;
    shadowCount++;
    occluder = blocker(point, hit.geometricNormal, light, scene, meshes);
    if (occluder) return 0.0f;
    float3 contribution = radiance * ((abs(cosine) * weight) * skyCloudTransmittance(point, light, sky));
    if (usesMedium && !inClearVolume) contribution *= distantTransmittance(point, light, *meshes.medium);
    return contribution;
}

static float3 pathDirect(Hit hit, ray r, constant Lighting &lighting, constant SkyField &sky,
                         instance_acceleration_structure scene, Meshes meshes,
                         thread uint &occluder1, thread uint &occluder2, thread uint &shadowCount,
                         uint exportedSpotlightCount, thread float3 &spotlightIrradiance, bool inClearVolume = false,
                         FocusedLight focused = {}) {
    Material material = meshes.materials[hit.material];
    if (usesDielectrics && material.indexOfRefraction > 0.0f) return 0.0f;
    float transmission = thinTransmission(material);
    float3 point = r.origin + r.direction * hit.distance;
    float3 irradiance = focused.irradiance * focused.weight;
    if (focused.weight < 1.0f) {
        uint broadOccluder = 0;
        float3 broad = directionalIrradiance(
            hit, point, lighting.direction, lighting.directional, transmission, sky, scene, meshes,
            inClearVolume, broadOccluder, shadowCount);
        if (focused.weight <= 0.5f) occluder1 = broadOccluder;
        irradiance += broad * (1.0f - focused.weight);
    }
    irradiance += directionalIrradiance(
        hit, point, lighting.secondaryDirection, lighting.secondaryDirectional, transmission, sky, scene, meshes,
        inClearVolume, occluder2, shadowCount);
    for (uint i = 0; i < lighting.spotCount; ++i) {
        SpotLight spot = meshes.spots[i];
        float3 offset = spot.positionAndRange.xyz - point;
        float d2 = dot(offset, offset);
        float range = spot.positionAndRange.w;
        if (d2 >= range * range || d2 < 0.000004f) continue;
        float3 toward = offset * rsqrt(d2);
        float cosine = signedDiffuseCosine(hit, toward);
        float weight = diffuseSideWeight(cosine, transmission);
        bool exports = i < exportedSpotlightCount && cosine > 0.0f;
        float angle = dot(-toward, spot.directionAndOuterCos.xyz);
        if (cosine == 0.0f || (!exports && weight == 0.0f) || angle <= spot.directionAndOuterCos.w) continue;
        if (!visibleSource(point, hit.geometricNormal, toward, spot.positionAndRange.xyz, scene, shadowCount)) continue;
        float cone = smoothstep(spot.directionAndOuterCos.w, spot.intensityAndInnerCos.w, angle);
        float fade = 1.0f - d2 / (range * range);
        float3 contribution = spot.intensityAndInnerCos.rgb * (abs(cosine) * cone * fade * fade / max(d2, 0.01f));
        if (usesMedium && !inClearVolume) contribution *= waterTransmittance(point, spot.positionAndRange.xyz, sqrt(d2), *meshes.medium);
        irradiance += contribution * weight;
        if (exports) spotlightIrradiance += contribution;
    }
    return diffusePigment(material, lighting) * (irradiance * (1.0f - reflectionProbability(material, hit, r, lighting)));
}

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

static float lightPDF(AreaLight light, uint mass, float distanceSquared, float lightCos, uint bins) {
    return (float(mass) / float(bins)) * (distanceSquared / (light.area * lightCos));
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

static float3 sampleLight(Hit hit, ray r, instance_acceleration_structure scene, Meshes meshes,
                          constant Lighting &lighting, uint primaryPick, bool continues, thread uint &state,
                          thread uint &shadowCount, bool inClearVolume = false) {
    Material material = meshes.materials[hit.material];
    if (!lighting.lightBins || (usesDielectrics && material.indexOfRefraction > 0.0f))
        return float3(0.0f);
    uint pick = uint(random(state) * float(lighting.lightBins));
    if (primaryPick != randomLightPick) pick = primaryPick;
    uint lo = 0, hi = lighting.lightCount - 1;
    while (lo < hi) {
        uint mid = (lo + hi) / 2;
        if (pick < meshes.lights[mid].cumulative) hi = mid;
        else lo = mid + 1;
    }
    AreaLight light = meshes.lights[lo];
    float u = sqrt(random(state)), v = random(state);
    float3 target = mix(light.a, mix(light.b, light.c, v), u);
    float3 point = r.origin + r.direction * hit.distance;
    float transmission = thinTransmission(material);
    // Sample about the same offset origin as the BSDF ray so both PDFs use the same measure.
    float side = transmission > 0.0f && dot(target - point, hit.geometricNormal) < 0.0f ? -1.0f : 1.0f;
    float3 origin = multipleImportance ? point + (0.002f * side) * hit.geometricNormal : point;
    float3 offset = target - origin;
    float distanceSquared = dot(offset, offset);
    if (distanceSquared < 0.000004f) return float3(0.0f);
    float3 direction = offset * rsqrt(distanceSquared);
    float signedCosine = signedDiffuseCosine(hit, direction);
    float surfaceCos = abs(signedCosine) * diffuseSideWeight(signedCosine, transmission);
    Material emitter = meshes.materials[light.material];
    float lightCos = emitterCosine(light, emitter, direction);
    if (surfaceCos <= 0.0f || lightCos <= 0.0f) return float3(0.0f);
    if (!visibleSource(point, hit.geometricNormal, direction, target, scene, shadowCount)) return float3(0.0f);
    uint mass = lightMass(meshes.lights, lo);
    float3 emitted = emission(emitter, lighting, float2(light.gain),
                              normalize(cross(light.b - light.a, light.c - light.a)), light.emissionTangent, -direction);
    if (usesMedium && !inClearVolume) emitted *= waterTransmittance(point, target, distance(point, target), *meshes.medium);
    float3 pigment = diffusePigment(material, lighting);
    if (multipleImportance) {
        float pdf = lightPDF(light, mass, distanceSquared, lightCos, lighting.lightBins);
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

static float emitterHitWeight(Hit hit, Hit previous, ray incoming, ray bounce, bool specular,
                              constant Lighting &lighting, Meshes meshes) {
    if (!lighting.lightBins || !hit.areaLightIndex) return 1.0f;
    uint index = hit.areaLightIndex - 1;
    uint mass = lightMass(meshes.lights, index);
    if (!mass) return 1.0f;
    if (!multipleImportance) return specular ? 1.0f : 0.0f;
    Material receiver = meshes.materials[previous.material];
    if (specular && !receiver.variableGloss) return 1.0f;
    AreaLight light = meshes.lights[index];
    float lightCos = emitterCosine(light, meshes.materials[light.material], bounce.direction);
    float distanceSquared = hit.distance * hit.distance;
    if (lightCos <= 0.0f || distanceSquared < 0.000004f) return 1.0f;
    float lightDensity = lightPDF(light, mass, distanceSquared, lightCos, lighting.lightBins);
    float2 bsdf = bsdfPDF(receiver, previous, incoming, bounce.direction, lighting);
    return (bsdf.x + bsdf.y) / (lightDensity + bsdf.x + bsdf.y);
}

// Fresnel is the exact unpolarized reflection probability for an ideal
// interface. Transmission carries the radiance-mode squared index ratio.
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

static float3 indirect(Hit hit, ray r, instance_acceleration_structure scene, Meshes meshes,
                       constant Lighting &lighting, constant SkyField &sky, uint primaryPick, uint depth,
                       thread uint &state,
                       thread uint &pathCount, thread uint &shadowCount) {
    float3 total = float3(0.0f), throughput = float3(1.0f);
    // Closed optics share one clear interior index. Depth represents their
    // union, and null crossings do not spend a scattering bounce.
    uint clearDepth = 0;
    for (uint bounce = 0, step = 0; bounce < depth && (!usesDielectrics || step < depth + 16); ++step) {
        uint pick = bounce == 0 ? primaryPick : randomLightPick;
        total += throughput * sampleLight(hit, r, scene, meshes, lighting, pick, true, state, shadowCount,
                                          clearDepth != 0);
        float3 direction;
        float3 origin = r.origin + r.direction * hit.distance;
        Material material = meshes.materials[hit.material];
        bool dielectric = usesDielectrics && material.indexOfRefraction > 0.0f;
        bool specular;
        if (dielectric) {
            specular = true;
            uint nextDepth = hit.frontFacing ? clearDepth + 1 : (clearDepth ? clearDepth - 1 : 0);
            float exterior = origin.y < meshes.medium->boundaryY ? meshes.medium->refractiveIndex : 1.0f;
            float from = clearDepth != 0 ? material.indexOfRefraction : exterior;
            float to = nextDepth != 0 ? material.indexOfRefraction : exterior;
            if (from == to) {
                direction = r.direction;
                clearDepth = nextDepth;
            } else {
                ++bounce;
                bool transmitted;
                direction = dielectricDirection(r.direction, hit.geometricNormal, from, to, state, transmitted);
                if (transmitted) {
                    float eta = from / to;
                    throughput *= eta * eta;
                    clearDepth = nextDepth;
                }
            }
        } else {
            ++bounce;
            specular = random(state) < reflectionProbability(material, hit, r, lighting);
        }
        if (!dielectric && specular) {
            direction = mirrorDirection(hit, r.direction);
            if (material.variableGloss) {
                direction = glossyDirection(direction, glossExponent(lighting), state);
                // A cosine-power BRDF divided by max(cosIn, cosOut) stays reciprocal
                // and keeps the sampled geometric weight at most one.
                if (dot(direction, hit.geometricNormal) <= 0.0f) break;
                throughput *= glossWeight(hit, r, direction);
            }
        } else if (!dielectric) {
            float transmission = thinTransmission(material);
            float side = transmission > 0.0f && random(state) < transmission ? -1.0f : 1.0f;
            direction = cosineDirection(side * hit.normal, state);
            if (side * dot(direction, hit.geometricNormal) <= 0.0f) break;
            throughput *= diffusePigment(material, lighting);
        }
        ray incoming = r;
        Hit previous = hit;
        r = secondaryRay(origin, hit.geometricNormal, direction, dielectric ? 0.00005f : 0.002f);
        pathCount++;
        hit = surface(r, scene, meshes, lighting.direction);
        if (!hit.tag) {
            float3 radiance = environment(r.origin, direction, lighting, sky, specular);
            if (usesMedium && clearDepth == 0) radiance *= distantTransmittance(origin, direction, *meshes.medium);
            total += throughput * radiance;
            break;
        }
        if (dot(hit.geometricNormal, r.direction) >= 0.0f) break;
        if (usesMedium && clearDepth == 0) {
            float3 target = r.origin + r.direction * hit.distance;
            throughput *= waterTransmittance(origin, target, distance(origin, target), *meshes.medium);
        }
        material = meshes.materials[hit.material];
        if (lighting.emissionTransport && material.emissionChannel) {
            float weight = emitterHitWeight(hit, previous, incoming, r, specular, lighting, meshes);
            total += weight * throughput
                * hitEmission(hit, r, lighting, meshes);
        }
        uint occluder1 = 0, occluder2 = 0;
        float3 unusedIrradiance = 0.0f;
        total += throughput * pathDirect(hit, r, lighting, sky, scene, meshes, occluder1, occluder2, shadowCount, 0,
                                         unusedIrradiance, clearDepth != 0);
        if (bounce == depth)
            total += throughput * sampleLight(hit, r, scene, meshes, lighting, randomLightPick, false, state,
                                              shadowCount, clearDepth != 0);
    }
    return total;
}

struct TemporalFrame {
    packed_float3 direct;
    uint blocker;
    float4 stochasticAndMoment;
    // A zero forward depth indicates that no paths were traced.
    float4 surface;
};
static_assert(sizeof(TemporalFrame) == 48, "Match the host temporal input stride");
constant float3 temporalLuma = float3(0.2126f, 0.7152f, 0.0722f);

static ray makePrimaryRay(uint2 p, constant CameraRay &cam, thread float &forward) {
    ray primary;
    cameraCellRay(p, cam, primary.origin, primary.direction);
    forward = dot(primary.direction, cam.forwardAndFar.xyz);
    primary.min_distance = cam.positionAndNear.w / forward;
    primary.max_distance = cam.forwardAndFar.w / forward;

    return primary;
}

static float4 primaryInScatter(ray primary, float distance, constant Lighting &lighting,
                               constant Medium &medium, instance_acceleration_structure scene) {
    if (!any(lighting.directional > 0.0f)) return 0.0f;
    float3 end = primary.origin + primary.direction * distance;
    float wet = wetLength(primary.origin, end, distance, medium.boundaryY);
    if (wet <= 0.0f) return 0.0f;
    float start = primary.origin.y < medium.boundaryY ? 0.0f : distance - wet;
    constexpr uint steps = 6;
    float step = wet / float(steps);
    float3 extinction = medium.absorption + medium.scattering;
    float3 opticalDepth = extinction * step;
    float3 intervalT = exp(-opticalDepth);
    // Integrate camera transmittance over each interval, with a series near zero.
    float3 intervalWeight = select((1.0f - intervalT) / extinction, step * (1.0f - opticalDepth * 0.5f),
                                   opticalDepth < 0.001f);
    float3 sum = 0.0f, viewT = 1.0f;
    intersector<triangle_data, instancing> visibility;
    visibility.assume_geometry_type(geometry_type::triangle);
    visibility.accept_any_intersection(true);
    for (uint i = 0; i < steps; ++i) {
        ray light;
        light.origin = primary.origin + primary.direction * (start + (float(i) + 0.5f) * step);
        light.direction = lighting.direction;
        light.min_distance = 0.0f;
        light.max_distance = secondaryRange;
        if (visibility.intersect(light, scene, 0xff).type == intersection_type::none)
            sum += viewT * distantTransmittance(light.origin, light.direction, medium);
        viewT *= intervalT;
    }
    // The fourth channel records directional visibility queries for diagnostics.
    return float4(sum * intervalWeight * (medium.scattering / (4.0f * M_PI_F)) * lighting.directional, float(steps));
}

kernel void path_trace_v3(
    instance_acceleration_structure scene [[buffer(0)]],
    const device Vertex *vertices [[buffer(1)]], const device uint *indices [[buffer(2)]],
    const device Face *faces [[buffer(3)]], const device Geometry *instances [[buffer(4)]],
    const device Material *materials [[buffer(5)]],
    constant CameraRay &cam [[buffer(6)]], constant Lighting &lighting [[buffer(7)]],
    constant Sampling &sampling [[buffer(8), function_constant(pathTracing)]],
    device float4 *accumulation [[buffer(9), function_constant(progressive)]],
    const device AreaLight *lights [[buffer(10)]],
    const device SpotLight *spots [[buffer(11)]],
    device TemporalFrame *temporalFrames [[buffer(12), function_constant(usesTemporal)]],
    device DeformingHit *deformingHits [[buffer(13), function_constant(hasDeformationHistory)]],
    constant SkyField &sky [[buffer(14)]],
    constant Atmosphere &atmosphere [[buffer(15)]],
    constant Medium *medium [[buffer(16), function_constant(readsMedium)]],
    constant SurfaceWaves *waves [[buffer(17), function_constant(usesSurfaceWaves)]],
    texture2d<float, access::write> attributes [[texture(0)]],
    texture2d<uint, access::write> tags [[texture(1)]],
    texture2d<float, access::write> diagnostics [[texture(2)]],
    texture2d<float, access::write> effects [[texture(3)]],
    texture2d<float, access::write> scatter [[texture(4)]],
    texture2d<uint, access::write> materialSlots [[texture(5)]],
    texture2d<uint, access::write> historyGuide [[texture(6), function_constant(reflectionHistory)]],
    texture2d<float, access::write> spotlightIrradiance [[texture(7)]],
    texture2d<float, access::write> volume [[texture(8), function_constant(usesScattering)]],
    uint2 p [[thread_position_in_grid]]) {
    if (p.x >= attributes.get_width() || p.y >= attributes.get_height()) return;

    float forward;
    ray primary = makePrimaryRay(p, cam, forward);

    Meshes meshes = {vertices, indices, faces, instances, materials, lights, spots, readsMedium ? medium : nullptr};
    DeformingHit correspondence;
    Hit hit = surface(primary, scene, meshes, lighting.direction, &correspondence);
    if (usesScattering) {
        float distance = hit.distance > 0.0f ? hit.distance : min(primary.max_distance, medium->distantLightDistance);
        volume.write(primaryInScatter(primary, distance, lighting, *medium, scene), p);
    }
    uint occluder = 0, occluder2 = 0, reflectionObject = 0;
    bool shadowRay = false, reflectionShadow = false;
    uint pathCount = 0, pathShadows = 0, primaryShadows = 0;
    float4 value = float4(0.0f), indirectLight = float4(0.0f);
    uint cell = p.x + p.y * attributes.get_width();
    TemporalFrame frame = {};
    float3 exportedIrradiance = 0.0f;
    if (pathTracing && hit.tag && dot(hit.geometricNormal, primary.direction) < 0.0f) {
        if (hasDeformationHistory && instances[hit.slot].offsets.x == deformingVertexBase)
            deformingHits[cell] = correspondence;
        float3 pigment = meshes.materials[hit.material].pigment;
        FocusedLight focused = {};
        if (usesSurfaceWaves)
            focused = focusDirectional(hit, primary, lighting, *waves, scene, meshes, occluder, primaryShadows);
        float3 directSurface = pathDirect(hit, primary, lighting, sky, scene, meshes, occluder, occluder2,
                                          primaryShadows, lighting.exportedSpotlightCount, exportedIrradiance, false, focused);
        float3 emitted = hitEmission(hit, primary, lighting, meshes);
        float hazeDensity = atmosphere.hazeColorAndDensity.w;
        float hazeMax = atmosphere.hazeMaxAndEmissionKeep.x;
        float haze = (hazeDensity > 0.0f && hazeMax > 0.0f)
            ? hazeMax * (1.0f - exp(-hazeDensity * hit.distance))
            : 0.0f;
        float transmit = 1.0f - haze;
        float emitTransmit = mix(transmit, 1.0f, saturate(atmosphere.hazeMaxAndEmissionKeep.y));
        float3 sun = directSurface * transmit + emitted * emitTransmit + atmosphere.hazeColorAndDensity.rgb * haze;
        // A shared random rotation gives each point a uniform marginal while spreading the batch across the CDF.
        uint shift = hash(cell ^ hash(sampling.seed + 0xc2b2ae35u) ^ hash(sampling.firstSample)) >> 8;
        float3 total = float3(0.0f);
        float secondMoment = 0.0f;
        for (uint sample = 0; sample < sampling.samples; ++sample) {
            uint rng = hash(cell ^ hash(sampling.seed) ^ hash(sampling.firstSample + sample));
            uint pick = randomLightPick;
            if (lighting.lightBins && stratifyLights && sampling.samples > 1)
                pick = (shift + sample * lighting.lightBins / sampling.samples) & (lighting.lightBins - 1u);
            float3 sampleValue = indirect(hit, primary, scene, meshes, lighting, sky, pick, sampling.bounces,
                                          rng, pathCount, pathShadows);
            total += sampleValue;
            if (usesTemporal) {
                float luma = dot(sampleValue, temporalLuma);
                secondMoment += luma * luma;
            }
        }
        uint count = sampling.samples;
        if (progressive) {
            if (sampling.history > 0) total += accumulation[cell].rgb;
            accumulation[cell] = float4(total, 0.0f);
            count += sampling.history;
        }
        float3 indirect = (total / float(count)) * transmit;
        if (usesTemporal) {
            float momentScale = transmit * transmit;
            frame = {packed_float3(sun), packBlocker(occluder, occluder2),
                     float4(indirect, (secondMoment / float(count)) * momentScale),
                     float4(hit.geometricNormal, hit.distance * forward)};
        }
        if (usesMedium && !usesTemporal) {
            float3 t = waterTransmittance(primary.origin, primary.origin + primary.direction * hit.distance,
                                          hit.distance, *medium);
            sun *= t;
            indirect *= t;
        }
        value = resolveInput(sun + indirect, pigment);
        indirectLight = float4(indirect, 0.0f);
    } else if (!pathTracing && hit.tag) {
        float3 pigment = meshes.materials[hit.material].pigment;
        float illumination = direct(hit, primary, lighting, scene, meshes, occluder, shadowRay);
        value = float4(pigment, illumination);
        if (meshes.materials[hit.material].emissionChannel)
            value = resolveInput(hitEmission(hit, primary, lighting, meshes), pigment);
        float specular = reflectionProbability(meshes.materials[hit.material], hit, primary, lighting);
        if (mode == 3 && specular > 0.0f) {
            float3 direction = mirrorDirection(hit, primary.direction);
            ray bounce = secondaryRay(primary.origin + primary.direction * hit.distance, hit.geometricNormal, direction);
            Hit reflection = surface(bounce, scene, meshes, lighting.direction);
            reflectionObject = (reflection.tag >> 8) + 1;
            float3 reflected = environment(bounce.origin, direction, lighting, sky, true);
            if (reflection.tag) {
                uint blockerObject;
                reflected = meshes.materials[reflection.material].pigment
                    * direct(reflection, bounce, lighting, scene, meshes, blockerObject, reflectionShadow);
                reflected += hitEmission(reflection, bounce, lighting, meshes);
            }
            value = resolveInput(mix(pigment * illumination, reflected, specular), pigment);
        }
    }
    if (usesTemporal) temporalFrames[cell] = frame;
    if (reflectionHistory) {
        uint reflected = 0;
        if (hit.tag && meshes.materials[hit.material].variableGloss && lighting.glossCoverage > 0.0f) {
            float3 direction = mirrorDirection(hit, primary.direction);
            ray probe = secondaryRay(primary.origin + primary.direction * hit.distance, hit.geometricNormal, direction);
            Hit guide = surface(probe, scene, meshes, lighting.direction);
            if (guide.tag) {
                uint4 id = instances[guide.slot].identity;
                uint range = uint(guide.distance * 4.0f);
                reflected = hash(guide.tag ^ hash(id.y) ^ hash(id.z) ^ hash(guide.material) ^ hash(range));
            }
        }
        historyGuide.write(reflected, p);
    }
    uint tag = hit.tag;
    materialSlots.write((hit.slot << 16) | hit.material, p);
    if (!usesTemporal) attributes.write(value, p);
    tags.write(tag, p);
    if (!is_null_texture(spotlightIrradiance)) spotlightIrradiance.write(float4(exportedIrradiance, 0.0f), p);
    if (!usesTemporal && !is_null_texture(scatter)) scatter.write(indirectLight, p);
    if (!is_null_texture(effects)) {
        float4 info = pathTracing
            ? float4(effectBlocker(occluder, occluder2), float(primaryShadows), float(pathCount), float(pathShadows))
            : float4(float(occluder), float(shadowRay), float(reflectionObject), float(reflectionShadow));
        effects.write(info, p);
    }
    if (!is_null_texture(diagnostics)) diagnostics.write(float4(hit.normal, hit.distance * forward), p);
}

enum TemporalEvent : uint {
    accepted = 0, reset = 1, cameraCut = 2, globalLight = 3, offscreen = 4,
    identityChanged = 5, depthChanged = 6, normalChanged = 7, directChanged = 8,
    shadowChanged = 9, noSurface = 11, dielectricHit = 12
};

struct TemporalMotion {
    float4x4 priorPoint;
    float3x3 priorNormal;
};
static_assert(sizeof(TemporalMotion) == 112, "Match the host motion stride");

struct TemporalHistory {
    float4 radianceAndQ;
    float4 surface;
    uint4 identity;
    packed_float3 direct;
    uint blocker;
    // Sample mass, age in frames, and second luminance moment.
    packed_float3 moments;
    uint primitive;
};
static_assert(sizeof(TemporalHistory) == 80, "Match the host temporal history stride");

static float3 surfacePoint(uint2 p, float depth, constant CameraRay &camera) {
    float3 displacement = camera.firstCell.xyz + float(p.x) * camera.stepX.xyz + float(p.y) * camera.stepY.xyz;
    return camera.positionAndNear.xyz + depth * camera.forwardAndFar.xyz
        + displacement * (camera.firstCell.w != 0.0f ? 1.0f : depth);
}

static uint nearestHistory(const device TemporalHistory *history, float4 clip, float3 normal,
                           uint4 identity, uint primitive, uint2 size, constant CameraRay &camera,
                           thread TemporalHistory &prior) {
    if (!all(isfinite(clip)) || clip.w <= 0.0f || clip.z < camera.positionAndNear.w
        || clip.z > camera.forwardAndFar.w) return offscreen;
    float2 pixel = (clip.xy / clip.w * float2(0.5f, -0.5f) + 0.5f) * float2(size);
    if (any(pixel < 0.0f) || any(pixel >= float2(size))) return offscreen;
    float n2 = dot(normal, normal);
    if (!isfinite(n2) || n2 <= 0.0f) return normalChanged;
    normal *= rsqrt(n2);

    int2 corner = int2(floor(pixel - 0.5f));
    float best = 0.64f;
    uint reason = noSurface;
    for (uint tap = 0; tap < 4; ++tap) {
        int2 q = corner + int2(tap & 1u, tap >> 1);
        if (any(q < 0) || any(q >= int2(size))) continue;
        float2 delta = float2(q) + 0.5f - pixel;
        float distance2 = dot(delta, delta);
        if (distance2 > best) continue;
        TemporalHistory candidate = history[uint(q.x) + uint(q.y) * size.x];
        if (candidate.moments.x == 0.0f) continue;
        if (any(candidate.identity != identity) || (hasDeformationHistory && candidate.primitive != primitive)) {
            if (reason == noSurface) reason = identityChanged;
            continue;
        }
        if (abs(candidate.surface.w - clip.z) > max(0.06f, 0.02f * clip.z)) {
            if (reason != accepted) reason = depthChanged;
            continue;
        }
        if (dot(candidate.surface.xyz, normal) < 0.985f) {
            if (reason != accepted) reason = normalChanged;
            continue;
        }
        prior = candidate;
        best = distance2;
        reason = accepted;
    }
    return reason;
}

static bool previousDeformedSurface(DeformingHit hit, Geometry instance, TemporalMotion transform,
                                    const device Vertex *previous, const device Vertex *current,
                                    const device uint *indices, float3 normal, float4 priorEye,
                                    thread float3 &point, thread float3 &geometric) {
    indices += instance.offsets.y + hit.primitive * 3;
    current += instance.offsets.x;
    uint a = indices[0], b = indices[1], c = indices[2];
    float3 weights(1.0f - hit.u - hit.v, hit.u, hit.v);
    Vertex pa = previous[a], pb = previous[b], pc = previous[c];
    float3 local = pa.position * weights.x + pb.position * weights.y + pc.position * weights.z;
    point = (transform.priorPoint * float4(local, 1.0f)).xyz;
    float3 currentGeometric = instance.normal * cross(current[b].position - current[a].position,
                                                      current[c].position - current[a].position);
    float side = dot(currentGeometric, normal);
    if (!isfinite(side) || side == 0.0f) return false;
    geometric = transform.priorNormal * cross(pb.position - pa.position, pc.position - pa.position);
    if (side < 0.0f) geometric = -geometric;
    float3 priorRay = priorEye.w != 0.0f ? priorEye.xyz : point - priorEye.xyz;
    // The corresponding triangle must have shown the same side in the previous view.
    if (!(dot(geometric, priorRay) < 0.0f)) return false;

    // Compare authored normals in one instance pose to isolate deformation from rigid motion.
    float3 priorShading = instance.normal * (pa.normal * weights.x + pb.normal * weights.y + pc.normal * weights.z);
    float3 currentShading = instance.normal * (current[a].normal * weights.x + current[b].normal * weights.y
                                               + current[c].normal * weights.z);
    float shadingAgreement = dot(normalize(priorShading), normalize(currentShading));
    return isfinite(shadingAgreement) && shadingAgreement >= 0.94f;
}

constant bool tracksGlyphMotion [[function_constant(14)]];

static float glyphMarginFromClip(uint2 p, uint2 size, float4 clip, float nearDistance) {
    if (clip.z < nearDistance) return 0.0f;
    float2 clipXY = clip.xy / clip.w;
    float2 priorCell = (clipXY * float2(0.5f, -0.5f) + 0.5f) * float2(size);
    if (any(priorCell < 0.0f) || any(priorCell >= float2(size))) return 0.0f;
    float movement = distance(priorCell, float2(p) + 0.5f);
    return 0.18f * (1.0f - saturate((movement - 0.25f) / 0.75f));
}

kernel void path_temporal_v2(
    const device TemporalFrame *frames [[buffer(0)]],
    const device TemporalHistory *previous [[buffer(1)]],
    device TemporalHistory *next [[buffer(2)]],
    const device TemporalMotion *motion [[buffer(3)]],
    const device Geometry *instances [[buffer(4)]],
    const device Material *materials [[buffer(5)]],
    constant CameraRay &camera [[buffer(6)]],
    constant float4x4 &priorView [[buffer(7)]],
    constant uint2 &control [[buffer(8)]],
    const device DeformingHit *deformingHits [[buffer(9), function_constant(hasDeformationHistory)]],
    const device Vertex *priorVertices [[buffer(10), function_constant(hasDeformationHistory)]],
    const device Vertex *currentVertices [[buffer(11), function_constant(hasDeformationHistory)]],
    const device uint *indices [[buffer(12), function_constant(hasDeformationHistory)]],
    constant float4 &priorEye [[buffer(13), function_constant(hasDeformationHistory)]],
    device float *glyphMotionMargins [[buffer(14), function_constant(tracksGlyphMotion)]],
    constant Medium *medium [[buffer(15), function_constant(usesMedium)]],
    texture2d<float, access::write> attributes [[texture(0)]],
    texture2d<float, access::write> scatter [[texture(1)]],
    texture2d<uint, access::read> tags [[texture(2)]],
    texture2d<uint, access::read> materialSlots [[texture(3)]],
    texture2d<float, access::write> freshRadiance [[texture(4), function_constant(temporalDiagnostics)]],
    texture2d<float, access::write> temporalRadiance [[texture(5), function_constant(temporalDiagnostics)]],
    texture2d<float, access::write> stats [[texture(6), function_constant(temporalDiagnostics)]],
    texture2d<uint, access::write> events [[texture(7), function_constant(temporalDiagnostics)]],
    uint2 p [[thread_position_in_grid]]) {
    uint2 size(attributes.get_width(), attributes.get_height());
    if (any(p >= size)) return;
    uint cell = p.x + p.y * size.x;
    TemporalFrame frame = frames[cell];
    if (frame.surface.w <= 0.0f) {
        if (tracksGlyphMotion) glyphMotionMargins[cell] = 0.0f;
        next[cell] = {};
        attributes.write(float4(0.0f), p);
        if (!is_null_texture(scatter)) scatter.write(float4(0.0f), p);
        if (temporalDiagnostics) {
            freshRadiance.write(float4(0.0f), p);
            temporalRadiance.write(float4(0.0f), p);
            stats.write(float4(0.0f), p);
            events.write(uint4(noSurface), p);
        }
        return;
    }

    uint slotMaterial = materialSlots.read(p).x;
    uint slot = slotMaterial >> 16, material = slotMaterial & 65535u;
    Geometry instance = instances[slot];
    uint4 identity = uint4(tags.read(p).x, material, instance.identity.yz);
    bool deforming = hasDeformationHistory && instance.offsets.x == deformingVertexBase;
    uint primitive = deforming ? deformingHits[cell].primitive : 0xffffffffu;
    TemporalHistory prior = {};
    float glyphMargin = 0.0f;
    uint reason = control.x;
    if (usesDielectrics && materials[material].indexOfRefraction > 0.0f) reason = dielectricHit;
    if (reason == accepted) {
        TemporalMotion transform = motion[slot];
        if (transform.priorPoint[3].w == 0.0f) reason = identityChanged;
        else if (deforming) {
            float3 point, normal;
            if (previousDeformedSurface(deformingHits[cell], instance, transform, priorVertices, currentVertices,
                                        indices, frame.surface.xyz, priorEye, point, normal)) {
                float4 clip = priorView * float4(point, 1.0f);
                reason = nearestHistory(previous, clip, normal, identity, primitive, size, camera, prior);
                if (tracksGlyphMotion && reason == accepted) {
                    // Glyph history stays at this cell even when radiance found
                    // its match in a neighboring cell.
                    const device TemporalHistory &sameCell = previous[cell];
                    if (sameCell.moments.x > 0.0f && all(sameCell.identity == identity) && sameCell.primitive == primitive)
                        glyphMargin = glyphMarginFromClip(p, size, clip, camera.positionAndNear.w);
                }
            } else reason = normalChanged;
        } else {
            float3 point = surfacePoint(p, frame.surface.w, camera);
            float4 clip = priorView * (transform.priorPoint * float4(point, 1.0f));
            reason = nearestHistory(previous, clip, transform.priorNormal * frame.surface.xyz,
                                    identity, primitive, size, camera, prior);
        }
    }
    if (tracksGlyphMotion) glyphMotionMargins[cell] = glyphMargin;
    float n = float(control.y);
    float alpha = 1.0f;
    if (reason == accepted) {
        float3 direct = float3(frame.direct);
        float3 old = float3(prior.direct);
        float change = length(direct - old) / max(0.08f, max(length(direct), length(old)));
        if (change >= 0.45f) reason = directChanged;
        else {
            float mass = min(prior.moments.x, 32.0f - n);
            alpha = n / (n + mass);
            if (change >= 0.15f || frame.blocker != prior.blocker) {
                reason = change >= 0.15f ? directChanged : shadowChanged;
                alpha = max(alpha, 0.25f);
            }
        }
    }

    float beta = 1.0f - alpha;
    float q = beta * beta * prior.radianceAndQ.w + alpha * alpha / n;
    float3 radiance = beta > 0.0f ? mix(prior.radianceAndQ.rgb, frame.stochasticAndMoment.rgb, alpha)
                                  : frame.stochasticAndMoment.rgb;
    float secondMoment = beta > 0.0f ? mix(prior.moments.z, frame.stochasticAndMoment.w, alpha)
                                     : frame.stochasticAndMoment.w;
    float age = beta > 0.0f ? min(prior.moments.y + 1.0f, 16777216.0f) : 1.0f;
    next[cell] = {float4(radiance, q), frame.surface, identity, frame.direct, frame.blocker,
                  packed_float3(n / alpha, age, secondMoment), primitive};

    float3 output = freshOnly ? frame.stochasticAndMoment.rgb : radiance;
    float3 total = float3(frame.direct) + output;
    float3 fresh = float3(frame.direct) + frame.stochasticAndMoment.rgb;
    if (usesMedium) {
        // Store surface radiance in history and attenuate along the current camera ray.
        float forward;
        ray primary = makePrimaryRay(p, camera, forward);
        float d = frame.surface.w / forward;
        float3 t = waterTransmittance(primary.origin, primary.origin + primary.direction * d, d, *medium);
        total *= t;
        output *= t;
        fresh *= t;
    }
    attributes.write(resolveInput(total, materials[material].pigment), p);
    if (!is_null_texture(scatter)) scatter.write(float4(output, 0.0f), p);
    if (temporalDiagnostics) {
        float luma = dot(radiance, temporalLuma);
        float variance = q < 1.0f ? max(0.0f, secondMoment - luma * luma) / max(1e-5f, 1.0f - q) : 0.0f;
        freshRadiance.write(float4(fresh, 1.0f), p);
        temporalRadiance.write(float4(total, 1.0f), p);
        stats.write(float4(age, 1.0f / q, variance, freshOnly ? 0.0f : beta), p);
        uint outcome = beta == 0.0f ? 2u : (reason == accepted ? 0u : 1u);
        events.write(uint4(reason | (outcome << 8)), p);
    }
}

constant bool stabilize [[function_constant(2)]];
constant bool adaptStabilization [[function_constant(3)]];
constant bool filterIndirect [[function_constant(4)]];
constant bool suppressIsolated [[function_constant(13)]];

static float glyphMargin(uint2 p, uint2 size, float depth, float3 priorOffset,
                         constant CameraRay &camera, constant float4x4 &priorView) {
    float3 hit = surfacePoint(p, depth, camera);
    float4 clip = priorView * float4(hit + priorOffset, 1.0f);
    return glyphMarginFromClip(p, size, clip, camera.positionAndNear.w);
}

struct GlyphHistory {
    float4 surface;
    uint4 identity;
    uint2 objectID;
    uint reflection;
    float directLuma;
};
static_assert(sizeof(GlyphHistory) == 48, "Match the host glyph history stride");

static float3 compressTone(float3 color, float compression) {
    float peak = max(color.r, max(color.g, color.b));
    return color / (1.0f + compression * (1.0f + peak));
}

// One scalar gain preserves chromaticity and leaves headroom without a hard highlight plateau.
static float3 mapOutput(float3 color, float compression, uint transform) {
    if (transform == 1u) return color / (1.0f + max(color.r, max(color.g, color.b)));
    return compressTone(color, compression);
}

struct ResolvePresentation { uint linearLight; float exposure; uint outputTransform; };
static_assert(sizeof(ResolvePresentation) == 12 && __builtin_offsetof(ResolvePresentation, exposure) == 4
    && __builtin_offsetof(ResolvePresentation, outputTransform) == 8,
    "Match the Swift trace resolve uniforms");

kernel void path_resolve_v3(
    texture2d<float, access::write> cells [[texture(0)]],
    texture2d<float, access::write> glow [[texture(1)]],
    texture2d<float, access::write> attributes [[texture(2), function_constant(filterIndirect)]],
    texture2d<uint, access::read> tags [[texture(3)]],
    texture2d<float, access::read> scatter [[texture(4), function_constant(filterIndirect)]],
    texture2d<float, access::read> geometry [[texture(5), function_constant(filterIndirect)]],
    texture2d<float, access::read> effects [[texture(6), function_constant(filterIndirect)]],
    texture2d<uint, access::read> materialSlots [[texture(7)]],
    texture2d<float, access::read> raw [[texture(8)]],
    texture2d<uint, access::read> historyGuide [[texture(9), function_constant(reflectionHistory)]],
    texture2d<float, access::read> volume [[texture(10), function_constant(usesScattering)]],
    device GlyphHistory *history [[buffer(0), function_constant(stabilize)]],
    constant uint &hasHistory [[buffer(1), function_constant(stabilize)]],
    const device Material *materials [[buffer(2)]],
    constant CameraRay &camera [[buffer(3)]],
    constant float4x4 &priorView [[buffer(4), function_constant(adaptStabilization)]],
    constant float4 *priorOffsets [[buffer(5), function_constant(adaptStabilization)]],
    constant Lighting &lighting [[buffer(6)]],
    const device Geometry *instances [[buffer(7), function_constant(stabilize)]],
    constant SkyField &presentationSky [[buffer(8)]],
    constant ResolvePresentation &presentation [[buffer(9)]],
    const device float *glyphMotionMargins [[buffer(10), function_constant(tracksGlyphMotion)]],
    uint2 p [[thread_position_in_grid]]) {
    uint2 size = uint2(cells.get_width(), cells.get_height());
    if (any(p >= size)) return;

    uint tag = tags.read(p).x;
    uint cellIndex = p.x + size.x * p.y;
    Cell cell = {' ', float3(0.0f)};
    constexpr char ramp[] = ".:-=+*#%@";
    float3 inScatter = usesScattering ? presentation.exposure * volume.read(p).rgb : float3(0.0f);
    if (!tag) {
        if (filterIndirect) attributes.write(float4(0.0f), p);
        if (stabilize) history[cellIndex] = {};
        if (presentationSky.skyLow.w > 0.5f) {
            float3 origin, dir;
            cameraCellRay(p, camera, origin, dir);
            cell = resolveSkyCell(origin, dir, presentationSky);
            // Procedural sky glyphs match the raster resolve's zero bloom.
            writeGlyph(cell, p, cells);
            glow.write(float4(0.0f), p);
            return;
        }
        if (usesScattering && any(inScatter >= 1.0f / 255.0f)) {
            cell.color = mapOutput(inScatter, lighting.toneCompression, presentation.outputTransform);
            // A perceptual ramp gives the low-luminance range enough glyph levels.
            float level = sqrt(saturate(dot(cell.color, temporalLuma)));
            cell.glyph = uchar(ramp[uint(level * 8.0f)]);
        }
        storeCell(cell, p, cells, glow);
        return;
    }

    uint guide = materialSlots.read(p).x;
    Material material = materials[guide & 0xffff];
    float4 result;
    float4 surface = float4(0.0f);
    uint blocker = 0;
    float directLuma = 0.0f;
    if (filterIndirect) {
        float4 center = scatter.read(p);
        surface = geometry.read(p);
        blocker = uint(effects.read(p).x);
        float3 sum = 2.0f * center.rgb;
        float weightSum = 2.0f;
        constexpr float3 luma = float3(0.2126f, 0.7152f, 0.0722f);
        float3 neighborhood = float3(0.0f);
        float neighborhoodWeight = 0.0f, brightestNeighbor = 0.0f;
        uint neighbors = 0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                if (x == 0 && y == 0) continue;
                int2 q = int2(p) + int2(x, y);
                if (any(q < 0) || any(q >= int2(size))) continue;
                uint2 tap = uint2(q);
                if (tags.read(tap).x != tag || materialSlots.read(tap).x != guide || uint(effects.read(tap).x) != blocker) continue;
                float4 neighbor = geometry.read(tap);
                if (abs(neighbor.w - surface.w) > 0.18f || dot(surface.xyz, neighbor.xyz) < 0.94f) continue;
                float3 indirect = scatter.read(tap).rgb;
                float3 delta = indirect - center.rgb;
                float spatial = x != 0 && y != 0 ? 0.65f : 1.0f;
                float weight = spatial / (1.0f + 4.0f * dot(delta, delta));
                if (suppressIsolated && !material.emissionChannel) {
                    brightestNeighbor = max(brightestNeighbor, dot(indirect, luma));
                    neighborhood += spatial * indirect;
                    neighborhoodWeight += spatial;
                    neighbors++;
                }
                sum += indirect * weight;
                weightSum += weight;
            }
        }

        if (suppressIsolated && neighbors >= 4) {
            float centerLuma = dot(center.rgb, luma);
            float limit = brightestNeighbor + max(0.08f, 1.5f * brightestNeighbor);
            if (centerLuma > limit) {
                // Compatible neighbors bound the center without its radiance controlling their weights.
                sum = 2.0f * (limit / centerLuma) * center.rgb + neighborhood;
                weightSum = 2.0f + neighborhoodWeight;
            }
        }

        float3 pigment = material.pigment;
        float4 source = raw.read(p);
        float3 direct = source.rgb * source.w - center.rgb;
        directLuma = dot(direct, float3(0.2126f, 0.7152f, 0.0722f));
        cell.color = max(float3(0.0f), direct + sum / weightSum);
        result = resolveInput(cell.color, pigment);
        attributes.write(result, p);
    } else {
        result = raw.read(p);
        cell.color = result.rgb * result.w;
    }
    float3 surfaceColor = presentation.exposure * cell.color;
    if (lighting.toneCompression > 0.0f || presentation.exposure != 1.0f || presentation.outputTransform != 0u) {
        cell.color = mapOutput(surfaceColor, lighting.toneCompression, presentation.outputTransform);
        result = resolveInput(cell.color, material.pigment);
    }
    // Keep glyph thresholds in perceptual steps when presenting linear radiance.
    float level = (presentation.linearLight ? encodeSRGB(result.w) : result.w) * 8.0f;
    if (material.highlightGlyph) {
        // Keep a sparse ramp at low radiance and allocate its higher glyphs to highlights.
        float peak = max(cell.color.r, max(cell.color.g, cell.color.b));
        level = saturate((peak - 0.035f) / 0.40f) * 8.0f;
    }
    uint glyph = uint(level);
    if (stabilize) {
        uint2 objectID = instances[guide >> 16].identity.yz;
        uint reflection = reflectionHistory ? historyGuide.read(p).x : 0;
        if (!material.glyph && hasHistory) {
            // History stays in this cell. Reprojection only estimates how far the surface moved.
            GlyphHistory prior = history[cellIndex];
            bool sameLighting = !reflectionHistory
                || (prior.reflection == reflection && abs(prior.directLuma - directLuma) < 0.05f);
            if (sameLighting && prior.identity.x == tag && prior.identity.y == blocker && prior.identity.w == (guide & 0xffff) && all(prior.objectID == objectID)
                && abs(prior.surface.w - surface.w) < 0.12f && dot(prior.surface.xyz, surface.xyz) > 0.985f) {
                float last = float(prior.identity.z);
                float margin = 0.18f;
                if (tracksGlyphMotion && instances[guide >> 16].offsets.x == deformingVertexBase)
                    margin = glyphMotionMargins[cellIndex];
                else if (adaptStabilization)
                    margin = glyphMargin(p, size, surface.w, priorOffsets[guide >> 16].xyz, camera, priorView);
                if (margin > 0.0f && level >= last - margin && level < last + (1.0f + margin)) {
                    glyph = prior.identity.z;
                }
            }
        }
        history[cellIndex] = {surface, uint4(tag, blocker, glyph, guide & 0xffff), objectID, reflection, directLuma};
    }
    cell.glyph = material.glyph ? uchar(material.glyph) : uchar(ramp[glyph]);
    if (usesScattering) cell.color = mapOutput(surfaceColor + inScatter, lighting.toneCompression, presentation.outputTransform);
    if (lighting.bloomThreshold > 0.0f) {
        writeGlyph(cell, p, cells);
        float peak = max(cell.color.r, max(cell.color.g, cell.color.b));
        float gain = material.emissionChannel ? smoothstep(lighting.bloomThreshold, 1.0f, peak) : 0.0f;
        glow.write(float4(cell.color * gain, 0), p);
    } else {
        storeCell(cell, p, cells, glow);
    }
}
