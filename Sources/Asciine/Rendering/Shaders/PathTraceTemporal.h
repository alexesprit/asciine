enum TemporalEvent : uint {
    accepted = 0, reset = 1, cameraCut = 2, globalLight = 3, offscreen = 4,
    identityChanged = 5, depthChanged = 6, normalChanged = 7, directChanged = 8,
    shadowChanged = 9, noSurface = 11, dielectricHit = 12
};

struct TemporalMotion {
    // Matches PathTracer's current-world or prior-mesh-local to prior-world transform.
    float4x4 priorPoint;
    float3x3 priorNormal;
};
static_assert(sizeof(TemporalMotion) == 112, "Match the host motion stride");

struct TemporalHistory {
    float4 radianceAndQ;  // W is the sum of squared normalized sample weights.
    float4 surface;  // XYZ: world-space normal. W: forward depth for reprojection.
    uint4 identity;
    packed_float3 direct;
    uint blocker;
    // Sample mass, age in frames, and second luminance moment.
    packed_float3 moments;
    uint primitive;
};
static_assert(sizeof(TemporalHistory) == 80, "Match the host temporal history stride");

/// Reconstructs the world hit at a cell center from forward depth along the camera axis.
static float3 surfacePoint(uint2 p, float depth, constant CameraRay &camera) {
    float3 displacement = camera.firstCell.xyz + float(p.x) * camera.stepX.xyz + float(p.y) * camera.stepY.xyz;
    return camera.positionAndNear.xyz + depth * camera.forwardAndFar.xyz
        + displacement * (camera.firstCell.w != 0.0f ? 1.0f : depth);
}

/// Picks the nearest compatible history texel among the four around the reprojected
/// center. Depth, normal and identity gates keep samples on the corresponding surface.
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
