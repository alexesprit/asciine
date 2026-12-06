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
    static let west: Float = -24, east: Float = 68, crest: Float = 44
    static let downhillGrade: Float = 0.24, wheelbase: Float = 2.66, nose: Float = 2.11
    static let trafficSettings = TrafficSettings(
        lanes: [
            TrafficLane(entry: east, exit: west, lateral: 4, arrivalTicks: 150...380),
            TrafficLane(entry: west, exit: east, lateral: 7.5, arrivalTicks: 150...380),
        ],
        vehicleLengths: vehicleLengths,
        desiredSpeeds: 3.6...8.2, entrySpeed: 3, acceleration: 1.5, comfortBraking: 2.8,
        clearance: 1.6, headway: 1.1, gapResponse: 0.55, laneCapacity: 8)

    static func roadHeight(at x: Float) -> Float { -max(0, x - crest) * downhillGrade }

    static let firstCarOwner: UInt32 = 64
    private(set) var mesh = OceanDriveIndexedMesh()
    private(set) var palms: [PalmRig] = []
    private(set) var verticesByPalmPart: [[Int]] = []
    private(set) var assetSources: [String: URL] = [:]
    private(set) var carMeshes: [CarMesh] = []
    private var owner: UInt32 = 1
    private var palmPartCount = 0

    private static let roadPath = "Street/Road"
    private static let sidewalkPath = "Street/Sidewalk"
    private static let laneMarkingsPath = "Street/LaneMarkings"
    private static let hotelPaths = (1...4).map { "Buildings/Hotel\($0)" }
    private static let skylinePath = "Buildings/Skyline"
    private static let palmPath = "Vegetation/Palm"
    private static let road = bundledAsset(roadPath)
    private static let sidewalk = bundledAsset(sidewalkPath)
    private static let laneMarkings = bundledAsset(laneMarkingsPath)
    private static let hotels = hotelPaths.map { bundledAsset($0) }
    private static let skyline = bundledAsset(skylinePath)
    private static let skylineRestHeight: Float = 8
    private static let palmAsset = bundledAsset(palmPath)
    private static let streetPaths = [roadPath, sidewalkPath, laneMarkingsPath, skylinePath, palmPath] + hotelPaths

    var streetTriangles: Range<Int> {
        0..<(carMeshes.lazy.map(\.triangles.lowerBound).min() ?? mesh.triangles.count)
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

    init(seed: UInt64, traffic: Bool = true) {
        var random = RNG(seed &* 0xD6E8_FEB8_6659_FD93)
        buildStreet(traffic: traffic)
        let floors = [3, 2, 4, 3]
        for (i, floorCount) in floors.enumerated() {
            owner = UInt32(10 + i)
            // Keep the seeded windows and subsequent palms stable across asset edits.
            let windows = (0..<(floorCount * 8)).map { _ in random.uni() < 0.56 }
            if let mesh = Self.hotels[i] {
                appendStreetMesh(mesh, windows: windows)
            } else {
                let walls = [rgb(178, 121, 159), rgb(102, 169, 178), rgb(189, 147, 121), rgb(132, 138, 186)]
                let tubes = [rgb(255, 62, 152), rgb(65, 247, 229), rgb(255, 176, 79), rgb(242, 107, 172)]
                hotel(x: Float(i * 10 - 6), floors: floorCount, wall: walls[i], tube: tubes[i], windows: windows)
            }
        }
        for (i, x) in [-3, 5, 17, 26, 35].enumerated() {
            owner = UInt32(30 + i)
            palm(x: Float(x), height: random.range(6.2, 7.8), phase: random.range(0, TAU))
        }
        let heights = (0..<8).map { _ in random.range(6, 11) }
        if let mesh = Self.skyline {
            owner = 50
            appendStreetMesh(mesh, towerHeights: heights)
        } else {
            for (i, height) in heights.enumerated() {
                owner = UInt32(50 + i)
                let x = Float(i * 4 + 6)
                box(V3(x, 0, -11), V3(x + 3.3, height, -8), rgb(70, 73, 112))
            }
        }
        if traffic {
            owner = Self.firstCarOwner
            carMeshes = buildCarMeshes()
        }
        bindPalmVertices()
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

    private mutating func appendStreetMesh(
        _ asset: OceanDriveTriangleAsset, traffic: Bool = true, windows: [Bool] = [], towerHeights: [Float] = []
    ) {
        struct Placement: Hashable {
            let source: Int
            let heightScale: Float
            let clipRoad: Bool
        }
        let source = asset.mesh
        var vertices: [Placement: UInt32] = [:], surfaces: [Placement: Int] = [:]
        for var triangle in source.triangles {
            let role = triangle.material.role
            var heightScale: Float = 1
            switch role {
            case "road-ramp" where !traffic: continue
            case let window? where window.hasPrefix("window-"):
                if let index = Int(window.dropFirst(7)), windows.indices.contains(index), windows[index] {
                    triangle = .init(
                        indices: triangle.indices, material: .init(finish: .window, pigment: rgb(252, 180, 116)),
                        surface: triangle.surface)
                }
            case let tower? where tower.hasPrefix("tower-"):
                if let index = Int(tower.dropFirst(6)), towerHeights.indices.contains(index) {
                    owner = UInt32(50 + index)
                    heightScale = towerHeights[index] / Self.skylineRestHeight
                }
            default: break
            }
            let clipRoad = role == "road-flat" && !traffic
            func point(_ p: V3) -> V3 {
                V3(clipRoad ? max(p.x, -18) : p.x, p.y * heightScale, p.z)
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
                    indices: ids, material: triangle.material, owner: owner, surface: triangle.surface,
                    lamp: triangle.lamp))
        }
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
            box(V3(-18, -0.04, -1), V3(44, 0.18, 2.25), rgb(135, 124, 148))
        }
        if let markings = Self.laneMarkings {
            appendStreetMesh(markings)
        } else {
            buildLaneMarkings()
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
        deformationPart: Int? = nil, role: String? = nil, lamp: OceanDriveIndexedMesh.LampGroup? = nil
    ) {
        mesh.appendQuad(
            a, b, c, d, material: .init(finish: finish, pigment: color, role: role), owner: owner,
            deformationPart: deformationPart, lamp: lamp)
    }

    mutating func box(
        _ lo: V3, _ hi: V3, _ color: V3?, _ finish: Finish = .stucco, lamp: OceanDriveIndexedMesh.LampGroup? = nil
    ) {
        let a = V3(lo.x, lo.y, hi.z), b = V3(hi.x, lo.y, hi.z), c = V3(hi.x, lo.y, lo.z)
        let lift = V3(0, hi.y - lo.y, 0)
        quad(a, b, b + lift, a + lift, color, finish, lamp: lamp)
        quad(b, c, c + lift, b + lift, color, finish, lamp: lamp)
        quad(c, lo, lo + lift, c + lift, color, finish, lamp: lamp)
        quad(lo, a, a + lift, lo + lift, color, finish, lamp: lamp)
        quad(a + lift, b + lift, c + lift, lo + lift, color, finish, lamp: lamp)
    }

    private mutating func hotel(x: Float, floors: Int, wall: V3, tube: V3, windows: [Bool]) {
        let h = Float(floors) * 1.35 + 1.8
        box(V3(x, 0, -4), V3(x + 9.5, h, 0), wall)
        box(V3(x + 1, h, -3.6), V3(x + 8, h + 0.35, -0.3), wall)
        let fin = x + (floors == 2 ? 2 : 6)
        box(V3(fin, 0.18, -1), V3(fin + 1.45, h + 0.9, 0.3), wall * 1.15)
        if floors == 2 {
            // A sunrise marquee in concentric enamel and tube arcs.
            let center = V3(fin + 0.72, h + 0.55, 0.49)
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
                V3(dx, 2.12, 0.3), V3(dx + 0.14, h + 1.35 - Float(abs(i - 1)) * 0.42, 0.45), tube, .neon,
                lamp: .streetNeon)
        }
        for level in 0..<floors {
            let y = 2.2 + 1.35 * Float(level)
            for col in 0..<8 {
                let left = x + 0.32 + Float(col) * 1.15
                let lit = windows[level * 8 + col]
                box(
                    V3(left, y, 0), V3(left + 0.84, y + 0.75, 0.05),
                    lit ? rgb(252, 180, 116) : rgb(59, 76, 107), lit ? .window : .glass)
            }
            box(V3(x - 0.1, y - 0.2, -0.45), V3(x + 9.6, y - 0.04, 0.22), wall * 1.22)
        }
        box(V3(x + 0.3, 0.18, 0), V3(x + 9.2, 1.62, 0.11), rgb(61, 91, 111), .glass)
        for col in 0..<6 {
            let left = x + 0.4 + Float(col) * 1.68
            box(V3(left, 0.18, 0.11), V3(left + 0.23, 1.68, 0.18), wall)
        }
        box(V3(x, 1.64, -0.1), V3(x + 9.4, 1.97, 1.05), lerp(wall, tube, 0.45))
        box(V3(x, 1.78, 1.05), V3(x + 9.4, 1.92, 1.09), tube, .canopyLamp, lamp: .canopy)
    }

    private mutating func palm(x: Float, height: Float, phase: Float) {
        if let asset = Self.palmAsset, let rig = asset.palm {
            let base: Float = 0.18
            let scale = (height - base) / (7 - base)
            func trunk(_ p: V3) -> V3 { V3(x + p.x, base + (p.y - base) * scale, p.z + 1.68) }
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
            let rig = PalmMesh.append(x: x, height: height, phase: phase, firstPart: palmPartCount) {
                quad($0, $1, $2, $3, $4, $5, deformationPart: $6)
            }
            palms.append(rig)
            palmPartCount += 1 + rig.fronds.count
        }
    }
}
