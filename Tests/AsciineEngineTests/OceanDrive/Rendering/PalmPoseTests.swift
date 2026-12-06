import Foundation
import simd
import Testing

@testable import AsciineEngine

struct PalmPoseTests {

    @Test func windAndTrafficAreIndependentOfViewportAndPartition() throws {
        let scene = OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7)
        let other = OceanDriveScene(cols: scene.cols * 2, rows: scene.rows * 2, cellAspect: 1, seed: 7)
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
    @Test func trunkStaysOnItsHingeAndFrondsFollowTheCrown() throws {
        let scene = OceanDriveScene(cols: 64, rows: 32, cellAspect: 2, seed: 7)
        scene.advance(6)
        var posed: [Int: V3] = [:]
        scene.posePalms { index, surface in posed[index] = surface.position }
        for palm in scene.geometry.palms {
            let rest = scene.geometry.vertices
            let trunk = palm.upperTrunk.lowerBound
            let bottom = try #require(posed[trunk])
            #expect(bottom == rest[trunk].position)
            let crownShift = try #require(posed[trunk + 2]) - rest[trunk + 2].position
            #expect(crownShift.y == 0)
            #expect(simd_length(crownShift) > 0.001)
            for frond in palm.fronds {
                let leading = try #require(posed[frond.vertices.lowerBound])
                let trailing = try #require(posed[frond.vertices.lowerBound + 3])
                #expect(simd_distance((leading + trailing) / 2, palm.crown + crownShift) < 0.00001)
            }
        }
    }
}
