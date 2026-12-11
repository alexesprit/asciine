constant bool stabilize [[function_constant(2)]];
constant bool adaptStabilization [[function_constant(3)]];
constant bool filterIndirect [[function_constant(4)]];
constant bool suppressIsolated [[function_constant(13)]];

static float glyphMargin(uint2 p, uint2 size, float depth, float3 priorOffset,
                         constant CameraRay &camera, constant float4x4 &priorView) {
    float3 hit = cameraWorldPointAtForwardDepth(p, depth, camera);
    float4 clip = priorView * float4(hit + priorOffset, 1.0f);
    return glyphMarginFromClip(p, size, clip, camera.positionAndNear.w);
}

// Per-cell glyph hysteresis. PathTraceTemporal.h holds reprojected radiance history.
struct GlyphHistory {
    float4 surface;
    uint4 identity;
    uint2 objectID;
};
static_assert(sizeof(GlyphHistory) == 48, "Match the host glyph history stride");

static float3 compressTone(float3 color, float compression) {
    float peak = max(color.r, max(color.g, color.b));
    return color / (1.0f + compression * (1.0f + peak));
}

// One scalar gain preserves chromaticity and leaves headroom without a hard highlight plateau.
static float3 mapOutput(float3 color, float compression, uint transform) {
    if (transform == 1u) return color / (1.0f + max(color.r, max(color.g, color.b)));
    if (transform == 2u) return color;  // Explicit extended transform requests retain passthrough.
    return compressTone(color, compression);
}

struct ResolvePresentation { uint linearLight; float exposure; uint outputTransform; uint sdrTransform; float hdrGain; float hdrKnee; };
static_assert(sizeof(ResolvePresentation) == 24
    && __builtin_offsetof(ResolvePresentation, exposure) == 4
    && __builtin_offsetof(ResolvePresentation, outputTransform) == 8
    && __builtin_offsetof(ResolvePresentation, sdrTransform) == 12
    && __builtin_offsetof(ResolvePresentation, hdrGain) == 16
    && __builtin_offsetof(ResolvePresentation, hdrKnee) == 20,
    "Match the Swift trace resolve uniforms");

// HDR/EDR payload: exact SDR display value (clamped as SDR storage would), plus a
// display-domain extension above the knee. The extension is defined in display
// space (never assumes scene-referred radiance 1.0 equals white) and is material
// agnostic: any surface whose SDR tone-mapped value exceeds the knee extends.
static float3 hdrPayload(float3 color, float compression, uint sdrTransform,
                         float gain, float knee) {
    float3 d = mapOutput(color, compression, sdrTransform);
    return clamp(d, float3(0.0f), float3(1.0f)) + gain * max(float3(0.0f), d - knee);
}

// Applies the active output mapping: HDR (transform 2) yields the extended SDR
// payload; otherwise the historical SDR mapping unchanged.
static float3 presentationColor(float3 color, float compression,
                                constant ResolvePresentation &p) {
    if (p.outputTransform == 2u) {
        return hdrPayload(color, compression, p.sdrTransform, p.hdrGain, p.hdrKnee);
    }
    return mapOutput(color, compression, p.outputTransform);
}

// Filters unexposed scene-linear stochastic RGB. The normal, forward depth, blocker
// and packed instance/material IDs are guides on the same cell grid.
static float3 filterStochasticRadiance(
    uint2 p, uint2 size, uint tag, uint guide, float4 surface, uint blocker, Material material, float3 center,
    texture2d<float, access::read> scatter, texture2d<float, access::read> geometry,
    texture2d<float, access::read> effects, texture2d<uint, access::read> tags,
    texture2d<uint, access::read> materialSlots) {
    float3 sum = 2.0f * center;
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
            float3 delta = indirect - center;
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
        float centerLuma = dot(center, luma);
        float limit = brightestNeighbor + max(0.08f, 1.5f * brightestNeighbor);
        if (centerLuma > limit) {
            // Compatible neighbors bound the center without its radiance controlling their weights.
            sum = 2.0f * (limit / centerLuma) * center + neighborhood;
            weightSum = 2.0f + neighborhoodWeight;
        }
    }
    return sum / weightSum;
}

