import Metal
import QuartzCore
import simd

final class OceanDriveGPU: MetalRasterAdapter, RasterGridFrame {
    private let scene: OceanDriveScene
    private let buffers: IndexedBuffers
    private let parts: MTLBuffer
    private let streetIndices: Range<Int>
    private let carIndices: [Range<Int>]
    private struct CarDraw {
        // periphery:ignore - Read by oceanDrive_v2_vertex.
        var pose: VehiclePose
        var owner: UInt32
        var tailIntensity: Float
        var lampGain: Float
        var paint: V3
        var headlightColor: SIMD4<Float>
    }
    private var cars: [(Range<Int>, CarDraw)] = []
    private var wind = SIMD4<Float>.zero
    private var footprints: [WetFootprint] = []
    private var spots: [TraceSpotLight] = []
    private var headlightCount = 0
    private var spotBuffer: MTLBuffer?
    private var windowBuffer: MTLBuffer?
    private var windowRevision: UInt64?
    private let raster: MTLRenderPipelineState
    let resolve: MTLComputePipelineState
    private(set) var scenePreparationTime: CFTimeInterval = 0

    init(scene: OceanDriveScene, device: MTLDevice, library: MTLLibrary, extendedRange: Bool) throws {
        let source = scene.geometry.mesh
        let streetEnd = scene.geometry.streetTriangles.upperBound
        streetIndices = 0..<(streetEnd * 3)
        carIndices = scene.geometry.carMeshes.map { ($0.triangles.lowerBound * 3)..<($0.triangles.upperBound * 3) }

        var vertices: [RasterVertex] = []
        var indices: [UInt32] = []
        var prepared: [RasterCorner: UInt32] = [:]
        indices.reserveCapacity(source.triangles.count * 3)
        for (primitive, triangle) in source.triangles.enumerated() {
            let tag = triangle.owner << 8 | UInt32(triangle.material.finish.rawValue)
            let headlight = triangle.lamp?.isHeadlight == true
            let pigment = triangle.material.color()
            let facadeSpill = scene.geometry.facadeSpills[triangle.owner]
            let paintOrRoom: Float
            if primitive >= streetEnd {
                paintOrRoom = triangle.material.paintFactor
            } else if triangle.lamp == .canopy && OceanDriveGeometry.isStreetLampOwner(triangle.owner) {
                paintOrRoom = -1
            } else {
                paintOrRoom = Float(scene.windowIndex(for: triangle.windowKey))
            }
            let surface = triangle.surface.map { source.surfaces[$0] }
            let i = triangle.indices
            let midpoint =
                surface?.center
                ?? (source.vertices[Int(i.x)].position + source.vertices[Int(i.y)].position
                    + source.vertices[Int(i.z)].position) / 3
            for corner in 0..<3 {
                let index = i[corner]
                let vertex = source.vertices[Int(index)]
                let normal =
                    vertex.deformationPart == nil && primitive < streetEnd
                    ? surface?.normal ?? vertex.normal : vertex.normal
                let shade = OceanDriveSurface(
                    normal: normal, midpoint: midpoint, pigment: pigment, tag: tag, facadeSpill: facadeSpill,
                    environment: nil)
                let key = RasterCorner(
                    vertex: index, tag: tag, normal: normal, shade: shade.attributes,
                    paintOrRoom: paintOrRoom, headlight: headlight)
                if let previous = prepared[key] {
                    indices.append(previous)
                } else {
                    let next = UInt32(vertices.count)
                    indices.append(next)
                    prepared[key] = next
                    vertices.append(
                        RasterVertex(
                            position: vertex.position, normal: normal, attributes: shade.attributes, tag: tag,
                            part: Int32(vertex.deformationPart ?? -1),
                            twoSided: triangle.material.finish.isTwoSided ? 1 : 0,
                            headlight: headlight ? 1 : 0, paintOrRoom: paintOrRoom))
                }
            }
        }

        var partData = scene.palmParts
        if partData.isEmpty {
            partData.append(PalmPart(pivotAndPhase: .zero, axisAndPhase: .zero, inverseHeight: 0))
        }
        guard
            MemoryLayout<VehiclePose>.stride == 64, MemoryLayout<VehiclePose>.offset(of: \.rotation) == 16,
            MemoryLayout<CarDraw>.stride == 112, MemoryLayout<CarDraw>.offset(of: \.owner) == 64,
            MemoryLayout<CarDraw>.offset(of: \.tailIntensity) == 68, MemoryLayout<CarDraw>.offset(of: \.lampGain) == 72,
            MemoryLayout<CarDraw>.offset(of: \.paint) == 80, MemoryLayout<CarDraw>.offset(of: \.headlightColor) == 96,
            MemoryLayout<WetFootprint>.stride == 32, MemoryLayout<TraceSpotLight>.stride == 48,
            MemoryLayout<RasterRoadLighting>.stride == 80,
            MemoryLayout<RasterRoadLighting>.offset(of: \.lightCount) == 64,
            MemoryLayout<RasterRoadLighting>.offset(of: \.headlightCount) == 76,
            MemoryLayout<RasterVertex>.stride == 64, MemoryLayout<RasterVertex>.offset(of: \.normal) == 16,
            MemoryLayout<RasterVertex>.offset(of: \.attributes) == 32,
            MemoryLayout<RasterVertex>.offset(of: \.tag) == 48, MemoryLayout<RasterVertex>.offset(of: \.part) == 52,
            MemoryLayout<RasterVertex>.offset(of: \.twoSided) == 56,
            MemoryLayout<RasterVertex>.offset(of: \.headlight) == 58,
            MemoryLayout<RasterVertex>.offset(of: \.paintOrRoom) == 60,
            MemoryLayout<OceanDriveRasterLighting>.stride == 96,
            MemoryLayout<OceanDriveRasterAtmosphere>.stride == 64,
            MemoryLayout<SkyField>.stride == 176,
            MemoryLayout<PalmPart>.stride == 48,
            let parts = device.makeBuffer(bytes: partData, length: partData.count * MemoryLayout<PalmPart>.stride),
            let mesh = IndexedBuffers(device: device, vertices: vertices, indices: indices)
        else { throw GridSetupError() }
        self.scene = scene
        self.parts = parts
        buffers = mesh
        raster = try gridPipeline("oceanDrive_v2", device: device, library: library)
        resolve = try library.computePipeline("oceanDrive_resolve", extendedRange: extendedRange)
    }

