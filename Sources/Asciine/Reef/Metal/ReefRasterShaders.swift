// swift-format-ignore
let reefRasterShaderSource = #"""
struct ResolveUniforms {
    uint width, height, countStatus, unused;
    float4 camera;   // x, y, z, focal
    float4 grid;     // cx, cy, aspect, time
    float4 sand;     // w holds the anemone radius
    float4 light, anemone, anemoneTip;
    float4 right, up, forward;
};

float reefSmooth(float a, float b, float x) {
    float t = saturate((x - a) / (b - a));
    return t * t * (3.0f - 2.0f * t);
}

float hash01(int x, int y) {
    uint h = uint(x) * 0x85EBCA6Bu ^ uint(y) * 0xC2B2AE35u;
    h ^= h >> 15;
    h *= 0x2C1B3C6Du;
    h ^= h >> 12;
    h *= 0x297A2D39u;
    h ^= h >> 15;
    return float(h >> 8) / 16777216.0f;
}

float noise(float x, float y) {
    float xi = floor(x), yi = floor(y);
    float fx = x - xi, fy = y - yi;
    float u = fx * fx * (3.0f - 2.0f * fx);
    float v = fy * fy * (3.0f - 2.0f * fy);
    int ix = int(xi), iy = int(yi);
    float a = mix(hash01(ix, iy), hash01(ix + 1, iy), u);
    float b = mix(hash01(ix, iy + 1), hash01(ix + 1, iy + 1), u);
    return mix(a, b, v);
}

constant float rasterFar = 64.0f;

struct Rim {
    bool edge;
    float x, y;
};

struct Neighborhood {
    depth2d<float, access::read> depth;
    texture2d<uint, access::read> tags;
    constant ResolveUniforms &u;
    int2 p;
    uint tag;
    float z;

    float inside(int dx, int dy) const {
        int2 other = p + int2(dx, dy);
        if (other.x < 0 || other.y < 0 || other.x >= int(u.width) || other.y >= int(u.height)) return 1.0f;
        uint neighbor = tags.read(uint2(other)).x;
        if ((neighbor & 0xffffffu) == (tag & 0xffffffu)) return 1.0f;
        return neighbor != 0 && depth.read(uint2(other)) < z - 0.02f / rasterFar ? 1.0f : 0.0f;
    }

    Rim rim() const {
        float l = inside(-1, 0), r = inside(1, 0), u = inside(0, -1), d = inside(0, 1);
        bool edge = l == 0.0f || r == 0.0f;
        if (!edge) {
            if (u == 0.0f && d == 0.0f) return {false, 0.0f, 0.0f};
            if (u == 0.0f) edge = inside(0, 2) == 1.0f && inside(0, 3) == 1.0f;
            if (d == 0.0f) edge = inside(0, -2) == 1.0f && inside(0, -3) == 1.0f;
        }
        if (!edge) return {false, 0.0f, 0.0f};
        float ul = inside(-1, -1), ur = inside(1, -1), dl = inside(-1, 1), dr = inside(1, 1);
        return {true, (ur + 2.0f * r + dr) - (ul + 2.0f * l + dl),
                      (dl + 2.0f * d + dr) - (ul + 2.0f * u + ur)};
    }
};

uchar rimGlyph(Rim rim, bool rounded) {
    float tx = -rim.y, ty = rim.x;
    float ax = abs(tx), ay = abs(ty);
    if (ay < 0.42f * ax) return rim.y > 0.0f ? '-' : '_';
    if (ax < 0.42f * ay) return rounded ? (rim.x > 0.0f ? '(' : ')') : '|';
    return tx * ty < 0.0f ? '/' : '\\';
}

uchar strokeGlyph(float dx, float dy) {
    float ax = abs(dx), ay = abs(dy);
    if (ay < 0.42f * ax) return '-';
    if (ax < 0.42f * ay) return '|';
    return dx * dy < 0.0f ? '/' : '\\';
}

