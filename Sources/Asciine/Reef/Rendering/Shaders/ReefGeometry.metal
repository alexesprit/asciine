#include "Reef.h"

// Mesh and stroke formulas mirror the CPU reef drawing passes.
struct GeometryFrame {
    float4 position, forward, up, side, velocity;
    uint4 counts;
    uint bubbleCount;
};

struct FishVertex {
    float4 position;  // w is the spine displacement at this ring
    float4 local;
};

struct DrawLayout {
    uint vertexCount, instanceCount, vertexStart, baseInstance;
    uint dorsal, anal;
};

struct CoralStroke {
    float4 aAndPhase, bAndGlyph, tint;
};

struct Particle {
    float4 positionAndPhaseOrSize;
    float speedOrDelay;
};

// Swift Float.pi is rounded toward zero. The fin profiles depend on its endpoint sine.
constant float reefPi = 0x1.921fb4p+1f;
constant uint fishRings = 34, fishSides = 22;
constant uint armNodes = 12, armSides = 8;
constant uint armVertices = (armNodes + 1) * armSides + 1;
constant uint pairedRays = 32, tailRays = 21;

float3 reefNorm(float3 v, float3 fallback = float3(0, 1, 0)) {
    float l2 = dot(v, v);
    return l2 > 1e-12f ? v / sqrt(l2) : fallback;
}

float eyeDepth(float3 p, constant ResolveUniforms &u) {
    return max(dot(p - u.camera.xyz, u.forward.xyz), ASCIINE_NEAR_DISTANCE);
}

float fog(float z) { return clamp(1.0f - (z - 4.7f) * 0.3f, 0.3f, 1.0f); }
float armFog(float z) { return clamp(1.04f - (z - 4.9f) * 0.36f, 0.36f, 1.0f); }

float halfWidth(float s) { return halfHeight(s) * (0.68f - 0.38f * min(s, 1.0f)); }

float lateral(float s, constant GeometryFrame &f) {
    float amp = 0.04f + 0.075f * f.position.w;
    float env = 0.08f + 0.92f * precise::pow(max(s, 0.0f), 1.8f);
    float c = s - 0.4f;
    return amp * env * precise::sin(f.forward.w - (2.0f * reefPi) * 0.85f * s) + f.up.w * 0.2f * c * c;
}

float3 world(float3 p, constant GeometryFrame &f) {
    return f.position.xyz + (f.forward.xyz * p.x + f.up.xyz * p.y + f.side.xyz * p.z) * 1.2f;
}

uint finRays(float s0, float s1, float y, constant GeometryFrame &f, constant ResolveUniforms &u) {
    float3 a = project(world(float3(0.5f - s0, y, lateral(s0, f)), f), u);
    float3 b = project(world(float3(0.5f - s1, y, lateral(s1, f)), f), u);
    float d = max(abs(b.x - a.x), abs(b.y - a.y) * 1.5f);
    return uint(clamp(int(d * 0.92f) + 1, 5, 72));
}

kernel void reef_pose(constant ResolveUniforms &u [[buffer(0)]],
                      constant GeometryFrame &f [[buffer(1)]],
                      device FishVertex *pose [[buffer(2)]],
                      device DrawLayout &layout [[buffer(3)]],
                      device atomic_uint *count [[buffer(4)]],
                      uint id [[thread_position_in_grid]]) {
    if (id >= fishRings * fishSides) return;
    if (id == 0) {
        uint dorsal = finRays(0.24f, 0.81f, 0.2f, f, u);
        uint anal = finRays(0.60f, 0.83f, -0.15f, f, u);
        uint details = f.counts.y * (armNodes - 1) + 2 + (dorsal + anal + pairedRays + tailRays) * 7
                     + f.counts.z + f.counts.w + f.bubbleCount;
        layout = {4, details, 0, 0, dorsal, anal};
        atomic_store_explicit(count, 0, memory_order_relaxed);
    }
    float s = precise::pow(float(id / fishSides) / float(fishRings - 1), 1.25f);
    float a = float(id % fishSides) / float(fishSides) * (2.0f * reefPi);
    float ca = precise::cos(a), h = halfHeight(s);
    float3 p = float3(0.5f - s, h * precise::sin(a), h * (0.68f - 0.38f * s) * (ca < 0 ? -1.0f : 1.0f)
                                                 * precise::pow(abs(ca), 1.25f));
    float2 e = p.xy - float2(0.5f - 0.09f, 0.055f);
    float ed = sqrt(e.x * e.x + e.y * e.y) / (0.044f * 1.7f);
    float bulge = 0;
    if (ed < 1.0f && abs(ca) > 0.3f) {
        float q = 1.0f - ed * ed;
        bulge = (ca < 0 ? -1.0f : 1.0f) * 0.026f * q * q;
    }
    float lat = lateral(s, f);
    pose[id] = {float4(world(float3(p.xy, p.z + bulge + lat), f), lat), float4(p, 0)};
}