// PathTracer.encode binds TraceResolveUniforms at buffer 9 and supplies the unexposed
// radiance planes from trace or temporal. Grid.h defines the final packed cell.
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
            cell.color = presentationColor(inScatter, lighting.toneCompression, presentation);
            // A perceptual ramp gives the low-luminance range enough glyph levels.
            float3 appearance = presentation.outputTransform == 2u
                ? mapOutput(inScatter, lighting.toneCompression, presentation.sdrTransform) : cell.color;
            float level = sqrt(saturate(dot(appearance, temporalLuma)));
            cell.glyph = uchar(ramp[uint(level * 8.0f)]);
        }
        if (presentation.outputTransform == 2u) {
            writeGlyph(cell, p, cells);
            float3 seed = mapOutput(inScatter, lighting.toneCompression, presentation.sdrTransform);
            glow.write(float4(seed * ink(cell.glyph), 0.0f), p);
        } else {
            storeCell(cell, p, cells, glow);
        }
        return;
    }

    uint guide = materialSlots.read(p).x;
    Material material = materials[guide & 0xffff];
    float4 result;
    float4 surface = float4(0.0f);
    uint blocker = 0;
    if (filterIndirect) {
        float4 center = scatter.read(p);
        surface = geometry.read(p);
        blocker = uint(effects.read(p).x);
        float3 filtered = filterStochasticRadiance(
            p, size, tag, guide, surface, blocker, material, center.rgb, scatter, geometry, effects, tags, materialSlots);
        float3 pigment = material.pigment;
        float4 source = raw.read(p);
        // Recover deterministic illumination from the unfiltered total before adding
        // the spatially filtered stochastic term. Exposure follows this recombination.
        float3 direct = source.rgb * source.w - center.rgb;
        cell.color = max(float3(0.0f), direct + filtered);
        result = resolveInput(cell.color, pigment);
        attributes.write(result, p);
    } else {
        result = raw.read(p);
        cell.color = result.rgb * result.w;
    }
    float3 surfaceColor = presentation.exposure * cell.color;
    // HDR keeps the raw SDR-mapped value as the glow seed (SDR saturates it in
    // the final blur), independent of the extended cell payload.
    float3 hdrGlowSeed = float3(0.0f);
    if (lighting.toneCompression > 0.0f || presentation.exposure != 1.0f || presentation.outputTransform != 0u) {
        if (presentation.outputTransform == 2u) {
            // HDR/EDR: payload = exact SDR tone-mapped display value (clamped as
            // SDR storage would) plus a display-domain extension above the knee.
            // The default ramp uses the SDR-mapped value. The highlight ramp reads cell.color.
            hdrGlowSeed = mapOutput(surfaceColor, lighting.toneCompression, presentation.sdrTransform);
            cell.color = presentationColor(surfaceColor, lighting.toneCompression, presentation);
            result = resolveInput(
                mapOutput(surfaceColor, lighting.toneCompression, presentation.sdrTransform),
                material.pigment);
        } else {
            cell.color = mapOutput(surfaceColor, lighting.toneCompression, presentation.outputTransform);
            result = resolveInput(cell.color, material.pigment);
        }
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
        if (!material.glyph && hasHistory) {
            // History stays in this cell. Reprojection only estimates how far the surface moved.
            GlyphHistory prior = history[cellIndex];
            if (prior.identity.x == tag && prior.identity.y == blocker && prior.identity.w == (guide & 0xffff) && all(prior.objectID == objectID)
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
        history[cellIndex] = {surface, uint4(tag, blocker, glyph, guide & 0xffff), objectID};
    }
    cell.glyph = material.glyph ? uchar(material.glyph) : uchar(ramp[glyph]);
    if (usesScattering) {
        cell.color = presentationColor(surfaceColor + inScatter, lighting.toneCompression, presentation);
        if (presentation.outputTransform == 2u) {
            hdrGlowSeed = mapOutput(surfaceColor + inScatter, lighting.toneCompression, presentation.sdrTransform);
        }
    }
    if (lighting.bloomThreshold > 0.0f) {
        writeGlyph(cell, p, cells);
        float peak = max(cell.color.r, max(cell.color.g, cell.color.b));
        float gain = material.emissionChannel ? smoothstep(lighting.bloomThreshold, 1.0f, peak) : 0.0f;
        // HDR seeds the bloom glow with the raw SDR-mapped value (as SDR does),
        // so zero-gain halos match; positive gain lets the halo extend.
        float3 bloomColor = presentation.outputTransform == 2u ? hdrGlowSeed : cell.color;
        glow.write(float4(bloomColor * gain, 0), p);
    } else if (presentation.outputTransform == 2u) {
        // HDR: write the cell (payload) and seed the glow with the raw SDR value,
        // matching the SDR path; the final blur saturates it at zero gain.
        writeGlyph(cell, p, cells);
        glow.write(float4(hdrGlowSeed * ink(cell.glyph), 0.0f), p);
    } else {
        storeCell(cell, p, cells, glow);
    }
}
