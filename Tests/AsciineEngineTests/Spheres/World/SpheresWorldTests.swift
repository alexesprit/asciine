import Foundation
import simd
import Testing

@testable import AsciineEngine

struct SpheresWorldTests {
    @Test func independentBallsReachKnownPositionsWithoutPenetratingFloor() {
        let scene = SpheresIndependentScene(cols: 64, rows: 32, cellAspect: 2)
        // The first ball starts at phase -1.55 and reaches phase zero at 1.55 / 0.27 seconds.
        #expect(abs(scene.center(at: 0).x - (-1.7699524)) < 0.000001)
        scene.advance(1.55 / 0.27)
        #expect(simd_distance(scene.center(at: 0), V3(-1.55, 0.8, -0.4)) < 0.000001)
        for (index, radius) in [Float(0.8), 1.1, 0.48].enumerated() {
            #expect(scene.center(at: index).y - radius == 0)
        }
    }

    @Test func sharedRouteReachesTheSecondDisplayAndKeepsCentersWhenReframed() throws {
        let first = region("first", x: 0)
        let second = region("second", x: 384)
        let layout = try DisplayLayout([first, second])
        let world = SpheresWorld(layout: layout)
        let stationary = SpheresWorld(layout: try DisplayLayout([first]))
        world.seek(to: 420)
        stationary.seek(to: 420)
        #expect(world.centers == stationary.centers)
        world.advanceLive(by: 420)
        stationary.seek(to: 840)
        #expect(world.tick == 840)
        for (moving, fixed) in zip(world.centers, stationary.centers) {
            #expect(simd_distance(moving - fixed, V3(4, 0, 0)) < 0.000001)
        }
        let before = world.centers
        world.updateLayout(try DisplayLayout([second]))
        world.seek(to: 840)
        #expect(world.centers == before)
        world.seek(to: 841)
        #expect(simd_distance(world.centers[0], before[0]) < 0.1)
    }

    private func region(_ name: String, x: Int) -> DisplayRegion {
        let rect = CGRect(x: x, y: -40, width: 384, height: 320)
        return DisplayRegion(id: name, frame: rect, pixels: rect.size, scale: 1, rotation: 0)
    }
}