    func prepare(
        command: MTLCommandBuffer, timings _: GPUStageTimings?, measureGeometry: Bool,
        collectStatus _: Bool, cpuProfile: CPUFrameProfile?
    ) -> RasterGridFrame? {
        let start = measureGeometry ? CACurrentMediaTime() : 0
        let cpuStart = cpuProfile != nil ? threadCPUTime() : 0
        cars.removeAll(keepingCapacity: true)
        for car in scene.traffic.cars {
            let draw = CarDraw(
                pose: car.pose(in: scene.traffic.settings.lanes[car.lane]), owner: car.owner,
                tailIntensity: car.tailIntensity, lampGain: car.lampGain, paint: scene.mesh(for: car).paint,
                headlightColor: car.headlightTint.map { SIMD4($0.pigment, 1) } ?? .zero)
            cars.append((carIndices[car.appearance], draw))
        }
        if scene.weather.wetness > 0 { footprints = scene.lamps.project(scene) }
        (spots, headlightCount) = scene.vehicleSpotLights()
        spotBuffer = nil
        if spots.count * MemoryLayout<TraceSpotLight>.stride > 4096 {
            spotBuffer = spots.withUnsafeBytes { command.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
            guard spotBuffer != nil else { return nil }
        }
        let windows = scene.windowFrame
        if windowRevision != windows.revision {
            guard
                let buffer = windows.words.withUnsafeBytes({
                    command.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)
                })
            else { return nil }
            windowBuffer = buffer
            windowRevision = windows.revision
        }
        wind = SIMD4(scene.time, scene.windIntensity, scene.weather.wind.x, scene.weather.wind.y)
        scenePreparationTime = measureGeometry ? CACurrentMediaTime() - start : 0
        if let cpuProfile { cpuProfile.preparation += threadCPUTime() - cpuStart }
        return self
    }

    let rasterDepth = MetalRasterDepth(range: OceanDriveScene.rasterRange)

    func draw(on encoder: MTLRenderCommandEncoder) {
        var matrix = gridProjection(scene.cam, cols: scene.cols, rows: scene.rows)
        var lighting = OceanDriveRasterLighting(scene.environment)
        var depth = rasterDepth.shaderParameters
        encoder.setVertexBytes(&depth, length: MemoryLayout.size(ofValue: depth), index: 10)
        encoder.setVertexBytes(&lighting, length: MemoryLayout<OceanDriveRasterLighting>.stride, index: 6)
        encoder.setVertexBuffer(windowBuffer, offset: 0, index: 9)
        encoder.setRenderPipelineState(raster)
        encoder.setVertexBytes(&matrix, length: MemoryLayout.size(ofValue: matrix), index: 0)
        encoder.setVertexBytes(&wind, length: MemoryLayout.size(ofValue: wind), index: 2)
        encoder.setVertexBuffer(parts, offset: 0, index: 4)
        encoder.setVertexBuffer(buffers.vertices, offset: 0, index: 1)
        func draw(_ indices: Range<Int>, _ car: CarDraw) {
            var instance = car
            encoder.setVertexBytes(&instance, length: MemoryLayout<CarDraw>.stride, index: 5)
            buffers.draw(indices, on: encoder)
        }
        draw(
            streetIndices,
            CarDraw(pose: .identity, owner: 0, tailIntensity: 0, lampGain: 1, paint: .zero, headlightColor: .zero))
        for (indices, car) in cars { draw(indices, car) }
    }

