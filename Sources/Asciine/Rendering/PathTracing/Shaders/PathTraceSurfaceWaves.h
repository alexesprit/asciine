// Focused directional irradiance through a local wave surface. Swift packs wave modes in TraceSurfaceWaves.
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
