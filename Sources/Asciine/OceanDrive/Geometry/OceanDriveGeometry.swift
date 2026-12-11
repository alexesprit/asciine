import Foundation
import simd

/// Metres, Y up. Traffic travels along X, hotel doors face +Z.
struct OceanDriveGeometry {
    enum Finish: UInt8, Decodable {
        case paving = 2, stucco, glass, window, neon, bark, paint, frond, tailLamp, canopyLamp

        var isTwoSided: Bool { self == .frond }
    }

    struct CarMesh {
        let vertices, triangles: Range<Int>
        let radius: Float
        var paint = V3.zero
    }
    struct StreetLampMesh {
        let lamp: OceanDriveStreetLamp
        let vertices, triangles: Range<Int>
    }
    struct FacadeSpill {
        let anchor: SIMD2<Float>
        let pigment: V3
    }
    static let west: Float = -90, east: Float = 88, crest: Float = 60
    static let downhillGrade: Float = 0.22, wheelbase: Float = 2.66, nose: Float = 2.11
    static let buildingBackZ: Float = -1.5
    static let trafficSettings = TrafficSettings(
        lanes: [
            TrafficLane(entry: east, exit: west, lateral: 4, arrivalTicks: 150...380),
            TrafficLane(entry: west, exit: east, lateral: 7.5, arrivalTicks: 150...380),
        ],
        vehicleLengths: vehicleLengths,
        desiredSpeeds: 3.6...8.2, entrySpeed: 3, acceleration: 1.5, comfortBraking: 2.8,
        clearance: 1.6, headway: 1.1, gapResponse: 0.55, laneCapacity: 8)

    static func roadHeight(at x: Float) -> Float { -max(0, x - crest) * downhillGrade }

    static let palmStations = (0..<10).map { -21.5 + Float($0) * 9 }
    static let firstStreetLampOwner: UInt32 = 72
    // The rain overlay and diagnostics use this boundary to distinguish vehicles from scenery.
    static let firstCarOwner: UInt32 = 96
    private(set) var mesh = OceanDriveIndexedMesh()
    private(set) var palms: [PalmRig] = []
    private(set) var verticesByPalmPart: [[Int]] = []
    private(set) var assetSources: [String: URL] = [:]
    private(set) var carMeshes: [CarMesh] = []
    private(set) var streetLampMeshes: [StreetLampMesh] = []
    private(set) var facadeSpills: [UInt32: FacadeSpill] = [:]
    private var owner: UInt32 = 1
    private var palmPartCount = 0

    private static let roadPath = "Street/Road"
    private static let sidewalkPath = "Street/Sidewalk"
    private static let laneMarkingsPath = "Street/LaneMarkings"
    private static let promenadePath = "Street/Promenade"
    private static let hotelPaths = (1...4).map { "Buildings/Hotel\($0)" }
    private static let modularBuildingPaths = [
        "Buildings/DecoTower", "Buildings/CornerCafe",
    ]
    private static let skylinePath = "Buildings/Skyline"
    private static let palmPath = "Vegetation/Palm"
    private static let skylineRestHeight: Float = 8
    private static let skylineTowerCount = 8
    private static let centralTowerOwners = Array(UInt32(50)...57)
    private static let streetPaths =
        [
            roadPath, sidewalkPath, laneMarkingsPath, promenadePath, skylinePath, palmPath,
            OceanDriveStreetLamp.assetPath,
        ]
        + hotelPaths + modularBuildingPaths

    // Cache decoded scenery across viewports. Traffic assets load separately.
    private static let sceneryAssets = Result {
        try Dictionary(uniqueKeysWithValues: streetPaths.map { ($0, try checkedAsset($0)) })
    }

    var streetTriangles: Range<Int> {
        0..<(carMeshes.lazy.map(\.triangles.lowerBound).min() ?? mesh.triangles.count)
    }

    var streetTrianglesBeforeLamps: Range<Int> {
        0..<(streetLampMeshes.first?.triangles.lowerBound ?? streetTriangles.upperBound)
    }

    static func isStreetLampOwner(_ owner: UInt32) -> Bool {
        (firstStreetLampOwner..<(firstStreetLampOwner + UInt32(palmStations.count - 1))).contains(owner)
    }

    init(mesh: OceanDriveIndexedMesh, carMeshes: [CarMesh] = [], palms: [PalmRig] = []) {
        self.mesh = mesh
        self.carMeshes = carMeshes
        self.palms = palms
        palmPartCount = 1 + (palms.flatMap { [$0.upperTrunk] + $0.fronds.map(\.part) }.max() ?? -1)
        bindPalmVertices()
    }

    struct StreetModule {
        let restX: Float
        let assetPath: String
        var spill: FacadeSpill?
    }