float armAlong(float t) { return 0.08f + 0.92f * reefSmooth(0.02f, 0.72f, t); }

Surface armVertex(uint id, const device float3 *nodes, const device float2 *arms, constant ResolveUniforms &u) {
    uint arm = id / armVertices, v = id % armVertices;
    uint k = min(v / armSides, armNodes - 1);
    const device float3 *spine = nodes + arm * armNodes;
    float3 a = spine[max(k, 1u) - 1], b = spine[min(k + 1, armNodes - 1)], p = spine[k];
    float3 t = reefNorm(b - a);
    float along = float(k) / float(armNodes - 1);
    float2 dir = strokeDirection(project(b, u).xy - project(a, u).xy);
    float4 parameters = float4(along, dir, float(3u | ((100u + arm) << 8)));
    float2 armParams = arms[arm];
    if (v == armVertices - 1) {
        float3 tip = p + t * (armParams.x * 0.92f * 1.15f);
        return {float4(tip, armParams.y * armFog(eyeDepth(tip, u))), parameters};
    }
    float3 e1 = reefNorm(cross(t, reefNorm(u.camera.xyz - p)), float3(1, 0, 0));
    float3 e2 = cross(e1, t);
    float angle = float(v % armSides) / float(armSides) * (2.0f * reefPi);
    float3 n = e1 * precise::cos(angle) + e2 * precise::sin(angle);
    float q = (along - 0.9f) / 0.09f;
    float r = armParams.x * (1.0f - 0.28f * along + 0.2f * precise::exp(-(q * q)));
    float f = armFog(eyeDepth(p, u));
    if (v / armSides == armNodes) {
        return {float4(p + t * (r * 0.7f) + n * (r * 0.72f), armParams.y * f * 0.9f), parameters};
    }
    float shade = 0.5f + 0.62f * max(0.0f, dot(n, reefNorm(float3(-0.75f, 0.5f, 0.45f))));
    return {float4(p + n * r, min(armAlong(along) * shade * armParams.y * f, 1.0f)), parameters};
}

Surface fishVertex(uint id, const device FishVertex *pose, constant GeometryFrame &f,
                   constant ResolveUniforms &u) {
    uint i = id / fishSides, j = id % fishSides;
    uint ia = max(i, 1u) - 1, ib = min(i + 1, fishRings - 1);
    uint ja = (j + fishSides - 1) % fishSides, jb = (j + 1) % fishSides;
    FishVertex v = pose[id];
    float3 p = v.position.xyz;
    float3 n = f.forward.xyz;
    if (i != 0) {
        float3 ds = pose[ib * fishSides + j].position.xyz - pose[ia * fishSides + j].position.xyz;
        float3 da = pose[i * fishSides + jb].position.xyz - pose[i * fishSides + ja].position.xyz;
        n = reefNorm(cross(da, ds), n);
        if (dot(n, p - world(float3(v.local.x, 0, v.position.w), f)) < 0) n = -n;
    }
    float diff = max(0.0f, dot(n, reefNorm(float3(-0.3f, 0.9f, 0.35f))));
    float head = max(0.0f, dot(n, reefNorm(u.camera.xyz - p)));
    float time = u.grid.w;
    float light = 0.3f + 0.5f * diff + 0.3f * head * head;
    light *= 0.82f + 0.36f * noise(p.x * 3.1f + time * 0.9f, p.y * 2.2f + p.z * 3.1f - time * 0.6f);
    return {float4(p, min(light, 1.0f) * (0.45f + 0.55f * fog(eyeDepth(p, u)))), float4(v.local.xyz, 258)};
}

