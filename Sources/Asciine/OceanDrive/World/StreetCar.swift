struct StreetCar: Equatable {
    let id: UInt64
    let lane, appearance: Int
    let length, desiredSpeed: Float
    var distance: Float = 0  // Front bumper measured along the lane from its entrance.
    var speed: Float
    var acceleration: Float = 0
}
