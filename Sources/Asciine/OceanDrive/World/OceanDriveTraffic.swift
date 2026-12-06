/// No passing: the previous vehicle visited in each lane is its nearest leader.
/// Distances and speeds use metres and seconds. Only advancing changes state.
struct OceanDriveTraffic {
    static let hz = 60
    private static let dt = 1 / Float(hz)
    let settings: TrafficSettings
    private let seed: UInt64
    private(set) var cars: [StreetCar]
    private(set) var tick: Int
    private var nextID: UInt64
    private var random: RNG
    private var arrivalTicksRemaining: [Double]

    static func arrivalRate(at civilSeconds: Double) -> Double {
        let hour = Float(civilSeconds / 3600)
        let daytime = smooth(4, 7, hour) * (1 - smooth(19, 22, hour))
        let morningPeak = 1 - smooth(0, 2, abs(hour - 8))
        let eveningPeak = 1 - smooth(0, 2, abs(hour - 17.5))
        return 1.0 / 3 + (2.0 / 3) * Double(daytime) + 0.5 * Double(max(morningPeak, eveningPeak))
    }

    enum InitialStateError: Error {
        case invalidLane, duplicateID, laneOverCapacity
    }

    init(seed: UInt64, settings: TrafficSettings, warmupTicks: Int = 0, warmupArrivalRate: Double = 1) {
        self.init(
            seed: seed, settings: settings, validated: [], warmupTicks: warmupTicks,
            warmupArrivalRate: warmupArrivalRate)
    }

    init(seed: UInt64, settings: TrafficSettings, initial: [StreetCar], warmupTicks: Int = 0) throws {
        var ids = Set<UInt64>()
        var counts = Array(repeating: 0, count: settings.lanes.count)
        for car in initial {
            guard counts.indices.contains(car.lane) else { throw InitialStateError.invalidLane }
            guard ids.insert(car.id).inserted else { throw InitialStateError.duplicateID }
            counts[car.lane] += 1
            guard counts[car.lane] <= settings.laneCapacity else { throw InitialStateError.laneOverCapacity }
        }
        self.init(seed: seed, settings: settings, validated: initial, warmupTicks: warmupTicks, warmupArrivalRate: 1)
    }

    private init(
        seed: UInt64, settings: TrafficSettings, validated initial: [StreetCar], warmupTicks: Int,
        warmupArrivalRate: Double
    ) {
        precondition(warmupTicks >= 0 && !settings.vehicleLengths.isEmpty && settings.laneCapacity > 0)
        precondition(settings.headway > 0 && settings.clearance >= 0 && settings.entrySpeed >= 0)
        self.settings = settings
        self.seed = seed
        cars = initial.sorted { $0.distance > $1.distance }
        nextID = initial.map(\.id).max().map { $0 + 1 } ?? 0
        tick = -warmupTicks
        var rng = RNG(seed ^ 0xD5CC_139A_D312_A759)
        arrivalTicksRemaining = settings.lanes.map { lane in
            guard let interval = lane.arrivalTicks else { return .infinity }
            precondition(interval.lowerBound > 0)
            return Double(interval.lowerBound + rng.int(interval.count))
        }
        random = rng
        advance(to: 0) { _ in warmupArrivalRate }
    }

    mutating func advance(to target: Int, arrivalRate: (Int) -> Double = { _ in 1 }) {
        while tick < target {
            tick += 1
            let rate = arrivalRate(tick)
            for lane in settings.lanes.indices { step(lane: lane, arrivalRate: rate) }
            cars.removeAll { $0.distance - $0.length > settings.lanes[$0.lane].length }
        }
    }

    private mutating func step(lane: Int, arrivalRate: Double) {
        let dt = Self.dt
        var leader: StreetCar?
        var count = 0
        for i in cars.indices where cars[i].lane == lane {
            var car = cars[i]
            var target = car.desiredSpeed
            var limit = Float.infinity
            if let leader {
                // Use the starting gap for the speed controller and the leader's
                // updated rear bumper for the exact end-of-step clearance bound.
                let room = leader.distance - leader.length - car.distance - settings.clearance
                let gapError = room - leader.speed * dt - settings.headway * car.speed
                target = min(target, max(0, leader.speed + settings.gapResponse * gapError))
                limit = max(0, room / (settings.headway + dt))
            }
            let change = min(settings.acceleration * dt, max(-settings.comfortBraking * dt, target - car.speed))
            // Emergency braking may exceed comfortBraking to preserve the next tick’s bumper gap.
            let speed = min(limit, car.speed + change)
            car.acceleration = (speed - car.speed) / dt
            car.distance += speed * dt
            car.speed = speed
            cars[i] = car
            leader = car
            count += 1
        }
        arrivalTicksRemaining[lane] = max(0, arrivalTicksRemaining[lane] - arrivalRate)
        guard arrivalTicksRemaining[lane] == 0, count < settings.laneCapacity,
            let interval = settings.lanes[lane].arrivalTicks
        else { return }
        let entrySpeed = min(settings.entrySpeed, leader?.speed ?? settings.entrySpeed)
        if let leader, leader.distance - leader.length < settings.clearance + settings.headway * entrySpeed { return }
        let appearance = random.int(settings.vehicleLengths.count)
        let desired = random.range(settings.desiredSpeeds.lowerBound, settings.desiredSpeeds.upperBound)
        // Sample by trip so lamp variation leaves the traffic RNG sequence intact.
        var lampRandom = RNG(seed ^ (nextID &* 0x9E37_79B9_7F4A_7C15))
        let lampGain = lerp(0.65, 1.35, (lampRandom.uni() + lampRandom.uni()) / 2)
        let tint: StreetCar.HeadlightTint = lampRandom.int(2) == 0 ? .warm : .cool
        cars.append(
            StreetCar(
                id: nextID, lane: lane, appearance: appearance, length: settings.vehicleLengths[appearance],
                desiredSpeed: desired, speed: min(desired, entrySpeed), lampGain: lampGain, headlightTint: tint))
        nextID += 1
        arrivalTicksRemaining[lane] = Double(interval.lowerBound + random.int(interval.count))
    }
}