// Direct details carry atlas intent in the interpolant used for lighting by shaded geometry.
Detail mark(float3 p, uint glyph, float3 color, float bias = 0, bool explicitGlyph = false) {
    return {float4(p, float(explicitGlyph)), float4(p, float(explicitGlyph)), float4(color, bias), 1u | (glyph << 24)};
}

Detail line(float3 a, float3 b, float3 color, bool explicitGlyph = false) {
    return {float4(a, float(explicitGlyph)), float4(b, float(explicitGlyph)), float4(color, 0), 1u};
}

Detail armFilament(uint id, const device float3 *nodes, const device float2 *arms,
                   constant ResolveUniforms &u) {
    uint arm = id / (armNodes - 1), k = id % (armNodes - 1);
    float3 a = nodes[arm * armNodes + k], b = nodes[arm * armNodes + k + 1];
    float ta = float(k) / float(armNodes - 1), tb = float(k + 1) / float(armNodes - 1);
    float la = armAlong(ta) * arms[arm].y * armFog(eyeDepth(a, u)) * 0.9f;
    float lb = armAlong(tb) * arms[arm].y * armFog(eyeDepth(b, u)) * 0.9f;
    return {float4(a, la), float4(b, lb), float4(ta, 0, 0, 0.01f), 3u | ((100u + arm) << 8)};
}

Detail fishEye(uint id, constant GeometryFrame &f, constant ResolveUniforms &u) {
    float side = id == 0 ? -1.0f : 1.0f;
    float x = 0.5f - 0.09f, s = 0.5f - x;
    float hh = halfHeight(s), y = 0.055f;
    float z = halfWidth(s) * sqrt(1.0f - (y * y) / (hh * hh)) * side;
    float3 p = world(float3(x, y, z + lateral(s, f)), f) + f.side.xyz * (side * 0.004f);
    if (0.044f * 1.2f * u.camera.w * u.grid.z / eyeDepth(p, u) > 1.2f) return {};
    return mark(p, '@', float3(255, 236, 170) / 255.0f, -0.012f, true);
}

float3 finColor(float q) {
    float3 deep = float3(230, 72, 20) / 255.0f, orange = float3(255, 126, 26) / 255.0f;
    float3 dark = float3(104, 80, 148) / 255.0f;
    if (q < 0.5f) return mix(deep, orange, q * 2.0f);
    if (q < 0.62f) return mix(orange, dark, (q - 0.5f) / 0.12f);
    if (q < 0.84f) return dark;
    return float3(208, 224, 255) / 255.0f;
}

