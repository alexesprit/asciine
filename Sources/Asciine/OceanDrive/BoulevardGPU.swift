import Metal
import QuartzCore
import simd

final class BoulevardGPU: SceneGPU, GridFrame {
    private let scene: BoulevardScene
    private let buffers: IndexedBuffers
    private let faces, parts: MTLBuffer
    private struct CarDraw {
        // periphery:ignore - Read by boulevard_vertex.
        var pose: SIMD4<Float>
        // periphery:ignore - Read by boulevard_vertex.
        var owner: UInt32
        // periphery:ignore - Read by boulevard_vertex.
        var tailIntensity: Float
    }
    private var cars: [(Range<Int>, CarDraw)] = []
    private var wind = SIMD4<Float>.zero
    private var footprints: [WetFootprint] = []
    private let projection: simd_float4x4
    private let raster: MTLRenderPipelineState
    let resolve: MTLComputePipelineState
    private(set) var scenePreparationTime: CFTimeInterval = 0

    init(scene: BoulevardScene, device: MTLDevice, library: MTLLibrary) throws {
        // One normal and one rigid/sheared part per four-vertex flat face.
        var faceData = stride(from: 0, to: scene.world.vertices.count, by: 4).map {
            let vertex = scene.world.vertices[$0]
            let finish = Boulevard.Finish(rawValue: UInt8(truncatingIfNeeded: vertex.tag))
            return PalmFace(normal: vertex.normal, part: -1, twoSided: finish?.isTwoSided == true ? 1 : 0)
        }
        var partData: [PalmPart] = []
        func bind(_ vertices: Range<Int>, _ part: PalmPart) {
            let index = Int32(partData.count)
            partData.append(part)
            for i in stride(from: vertices.lowerBound, to: vertices.upperBound, by: 4) {
                faceData[i / 4].part = index
            }
        }
        for palm in scene.world.palms {
            bind(
                palm.upperTrunk,
                PalmPart(
                    pivotAndPhase: SIMD4(palm.hinge, palm.phase), axisAndPhase: .zero,
                    inverseHeight: 1 / (palm.crown.y - palm.hinge.y)))
            for frond in palm.fronds {
                bind(
                    frond.vertices,
                    PalmPart(
                        pivotAndPhase: SIMD4(palm.crown, palm.phase),
                        axisAndPhase: SIMD4(frond.axis, frond.phase), inverseHeight: 0))
            }
        }
        guard
            MemoryLayout<PalmFace>.stride == 32, MemoryLayout<PalmPart>.stride == 48,
            let faces = device.makeBuffer(bytes: faceData, length: faceData.count * MemoryLayout<PalmFace>.stride),
            let parts = device.makeBuffer(bytes: partData, length: partData.count * MemoryLayout<PalmPart>.stride),
            let mesh = IndexedBuffers(
                device: device, vertices: BoulevardSurface.prepare(scene.world), indices: scene.world.indices),
            let function = library.makeFunction(name: "boulevard_resolve")
        else { throw GridSetupError() }
        self.scene = scene
        self.faces = faces
        self.parts = parts
        buffers = mesh
        projection = gridProjection(scene.cam, cols: scene.cols, rows: scene.rows)
        raster = try gridPipeline("boulevard", device: device, library: library)
        resolve = try device.makeComputePipelineState(function: function)
    }

    func prepare(
        command _: MTLCommandBuffer, timings _: GPUStageTimings?, measureGeometry: Bool,
        collectStatus _: Bool, cpuProfile: CPUFrameProfile?
    ) -> GridFrame? {
        let start = measureGeometry ? CACurrentMediaTime() : 0
        let cpuStart = cpuProfile != nil ? threadCPUTime() : 0
        cars.removeAll(keepingCapacity: true)
        for car in scene.traffic.cars {
            let draw = CarDraw(
                pose: car.pose(in: scene.traffic.settings.lanes[car.lane]), owner: car.owner,
                tailIntensity: car.tailIntensity)
            cars.append((scene.mesh(for: car).indices, draw))
        }
        if scene.weather.wetness > 0 { footprints = scene.lamps.project(scene) }
        wind = SIMD4(scene.time, scene.windIntensity, scene.weather.wind.x, scene.weather.wind.y)
        scenePreparationTime = measureGeometry ? CACurrentMediaTime() - start : 0
        if let cpuProfile { cpuProfile.preparation += threadCPUTime() - cpuStart }
        return self
    }

