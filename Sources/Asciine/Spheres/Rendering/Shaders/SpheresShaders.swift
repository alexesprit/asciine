// swift-format-ignore
let spheresShaderSource = #"""
struct SphereVertex {
    float3 position;
    float3 normal;
};

struct SphereObject {
    float4 centerAndRadius;
    float4 colorAndID;
};

vertex SurfaceVaryings sphere_vertex(
    uint id [[vertex_id]], constant float4x4 &viewProjection [[buffer(0)]],
    const device SphereVertex *mesh [[buffer(1)]], constant SphereObject &object [[buffer(2)]],
    constant float3 &light [[buffer(3)]]) {
    SphereVertex vertexData = mesh[id];
    float3 world = object.centerAndRadius.xyz + vertexData.position * object.centerAndRadius.w;
    float4 clip = viewProjection * float4(world, 1.0f);
    float illumination = 0.18f + 0.82f * saturate(dot(vertexData.normal, light));
    return {float4(clip.xy / clip.w, clip.z / 64.0f, 1.0f), float4(object.colorAndID.rgb, illumination), (uint(object.colorAndID.w) << 8) | 2u};
}

fragment Attributes sphere_fragment(SurfaceVaryings v [[stage_in]]) {
    return {v.attributes, v.tag};
}

kernel void sphere_resolve(
    texture2d<float, access::write> cells [[texture(0)]],
    texture2d<float, access::write> glow [[texture(1)]],
    texture2d<float, access::read> attributes [[texture(2)]],
    texture2d<uint, access::read> tags [[texture(3)]],
    uint2 p [[thread_position_in_grid]]) {
    if (p.x >= cells.get_width() || p.y >= cells.get_height()) return;
    Cell cell = {' ', float3(0.0f)};
    uint object = tags.read(p).x;
    if (object != 0) {
        float4 surface = attributes.read(p);
        constexpr char ramp[] = ".:-=+*#%@";
        cell.glyph = (object >> 8) == 1 ? '.' : uchar(ramp[uint(saturate(surface.w) * 8.0f)]);
        cell.color = surface.rgb * surface.w;
    }
    storeCell(cell, p, cells, glow);
}
"""#

extension SpheresScene {
    var program: GridProgram { Self.shaders }
    static let shaders = GridProgram(source: gridShaderSource + "\n" + spheresShaderSource)
}
