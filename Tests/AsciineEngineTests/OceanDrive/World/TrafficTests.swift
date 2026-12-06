import Testing

@testable import AsciineEngine

struct TrafficTests {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    private let fixture = TrafficSettings(
        lanes: [
            TrafficLane(entry: 110, exit: -30, lateral: 2, arrivalTicks: nil),
            TrafficLane(entry: -30, exit: 110, lateral: 6, arrivalTicks: nil),
        ],
        vehicleLengths: [4, 5.5, 3.8], desiredSpeeds: 3...9, entrySpeed: 3, acceleration: 1.5, comfortBraking: 2.8,
        clearance: 1.6, headway: 1.1, gapResponse: 0.55, laneCapacity: 8)

    private func checkClearance(_ cars: [StreetCar], settings: TrafficSettings) throws {
        for lane in settings.lanes.indices {
            var leader: StreetCar?
            let ordered = cars.filter { $0.lane == lane }.sorted { $0.distance > $1.distance }
            for car in ordered {
                if let leader {
                    let gap = leader.distance - leader.length - car.distance
                    let required = settings.clearance + settings.headway * car.speed
                    if car.acceleration < -settings.comfortBraking - 0.001 && gap > required + 0.0001 {
                        throw Failure("Emergency braking with spare clearance.")
                    }
                    guard gap + 0.0001 >= required else {
                        throw Failure("Car \(car.id) passed its leader or violated bumper clearance.")
                    }
                }
                leader = car
            }
            guard ordered.count <= settings.laneCapacity else { throw Failure("Lane population exceeded capacity.") }
        }
    }

    @Test func validatesInitialPopulation() throws {
        var settings = fixture
        settings.laneCapacity = 1
        func car(_ id: UInt64, lane: Int) -> StreetCar {
            StreetCar(id: id, lane: lane, appearance: 0, length: 4, desiredSpeed: 3, speed: 3)
        }
        let valid = [car(7, lane: 0), car(8, lane: 1)]
        let model = try OceanDriveTraffic(seed: 7, settings: settings, initial: valid)
        guard Set(model.cars.map(\.id)) == [7, 8] else { throw Failure("Valid initial fleet was rejected or changed.") }

        let cases: [([StreetCar], OceanDriveTraffic.InitialStateError)] = [
            ([car(7, lane: -1)], .invalidLane), ([car(7, lane: 2)], .invalidLane),
            ([car(7, lane: 0), car(7, lane: 1)], .duplicateID),
            ([car(7, lane: 0), car(8, lane: 0)], .laneOverCapacity),
        ]
        for (initial, expected) in cases {
            do {
                _ = try OceanDriveTraffic(seed: 7, settings: settings, initial: initial)
                throw Failure("Invalid initial fleet accepted; expected \(expected).")
            } catch let error as OceanDriveTraffic.InitialStateError where error == expected {}
        }
    }

    @Test func followsAndRecoversAfterLeaderExits() throws {
        let leader = StreetCar(id: 7, lane: 0, appearance: 1, length: 5.5, desiredSpeed: 3, distance: 33, speed: 3)
        let follower = StreetCar(id: 8, lane: 0, appearance: 0, length: 4, desiredSpeed: 8, distance: 7, speed: 8)
        var flow = try OceanDriveTraffic(seed: 7, settings: fixture, initial: [follower, leader])
        var brakingTicks = 0, matchedTicks = 0, recoveredTicks = 0
        for tick in 1...(60 * OceanDriveTraffic.hz) {
            let previous = flow.cars
            flow.advance(to: tick)
            try checkClearance(flow.cars, settings: fixture)
            guard let car = flow.cars.first(where: { $0.id == follower.id }) else { continue }
            let prior = previous.first { $0.id == car.id }!
            let measured = (car.speed - prior.speed) * Float(OceanDriveTraffic.hz)
            guard abs(car.acceleration - measured) < 0.001, measured >= -fixture.comfortBraking - 0.001,
                measured <= fixture.acceleration + 0.001
            else { throw Failure("Abrupt or unreported speed change.") }
            if flow.cars.contains(where: { $0.id == leader.id }) {
                if measured < -0.1 { brakingTicks += 1 }
                if abs(car.speed - leader.speed) < 0.1 { matchedTicks += 1 }
            } else if measured > 0.1 && car.speed > leader.speed + 0.5 {
                recoveredTicks += 1
            }
        }
        guard min(brakingTicks, matchedTicks, recoveredTicks) > 5, flow.cars.isEmpty else {
            throw Failure("Expected sustained braking, following, recovery and departure.")
        }
    }