    struct StreetSlot {
        let x: Float
        let module: StreetModule
        let owner: UInt32
    }

    private static let pinkSpill = FacadeSpill(anchor: SIMD2(6.72, 0), pigment: rgb(255, 106, 164))
    private static let aquaSpill = FacadeSpill(anchor: SIMD2(2.72, 0), pigment: rgb(58, 241, 224))

    private static let coreModules: [StreetModule] = [
        StreetModule(restX: -6, assetPath: hotelPaths[0], spill: pinkSpill),
        StreetModule(restX: 4, assetPath: hotelPaths[1], spill: aquaSpill),
        StreetModule(restX: 14, assetPath: hotelPaths[2], spill: pinkSpill),
        StreetModule(restX: 24, assetPath: hotelPaths[3], spill: pinkSpill),
    ]

    private static let flankingModules: [StreetModule] = [
        StreetModule(restX: 0, assetPath: modularBuildingPaths[0]),
        StreetModule(restX: 0, assetPath: modularBuildingPaths[1]),
    ]

    static func modularSlots() -> [StreetSlot] {
        let tower = flankingModules[0], cafe = flankingModules[1]
        return [
            StreetSlot(x: -26, module: cafe, owner: 14),
            StreetSlot(x: -16, module: tower, owner: 15),
            StreetSlot(x: -6, module: coreModules[0], owner: 10),
            StreetSlot(x: 4, module: coreModules[1], owner: 11),
            StreetSlot(x: 14, module: coreModules[2], owner: 12),
            StreetSlot(x: 24, module: coreModules[3], owner: 13),
            StreetSlot(x: 34, module: cafe, owner: 16),
            StreetSlot(x: 44, module: tower, owner: 17),
            StreetSlot(x: 54, module: coreModules[1], owner: 18),
        ]
    }

    init(seed: UInt64, traffic: Bool = true) throws {
        let scenery = try Self.sceneryAssets.get()
        var random = RNG(seed &* 0xD6E8_FEB8_6659_FD93)
        buildStreet(scenery, traffic: traffic)
        var nextWindowIndex = 0
        for slot in Self.modularSlots() {
            owner = slot.owner
            let origin = V3(slot.x, 0, Self.buildingBackZ)
            if let spill = slot.module.spill {
                facadeSpills[slot.owner] = FacadeSpill(
                    anchor: spill.anchor + SIMD2(origin.x, origin.z), pigment: spill.pigment)
            }
            let offset = origin - V3(slot.module.restX, 0, 0)
            appendStreetMesh(
                scenery[slot.module.assetPath]!, lightWindows: true, windowBaseIndex: &nextWindowIndex, offset: offset)
        }
        let palmAsset = scenery[Self.palmPath]!
        guard let rig = palmAsset.palm else {
            throw OceanDriveTriangleAsset.Invalid(url: palmAsset.url, reason: "Missing palm rig")
        }
        let palmOwners = Array(UInt32(30)...42) + Array(64...70)
        let palmRows: [(z: Float, ground: Float)] = [(1.90, 0.18), (13, 0.12)]
        var palmRandom = random
        for (station, x) in Self.palmStations.enumerated() {
            for (index, row) in palmRows.enumerated() {
                owner = palmOwners[station * palmRows.count + index]
                appendPalm(
                    palmAsset, rig: rig, x: x, z: row.z, ground: row.ground,
                    height: palmRandom.range(6.2, 7.8), phase: palmRandom.range(0, TAU))
            }
        }
        // Keep the skyline seed stream where the original thirteen palms left it.
        for _ in 0..<26 { _ = random.next() }
        // Keep central tower IDs and place the other copies in unused scenery slots.
        let skyline = scenery[Self.skylinePath]!
        let placements: [(x: Float, owners: [UInt32])] = [
            (-32, Array(19...26)), (0, Self.centralTowerOwners), (22, Array(43...49) + [58]),
        ]
        for placement in placements {
            let towers = placement.owners.map { TowerPlacement(owner: $0, height: random.range(6, 11)) }
            appendStreetMesh(
                skyline, lightWindows: true, windowBaseIndex: &nextWindowIndex, towers: towers,
                offset: V3(placement.x, 0, Self.buildingBackZ))
        }
        appendStreetLamps(scenery[OceanDriveStreetLamp.assetPath]!)
        if traffic {
            owner = Self.firstCarOwner
            carMeshes = try buildCarMeshes()
        }
        bindPalmVertices()
    }