    func draw(on encoder: MTLRenderCommandEncoder) {
        var matrix = projection
        let env = scene.environment
        var light = SIMD4(env.direction, env.ambient)
        var tint = SIMD4(env.tint, env.windows)
        var emission = SIMD4(env.neon, env.vehicleLamps, env.streetLamps, 0)
        encoder.setVertexBytes(&light, length: MemoryLayout.size(ofValue: light), index: 6)
        encoder.setVertexBytes(&tint, length: MemoryLayout.size(ofValue: tint), index: 7)
        encoder.setVertexBytes(&emission, length: MemoryLayout.size(ofValue: emission), index: 8)
        encoder.setRenderPipelineState(raster)
        encoder.setVertexBytes(&matrix, length: MemoryLayout.size(ofValue: matrix), index: 0)
        encoder.setVertexBytes(&wind, length: MemoryLayout.size(ofValue: wind), index: 2)
        encoder.setVertexBuffer(faces, offset: 0, index: 3)
        encoder.setVertexBuffer(parts, offset: 0, index: 4)
        encoder.setVertexBuffer(buffers.vertices, offset: 0, index: 1)
        func draw(_ indices: Range<Int>, _ car: CarDraw) {
            var instance = car
            encoder.setVertexBytes(&instance, length: MemoryLayout<CarDraw>.stride, index: 5)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: indices.count, indexType: .uint32,
                indexBuffer: buffers.indices, indexBufferOffset: indices.lowerBound * 4)
        }
        let streetCount = scene.world.carMeshes.first?.indices.lowerBound ?? buffers.count
        draw(0..<streetCount, CarDraw(pose: .zero, owner: 0, tailIntensity: 0))
        for (indices, car) in cars { draw(indices, car) }
    }

    func bindResolve(_ encoder: MTLComputeCommandEncoder) {
        let tile = RainGeneration.tile(rows: scene.rows, aspect: scene.cam.aspect)
        var weather = SIMD4(
            scene.weather.seed, UInt32(tile.x), UInt32(tile.y),
            scene.weather.wetness > 0 ? UInt32(footprints.count) : 0)
        var wetness = scene.weather.wetness
        encoder.setBytes(&wetness, length: 4, index: 2)
        var count = UInt32(scene.weather.hasDrops ? scene.weather.births.count : 0)
        encoder.setBytes(&count, length: 4, index: 3)
        var samples = simd_float4x4()
        if count > 0 {
            let right = SIMD2(scene.cam.right.x, scene.cam.right.z)
            for (i, birth) in scene.weather.births.enumerated() {
                samples[i] = RainGeneration(birth, weather: scene.weather, right: right).sample
            }
        }
        encoder.setBytes(&samples, length: MemoryLayout.size(ofValue: samples), index: 4)
        encoder.setBytes(&weather, length: 16, index: 0)
        // Eight hotel emitters plus four lamps for each of at most sixteen cars fit in inline Metal constants.
        if scene.weather.wetness > 0 && !footprints.isEmpty {
            encoder.setBytes(footprints, length: footprints.count * MemoryLayout<WetFootprint>.stride, index: 1)
        } else {
            var empty = WetFootprint(ellipse: .zero, color: .zero)
            encoder.setBytes(&empty, length: MemoryLayout<WetFootprint>.stride, index: 1)
        }
    }
}

// Swift/Metal layouts for immutable world-space rig inputs.
private struct PalmFace {
    // periphery:ignore - Read by boulevard_vertex.
    let normal: V3
    // periphery:ignore - Metal reads the part index; -1 denotes a static face.
    var part: Int32
    // periphery:ignore - Material lighting property read by posePalm.
    let twoSided: UInt32
}

private struct PalmPart {
    // periphery:ignore - Read by boulevard_vertex.
    let pivotAndPhase: SIMD4<Float>
    // periphery:ignore - Frond rotation axis and phase.
    let axisAndPhase: SIMD4<Float>
    // periphery:ignore - Upper trunk inverse height, zero for a frond.
    let inverseHeight: Float
}

// swift-format-ignore
let boulevardShaders = #"""
struct StreetVertex { float3 position; float4 attributes; uint tag; };

struct CarDraw { float4 pose; uint owner; float tailIntensity; };
struct PalmFace { float3 normal; int part; uint twoSided; };
struct PalmPart { float4 pivotAndPhase, axisAndPhase; float inverseHeight; };

