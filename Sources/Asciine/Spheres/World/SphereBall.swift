struct SphereBall {
    let center: V3
    let radius: Float
    let color: V3

    static let defaults = [
        SphereBall(center: V3(-1.55, 0.8, -0.4), radius: 0.8, color: rgb(241, 119, 77)),
        SphereBall(center: V3(0.45, 1.1, -1.2), radius: 1.1, color: rgb(79, 165, 232)),
        SphereBall(center: V3(1.65, 0.48, 0.85), radius: 0.48, color: rgb(228, 194, 83)),
    ]
}
