import Foundation
import simd

/// Versioned, validated input to the Ocean Drive geometry builders.
struct OceanDriveTriangleAsset {
    enum Kind: String, Decodable {
        case street, vehicle, palm
    }

    struct Vehicle: Decodable {
        let front, rear, wheelbase: Float
    }

    struct Invalid: LocalizedError {
        let url: URL
        let reason: String
        var errorDescription: String? { "\(url.path): \(reason)" }
    }

    private struct File: Decodable {
        struct Primitive: Decodable {
            let indices: SIMD3<UInt32>
            let material: Int
            let surface: Int?
            let lamp: OceanDriveIndexedMesh.LampGroup?
        }

        let kind: Kind
        let vertices: [OceanDriveIndexedMesh.Vertex]
        let triangles: [Primitive]
        let materials: [OceanDriveIndexedMesh.Material]
        let surfaces: [OceanDriveIndexedMesh.Surface]
        let vehicle: Vehicle?
        let palm: PalmRig?
    }

    let url: URL
    let bundledPath: String?
    let kind: Kind
    let mesh: OceanDriveIndexedMesh
    let vehicle: Vehicle?
    let palm: PalmRig?
    let lower, upper: V3

    static func bundled(_ path: String, kind: Kind?) throws -> Self {
        let directory: URL?
        #if ASCIINE_SWIFTPM_RESOURCES
        directory = Bundle.module.resourceURL?.appendingPathComponent("Runtime", isDirectory: true)
        #else
        let owner = Bundle(for: OceanDriveScene.self)
        let resources =
            owner.bundleURL.pathExtension == "saver"
            ? owner.resourceURL : owner.executableURL?.deletingLastPathComponent()
        directory = resources?.appendingPathComponent("OceanDrive", isDirectory: true)
        #endif
        guard let directory else {
            throw Invalid(url: URL(fileURLWithPath: path + ".json"), reason: "Missing Ocean Drive resource directory")
        }
        let url = directory.appendingPathComponent(path + ".json")
        return try Self(url: url, expectedKind: kind, bundledPath: path)
    }