// Same rest-pose transforms as PalmRig.swift, evaluated before projection.
float3 posePalm(thread StreetVertex &v, PalmFace face, constant PalmPart &part, float4 wind) {
    float3 normal = face.normal;
    float t = wind.x;
    float strength = wind.y * smoothstep(0.0f, 2.0f, t);
    float phase = part.pivotAndPhase.w;
    float3 drift = strength * (0.10f + 0.027f * sin(0.68f * t + phase)) * float3(wind.z, 0, wind.w);
    float3 relative = v.position - part.pivotAndPhase.xyz;
    if (part.inverseHeight > 0.0f) {
        float3 slope = drift * part.inverseHeight;
        v.position += slope * relative.y;
        // Inverse transpose of the Y-dependent horizontal shear.
        normal.y -= dot(slope, normal);
    } else {
        float frondPhase = part.axisAndPhase.w;
        float response = dot(float3(wind.z, 0, wind.w), cross(float3(0,1,0), part.axisAndPhase.xyz));
        float angle = strength * response * (0.038f + 0.045f * sin(0.94f * t + frondPhase) + 0.018f * sin(1.39f * t + 2 * frondPhase));
        float halfCos;
        float3 q = part.axisAndPhase.xyz * sincos(0.5f * angle, halfCos);
        // Quaternion rotation minus identity, matching the CPU rest-position offset.
        v.position += drift + 2 * cross(q, cross(q, relative) + halfCos * relative);
        normal += 2 * cross(q, cross(q, normal) + halfCos * normal);
    }
    return normalize(normal);
}

vertex SurfaceVaryings boulevard_vertex(uint i [[vertex_id]], constant float4x4 &matrix [[buffer(0)]],
                                        device const StreetVertex *vertices [[buffer(1)]], constant float4 &wind [[buffer(2)]],
                                        device const PalmFace *faces [[buffer(3)]], constant PalmPart *parts [[buffer(4)]],
                                        constant CarDraw &car [[buffer(5)]], constant float4 &light [[buffer(6)]],
                                        constant float4 &tint [[buffer(7)]], constant float4 &emission [[buffer(8)]]) {
    StreetVertex v = vertices[i];
    PalmFace face = faces[i / 4];
    float3 n = face.normal;
    if (face.part >= 0) n = posePalm(v, face, parts[face.part], wind);
    if (car.owner != 0) {
        float4 pose = car.pose;
        uint finish = v.tag & 255u;
        if (finish == \#(Boulevard.Finish.tailLamp.rawValue)u) {
            finish = \#(Boulevard.Finish.neon.rawValue)u;
            v.attributes.w = car.tailIntensity;
        }
        v.tag = (car.owner << 8) | finish;
        float grade = \#(Boulevard.downhillGrade)f * saturate((pose.x - \#(Boulevard.crest)f) / \#(Boulevard.wheelbase)f + 0.5f);
        float3 forward = normalize(float3(pose.w, -pose.w * grade, 0));
        float3x3 rotation(forward, float3(grade, 1, 0) * abs(forward.x), float3(0, 0, pose.w));
        v.position = pose.xyz + rotation * v.position;
        n = rotation * face.normal;
    }
    uint finish = v.tag & 255u;
    if (finish == \#(Boulevard.Finish.neon.rawValue)u) {
        v.attributes.w *= car.owner ? emission.y : emission.x;
    } else if (finish == \#(Boulevard.Finish.canopyLamp.rawValue)u) {
        v.tag = (v.tag & ~255u) | \#(Boulevard.Finish.neon.rawValue)u;
        v.attributes.w = emission.z;
    } else if (finish == \#(Boulevard.Finish.window.rawValue)u) {
        v.attributes.w = tint.w;
    } else {
        float cosine = dot(n, light.xyz);
        v.attributes.w = light.w + 0.52f * (face.twoSided ? abs(cosine) : max(0.0f, cosine));
        v.attributes.rgb *= tint.rgb;
    }
    float4 p = matrix * float4(v.position, 1);
    // Hardware clips near crossings and interpolates reciprocal W.
    return {float4(p.xy, p.w - 0.05f, p.w), v.attributes, v.tag};
}

struct StreetSample { float4 attributes [[color(0)]]; uint tag [[color(1)]]; float depth [[depth(any)]]; };
fragment StreetSample boulevard_fragment(SurfaceVaryings v [[stage_in]]) {
    return {v.attributes, v.tag, 1.0f / (64.0f * v.position.w)};
}

