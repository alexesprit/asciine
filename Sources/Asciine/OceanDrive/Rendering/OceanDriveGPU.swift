import Metal
import QuartzCore
import simd

final class OceanDriveGPU: SceneGPU, GridFrame {
    private let scene: OceanDriveScene
    private let buffers: IndexedBuffers
    private let faces, parts: MTLBuffer
    private struct CarDraw {
        // periphery:ignore - Read by oceanDrive_vertex.
        var pose: VehiclePose
        var owner: UInt32
        var tailIntensity: Float
    }
    private var cars: [(Range<Int>, CarDraw)] = []
    private var wind = SIMD4<Float>.zero
    private var footprints: [WetFootprint] = []
    private let projection: simd_float4x4
    private let raster: MTLRenderPipelineState
    let resolve: MTLComputePipelineState
    private(set) var scenePreparationTime: CFTimeInterval = 0

    init(scene: OceanDriveScene, device: MTLDevice, library: MTLLibrary) throws {
        // One normal and one rigid/sheared part per four-vertex flat face.
        var faceData = stride(from: 0, to: scene.geometry.vertices.count, by: 4).map {
            let vertex = scene.geometry.vertices[$0]
            let finish = OceanDriveGeometry.Finish(rawValue: UInt8(truncatingIfNeeded: vertex.tag))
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
        for palm in scene.geometry.palms {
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
            MemoryLayout<VehiclePose>.stride == 64, MemoryLayout<VehiclePose>.offset(of: \.rotation) == 16,
            MemoryLayout<CarDraw>.stride == 80, MemoryLayout<CarDraw>.offset(of: \.owner) == 64,
            MemoryLayout<CarDraw>.offset(of: \.tailIntensity) == 68,
            MemoryLayout<WetFootprint>.stride == 32,
            MemoryLayout<PalmFace>.stride == 32, MemoryLayout<PalmPart>.stride == 48,
            let faces = device.makeBuffer(bytes: faceData, length: faceData.count * MemoryLayout<PalmFace>.stride),
            let parts = device.makeBuffer(bytes: partData, length: partData.count * MemoryLayout<PalmPart>.stride),
            let mesh = IndexedBuffers(
                device: device, vertices: OceanDriveSurface.prepare(scene.geometry), indices: scene.geometry.indices)
        else { throw GridSetupError() }
        self.scene = scene
        self.faces = faces
        self.parts = parts
        buffers = mesh
        projection = gridProjection(scene.cam, cols: scene.cols, rows: scene.rows)
        raster = try gridPipeline("oceanDrive", device: device, library: library)
        resolve = try library.computePipeline("oceanDrive_resolve")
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
            buffers.draw(indices, on: encoder)
        }
        let streetCount = scene.geometry.carMeshes.first?.indices.lowerBound ?? buffers.count
        draw(0..<streetCount, CarDraw(pose: .identity, owner: 0, tailIntensity: 0))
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
    // periphery:ignore - Read by oceanDrive_vertex.
    let normal: V3
    // periphery:ignore - Metal reads the part index; -1 denotes a static face.
    var part: Int32
    // periphery:ignore - Material lighting property read by posePalm.
    let twoSided: UInt32
}

private struct PalmPart {
    // periphery:ignore - Read by oceanDrive_vertex.
    let pivotAndPhase: SIMD4<Float>
    // periphery:ignore - Frond rotation axis and phase.
    let axisAndPhase: SIMD4<Float>
    // periphery:ignore - Upper trunk inverse height, zero for a frond.
    let inverseHeight: Float
}
