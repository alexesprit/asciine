#include "PathTrace.metal"

struct Input { float4 lobe, normal, geometry, view, toward, uniform, pigment; };
struct Output { float4 direction, weight, evaluation, distribution, sampleEvaluation; };

kernel void probeGGX(const device Input *input [[buffer(0)]], device Output *output [[buffer(1)]],
                     uint id [[thread_position_in_grid]]) {
    Input x = input[id];
    GGXSample sample = sampleGGX(x.lobe, x.normal.xyz, x.geometry.xyz, x.view.xyz, x.uniform.xy);
    GGXEvaluation evaluation = evaluateGGX(x.lobe, x.normal.xyz, x.geometry.xyz, x.view.xyz, x.toward.xyz);
    float ch = dot(x.normal.xyz, x.toward.xyz);
    float distribution = x.lobe.w > 0.0f && ch > 0.0f
        ? ggxDistribution(x.lobe.w, x.normal.xyz, x.toward.xyz, ch) : 0.0f;
    GGXEvaluation sampled = evaluateGGX(x.lobe, x.normal.xyz, x.geometry.xyz, x.view.xyz, sample.direction);
    output[id] = {float4(sample.direction, sample.pdf), float4(sample.weight, float(sample.valid)),
                  float4(evaluation.projectedScatter(), evaluation.pdf), float4(distribution),
                  float4(sampled.projectedScatter(), sampled.pdf)};
}

kernel void probeDiffuseGGX(const device Input *input [[buffer(0)]], device Output *output [[buffer(1)]],
                            uint id [[thread_position_in_grid]]) {
    Input x = input[id];
    Material material = {};
    material.mode = diffuseGGXMaterial;
    material.ggx = x.lobe;
    material.pigment = x.pigment.xyz;
    Hit hit = {};
    hit.normal = x.normal.xyz;
    hit.geometricNormal = x.geometry.xyz;
    uint state = as_type<uint>(x.uniform.w);
    GGXSample sample = sampleGGXMaterial(material, hit, x.view.xyz, state);
    GGXMaterialEvaluation evaluation = evaluateGGXMaterial(material, hit, x.view.xyz, x.toward.xyz);
    GGXMaterialEvaluation sampled = evaluateGGXMaterial(material, hit, x.view.xyz, sample.direction);
    DiffuseGGXProbabilities p = diffuseGGXProbabilities(
        diffuseGGXPigment(material), material.ggx.xyz, diffuseGGXAttenuation(saturate(dot(hit.normal, x.view.xyz))));
    float qSpecular = evaluateGGX(x.lobe, hit.normal, hit.geometricNormal, x.view.xyz, x.toward.xyz).pdf;
    output[id] = {float4(sample.direction, sample.pdf), float4(sample.weight, float(sample.valid)),
                  float4(evaluation.projectedScatter, evaluation.pdf), float4(p.diffuse, p.specular, qSpecular, 0),
                  float4(sampled.projectedScatter, sampled.pdf)};
}

kernel void probeGGXEndpoint(instance_acceleration_structure scene [[buffer(0)]],
                             const device Vertex *vertices [[buffer(1)]], const device uint *indices [[buffer(2)]],
                             const device Face *faces [[buffer(3)]],
                             const device Geometry *instances [[buffer(4)]],
                             const device Material *materials [[buffer(5)]],
                             constant float4 *input [[buffer(8)]], device float4 *output [[buffer(9)]],
                             const device AreaLight *lights [[buffer(10)]]) {
    float3 origin = input[0].xyz;
    float2 uv = input[1].xy;
    AreaLight light = lights[0];
    float3 offset = ggxTriangleOffset(light, origin, uv);
    ray connection = {origin, offset * rsqrt(dot(offset, offset)), 0.0f, secondaryRange};
    Meshes meshes = {vertices, indices, faces, instances, materials, lights, nullptr, nullptr};
    uint count = 0;
    GGXEmitterEndpoint endpoint = ggxEmitterEndpoint(connection, light, materials[light.material], 1, true,
                                                      scene, meshes, count);
    intersector<triangle_data, instancing> query;
    query.assume_geometry_type(geometry_type::triangle);
    auto capped = query.intersect(connection, scene, 0xff);
    bool continuation = capped.type != intersection_type::none
        && faces[instances[capped.instance_id].offsets.z + capped.primitive_id].areaLightIndex == 1;
    output[0] = float4(length(offset), endpoint.distance, float(endpoint.reachableByContinuation), float(continuation));
    output[1] = float4(connection.direction, float(count));
}