struct WetFootprint { float4 ellipse; float4 color; };
kernel void boulevard_resolve(texture2d<float, access::write> cells [[texture(0)]],
                             texture2d<float, access::write> glow [[texture(1)]],
                             texture2d<float, access::read> attrs [[texture(2)]],
                             texture2d<uint, access::read> tags [[texture(3)]],
                             constant uint4 &weather [[buffer(0)]], constant WetFootprint *lights [[buffer(1)]],
                             constant float &wetness [[buffer(2)]], constant uint &count [[buffer(3)]],
                             constant float4 *births [[buffer(4)]], uint2 p [[thread_position_in_grid]]) {
    if (any(p >= uint2(cells.get_width(), cells.get_height()))) return;
    float4 a = attrs.read(p);
    uint finish = tags.read(p).x & 255u;
    constexpr char ramp[] = ".:-=+*#%@";
    uchar glyph = ' ';
    switch (finish) {
        case 0: break;
        case 2: glyph = '.'; break;
        case 4: glyph = ':'; break;
        case 5: glyph = '#'; break;
        case 6: glyph = '@'; break;
        case 8: glyph = '='; break;
        default: glyph = ramp[uint(saturate(a.w) * 8.0f)];
    }
    float3 color = finish ? a.rgb * a.w : float3(0);
    if (wetness > 0 && finish == 2u) {
        float3 reflected(0);
        float ripple = float((p.y * 0x85EBCA6Bu ^ p.y * p.y * 0x27D4EB2Du) >> 24) / 255;
        for (uint i = 0; i < weather.w; ++i) {
            float4 e = lights[i].ellipse;
            float2 d = (float2(p) + 0.5f - e.xy) * e.zw;
            float weight = max(0.0f, 1.0f - dot(d, d));
            if (lights[i].color.w > 0) {
                if (d.y <= -0.22f || d.y >= 1 || (d.y >= 0.15f && ripple <= 0.18f)) continue;
                float across = abs(d.x + (ripple - 0.5f) * 0.65f);
                float band = saturate((0.6f + ripple * 0.75f - across) * 2);
                weight = band * min(1 + d.y / 0.22f, 1 - d.y) * (0.85f + 0.5f * ripple);
            }
            reflected += lights[i].color.rgb * weight;
        }
        float grain = float((p.x * 13u ^ p.y * 83u ^ p.x * p.y) & 7u) / 7.0f;
        color = color * (1 - 0.34f * wetness) + reflected * (wetness * (0.22f + grain * 0.67f));
        if (wetness * max(reflected.r, max(reflected.g, reflected.b)) > 0.13f) glyph = grain > 0.55f ? '=' : '-';
    }
    if (finish == 0u || finish == 2u) {
        for (uint j = 0; j < count; ++j) {
            float4 sample = births[j];
            uint slot = uint(int(sample.w));
            uint2 tile = weather.yz;
            uint2 q = p + (slot * uint2(11,7)) % tile;
            uint2 id = q / tile;
            uint h = id.x * 0x9E3779B9u ^ id.y * 0x85EBCA6Bu ^ slot * 0xC2B2AE35u ^ weather.x;
            h ^= h >> 16; h *= 0x7FEB352Du; h ^= h >> 15;
            if (float(h & 255u) + 0.5f >= sample.y * 256) continue;
            float size = float((h >> 8) & 63u) / 63 * (0.44f + 0.56f * sample.y);
            float age = sample.x - float((h >> 14) & 31u) / 128;
            float life = 0.72f + float((h >> 19) & 31u) / 64;
            if (age <= 0 || age >= life) continue;
            float x = 0.20f + float(h >> 24) / 255 * 0.60f + sample.z;
            float y = 0.12f + float((h >> 13) & 15u) / 128 + age * (0.33f + 0.29f * size);
            int k = int(y * tile.y) - int(q.y % tile.y);
            if (q.x % tile.x != uint(x * tile.x) || k < 0 || k > int(min(size * size * 0.17f, age * (0.33f + 0.29f * size)) * tile.y)) continue;
            float light = (0.50f + 0.29f * size + float(h >> 28) / 80) * min(1.0f, min(age, life - age) * 10);
            color += float3(0.22f, 0.27f, 0.34f) * (light / float(1 + k));
            glyph = sample.z < -0.012f ? '/' : (sample.z > 0.012f ? 92 : '|');
        }
    }
    writeGlyph({glyph, color}, p, cells);
    bool emissive = finish == \#(Boulevard.Finish.window.rawValue) || finish == \#(Boulevard.Finish.neon.rawValue);
    float weight = emissive ? smoothstep(\#(BoulevardScene.bloomThreshold)f, 1.0f, max(color.r, max(color.g, color.b))) : 0.0f;
    glow.write(float4(color * weight, 0), p);
}
"""#
