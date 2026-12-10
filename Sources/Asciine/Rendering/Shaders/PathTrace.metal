#include "ASCIISky.h"
#include "Camera.h"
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

/// Reconstructed surface. Distance is measured along the unit world-space ray.
/// The slot addresses the instance table and areaLightIndex follows TraceFace’s one-based convention.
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

// Swift upload layouts are TraceMaterialUniforms and TraceFrameUniforms in TraceUniforms.swift.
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
// TraceAcceleration writes vertex/index/face/material offsets and the tag and persistent instance ID.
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

#include "PathTraceMedium.h"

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

static Hit intersectSurface(ray r, instance_acceleration_structure scene, Meshes meshes, float3 light,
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

/// Offsets the world-space origin along the geometric normal toward the outgoing side
/// to reduce self-intersections. Bias is in scene units.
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

static float3 environmentRadiance(float3 origin, float3 direction, constant Lighting &lighting,
                          constant SkyField &sky, bool includeDisks) {
    if (sky.skyLow.w > 0.5f) {
        return sampleSkyField(origin, direction, sky, includeDisks);
    }
    return mix(lighting.skyLow, lighting.skyHigh, saturate(direction.y));
}

// W carries relative illumination for glyph selection. RGB * W reconstructs linear radiance.
static float4 resolveInput(float3 radiance, float3 pigment) {
    constexpr float3 luma = float3(0.2126f, 0.7152f, 0.0722f);
    float illumination = max(0.001f, saturate(dot(radiance, luma) / max(0.000001f, dot(pigment, luma))));
    return float4(radiance / illumination, illumination);
}

/// Advances the RNG state once and returns a 24-bit sample in [0, 1).
static float random(thread uint &state) {
    state = hash(state + 0x9e3779b9u);
    return float(state >> 8) * (1.0f / 16777216.0f);
}

#include "PathTraceBSDF.h"

/// Re-aims from the offset origin and stops short of the target to exclude the emitter itself.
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

static float3 evaluateDirectionalAndSpotLighting(
    Hit hit, ray r, constant Lighting &lighting, constant SkyField &sky,
    instance_acceleration_structure scene, Meshes meshes,
    thread uint &occluder1, thread uint &occluder2, thread uint &shadowCount,
    uint exportedSpotlightCount, thread float3 &spotlightIrradiance,
    bool inClearVolume = false, FocusedLight focused = {}) {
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

#include "PathTraceAreaLights.h"

// One stochastic path from the primary hit, including explicit area-light samples at surfaces.
static float3 samplePathRadiance(Hit hit, ray r, instance_acceleration_structure scene, Meshes meshes,
                                 constant Lighting &lighting, constant SkyField &sky, uint primaryPick, uint bounceLimit,
                                 thread uint &state, thread uint &pathCount, thread uint &shadowCount) {
    float3 total = float3(0.0f), throughput = float3(1.0f);
    // Closed optics share one clear interior index. The count tracks overlap of
    // their volumes, and crossings without an index change spend no bounce.
    uint clearDepth = 0;
    for (uint bounce = 0, step = 0; bounce < bounceLimit && (!usesDielectrics || step < bounceLimit + 16); ++step) {
        uint pick = bounce == 0 ? primaryPick : randomLightPick;
        total += throughput * sampleAreaLight(hit, r, scene, meshes, lighting, pick, true, state, shadowCount,
                                              clearDepth != 0);

        // Sample the next direction and apply its scattering weight to throughput.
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

        // Follow the sampled ray and accumulate radiance from the next event.
        ray incoming = r;
        Hit previous = hit;
        r = secondaryRay(origin, hit.geometricNormal, direction, dielectric ? 0.00005f : 0.002f);
        pathCount++;
        hit = intersectSurface(r, scene, meshes, lighting.direction);
        if (!hit.tag) {
            float3 radiance = environmentRadiance(r.origin, direction, lighting, sky, specular);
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
            float weight = emitterHitMISWeight(hit, previous, incoming, r, specular, lighting, meshes);
            total += weight * throughput
                * hitEmission(hit, r, lighting, meshes);
        }
        uint occluder1 = 0, occluder2 = 0;
        float3 unusedIrradiance = 0.0f;
        total += throughput * evaluateDirectionalAndSpotLighting(
            hit, r, lighting, sky, scene, meshes, occluder1, occluder2, shadowCount, 0,
            unusedIrradiance, clearDepth != 0);
        if (bounce == bounceLimit)
            total += throughput * sampleAreaLight(hit, r, scene, meshes, lighting, randomLightPick, false, state,
                                              shadowCount, clearDepth != 0);
    }
    return total;
}

struct TemporalFrame {
    // Deterministic surface radiance and its primary blocker are used to check history.
    packed_float3 direct;
    uint blocker;
    // RGB includes sampled area lights and bounced transport. W is the second luminance moment.
    float4 stochasticAndMoment;
    // XYZ is the world-space geometric normal. W is forward depth, zero when no paths were traced.
    float4 surface;
};
static_assert(sizeof(TemporalFrame) == 48, "Match the host temporal input stride");
constant float3 temporalLuma = float3(0.2126f, 0.7152f, 0.0722f);

static ray makePrimaryRay(uint2 p, constant CameraRay &cam, thread float &forward) {
    ray primary;
    cameraCellRay(p, cam, primary.origin, primary.direction);
    // Convert forward depths to distances along the normalized world-space ray.
    forward = dot(primary.direction, cam.forwardAndFar.xyz);
    primary.min_distance = cam.positionAndNear.w / forward;
    primary.max_distance = cam.forwardAndFar.w / forward;

    return primary;
}

// Scalar illumination used by the diagnostic tracing modes.
static float diagnosticIllumination(Hit hit, ray r, constant Lighting &lighting,
                                    instance_acceleration_structure scene, Meshes meshes,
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
    Hit hit = intersectSurface(primary, scene, meshes, lighting.direction, &correspondence);
    if (usesScattering) {
        float distance = hit.distance > 0.0f ? hit.distance : min(primary.max_distance, medium->distantLightDistance);
        volume.write(primaryInScatter(primary, distance, lighting, *medium, scene), p);
    }
    uint occluder = 0, occluder2 = 0, reflectionObject = 0;
    bool shadowRay = false, reflectionShadow = false;
    uint pathCount = 0, pathShadows = 0, primaryShadows = 0;
    float4 value = float4(0.0f), sampledLight = float4(0.0f);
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
        float3 analyticLight = evaluateDirectionalAndSpotLighting(
            hit, primary, lighting, sky, scene, meshes, occluder, occluder2,
            primaryShadows, lighting.exportedSpotlightCount, exportedIrradiance, false, focused);
        float3 emitted = hitEmission(hit, primary, lighting, meshes);
        float hazeDensity = atmosphere.hazeColorAndDensity.w;
        float hazeMax = atmosphere.hazeMaxAndEmissionKeep.x;
        float haze = (hazeDensity > 0.0f && hazeMax > 0.0f)
            ? hazeMax * (1.0f - exp(-hazeDensity * hit.distance))
            : 0.0f;
        float transmit = 1.0f - haze;
        float emitTransmit = mix(transmit, 1.0f, saturate(atmosphere.hazeMaxAndEmissionKeep.y));
        float3 deterministicRadiance = analyticLight * transmit + emitted * emitTransmit
            + atmosphere.hazeColorAndDensity.rgb * haze;
        // A shared random rotation gives each point a uniform marginal while spreading the batch across the CDF.
        uint shift = hash(cell ^ hash(sampling.seed + 0xc2b2ae35u) ^ hash(sampling.firstSample)) >> 8;
        float3 total = float3(0.0f);
        float secondMoment = 0.0f;
        for (uint sample = 0; sample < sampling.samples; ++sample) {
            uint rng = hash(cell ^ hash(sampling.seed) ^ hash(sampling.firstSample + sample));
            uint pick = randomLightPick;
            if (lighting.lightBins && stratifyLights && sampling.samples > 1)
                pick = (shift + sample * lighting.lightBins / sampling.samples) & (lighting.lightBins - 1u);
            float3 sampleValue = samplePathRadiance(
                hit, primary, scene, meshes, lighting, sky, pick, sampling.bounces, rng, pathCount, pathShadows);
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
        float3 sampledRadiance = (total / float(count)) * transmit;
        if (usesTemporal) {
            float momentScale = transmit * transmit;
            frame = {packed_float3(deterministicRadiance), packBlocker(occluder, occluder2),
                     float4(sampledRadiance, (secondMoment / float(count)) * momentScale),
                     float4(hit.geometricNormal, hit.distance * forward)};
        }
        if (usesMedium && !usesTemporal) {
            float3 t = waterTransmittance(primary.origin, primary.origin + primary.direction * hit.distance,
                                          hit.distance, *medium);
            deterministicRadiance *= t;
            sampledRadiance *= t;
        }
        value = resolveInput(deterministicRadiance + sampledRadiance, pigment);
        sampledLight = float4(sampledRadiance, 0.0f);
    } else if (!pathTracing && hit.tag) {
        float3 pigment = meshes.materials[hit.material].pigment;
        float illumination = diagnosticIllumination(hit, primary, lighting, scene, meshes, occluder, shadowRay);
        value = float4(pigment, illumination);
        if (meshes.materials[hit.material].emissionChannel)
            value = resolveInput(hitEmission(hit, primary, lighting, meshes), pigment);
        float specular = reflectionProbability(meshes.materials[hit.material], hit, primary, lighting);
        if (mode == 3 && specular > 0.0f) {
            float3 direction = mirrorDirection(hit, primary.direction);
            ray bounce = secondaryRay(primary.origin + primary.direction * hit.distance, hit.geometricNormal, direction);
            Hit reflection = intersectSurface(bounce, scene, meshes, lighting.direction);
            reflectionObject = (reflection.tag >> 8) + 1;
            float3 reflected = environmentRadiance(bounce.origin, direction, lighting, sky, true);
            if (reflection.tag) {
                uint blockerObject;
                reflected = meshes.materials[reflection.material].pigment
                    * diagnosticIllumination(reflection, bounce, lighting, scene, meshes, blockerObject, reflectionShadow);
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
            Hit guide = intersectSurface(probe, scene, meshes, lighting.direction);
            if (guide.tag) {
                uint4 id = instances[guide.slot].identity;
                uint range = uint(guide.distance * 4.0f);
                reflected = hash(guide.tag ^ hash(id.y) ^ hash(id.z) ^ hash(guide.material) ^ hash(range));
            }
        }
        historyGuide.write(reflected, p);
    }
    uint tag = hit.tag;
    // Shared by temporal and glyph resolve. Low 16 bits select material, high 16 bits select instance.
    materialSlots.write((hit.slot << 16) | hit.material, p);
    if (!usesTemporal) attributes.write(value, p);
    tags.write(tag, p);
    if (!is_null_texture(spotlightIrradiance)) spotlightIrradiance.write(float4(exportedIrradiance, 0.0f), p);
    if (!usesTemporal && !is_null_texture(scatter)) scatter.write(sampledLight, p);
    if (!is_null_texture(effects)) {
        float4 info = pathTracing
            ? float4(effectBlocker(occluder, occluder2), float(primaryShadows), float(pathCount), float(pathShadows))
            : float4(float(occluder), float(shadowRay), float(reflectionObject), float(reflectionShadow));
        effects.write(info, p);
    }
    if (!is_null_texture(diagnostics)) diagnostics.write(float4(hit.normal, hit.distance * forward), p);
}

#include "PathTraceTemporal.h"

#include "PathTraceResolve.h"