    init(url: URL, expectedKind: Kind? = nil, contents: Data? = nil, bundledPath: String? = nil) throws {
        self.bundledPath = bundledPath
        func invalid(_ reason: String) -> Invalid { Invalid(url: url, reason: reason) }
        let file: File
        do {
            let data = try contents ?? Data(contentsOf: url)
            struct Header: Decodable { let version: Int }
            let version = try JSONDecoder().decode(Header.self, from: data).version
            guard version == 1 else { throw invalid("unsupported mesh schema version \(version)") }
            file = try JSONDecoder().decode(File.self, from: data)
        } catch let error as Invalid {
            throw error
        } catch let error as DecodingError {
            throw invalid("invalid mesh JSON (\(error))")
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw invalid("Mesh file is missing")
        } catch {
            throw invalid(error.localizedDescription)
        }
        if let expectedKind, file.kind != expectedKind {
            throw invalid("expected a \(expectedKind.rawValue) asset, found \(file.kind.rawValue)")
        }
        guard let first = file.vertices.first, !file.triangles.isEmpty, !file.materials.isEmpty else {
            throw invalid("vertices, triangles and materials must be nonempty")
        }
        var lo = first.position, hi = first.position
        for (i, vertex) in file.vertices.enumerated() {
            guard Self.finite(vertex.position), Self.unit(vertex.normal) else {
                throw invalid("vertex \(i) has an invalid position or normal")
            }
            lo = simd_min(lo, vertex.position)
            hi = simd_max(hi, vertex.position)
        }
        guard Self.finite(hi - lo), simd_length_squared(hi - lo).isFinite else {
            throw invalid("mesh bounds are too large")
        }
        for (i, surface) in file.surfaces.enumerated() {
            guard Self.finite(surface.center), Self.unit(surface.normal) else {
                throw invalid("surface \(i) has an invalid center or normal")
            }
        }
        for (i, material) in file.materials.enumerated() {
            if let pigment = material.pigment {
                guard Self.finite(pigment), pigment.min() >= 0, pigment.max() <= 1 else {
                    throw invalid("material \(i) has invalid RGB values")
                }
            }
            guard Self.valid(material, for: file.kind) else {
                throw invalid("material \(i) has a finish, pigment or role incompatible with \(file.kind.rawValue)")
            }
        }
        var allowedParts: Set<Int> = []
        if let palm = file.palm, file.kind == .palm {
            guard Self.finite(palm.hinge), Self.finite(palm.crown), palm.phase.isFinite,
                palm.crown.y - palm.hinge.y > 0.0001, !palm.fronds.isEmpty,
                palm.fronds.allSatisfy({ Self.unit($0.axis) && abs($0.axis.y) < 0.001 && $0.phase.isFinite })
            else { throw invalid("invalid palm pivots, phase or frond axes") }
            let ids = [palm.upperTrunk] + palm.fronds.map(\.part)
            allowedParts = Set(ids)
            guard allowedParts == Set(ids.indices) else {
                throw invalid("palm part IDs must be unique and consecutive")
            }
        } else if file.kind == .palm || file.palm != nil {
            throw invalid("palm rig metadata must accompany a palm asset")
        }
        for (i, vertex) in file.vertices.enumerated() {
            if let part = vertex.deformationPart, !allowedParts.contains(part) {
                throw invalid("vertex \(i) references an unknown deformation part")
            }
        }
        if let vehicle = file.vehicle, file.kind == .vehicle {
            guard vehicle.front.isFinite, vehicle.rear.isFinite, vehicle.wheelbase.isFinite,
                vehicle.front > 0, vehicle.rear < 0, (0..<vehicle.front - vehicle.rear).contains(vehicle.wheelbase),
                vehicle.wheelbase > 0, abs(lo.y) <= 0.05,
                abs(hi.x - vehicle.front) <= 0.25, abs(lo.x - vehicle.rear) <= 0.25
            else { throw invalid("invalid vehicle bumpers, wheelbase or ground contact") }
        } else if file.kind == .vehicle || file.vehicle != nil {
            throw invalid("vehicle dimensions must accompany a vehicle asset")
        }
        var usedParts: Set<Int> = []
        var groups: Set<OceanDriveIndexedMesh.LampGroup> = []
        var lowerTrunkTop = -Float.infinity
        var upperTrunkBottom = Float.infinity
        var upperTrunkTop = -Float.infinity
        let triangles = try file.triangles.enumerated().map { i, triangle in
            let ids = triangle.indices
            guard (0..<3).allSatisfy({ file.vertices.indices.contains(Int(ids[$0])) }),
                file.materials.indices.contains(triangle.material),
                triangle.surface.map({ file.surfaces.indices.contains($0) }) ?? true
            else { throw invalid("triangle \(i) references a nonexistent vertex, material or surface") }
            let a = file.vertices[Int(ids.x)], b = file.vertices[Int(ids.y)], c = file.vertices[Int(ids.z)]
            let area = simd_length_squared(simd_cross(b.position - a.position, c.position - a.position))
            guard area > 0, area.isFinite else { throw invalid("triangle \(i) is degenerate") }
            let material = file.materials[triangle.material]
            let part = a.deformationPart
            guard part == b.deformationPart, part == c.deformationPart, part.map(allowedParts.contains) ?? true else {
                throw invalid("triangle \(i) crosses or references an unknown deformation part")
            }
            if let part { usedParts.insert(part) }
            if let palm = file.palm {
                let finish: OceanDriveGeometry.Finish = part == nil || part == palm.upperTrunk ? .bark : .frond
                guard finish == material.finish else {
                    throw invalid("triangle \(i) uses the wrong finish for its palm part")
                }
                if part == nil {
                    lowerTrunkTop = max(lowerTrunkTop, a.position.y, b.position.y, c.position.y)
                } else if part == palm.upperTrunk {
                    upperTrunkBottom = min(upperTrunkBottom, a.position.y, b.position.y, c.position.y)
                    upperTrunkTop = max(upperTrunkTop, a.position.y, b.position.y, c.position.y)
                }
            }
            if let lamp = triangle.lamp {
                let street = lamp == .streetNeon || lamp == .canopy
                guard material.finish == lamp.finish, file.kind == (street ? .street : .vehicle) else {
                    throw invalid("triangle \(i) has an incompatible lamp group")
                }
                groups.insert(lamp)
            }
            return OceanDriveIndexedMesh.Triangle(
                indices: ids, material: material, owner: 1, surface: triangle.surface, lamp: triangle.lamp)
        }
        let usedTowers = Set(triangles.compactMap(\.material.towerNumber))
        guard triangles.allSatisfy({ $0.material.windowTower.map(usedTowers.contains) ?? true }) else {
            throw invalid("a window references a tower with no body triangles")
        }
        guard usedParts == allowedParts else { throw invalid("palm has unreferenced rig parts") }
        if let palm = file.palm,
            abs(lowerTrunkTop - palm.hinge.y) > 0.001 || abs(upperTrunkBottom - palm.hinge.y) > 0.001
                || abs(upperTrunkTop - palm.crown.y) > 0.001
        {
            throw invalid("palm trunk parts must meet at the hinge and reach the crown")
        }
        if file.kind == .vehicle, groups != [.frontPositiveZ, .frontNegativeZ, .rearPositiveZ, .rearNegativeZ] {
            throw invalid("vehicle must assign triangles to both headlights and both taillights")
        }
        self.url = url
        kind = file.kind
        mesh = OceanDriveIndexedMesh(vertices: file.vertices, triangles: triangles, surfaces: file.surfaces)
        vehicle = file.vehicle
        palm = file.palm
        lower = lo
        upper = hi
    }

    private static func finite(_ v: V3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }
    private static func unit(_ v: V3) -> Bool { finite(v) && abs(simd_length_squared(v) - 1) < 0.01 }

    private static func valid(_ material: OceanDriveIndexedMesh.Material, for kind: Kind) -> Bool {
        if let parent = material.windowTower, kind != .street || material.windowNumber == nil || parent < 0 {
            return false
        }
        switch kind {
        case .vehicle:
            if material.pigment == nil {
                return material.finish == .stucco && (material.role == nil || material.role == "doorHandle")
            }
            return material.role == nil && [.stucco, .glass, .neon, .tailLamp].contains(material.finish)
        case .palm:
            return material.pigment != nil && material.role == nil && [.bark, .frond].contains(material.finish)
        case .street:
            guard material.pigment != nil, ![.bark, .frond, .tailLamp].contains(material.finish) else { return false }
            guard let role = material.role else { return true }
            switch role {
            case "road-flat", "road-ramp": return material.finish == .paving
            case _ where role.hasPrefix("window-"):
                return material.finish == .glass && material.windowNumber != nil
            case _ where role.hasPrefix("tower-"):
                return material.finish == .stucco && material.towerNumber != nil
            default: return false
            }
        }
    }
}
