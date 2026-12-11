import Foundation
import simd
import Testing

@testable import AsciineEngine

struct OceanDriveClockTests {

    @Test func curbLampsFollowDuskAndDawn() {
        #expect(OceanDriveEnvironment.midnight.roadLampsOn)
        #expect(OceanDriveEnvironment(seconds: 6 * 3600 - 1).roadLampsOn)
        #expect(!OceanDriveEnvironment(seconds: 6 * 3600).roadLampsOn)
        #expect(!OceanDriveEnvironment(seconds: 18 * 3600 - 1).roadLampsOn)
        #expect(OceanDriveEnvironment(seconds: 18 * 3600).roadLampsOn)
        #expect(OceanDriveEnvironment(seconds: 24 * 3600).roadLampsOn)
    }

    @Test func civilTimeAndEnvironmentTrackTheClock() throws {
        let scene = try OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7, clock: .fixed(0))
        let instant = Date(timeIntervalSince1970: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -60)!
        guard SceneClock.local.seconds(at: 123, now: { instant }, calendar: calendar) == 86340,
            SceneClock(argument: "23:59") == .fixed(86340), SceneClock(argument: "24:00") == nil,
            SceneClock.cycle.seconds(at: 120) == 0
        else { throw VerificationFailure("Civil time source or midnight wrap failed.") }

        var date = instant
        var reads = 0
        let live = try OceanDriveScene(cols: 48, rows: 32, cellAspect: 1, seed: 7, clock: .fixed(0)) {
            reads += 1
            return date
        }
        live.clock = .local
        let initial = live.environment
        date.addTimeInterval(43200)
        live.advance(0)
        guard reads == 1, live.environment == initial else {
            throw VerificationFailure("Paused street sampled civil time.")
        }
        live.advance(1)
        guard reads == 2, live.environment != initial else {
            throw VerificationFailure("Street ignored the injected clock.")
        }

