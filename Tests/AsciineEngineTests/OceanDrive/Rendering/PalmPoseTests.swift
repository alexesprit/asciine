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