    mutating func appendStreetLamps(_ asset: OceanDriveTriangleAsset) {
        precondition(streetLampMeshes.isEmpty && carMeshes.isEmpty)
        for (index, gap) in zip(Self.palmStations, Self.palmStations.dropFirst()).enumerated() {
            let parkSide = index.isMultiple(of: 2)
            let lamp = OceanDriveStreetLamp(
                base: V3((gap.0 + gap.1) / 2, 0.18, parkSide ? 9.50 : 2.00),
                intensity: 100, yaw: parkSide ? 180 : 0)
            let vertex = mesh.vertices.count, triangle = mesh.triangles.count
            mesh.append(lamp.placedMesh(asset.mesh), owner: Self.firstStreetLampOwner + UInt32(index))
            streetLampMeshes.append(
                .init(
                    lamp: lamp, vertices: vertex..<mesh.vertices.count,
                    triangles: triangle..<mesh.triangles.count))
        }
        record(asset)
    }

    private mutating func bindPalmVertices() {
        verticesByPalmPart = Array(repeating: [], count: palmPartCount)
        for (index, vertex) in mesh.vertices.enumerated() {
            if let part = vertex.deformationPart { verticesByPalmPart[part].append(index) }
        }
    }

    static func checkedAsset(_ name: String, candidate: URL? = nil) throws -> OceanDriveTriangleAsset {
        if let candidate,
            vehicleAssetNames.union(streetPaths).contains(where: {
                $0 != name && $0.caseInsensitiveCompare(name) == .orderedSame
            })
        {
            throw OceanDriveTriangleAsset.Invalid(
                url: candidate, reason: "Use the exact case of the bundled asset path")
        }
        let dimensions = vehicleDimensions(for: name)
        let kind: OceanDriveTriangleAsset.Kind? =
            dimensions != nil ? .vehicle : (name == palmPath ? .palm : (streetPaths.contains(name) ? .street : nil))
        let asset: OceanDriveTriangleAsset
        if let candidate {
            asset = try OceanDriveTriangleAsset(url: candidate, expectedKind: kind)
        } else {
            asset = try OceanDriveTriangleAsset.bundled(name, kind: kind)
        }
        if let dimensions, let vehicle = asset.vehicle,
            abs(vehicle.front - dimensions.front) > 0.0001 || abs(vehicle.rear - dimensions.rear) > 0.0001
                || abs(vehicle.wheelbase - dimensions.wheelbase) > 0.0001
        {
            throw OceanDriveTriangleAsset.Invalid(url: asset.url, reason: "dimensions differ from traffic settings")
        }
        if name == skylinePath,
            !asset.mesh.triangles.allSatisfy({
                let material = $0.material
                let tower = material.towerNumber ?? material.windowTower
                return tower.map { (0..<skylineTowerCount).contains($0) } ?? false
            })
        {
            throw OceanDriveTriangleAsset.Invalid(url: asset.url, reason: "Skyline triangles must identify a tower 0–7")
        }
        if name == OceanDriveStreetLamp.assetPath {
            let lenses = asset.mesh.triangles.filter { $0.material.finish == .canopyLamp }
            guard !lenses.isEmpty, lenses.allSatisfy({ $0.lamp == .canopy }) else {
                throw OceanDriveTriangleAsset.Invalid(
                    url: asset.url, reason: "StreetLamp requires grouped canopy lenses")
            }
        }
        return asset
    }

    private struct TowerPlacement {
        let owner: UInt32
        let height: Float
    }

    private mutating func appendStreetMesh(
        _ asset: OceanDriveTriangleAsset, traffic: Bool = true, offset: V3 = .zero
    ) {
        var ignored = 0
        appendStreetMesh(
            asset, traffic: traffic, lightWindows: false, windowBaseIndex: &ignored, offset: offset)
    }

