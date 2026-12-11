import Foundation
import simd
import Testing

@testable import AsciineEngine

struct PalmPoseTests {

    @Test func windAndTrafficAreIndependentOfViewportAndPartition() throws {
        let scene = try OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7, clock: .fixed(0))
        let other = try OceanDriveScene(
            cols: scene.cols * 2, rows: scene.rows * 2, cellAspect: 1, seed: 7, clock: .fixed(0))
        func positions(_ scene: OceanDriveScene) -> [V3] {
            var result: [V3] = []
            scene.posePalms { _, surface in result.append(surface.position) }
            return result
        }
        let rest = positions(scene)
        scene.advance(4)
        for _ in 0..<32 { other.advance(0.125) }
        guard scene.traffic.cars == other.traffic.cars else {
            throw VerificationFailure("Traffic depends on step size or viewport.")
        }
        let moving = positions(scene)
        guard moving == positions(other), moving != rest else {
            throw VerificationFailure("Wind depends on step or viewport.")
        }
        scene.windIntensity = 0
        guard positions(scene) == rest else { throw VerificationFailure("Calm wind changed rest geometry.") }
    }
}

extension PalmPoseTests {
    @Test func explicitPalmPartsPreserveThePoseAfterVertexReordering() throws {
        let positions = [V3(0, 2, 0), V3(0, 3, 0), V3(0.5, 3, 1), V3(0, 1, 0)]
        let parts: [Int?] = [0, 0, 1, nil]
        let rig = PalmRig(
            phase: 0, crown: positions[1], hinge: positions[0], upperTrunk: 0,
            fronds: [.init(part: 1, axis: V3(1, 0, 0), phase: 0)])
        func pose(_ order: [Int]) throws -> [Int: V3] {
            let mesh = OceanDriveIndexedMesh(
                vertices: order.map { .init(position: positions[$0], normal: V3(0, 1, 0), deformationPart: parts[$0]) })
            let scene = try OceanDriveScene(
                cols: 8, rows: 8, cellAspect: 1, seed: 7, trafficEnabled: false,
                geometry: OceanDriveGeometry(mesh: mesh, palms: [rig]), clock: .fixed(0))
            scene.advance(6)
            var result: [Int: V3] = [:]
            scene.posePalms { result[order[$0]] = $1.position }
            return result
        }
        let posed = try pose([0, 1, 2, 3])
        let reordered = try pose([2, 3, 0, 1])
        #expect(posed == reordered)
        #expect(posed[0] == positions[0] && posed[1] != positions[1] && posed[3] == nil)
    }

    @Test func trunkStaysOnItsHingeAndFrondsFollowTheCrown() throws {
        let scene = try OceanDriveScene(cols: 64, rows: 32, cellAspect: 2, seed: 7, clock: .fixed(0))
        scene.advance(6)
        var posed: [Int: V3] = [:]
        scene.posePalms { index, surface in posed[index] = surface.position }
        for palm in scene.geometry.palms {
            let rest = scene.geometry.mesh.vertices
            let trunk = scene.geometry.verticesByPalmPart[palm.upperTrunk]
            let low = try #require(trunk.min { rest[$0].position.y < rest[$1].position.y })
            let high = try #require(trunk.max { rest[$0].position.y < rest[$1].position.y })
            let bottom = try #require(posed[low])
            #expect(bottom == rest[low].position)
            let crownShift = try #require(posed[high]) - rest[high].position
            #expect(crownShift.y == 0)
            #expect(simd_length(crownShift) > 0.001)
            for frond in palm.fronds {
                let root = scene.geometry.verticesByPalmPart[frond.part].sorted {
                    simd_distance(rest[$0].position, palm.crown) < simd_distance(rest[$1].position, palm.crown)
                }
                try #require(root.count >= 2)
                let leading = try #require(posed[root[0]])
                let trailing = try #require(posed[root[1]])
                #expect(simd_distance((leading + trailing) / 2, palm.crown + crownShift) < 0.00001)
            }
        }
    }
}