    @Test func brakesInAnEmergency() throws {
        let leader = StreetCar(id: 7, lane: 0, appearance: 1, length: 5.5, desiredSpeed: 3.6, distance: 33, speed: 3.6)
        let speed: Float = 8
        let minimumGap = fixture.clearance + fixture.headway * speed
        let follower = StreetCar(
            id: 8, lane: 0, appearance: 0, length: 4, desiredSpeed: speed,
            distance: leader.distance - leader.length - minimumGap, speed: speed)
        var flow = try OceanDriveTraffic(seed: 7, settings: fixture, initial: [leader, follower])
        flow.advance(to: 1)
        guard let updated = flow.cars.first(where: { $0.id == follower.id }), flow.cars.count == 2 else {
            throw Failure("Emergency fixture lost a vehicle.")
        }
        let measured = (updated.speed - follower.speed) * Float(OceanDriveTraffic.hz)
        guard measured < -fixture.comfortBraking - 0.001, abs(updated.acceleration - measured) < 0.001 else {
            throw Failure("Follower failed to apply and report emergency braking.")
        }
        try checkClearance(flow.cars, settings: fixture)
    }

    @Test func waitsForBlockedEntrance() throws {
        var settings = fixture
        settings.lanes[0].arrivalTicks = 1...1
        let blocking = StreetCar(id: 19, lane: 0, appearance: 1, length: 5.5, desiredSpeed: 2, speed: 0)
        var flow = try OceanDriveTraffic(seed: 9, settings: settings, initial: [blocking])
        for tick in 1...600 {
            flow.advance(to: tick)
            if flow.cars.count == 1 { continue }
            let admitted = flow.cars[1]
            guard tick > 60, admitted.id > blocking.id, admitted.distance == 0 else {
                throw Failure("Entry did not wait for the rear of the blocking car.")
            }
            try checkClearance(flow.cars, settings: settings)
            return
        }
        throw Failure("Pending arrival never admitted after entrance cleared.")
    }

    // On a short, empty approach, measured admission intervals must reflect the
    // configured independent demand schedules; congestion cannot explain variation.
    @Test func followsIndependentArrivalSchedules() throws {
        var settings = fixture
        settings.lanes[0] = TrafficLane(entry: 4, exit: 0, lateral: 2, arrivalTicks: 300...350)
        settings.lanes[1] = TrafficLane(entry: 0, exit: 4, lateral: 6, arrivalTicks: 400...520)
        var flow = OceanDriveTraffic(seed: 7, settings: settings)
        var last = [0, 0], intervals = [Set<Int>(), Set<Int>()], speeds = [Set<Float>(), Set<Float>()]
        for tick in 1...9000 {
            flow.advance(to: tick)
            for car in flow.cars where car.distance == 0 {
                let interval = tick - last[car.lane]
                guard settings.lanes[car.lane].arrivalTicks!.contains(interval) else {
                    throw Failure("Uncongested arrival outside its lane's schedule.")
                }
                intervals[car.lane].insert(interval)
                speeds[car.lane].insert(car.desiredSpeed)
                last[car.lane] = tick
            }
        }
        guard (0..<2).allSatisfy({ intervals[$0].count > 1 && speeds[$0].count > 1 }) else {
            throw Failure("Traffic in one lane has uniform spacing or desired speed.")
        }
    }