void fishRay(uint id, uint dorsal, uint anal, constant GeometryFrame &f, constant ResolveUniforms &u,
             device Detail *out) {
    float3 a, b, mid;
    uint analEnd = dorsal + anal, pairedEnd = analEnd + pairedRays;
    bool curved = id >= pairedEnd;
    float bright = 0.95f;
    if (id < dorsal) {
        float t = float(id) / float(dorsal - 1);
        float s = 0.24f + 0.57f * t;
        float l1 = t < 0.52f ? precise::pow(precise::sin(reefPi * t / 0.52f), 0.55f) * 0.12f : 0;
        float l2 = t > 0.42f ? precise::pow(precise::sin(reefPi * (t - 0.42f) / 0.58f), 0.6f) * 0.15f : 0;
        float h = max(max(l1, l2), 0.03f), y = halfHeight(s) * 0.9f;
        float st = s + h * (0.03f + 0.2f * t * t);
        a = world(float3(0.5f - s, y, lateral(s, f)), f);
        b = world(float3(0.5f - st, y + h, lateral(st + 0.04f, f) + 0.012f * precise::sin(f.forward.w * 1.3f - 9.0f * t)), f);
    } else if (id < analEnd) {
        float t = float(id - dorsal) / float(anal - 1);
        float s = 0.60f + 0.23f * t;
        float h = 0.03f + 0.1f * precise::pow(precise::sin(reefPi * t), 0.6f), y = -halfHeight(s) * 0.9f;
        float st = s + h * 0.45f;
        a = world(float3(0.5f - s, y, lateral(s, f)), f);
        b = world(float3(0.5f - st, y - h, lateral(st + 0.04f, f)), f);
        bright *= 0.8f;
    } else if (id < pairedEnd) {
        uint ray = id - analEnd;
        float side = ray < 16 ? -1.0f : 1.0f;
        uint k = ray % 16;
        if (k < 6) {
            float s = 0.37f, t = float(k) / 5.0f;
            float angle = 0.3f + 0.75f * t, len = 0.15f * (1.0f - 0.35f * abs(t - 0.45f) * 2.0f);
            float3 base = float3(0.5f - s, -halfHeight(s) * 0.88f, side * halfWidth(s) * 0.45f);
            float3 tip = base + float3(-precise::sin(angle), -precise::cos(angle), side * 0.28f) * len;
            a = world(base + float3(0, 0, lateral(s, f)), f);
            b = world(tip + float3(0, 0, lateral(0.5f - tip.x, f)), f);
            bright *= 0.8f;
        } else {
            float s = 0.31f;
            float3 hinge = float3(0.5f - s, -0.22f * halfHeight(s), side * halfWidth(s) * 0.9f);
            float beat = f.side.w + (side > 0.0f ? 0.0f : 2.2f);
            float open = 0.62f + 0.36f * precise::sin(beat) - 0.25f * f.position.w;
            float3 axis = reefNorm(float3(-1, -0.18f, 0)) * precise::cos(open) + reefNorm(float3(0, -0.25f, side)) * precise::sin(open);
            float spread = float(k - 6) / 9.0f * 2.0f - 1.0f;
            float phi = 0.8f * spread + 0.22f * precise::sin(beat - 1.3f * spread);
            float len = 0.2f * (1.0f - 0.3f * spread * spread);
            float3 dir = axis * precise::cos(phi) + reefNorm(float3(0.2f, 1, 0)) * precise::sin(phi);
            float3 lat = float3(0, 0, lateral(s, f));
            a = world(hinge + lat, f);
            b = world(hinge + dir * len + lat, f);
        }
    } else {
        float spread = float(id - pairedEnd) / float(tailRays - 1) * 2.0f - 1.0f;
        float phi = 0.82f * spread, len = 0.23f * (1.0f - 0.12f * spread * spread);
        float y = halfHeight(1) * 0.9f * spread;
        float dx = len * precise::cos(phi), dy = len * precise::sin(phi);
        a = world(float3(-0.48f, y, lateral(0.98f, f)), f);
        mid = world(float3(-0.48f - dx * 0.5f, y + dy * 0.5f, lateral(0.98f + dx * 0.5f + 0.03f, f)), f);
        b = world(float3(-0.48f - dx, y + dy, lateral(0.98f + dx + 0.08f, f)), f);
    }
    if (!curved) mid = (a + b) * 0.5f;
    // A tail ray has its own control point; the other rays are straight.
    // Use the same quadratic evaluation for both, including the intermediate rounding.
    float3 prev = a;
    for (uint k = 1; k <= 7; ++k) {
        float q = float(k) / 7.0f;
        float3 p = mix(mix(a, mid, q), mix(mid, b, q), q);
        float3 color = finColor(q - 0.5f / 7.0f) * (bright * (0.45f + 0.55f * fog(eyeDepth(p, u))));
        out[k - 1] = line(prev, p, color, true);
        prev = p;
    }
}

