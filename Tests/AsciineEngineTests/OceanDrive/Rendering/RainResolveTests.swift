import Foundation
import simd
import Testing

@testable import AsciineEngine

struct RainResolveTests {

    @Test func rainAndReflectionsPreserveMasksAndReplay() throws {
        let cols = 192, rows = 60, aspect: Float = 2
        // A single eastbound trip makes it possible to distinguish its reflected tail lamps from static hotel lights.
        var settings = OceanDriveGeometry.trafficSettings
        settings.lanes = [TrafficLane(entry: -10, exit: 35, lateral: 7.5, arrivalTicks: nil)]
        let car = StreetCar(
            id: 7, lane: 0, appearance: 0, length: settings.vehicleLengths[0], desiredSpeed: 3,
            distance: 15, speed: 3)
        let traffic = try OceanDriveTraffic(seed: 7, settings: settings, initial: [car])
        func street() -> OceanDriveScene {
            OceanDriveScene(cols: cols, rows: rows, cellAspect: aspect, seed: 7, traffic: traffic)
        }
        let scene = street(), replay = street()
        func tailCenter() throws -> Float {
            let red = scene.lamps.project(scene).filter { $0.color.w == 1 }
            guard red.count == 2, red.allSatisfy({ $0.color.y < $0.color.x * 0.2 }) else {
                throw VerificationFailure("Expected only the two camera-facing rear lamps to reflect.")
            }
            return (red[0].ellipse.x + red[1].ellipse.x) / 2
        }
        scene.rainMode = .dynamic
        replay.rainMode = .dynamic
        let timeline = street()
        timeline.rainMode = .dynamic
        timeline.advance(35)
        guard !timeline.weather.hasDrops, timeline.weather.wetness > 0 else {
            throw VerificationFailure("Expected a drying road.")
        }
        let resized = OceanDriveScene(reframing: timeline, cols: cols * 2, rows: rows * 2, cellAspect: aspect)
        timeline.advance(1)
        for _ in 0..<100 { resized.advance(0.01) }
        guard resized.weather.births == timeline.weather.births, resized.weather.wetness == timeline.weather.wetness,
            resized.weather.wind == timeline.weather.wind
        else { throw VerificationFailure("Reframing reset the weather timeline.") }
        let first = try tailCenter()
        scene.advance(1)
        guard try tailCenter() > first + 1 else {
            throw VerificationFailure("Reflected lamps failed to follow the car.")
        }
        for _ in 0..<8 { replay.advance(0.125) }
        let cpu = scene.makeCPU()
        _ = cpu.render(measure: false, profile: nil)
        let buf = cpu.output.buf
        let dry = buf.mat.indices.map { buf.mat[$0] == 0 ? .zero : buf.par[$0] * buf.lum[$0] }
        let repeated = replay.makeCPU()
        _ = repeated.render(measure: false, profile: nil)
        guard buf.color == repeated.output.buf.color, buf.glyph == repeated.output.buf.glyph else {
            throw VerificationFailure("Rain changed with callback partition.")
        }
        var reflections = 0, drops = 0
        for i in dry.indices where buf.color[i] != dry[i] {
            switch buf.mat[i] {
            case OceanDriveGeometry.Finish.paving.rawValue:
                if buf.glyph[i] == ch("=") || buf.glyph[i] == ch("-") { reflections += 1 }
            case 0:
                if buf.glyph[i] != 0 { drops += 1 }
            default: throw VerificationFailure("Wet resolve painted over protected geometry.")
            }
        }
        guard reflections > 0, drops > 0 else {
            throw VerificationFailure("Expected reflected light and rain streaks, found \(reflections) and \(drops).")
        }
    }
}
