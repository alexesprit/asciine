package enum OceanDriveWeatherSpeed {
    package static func validated(_ value: Float?) -> Float? {
        guard let value, value > 0, value <= 100 else { return nil }
        return value
    }
}