float3 swayed(float3 p, float phase, constant GeometryFrame &f, float time) {
    float3 d = p - f.position.xyz;
    float near = precise::exp(-dot(d, d) / 0.2f);
    return p + float3(0.05f * p.y * precise::sin(time * 0.6f + phase + p.y * 2.0f), 0, 0)
             + f.velocity.xyz * (near * 0.5f * p.y);
}

Detail coralDetail(CoralStroke c, constant GeometryFrame &f, constant ResolveUniforms &u) {
    float3 b = swayed(c.bAndGlyph.xyz, c.aAndPhase.w, f, u.grid.w);
    uint glyph = uint(c.bAndGlyph.w);
    if (glyph != 0) {
        b.y += 0.02f;
        float lit = min((0.5f + 0.9f * c.bAndGlyph.y) * fog(eyeDepth(b, u)), 1.0f);
        return mark(b, glyph, c.tint.xyz * lit, -0.01f);
    }
    float3 a = swayed(c.aAndPhase.xyz, c.aAndPhase.w, f, u.grid.w);
    float lit = min((0.35f + 0.9f * c.bAndGlyph.y) * fog(eyeDepth(b, u)), 0.85f);
    return line(a, b, c.tint.xyz * lit);
}

Detail particleDetail(Particle particle, bool snow, constant ResolveUniforms &u) {
    float4 p = particle.positionAndPhaseOrSize;
    float z = eyeDepth(p.xyz, u);
    if (z < 0.6f || (!snow && particle.speedOrDelay > 0.0f)) return {};
    if (snow) {
        float w = 0.5f + 0.5f * precise::sin(u.grid.w * particle.speedOrDelay + p.w);
        float b = 0.3f + 0.7f * w * w;
        return mark(p.xyz, b < 0.5f ? '.' : b < 0.8f ? '+' : '*',
                    (float3(104, 160, 250) / 255.0f) * (b * (0.45f + 0.55f * fog(z))));
    }
    return mark(p.xyz, p.w < 0.4f ? '.' : p.w < 0.75f ? 'o' : 'O',
                (float3(170, 214, 255) / 255.0f) * (0.85f * fog(z)));
}

kernel void reef_geometry(constant ResolveUniforms &u [[buffer(0)]],
                          constant GeometryFrame &f [[buffer(1)]],
                          const device FishVertex *pose [[buffer(2)]],
                          const device DrawLayout &layout [[buffer(3)]],
                          const device float3 *nodes [[buffer(5)]],
                          const device float2 *arms [[buffer(6)]],
                          const device CoralStroke *corals [[buffer(7)]],
                          const device Particle *particles [[buffer(8)]],
                          device Surface *surfaces [[buffer(9)]],
                          device Detail *details [[buffer(10)]],
                          uint id [[thread_position_in_grid]]) {
    uint armEnd = f.counts.y * armVertices;
    if (id < armEnd) surfaces[id] = armVertex(id, nodes, arms, u);
    else if (id < armEnd + fishRings * fishSides) surfaces[id] = fishVertex(id - armEnd, pose, f, u);

    uint filamentEnd = f.counts.y * (armNodes - 1);
    uint eyeEnd = filamentEnd + 2;
    uint rays = layout.dorsal + layout.anal + pairedRays + tailRays;
    uint coralEnd = eyeEnd + rays + f.counts.z;
    if (id < filamentEnd) {
        details[id] = armFilament(id, nodes, arms, u);
    } else if (id < eyeEnd) {
        details[id] = fishEye(id - filamentEnd, f, u);
    } else if (id < eyeEnd + rays) {
        uint ray = id - eyeEnd;
        fishRay(ray, layout.dorsal, layout.anal, f, u, details + eyeEnd + ray * 7);
    } else if (id < coralEnd) {
        uint coral = id - eyeEnd - rays;
        details[eyeEnd + rays * 7 + coral] = coralDetail(corals[coral], f, u);
    } else if (id < coralEnd + f.counts.w + f.bubbleCount) {
        uint particle = id - coralEnd;
        details[eyeEnd + rays * 7 + f.counts.z + particle] = particleDetail(particles[particle], particle < f.counts.w, u);
    }
}
