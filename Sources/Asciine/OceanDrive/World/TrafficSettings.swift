struct TrafficLane {
    var entry, exit, lateral: Float
    // A nil schedule admits no new trips (e.g. a closed entrance).
    var arrivalTicks: ClosedRange<Int>?

    var direction: Float { exit > entry ? 1 : -1 }
    var length: Float { abs(exit - entry) }
    func longitudinal(at distance: Float) -> Float { entry + direction * distance }
}

struct TrafficSettings {
    var lanes: [TrafficLane]
    var vehicleLengths: [Float]  // One physical footprint per available appearance.
    var desiredSpeeds: ClosedRange<Float>
    var entrySpeed, acceleration, comfortBraking: Float
    var clearance, headway, gapResponse: Float
    var laneCapacity: Int
}
