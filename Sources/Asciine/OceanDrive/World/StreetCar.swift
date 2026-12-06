struct StreetCar: Equatable {
    enum HeadlightTint: CaseIterable { case warm, cool }

    let id: UInt64
    let lane, appearance: Int
    let length, desiredSpeed: Float
    let lampGain: Float
    let headlightTint: HeadlightTint?
    var distance: Float  // Front bumper measured along the lane from its entrance.
    var speed: Float
    var acceleration: Float

    init(
        id: UInt64, lane: Int, appearance: Int, length: Float, desiredSpeed: Float,
        distance: Float = 0, speed: Float, acceleration: Float = 0, lampGain: Float = 1,
        headlightTint: HeadlightTint? = nil
    ) {
        self.id = id
        self.lane = lane
        self.appearance = appearance
        self.length = length
        self.desiredSpeed = desiredSpeed
        self.lampGain = lampGain
        self.headlightTint = headlightTint
        self.distance = distance
        self.speed = speed
        self.acceleration = acceleration
    }
}