kernel void probeGGXBalance(instance_acceleration_structure scene [[buffer(0)]],
                            const device Vertex *vertices [[buffer(1)]], const device uint *indices [[buffer(2)]],
                            const device Face *faces [[buffer(3)]], const device Geometry *instances [[buffer(4)]],
                            const device Material *materials [[buffer(5)]], constant Lighting &lighting [[buffer(7)]],
                            device float4 *output [[buffer(9)]], const device AreaLight *lights [[buffer(10)]]) {
    Meshes meshes = {vertices, indices, faces, instances, materials, lights, nullptr, nullptr};
    float3 normal(0, 0, 1);
    ray incoming = {normal, -normal, 0.0f, secondaryRange};
    Hit receiver = {0x102, 0, 0, 1.0f, normal, normal};
    uint state = 7, count = 0;
    uint pick = lighting.lightBins - 1;
    float3 lightSide = sampleAreaLight(receiver, incoming, scene, meshes, lighting, pick, true, state, count);
    state = 7;
    float3 terminal = sampleAreaLight(receiver, incoming, scene, meshes, lighting, pick, false, state, count);
    state = 7;
    random(state);
    float u = sqrt(random(state)), v = random(state);
    float3 origin = secondaryBias * normal;
    float3 offset = ggxTriangleOffset(lights[1], origin, float2(u * (1.0f - v), u * v));
    ray bounce = secondaryRay(0.0f, normal, offset * rsqrt(dot(offset, offset)));
    Hit hit = intersectSurface(bounce, scene, meshes, normal);
    uint mass = lightMass(lights, 1);
    float pLight = ggxLightPDF(lights[1], mass, lighting.lightBins, hit.geometricNormal, bounce.direction, hit.distance);
    float pBSDF = evaluateGGXMaterial(materials[0], receiver, normal, bounce.direction).pdf;
    float hitSide = emitterHitMISWeight(hit, receiver, incoming, bounce, false, pBSDF, lighting, meshes);
    output[0] = float4(float(mass) / float(lighting.lightBins), pLight, pBSDF, float(hit.areaLightIndex));
    output[1] = float4(lightSide.x / terminal.x, hitSide, terminal.x, lightSide.x);
    hit.areaLightIndex = 0;
    float unregistered = emitterHitMISWeight(hit, receiver, incoming, bounce, false, pBSDF, lighting, meshes);
    float zeroMass = ggxLightPDF(lights[1], 0, lighting.lightBins, hit.geometricNormal, bounce.direction, hit.distance);
    float near = ggxLightPDF(lights[1], mass, lighting.lightBins, hit.geometricNormal, bounce.direction, 0.001f);
    output[2] = float4(unregistered, zeroMass, near, hit.distance);
    hit.areaLightIndex = 2;
    hit.emitterBarycentric = float2(0.01f, 0.01f); // on the triangle but off the connection ray
    float inconsistent = emitterHitMISWeight(hit, receiver, incoming, bounce, false, pBSDF, lighting, meshes);
    hit = intersectSurface(bounce, scene, meshes, normal);
    float delta = emitterHitMISWeight(hit, receiver, incoming, bounce, false, 0.0f, lighting, meshes);
    output[3] = float4(inconsistent, delta, 0, 0);
}
