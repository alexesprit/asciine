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
        let scene = OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7)
        let instant = Date(timeIntervalSince1970: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -60)!
        guard OceanDriveClock.local.seconds(at: 123, now: { instant }, calendar: calendar) == 86340,
            OceanDriveClock(argument: "23:59") == .fixed(86340), OceanDriveClock(argument: "24:00") == nil,
            OceanDriveClock.cycle.seconds(at: 120) == 0
        else { throw VerificationFailure("Civil time source or midnight wrap failed.") }

        var date = instant
        var reads = 0
        let live = OceanDriveScene(cols: 48, rows: 32, cellAspect: 1, seed: 7) {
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
            day.ambient > midnight.ambient, day.direction != midnight.direction,
            day.skyBottom != midnight.skyBottom, day.skyTop != midnight.skyTop
        else { throw VerificationFailure("Missing day/night lighting response.") }
        var previous = midnight
        for minute in 1...1440 {
            let next = OceanDriveEnvironment(seconds: Double(minute % 1440 * 60))
            guard simd_distance(previous.direction, next.direction) < 0.035,
                simd_distance(previous.skyBottom, next.skyBottom) < 0.035,
                simd_distance(previous.tint, next.tint) < 0.035,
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
}