// Clip-space w = 1 keeps depth and material parameters affine in cell space,
// as in the CPU rasterizer. Depth is scaled by a power of two within the scene's range.
float3 project(float3 p, constant ResolveUniforms &u) {
    float3 d = p - u.camera.xyz;
    float z = max(dot(d, u.forward.xyz), \#(Camera.nearDistance)f);
    float k = u.camera.w / z;
    return float3(u.grid.x + dot(d, u.right.xyz) * k * u.grid.z,
                  u.grid.y - dot(d, u.up.xyz) * k, z);
}

float4 clipPosition(float3 cell, constant ResolveUniforms &u) {
    return float4(cell.x * 2.0f / float(u.width) - 1.0f,
                  1.0f - cell.y * 2.0f / float(u.height), cell.z / rasterFar, 1.0f);
}

struct Surface {
    float4 positionAndLight, parameterAndTag;
};

float2 strokeDirection(float2 delta) {
    return delta / max(length(delta), 1e-4f);
}

vertex SurfaceVaryings reef_surface_vertex(uint id [[vertex_id]], constant ResolveUniforms &u [[buffer(0)]],
                                           const device Surface *mesh [[buffer(1)]]) {
    Surface v = mesh[id];
    uint tag = uint(v.parameterAndTag.w);
    return {clipPosition(project(v.positionAndLight.xyz, u), u),
            float4(v.parameterAndTag.xyz, v.positionAndLight.w), tag};
}

fragment Attributes reef_surface_fragment(SurfaceVaryings v [[stage_in]]) {
    return {v.attributes, v.tag};
}

struct Detail {
    float4 a, b, parameterAndBias;
    uint tag;
};

struct DetailVaryings {
    float4 position [[position]];
    float4 a [[flat]];
    float4 delta [[flat]];
    float3 parameter [[flat]];
    uint tag [[flat]];
    int steps [[flat]];
};

vertex DetailVaryings reef_detail_vertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                         constant ResolveUniforms &u [[buffer(0)]],
                                         const device Detail *details [[buffer(1)]]) {
    Detail detail = details[id];
    if (detail.tag == 0) return {float4(2, 2, 0, 1), {}, {}, {}, 0, 1};
    float4 a = float4(project(detail.a.xyz, u), detail.a.w);
    float4 b = float4(project(detail.b.xyz, u), detail.b.w);
    a.z += detail.parameterAndBias.w;
    b.z += detail.parameterAndBias.w;
    float4 d = b - a;
    float span = max(abs(d.x), abs(d.y));
    if (!isfinite(span) || span > 4000.0f) {
        return {float4(2, 2, 0, 1), a, d, detail.parameterAndBias.xyz, detail.tag, 1};
    }
    int steps = max(int(ceil(span)), 1);
    uint tag = detail.tag;
    if (tag == 1) tag |= uint(strokeGlyph(d.x, d.y)) << 24;
    float3 param = detail.parameterAndBias.xyz;
    if ((tag & 255u) == 3) param.yz = strokeDirection(d.xy);

    // Cover the cell centres that could contain a stroke sample, including sub-cell strokes.
    // Major-axis padding is one cell; minor-axis padding also covers the slope of that extension.
    bool xMajor = abs(d.x) >= abs(d.y);
    float major = xMajor ? d.x : d.y;
    float minor = xMajor ? d.y : d.x;
    float2 end = corner >= 2 ? b.xy : a.xy;
    float along = (corner >= 2 ? 1.0f : -1.0f) * (major >= 0.0f ? 1.0f : -1.0f);
    float across = (corner & 1) != 0 ? 2.0f : -2.0f;
    if (span > 0.0f) across += along * minor / major;
    end += xMajor ? float2(along, across) : float2(across, along);
    return {clipPosition(float3(end, 0.0f), u), a, d, param, tag, steps};
}

struct DetailFragment {
    float4 values [[color(0)]];
    uint tag [[color(1)]];
    float depth [[depth(any)]];
};

fragment DetailFragment reef_detail_fragment(DetailVaryings v [[stage_in]]) {
    float2 cell = floor(v.position.xy);
    bool xMajor = abs(v.delta.x) >= abs(v.delta.y);
    float major = xMajor ? v.delta.x : v.delta.y;
    float centre = xMajor ? v.position.x - v.a.x : v.position.y - v.a.y;
    // For spans over one cell, adjacent samples are at least half a cell apart.
    // Only samples near this cell on the major axis can cover it.
    int nearest = v.steps == 1 ? 0 : int(round(clamp(centre / major, 0.0f, 1.0f) * float(v.steps)));
    float4 best = float4(0, 0, rasterFar, 0);
    for (int k = max(0, nearest - 2); k <= min(v.steps, nearest + 2); ++k) {
        float4 sample = v.a + v.delta * (float(k) / float(v.steps));
        if (all(floor(sample.xy) == cell) && sample.z < best.z) best = sample;
    }
    if (best.z == rasterFar) discard_fragment();
    return {float4(v.parameter, best.w), v.tag, best.z / rasterFar};
}

"""#