    func bindResolve(_ encoder: MTLComputeCommandEncoder) {
        var depth = rasterDepth.shaderParameters
        encoder.setBytes(&depth, length: MemoryLayout.size(ofValue: depth), index: 11)
        var road = RasterRoadLighting(scene: scene, lightCount: spots.count, headlightCount: headlightCount)
        encoder.setBytes(&road, length: MemoryLayout<RasterRoadLighting>.stride, index: 5)
        if let spotBuffer {
            encoder.setBuffer(spotBuffer, offset: 0, index: 6)
        } else if spots.isEmpty {
            // Metal needs a binding even when the light loop is empty.
            encoder.setBytes(&road, length: MemoryLayout<RasterRoadLighting>.stride, index: 6)
        } else {
            encoder.setBytes(spots, length: spots.count * MemoryLayout<TraceSpotLight>.stride, index: 6)
        }
        var rain = OceanDriveMetalRain(scene)
        var weather = SIMD4(
            rain.grid.x, rain.grid.y, rain.grid.z, scene.weather.wetness > 0 ? UInt32(footprints.count) : 0)
        var wetness = scene.weather.wetness
        var splash = rain.splash
        var sky = scene.environment.skyField(cloudShadowStrength: scene.environment.cloudShadowStrength)
        var atmosphere = OceanDriveRasterAtmosphere(scene.environment)
        encoder.setBytes(&splash, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 8)
        encoder.setBytes(&sky, length: MemoryLayout<SkyField>.stride, index: 9)
        encoder.setBytes(&atmosphere, length: MemoryLayout<OceanDriveRasterAtmosphere>.stride, index: 10)
        encoder.setBytes(&wetness, length: 4, index: 2)
        encoder.setBytes(&rain.count, length: 4, index: 3)
        encoder.setBytes(&rain.samples, length: MemoryLayout<simd_float4x4>.stride, index: 4)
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

private struct RasterCorner: Hashable {
    let vertex, tag: UInt32
    let normal: V3
    let shade: SIMD4<Float>
    let paintOrRoom: Float
    let headlight: Bool
}

private struct OceanDriveRasterLighting {
    // periphery:ignore - Read by oceanDrive_v2_vertex.
    let sunDirectionAndStrength: SIMD4<Float>
    // periphery:ignore - Read by oceanDrive_v2_vertex.
    let sunColorAndWindows: SIMD4<Float>
    // periphery:ignore - Read by oceanDrive_v2_vertex.
    let moonDirectionAndStrength: SIMD4<Float>
    // periphery:ignore - Read by oceanDrive_v2_vertex.
    let moonColorAndNeon: SIMD4<Float>
    // periphery:ignore - Read by oceanDrive_v2_vertex.
    let ambientColorAndVehicleLamps: SIMD4<Float>
    // periphery:ignore - Read by oceanDrive_v2_vertex.
    let emissionExtra: SIMD4<Float>

    init(_ env: OceanDriveEnvironment) {
        sunDirectionAndStrength = SIMD4(env.sunDirection, env.sunRasterStrength)
        sunColorAndWindows = SIMD4(env.sunColor, env.windows)
        moonDirectionAndStrength = SIMD4(env.moonDirection, env.moonRasterStrength)
        moonColorAndNeon = SIMD4(env.moonColor, env.neon)
        ambientColorAndVehicleLamps = SIMD4(env.ambientColor, env.vehicleLamps)
        let unlitLensReflectance = env.roadLampsOn ? 0 : OceanDriveStreetLamp.lensReflectance
        emissionExtra = SIMD4(env.streetLamps, unlitLensReflectance, 0, 0)
    }
}

private struct RasterVertex {
    // periphery:ignore - Read by oceanDrive_v2_vertex.
    let position: V3
    let normal: V3
    let attributes: SIMD4<Float>
    let tag: UInt32
    let part: Int32
    let twoSided, headlight: UInt16
    /// Vehicle paint multiplier, street window state index, or -1 for a curb lamp lens.
    let paintOrRoom: Float
}