    @Test(arguments: [UInt64(0), 7, .max], [15...90, 240...520])
    func maintainsSafeTrafficForOneHour(seed: UInt64, intervals: ClosedRange<Int>) throws {
        var settings = fixture
        for lane in settings.lanes.indices { settings.lanes[lane].arrivalTicks = intervals }
        var flow = OceanDriveTraffic(seed: seed, settings: settings)
        var latestID: UInt64?, lastEntry: Int?, headways = Set<Int>(), speeds = Set<Float>(), styles = Set<Int>()
        var arrivals = 0, exits = 0
        for tick in 1...(3600 * OceanDriveTraffic.hz) {
            let old = flow.cars
            flow.advance(to: tick)
            try checkClearance(flow.cars, settings: settings)
            var newIDs = Set<UInt64>()
            for car in flow.cars {
                let lane = settings.lanes[car.lane]
                let x = lane.longitudinal(at: car.distance)
                if let previous = old.first(where: { $0.id == car.id }) {
                    guard car.speed >= 0, car.speed <= car.desiredSpeed + 0.0001,
                        car.acceleration <= settings.acceleration + 0.001
                    else { throw Failure("Out-of-range speed or abrupt acceleration during open flow.") }
                    let dx = x - lane.longitudinal(at: previous.distance)
                    guard car.lane == previous.lane, (car.lane == 1 ? dx : -dx) >= 0,
                        abs(dx) <= settings.desiredSpeeds.upperBound / Float(OceanDriveTraffic.hz) + 0.0001
                    else { throw Failure("Trip reversed, jumped or switched lanes.") }
                } else {
                    guard newIDs.insert(car.id).inserted, latestID.map({ $0 < car.id }) ?? true,
                        x == lane.entry, car.distance == 0, settings.desiredSpeeds.contains(car.desiredSpeed),
                        settings.vehicleLengths.indices.contains(car.appearance),
                        car.length == settings.vehicleLengths[car.appearance]
                    else { throw Failure("Reused ID, invalid appearance or misplaced arrival.") }
                    arrivals += 1
                    speeds.insert(car.desiredSpeed)
                    styles.insert(car.appearance)
                    if car.lane == 0 {
                        if let lastEntry { headways.insert(tick - lastEntry) }
                        lastEntry = tick
                    }
                }
            }
            if let newest = newIDs.max() { latestID = newest }
            for car in old where !flow.cars.contains(where: { $0.id == car.id }) {
                let remaining = settings.lanes[car.lane].length - (car.distance - car.length)
                guard remaining >= 0, remaining <= car.desiredSpeed / Float(OceanDriveTraffic.hz) + 0.0001 else {
                    throw Failure("Vehicle removed before its rear crossed the exit.")
                }
                exits += 1
            }
        }
        guard exits > 100, arrivals - exits == flow.cars.count, headways.count > 5, styles.count > 1, speeds.count > 5
        else { throw Failure("Missing population turnover, varied arrivals, appearances or independent speeds.") }
    }

    @Test func replaysIndependentlyOfSamplingCadence() throws {
        var settings = fixture
        settings.lanes[1].arrivalTicks = 60...180
        var a = OceanDriveTraffic(seed: 11, settings: settings)
        var b = a
        var c = OceanDriveTraffic(seed: 12, settings: settings)
        var differingSeed = false
        var lampGains: [UInt64: Float] = [:]
        var headlightTints: [UInt64: StreetCar.HeadlightTint] = [:]
        for boundary in stride(from: 30, through: 3600, by: 30) {
            for tick in (boundary - 29)...boundary {
                a.advance(to: tick)
                // Extra consumers read the same published tick.
                let snapshot = a.cars
                a.advance(to: tick)
                guard a.cars == snapshot else { throw Failure("Repeated sample advanced traffic.") }
            }
            b.advance(to: boundary)
            c.advance(to: boundary)
            guard a.cars == b.cars else { throw Failure("Replay depends on sampling cadence.") }
            for car in a.cars {
                guard (0.65...1.35).contains(car.lampGain), lampGains[car.id, default: car.lampGain] == car.lampGain
                else { throw Failure("Lamp gain is out of range or changed within a trip.") }
                guard let tint = car.headlightTint, headlightTints[car.id, default: tint] == tint
                else { throw Failure("Headlight tint was missing or changed within a trip.") }
                lampGains[car.id] = car.lampGain
                headlightTints[car.id] = tint
            }
            if a.cars != c.cars { differingSeed = true }
        }
        guard differingSeed else { throw Failure("Seed had no effect.") }
        guard Set(lampGains.values).count > 1 else { throw Failure("Spawned cars have identical lamp gains.") }
        guard Set(headlightTints.values) == Set(StreetCar.HeadlightTint.allCases)
        else { throw Failure("Traffic did not use both headlight tints.") }
    }
}