    private mutating func appendStreetMesh(
        _ asset: OceanDriveTriangleAsset, traffic: Bool = true, lightWindows: Bool, windowBaseIndex: inout Int,
        towers: [TowerPlacement] = [], offset: V3 = .zero
    ) {
        struct Placement: Hashable {
            let source: Int
            let heightScale: Float
            let clipRoad: Bool
        }
        struct LocalWindow: Hashable {
            let tower: Int?
            let number: Int
        }
        let source = asset.mesh
        var vertices: [Placement: UInt32] = [:], surfaces: [Placement: Int] = [:]
        var windowIndices: [LocalWindow: Int] = [:]
        for var triangle in source.triangles {
            let material = triangle.material
            if material.role == "road-ramp" && !traffic { continue }
            let tower = (material.towerNumber ?? material.windowTower).flatMap {
                towers.indices.contains($0) ? towers[$0] : nil
            }
            let heightScale = tower.map { $0.height / Self.skylineRestHeight } ?? 1
            var windowKey: UInt32 = 0
            if lightWindows, let number = material.windowNumber {
                let room = LocalWindow(tower: material.windowTower, number: number)
                let index = windowIndices[room, default: windowIndices.count]
                windowIndices[room] = index
                windowKey = OceanDriveWindows.key(index: windowBaseIndex + index, isSkyline: tower != nil)
                // Preserve the authored glass pigment from Blender for the unlit state.
                triangle = .init(
                    indices: triangle.indices,
                    material: .init(finish: .window, pigment: material.pigment),
                    surface: triangle.surface)
            }
            let clipRoad = material.role == "road-flat" && !traffic
            func point(_ p: V3) -> V3 {
                V3((clipRoad ? max(p.x, -18) : p.x) + offset.x, p.y * heightScale + offset.y, p.z + offset.z)
            }
            func normal(_ n: V3) -> V3 {
                heightScale == 1 ? n : norm(V3(n.x, n.y / heightScale, n.z))
            }
            var ids = triangle.indices
            for corner in 0..<3 {
                let index = Int(triangle.indices[corner])
                let key = Placement(source: index, heightScale: heightScale, clipRoad: clipRoad)
                if vertices[key] == nil {
                    let vertex = source.vertices[index]
                    vertices[key] = UInt32(mesh.vertices.count)
                    mesh.vertices.append(.init(position: point(vertex.position), normal: normal(vertex.normal)))
                }
                ids[corner] = vertices[key]!
            }
            if let index = triangle.surface {
                let key = Placement(source: index, heightScale: heightScale, clipRoad: clipRoad)
                if surfaces[key] == nil {
                    let surface = source.surfaces[index]
                    surfaces[key] = mesh.surfaces.count
                    mesh.surfaces.append(.init(center: point(surface.center), normal: normal(surface.normal)))
                }
                triangle.surface = surfaces[key]
            }
            mesh.triangles.append(
                .init(
                    indices: ids, material: triangle.material, owner: tower?.owner ?? owner, surface: triangle.surface,
                    lamp: triangle.lamp, windowKey: windowKey))
        }
        windowBaseIndex += windowIndices.count
        record(asset)
    }

    mutating func appendCarMesh(_ asset: OceanDriveTriangleAsset) {
        mesh.append(asset.mesh, owner: owner)
        record(asset)
    }

    private mutating func record(_ asset: OceanDriveTriangleAsset) {
        if let path = asset.bundledPath { assetSources[path] = asset.url }
    }

    private mutating func buildStreet(_ scenery: [String: OceanDriveTriangleAsset], traffic: Bool) {
        appendStreetMesh(scenery[Self.roadPath]!, traffic: traffic)
        owner = 2
        appendStreetMesh(scenery[Self.sidewalkPath]!)
        owner = 3
        appendStreetMesh(scenery[Self.laneMarkingsPath]!)
        let promenade = scenery[Self.promenadePath]!
        for (index, x) in [Float(-12), 0, 12, 24, 36, 48].enumerated() {
            owner = UInt32(4 + index)
            appendStreetMesh(promenade, offset: V3(x, 0, 0))
        }
        owner = 27
        appendStreetMesh(promenade, offset: V3(-24, 0, 0))
    }

    private mutating func appendPalm(
        _ asset: OceanDriveTriangleAsset, rig: PalmRig, x: Float, z: Float, ground: Float, height: Float, phase: Float
    ) {
        let authoredBase: Float = 0.18
        let scale = (height - authoredBase) / (7 - authoredBase)
        func trunk(_ p: V3) -> V3 { V3(x + p.x, ground + (p.y - authoredBase) * scale, p.z + z) }
        let crown = trunk(rig.crown), hinge = trunk(rig.hinge)
        let sine = sin(phase), cosine = cos(phase)
        func turn(_ v: V3) -> V3 {
            V3(cosine * v.x - sine * v.z, v.y, sine * v.x + cosine * v.z)
        }
        let offset = palmPartCount
        var source = asset.mesh
        source.vertices = source.vertices.map { vertex in
            let part = vertex.deformationPart
            let isFrond = part != nil && part != rig.upperTrunk
            let p = isFrond ? crown + turn(vertex.position - rig.crown) : trunk(vertex.position)
            let n = vertex.normal
            let normal = isFrond ? norm(turn(n)) : norm(V3(n.x, n.y / scale, n.z))
            return .init(position: p, normal: normal, deformationPart: part.map { $0 + offset })
        }
        // The listed surfaces are evaluated in the asset's local rest pose.
        // Palm finishes use vertex lighting, including when they move.
        source.surfaces.removeAll()
        for i in source.triangles.indices { source.triangles[i].surface = nil }
        mesh.append(source, owner: owner)
        let fronds = rig.fronds.map {
            PalmRig.Frond(part: offset + $0.part, axis: turn($0.axis), phase: phase + $0.phase)
        }
        palms.append(
            PalmRig(
                phase: phase + rig.phase, crown: crown, hinge: hinge, upperTrunk: offset + rig.upperTrunk,
                fronds: fronds))
        palmPartCount += 1 + fronds.count
        record(asset)
    }
}