        let midnight = scene.environment
        let vertices = scene.geometry.mesh.vertices
        let triangles = scene.geometry.mesh.triangles
        scene.clock = .fixed(43200)
        let day = scene.environment
        guard day.neon < midnight.neon, day.windows < midnight.windows, day.streetLamps < midnight.streetLamps,
            day.vehicleLamps < midnight.vehicleLamps,
            day.ambient > midnight.ambient, day.sunRasterStrength > midnight.sunRasterStrength,
            day.rasterLight(normal: V3(0, 1, 0), twoSided: false).intensity
                > midnight.rasterLight(normal: V3(0, 1, 0), twoSided: false).intensity,
            day.skyBottom != midnight.skyBottom, day.skyTop != midnight.skyTop
        else { throw VerificationFailure("Missing day/night lighting response.") }
        var previous = OceanDriveEnvironment(seconds: 0)
        for minute in 1...1440 {
            let next = OceanDriveEnvironment(seconds: Double(minute % 1440 * 60))
            guard simd_distance(previous.sunDirection, next.sunDirection) < 0.035,
                simd_distance(previous.moonDirection, next.moonDirection) < 0.035,
                simd_distance(previous.skyBottom, next.skyBottom) < 0.035,
                simd_distance(previous.ambientColor, next.ambientColor) < 0.035,
                abs(previous.neon - next.neon) < 0.015
            else { throw VerificationFailure("Light discontinuity at minute \(minute).") }
            previous = next
        }
        scene.clock = .fixed(0)
        guard scene.environment == midnight, scene.time == 0,
            vertices.withUnsafeBufferPointer({ $0.baseAddress })
                == scene.geometry.mesh.vertices.withUnsafeBufferPointer({ $0.baseAddress }),
            triangles.withUnsafeBufferPointer({ $0.baseAddress })
                == scene.geometry.mesh.triangles.withUnsafeBufferPointer({ $0.baseAddress })
        else { throw VerificationFailure("Changing the clock replaced geometry or advanced simulation.") }
    }

    @Test func solarPathOverrideAdjustsTrajectoryInPlaceAndResetsCleanly() throws {
        let noon = 12.0 * 3600
        let baseline = OceanDriveEnvironment(seconds: noon)
        let explicitDefault = OceanDriveEnvironment(seconds: noon, solarPath: OceanDriveSolarPath())
        #expect(simd_distance(baseline.sunDirection, explicitDefault.sunDirection) < 1e-5)
        #expect(abs(baseline.sunElevation - explicitDefault.sunElevation) < 1e-5)

        let scene = try OceanDriveScene(cols: 96, rows: 32, cellAspect: 2, seed: 7, clock: .fixed(12 * 3600))
        scene.advance(2)
        let beforeOverride = scene.environment
        let carIDsBefore = scene.traffic.cars.map(\.id)
        let cloudDisplacementBefore = scene.weather.atmosphere.cloudDisplacement

        scene.solarPathOverride = OceanDriveSolarPath(azimuthDegrees: 25, peakElevationDegrees: 45)
        #expect(simd_distance(scene.environment.sunDirection, beforeOverride.sunDirection) > 0.1)
        #expect(abs(scene.environment.sunElevation - sin(45 * Float.pi / 180)) < 1e-4)
        #expect(scene.traffic.cars.map(\.id) == carIDsBefore)
        #expect(scene.weather.atmosphere.cloudDisplacement == cloudDisplacementBefore)

        scene.solarPathOverride = nil
        #expect(scene.environment == beforeOverride)
    }

    @Test func civilTimeFreezeAndCycleSpeedPreserveWeatherAndTrafficProgression() throws {
        let scene = try OceanDriveScene(cols: 96, rows: 32, cellAspect: 2, seed: 7, clock: .cycle)
        scene.advance(10)
        let frozenCivil = scene.civilSeconds
        let displacementBefore = scene.weather.atmosphere.cloudDisplacement
        let carDistancesBefore = scene.traffic.cars.map(\.distance)

        scene.civilTimeFrozen = true
        scene.advance(5)
        #expect(scene.civilSeconds == frozenCivil)
        #expect(scene.weather.atmosphere.cloudDisplacement != displacementBefore)
        #expect(scene.traffic.cars.map(\.distance) != carDistancesBefore)

        scene.civilTimeFrozen = false
        scene.clockSpeed = 2
        scene.advance(5)
        let expected = (frozenCivil + 5 * 720 * 2).truncatingRemainder(dividingBy: 86400)
        #expect(abs(scene.civilSeconds - expected) < 1e-3)
    }
    @Test func cycleTrafficSamplesTheEffectiveClockAtEachTrafficTick() throws {
        func street() throws -> OceanDriveScene {
            try OceanDriveScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, clock: .cycle)
        }
        let coarse = try street(), fine = try street()
        let hz = Double(OceanDriveTraffic.hz)
        var expected = coarse.traffic

        func check(duration: Int, civilAtTick: (Double) -> Double) {
            let start = expected.tick
            expected.advance(to: start + duration * Int(hz)) { tick in
                OceanDriveTraffic.arrivalRate(at: civilAtTick(Double(tick - start) / hz))
            }
            coarse.advance(Float(duration))
            for _ in 0..<(duration * 8) { fine.advance(0.125) }
            #expect(coarse.traffic.cars == expected.cars)
            #expect(fine.traffic.cars == expected.cars)
            #expect(coarse.civilSeconds == fine.civilSeconds)
        }

        check(duration: 40) { $0 * 720 }
        for scene in [coarse, fine] { scene.civilTimeFrozen = true }
        check(duration: 30) { _ in 28_800 }
        for scene in [coarse, fine] {
            scene.clockSpeed = 3
            scene.civilTimeFrozen = false
        }
        check(duration: 35) { (28_800 + $0 * 2160).truncatingRemainder(dividingBy: 86400) }
        for scene in [coarse, fine] { scene.clockSpeed = 1 }
        check(duration: 20) { 18_000 + $0 * 720 }
    }

}
