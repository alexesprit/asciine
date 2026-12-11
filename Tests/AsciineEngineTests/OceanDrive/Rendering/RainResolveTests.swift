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
            distance: 22, speed: 3)
        let traffic = try OceanDriveTraffic(seed: 7, settings: settings, initial: [car])
        func street() throws -> OceanDriveScene {
            try OceanDriveScene(cols: cols, rows: rows, cellAspect: aspect, seed: 7, traffic: traffic, clock: .fixed(0))
        }
        let scene = try street(), replay = try street()
        func tailCenter() throws -> Float {
            let red = scene.lamps.project(scene).filter { $0.color.w == 1 }
            guard red.count == 2, red.allSatisfy({ $0.color.y < $0.color.x * 0.2 }) else {
                throw VerificationFailure("Expected only the two camera-facing rear lamps to reflect.")
            }
            return (red[0].ellipse.x + red[1].ellipse.x) / 2
        }
        scene.rainMode = .dynamic
        replay.rainMode = .dynamic
        let timeline = try street()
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
        let repeated = replay.makeCPU()
        _ = repeated.render(measure: false, profile: nil)
        guard buf.color == repeated.output.buf.color, buf.glyph == repeated.output.buf.glyph else {
            throw VerificationFailure("Rain changed with callback partition.")
        }
        let rainGlyphs = [ch("|"), ch("/"), ch("\\")]
        var reflections = 0, drops = 0, foreground = 0
        for i in buf.mat.indices {
            let glyph = buf.glyph[i]
            let isExplicit = (glyph & explicitGlyphBit) != 0
            let baseGlyph = glyph & ~explicitGlyphBit
            switch buf.mat[i] {
            case OceanDriveGeometry.Finish.paving.rawValue:
                if !isExplicit && (glyph == ch("=") || glyph == ch("-")) { reflections += 1 }
            case 0:
                if isExplicit {
                    guard rainGlyphs.contains(baseGlyph) else {
                        throw VerificationFailure("Expected explicit sky cell to be a rain stroke.")
                    }
                    drops += 1
                }
            case OceanDriveGeometry.Finish.neon.rawValue, OceanDriveGeometry.Finish.window.rawValue:
                if isExplicit || rainGlyphs.contains(baseGlyph) {
                    throw VerificationFailure("Wet resolve painted over an emissive surface.")
                }
            default:
                if isExplicit {
                    guard rainGlyphs.contains(baseGlyph) else {
                        throw VerificationFailure("Expected a foreground rain stroke over geometry.")
                    }
                    foreground += 1
                }
            }
        }
        guard reflections > 0, drops > 0, foreground > 0 else {
            throw VerificationFailure(
                "Expected reflections, background rain and foreground rain, found \(reflections), \(drops), \(foreground)."
            )
        }
    }

    @Test func splashesAppearOnlyOnPavementInHeadlightBeams() throws {
        var settings = OceanDriveGeometry.trafficSettings
        settings.lanes = [TrafficLane(entry: 28, exit: -50, lateral: 4, arrivalTicks: nil)]
        let car = StreetCar(
            id: 7, lane: 0, appearance: 0, length: settings.vehicleLengths[0], desiredSpeed: 3,
            distance: 15, speed: 3)
        let traffic = try OceanDriveTraffic(seed: 7, settings: settings, initial: [car])
        let scene = try OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7, traffic: traffic, clock: .fixed(0))
        let cpu = scene.makeCPU()
        let buf = cpu.output.buf
        func splashes() -> [Int] {
            _ = cpu.render(measure: false, profile: nil)
            return buf.glyph.indices.filter { buf.glyph[$0] == ch("'") | explicitGlyphBit }
        }
        #expect(splashes().isEmpty)
        scene.advance(1)
        scene.rainMode = .on
        var onsetSplashes = 0
        for _ in 1..<OceanDriveWeather.birthTicks {
            scene.advance(1 / Float(OceanDriveWeather.hz))
            try #require(!scene.weather.hasDrops && scene.weather.wetness == 0)
            onsetSplashes += splashes().count
        }
        #expect(onsetSplashes > 0)
        var wetSplashes = 0
        for _ in 0..<30 {
            scene.advance(0.1)
            let (spots, headlightCount) = scene.vehicleSpotLights()
            let headlights = spots.prefix(headlightCount)
            let road = RasterRoadLighting(scene: scene, lightCount: headlights.count)
            for i in splashes() {
                try #require(buf.mat[i] == OceanDriveGeometry.Finish.paving.rawValue)
                let beam = road.reflectedLight(
                    x: i % buf.cols, y: i / buf.cols, depth: buf.linearDepth(at: i), albedo: V3(repeating: 1),
                    lamps: headlights)
                try #require(beam.max() > 0.035)
                wetSplashes += 1
            }
        }
        #expect(wetSplashes > 0)
        scene.advance(16)
        scene.rainMode = .off
        scene.advance(10)
        #expect(scene.weather.wetness > 0)
        #expect(splashes().isEmpty)
    }
}
