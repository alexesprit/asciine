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
    private static let road = bundledAsset(roadPath)
    private static let sidewalk = bundledAsset(sidewalkPath)
    private static let laneMarkings = bundledAsset(laneMarkingsPath)
    private static let promenade = bundledAsset(promenadePath)
    private static let hotels = hotelPaths.map { bundledAsset($0) }
    private static let decoTower = bundledAsset("Buildings/DecoTower")
    private static let cornerCafe = bundledAsset("Buildings/CornerCafe")
    private static let skyline = bundledAsset(skylinePath)
    private static let skylineRestHeight: Float = 8
    private static let skylineTowerCount = 8
    private static let centralTowerOwners = Array(UInt32(50)...57)
    private static let palmAsset = bundledAsset(palmPath)
    private static let streetLampAsset = bundledAsset(OceanDriveStreetLamp.assetPath)
    private static let streetPaths =
        [
            roadPath, sidewalkPath, laneMarkingsPath, promenadePath, skylinePath, palmPath,
            OceanDriveStreetLamp.assetPath,
        ]
        + hotelPaths + modularBuildingPaths

    var streetTriangles: Range<Int> {
        0..<(carMeshes.lazy.map(\.triangles.lowerBound).min() ?? mesh.triangles.count)
    }

    var streetTrianglesBeforeLamps: Range<Int> {
        0..<(streetLampMeshes.first?.triangles.lowerBound ?? streetTriangles.upperBound)
    }

    static func isStreetLampOwner(_ owner: UInt32) -> Bool {
        (firstStreetLampOwner..<(firstStreetLampOwner + UInt32(palmStations.count - 1))).contains(owner)
    }

    func missingBundledAssets(traffic: Bool) -> [String] {
        var required = Set(Self.streetPaths)
        if traffic { required.formUnion(Self.vehicleAssetNames) }
        return required.subtracting(assetSources.keys).sorted()
    }

    init(mesh: OceanDriveIndexedMesh, carMeshes: [CarMesh] = [], palms: [PalmRig] = []) {
        self.mesh = mesh
        self.carMeshes = carMeshes
        self.palms = palms
        palmPartCount = 1 + (palms.flatMap { [$0.upperTrunk] + $0.fronds.map(\.part) }.max() ?? -1)
        bindPalmVertices()
    }

    struct StreetModule {
        // periphery:ignore - The modular layout test checks the intended asset path.
        let path: String
        let restX: Float
        let fallbackFloors: Int
        let fallbackWall: V3
        let fallbackTube: V3
        let asset: OceanDriveTriangleAsset?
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
        StreetModule(
            path: hotelPaths[0], restX: -6, fallbackFloors: 3, fallbackWall: rgb(178, 121, 159),
            fallbackTube: rgb(255, 62, 152), asset: hotels[0], spill: pinkSpill),
        StreetModule(
            path: hotelPaths[1], restX: 4, fallbackFloors: 2, fallbackWall: rgb(102, 169, 178),
            fallbackTube: rgb(65, 247, 229), asset: hotels[1], spill: aquaSpill),
        StreetModule(
            path: hotelPaths[2], restX: 14, fallbackFloors: 4, fallbackWall: rgb(189, 147, 121),
            fallbackTube: rgb(255, 176, 79), asset: hotels[2], spill: pinkSpill),
        StreetModule(
            path: hotelPaths[3], restX: 24, fallbackFloors: 3, fallbackWall: rgb(132, 138, 186),
            fallbackTube: rgb(242, 107, 172), asset: hotels[3], spill: pinkSpill),
    ]

    private static let flankingModules: [StreetModule] = [
        StreetModule(
            path: "Buildings/DecoTower", restX: 0, fallbackFloors: 3, fallbackWall: rgb(112, 198, 172),
            fallbackTube: rgb(255, 71, 143), asset: decoTower),
        StreetModule(
            path: "Buildings/CornerCafe", restX: 0, fallbackFloors: 2, fallbackWall: rgb(232, 199, 112),
            fallbackTube: rgb(51, 242, 235), asset: cornerCafe),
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

    init(seed: UInt64, traffic: Bool = true) {
        var random = RNG(seed &* 0xD6E8_FEB8_6659_FD93)
        buildStreet(traffic: traffic)
        var nextWindowIndex = 0
        for slot in Self.modularSlots() {
            owner = slot.owner
            let origin = V3(slot.x, 0, Self.buildingBackZ)
            if let spill = slot.module.spill {
                facadeSpills[slot.owner] = FacadeSpill(
                    anchor: spill.anchor + SIMD2(origin.x, origin.z), pigment: spill.pigment)
            }
            if let asset = slot.module.asset {
                let offset = origin - V3(slot.module.restX, 0, 0)
                appendStreetMesh(asset, lightWindows: true, windowBaseIndex: &nextWindowIndex, offset: offset)
            } else {
                hotel(
                    origin: origin, floors: slot.module.fallbackFloors, wall: slot.module.fallbackWall,
                    tube: slot.module.fallbackTube, windowBaseIndex: &nextWindowIndex)
            }
        }
        let palmOwners = Array(UInt32(30)...42) + Array(64...70)
        let palmRows: [(z: Float, ground: Float)] = [(1.90, 0.18), (13, 0.12)]
        var palmRandom = random
        for (station, x) in Self.palmStations.enumerated() {
            for (index, row) in palmRows.enumerated() {
                owner = palmOwners[station * palmRows.count + index]
                palm(
                    x: x, z: row.z, ground: row.ground,
                    height: palmRandom.range(6.2, 7.8), phase: palmRandom.range(0, TAU))
            }
        }
        // Keep the skyline seed stream where the original thirteen palms left it.
        for _ in 0..<26 { _ = random.next() }
        if let mesh = Self.skyline {
            // Keep central tower IDs and place the other copies in unused scenery slots.
            let placements: [(x: Float, owners: [UInt32])] = [
                (-32, Array(19...26)), (0, Self.centralTowerOwners), (22, Array(43...49) + [58]),
            ]
            for placement in placements {
                let towers = placement.owners.map { TowerPlacement(owner: $0, height: random.range(6, 11)) }
                appendStreetMesh(
                    mesh, lightWindows: true, windowBaseIndex: &nextWindowIndex, towers: towers,
                    offset: V3(placement.x, 0, Self.buildingBackZ))
            }
        } else {
            for (i, towerOwner) in Self.centralTowerOwners.enumerated() {
                owner = towerOwner
                let height = random.range(6, 11)
                let x = Float(i * 4 + 6)
                box(V3(x, 0, -11), V3(x + 3.3, height, -8), rgb(70, 73, 112))
            }
        }
        appendStreetLamps()
        if traffic {
            owner = Self.firstCarOwner
            carMeshes = buildCarMeshes()
        }
        bindPalmVertices()
    }

    mutating func appendStreetLamps() {
        precondition(streetLampMeshes.isEmpty && carMeshes.isEmpty)
        guard let asset = Self.streetLampAsset else { return }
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

    static func bundledAsset(_ name: String) -> OceanDriveTriangleAsset? {
        do {
            return try checkedAsset(name)
        } catch {
            NSLog(
                "Asciine could not load the Ocean Drive %@ mesh: %@", name == palmPath ? "palm" : name,
                error.localizedDescription)
            return nil
        }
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

    private mutating func buildStreet(traffic: Bool) {
        if let road = Self.road {
            appendStreetMesh(road, traffic: traffic)
        } else {
            buildRoad(traffic: traffic)
        }
        owner = 2
        if let sidewalk = Self.sidewalk {
            appendStreetMesh(sidewalk)
        } else {
            box(V3(-27, -0.04, -2.5), V3(60, 0.18, 2.25), rgb(135, 124, 148))
        }
        owner = 3
        if let markings = Self.laneMarkings {
            appendStreetMesh(markings)
        } else {
            buildLaneMarkings()
        }
        if let promenade = Self.promenade {
            for (index, x) in [Float(-12), 0, 12, 24, 36, 48].enumerated() {
                owner = UInt32(4 + index)
                appendStreetMesh(promenade, offset: V3(x, 0, 0))
            }
            owner = 27
            appendStreetMesh(promenade, offset: V3(-24, 0, 0))
        }
    }

    private mutating func buildRoad(traffic: Bool) {
        let west = traffic ? Self.west - 3 : -18
        quad(
            V3(west, 0, 15), V3(Self.crest, 0, 15), V3(Self.crest, 0, -2), V3(west, 0, -2), rgb(63, 68, 100),
            .paving)
        if traffic {
            // On wide displays the far lane vanishes naturally over the crest.
            let crest = Self.crest, end = Self.east + 3
            let height = Self.roadHeight(at: end)
            quad(
                V3(crest, 0, 15), V3(end, height, 15), V3(end, height, -2), V3(crest, 0, -2), rgb(63, 68, 100), .paving)
        }
    }

    private mutating func buildLaneMarkings() {
        let median = (Self.trafficSettings.lanes[0].lateral + Self.trafficSettings.lanes[1].lateral) / 2
        for x in stride(from: -16, through: 40, by: 4) {
            quad(
                V3(Float(x), 0.014, median + 0.08), V3(Float(x + 2), 0.014, median + 0.08),
                V3(Float(x + 2), 0.014, median - 0.08), V3(Float(x), 0.014, median - 0.08), rgb(244, 191, 91), .paint)
        }
    }

    mutating func quad(
        _ a: V3, _ b: V3, _ c: V3, _ d: V3, _ color: V3?, _ finish: Finish,
        deformationPart: Int? = nil, role: String? = nil, lamp: OceanDriveIndexedMesh.LampGroup? = nil,
        windowKey: UInt32 = 0
    ) {
        mesh.appendQuad(
            a, b, c, d, material: .init(finish: finish, pigment: color, role: role), owner: owner,
            deformationPart: deformationPart, lamp: lamp, windowKey: windowKey)
    }

    mutating func box(
        _ lo: V3, _ hi: V3, _ color: V3?, _ finish: Finish = .stucco,
        lamp: OceanDriveIndexedMesh.LampGroup? = nil, windowKey: UInt32 = 0
    ) {
        let a = V3(lo.x, lo.y, hi.z), b = V3(hi.x, lo.y, hi.z), c = V3(hi.x, lo.y, lo.z)
        let lift = V3(0, hi.y - lo.y, 0)
        quad(a, b, b + lift, a + lift, color, finish, lamp: lamp, windowKey: windowKey)
        quad(b, c, c + lift, b + lift, color, finish, lamp: lamp, windowKey: windowKey)
        quad(c, lo, lo + lift, c + lift, color, finish, lamp: lamp, windowKey: windowKey)
        quad(lo, a, a + lift, lo + lift, color, finish, lamp: lamp, windowKey: windowKey)
        quad(a + lift, b + lift, c + lift, lo + lift, color, finish, lamp: lamp, windowKey: windowKey)
    }

    private mutating func hotel(
        origin: V3, floors: Int, wall: V3, tube: V3, windowBaseIndex: inout Int
    ) {
        func point(_ x: Float, _ y: Float, _ z: Float) -> V3 { origin + V3(x, y, z) }
        let h = Float(floors) * 1.35 + 1.8
        box(point(0, 0, -4), point(9.5, h, 0), wall)
        box(point(1, h, -3.6), point(8, h + 0.35, -0.3), wall)
        let fin: Float = floors == 2 ? 2 : 6
        box(point(fin, 0.18, -1), point(fin + 1.45, h + 0.9, 0.3), wall * 1.15)
        if floors == 2 {
            // A sunrise marquee in concentric enamel and tube arcs.
            let center = point(fin + 0.72, h + 0.55, 0.49)
            for step in 0..<16 {
                let a = Float(step) * .pi / 16, b = Float(step + 1) * .pi / 16
                let start = V3(cos(a), sin(a), 0), end = V3(cos(b), sin(b), 0)
                quad(
                    center + start * 2.1, center + end * 2.1, center + end * 0.85, center + start * 0.85, wall, .stucco)
                let lip = center + V3(0, 0, 0.02)
                quad(
                    lip + start * 2.1, lip + end * 2.1, lip + end * 1.91, lip + start * 1.91, tube, .neon,
                    lamp: .streetNeon)
            }
        }
        for i in 0..<3 {
            let dx = fin + 0.24 + Float(i) * 0.43
            box(
                point(dx, 2.12, 0.3), point(dx + 0.14, h + 1.35 - Float(abs(i - 1)) * 0.42, 0.45), tube, .neon,
                lamp: .streetNeon)
        }
        for level in 0..<floors {
            let y = 2.2 + 1.35 * Float(level)
            for col in 0..<8 {
                let left = 0.32 + Float(col) * 1.15
                let key = OceanDriveWindows.key(index: windowBaseIndex + level * 8 + col)
                box(
                    point(left, y, 0), point(left + 0.84, y + 0.75, 0.05), rgb(59, 76, 107), .window, windowKey: key)
            }
            box(point(-0.1, y - 0.2, -0.45), point(9.6, y - 0.04, 0.22), wall * 1.22)
        }
        windowBaseIndex += floors * 8
        box(point(0.3, 0.18, 0), point(9.2, 1.62, 0.11), rgb(61, 91, 111), .glass)
        for col in 0..<6 {
            let left = 0.4 + Float(col) * 1.68
            box(point(left, 0.18, 0.11), point(left + 0.23, 1.68, 0.18), wall)
        }
        box(point(0, 1.64, -0.1), point(9.4, 1.97, 1.05), lerp(wall, tube, 0.45))
        box(point(0, 1.78, 1.05), point(9.4, 1.92, 1.09), tube, .canopyLamp, lamp: .canopy)
    }

    private mutating func palm(x: Float, z: Float, ground: Float, height: Float, phase: Float) {
        let authoredBase: Float = 0.18
        if let asset = Self.palmAsset, let rig = asset.palm {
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
        } else {
            let rig = PalmMesh.append(
                x: x, z: z, ground: ground, height: height + ground - authoredBase, phase: phase,
                firstPart: palmPartCount
            ) {
                quad($0, $1, $2, $3, $4, $5, deformationPart: $6)
            }
            palms.append(rig)
            palmPartCount += 1 + rig.fronds.count
        }
    }
}
