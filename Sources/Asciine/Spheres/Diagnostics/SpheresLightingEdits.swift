import CoreFoundation
import Foundation
import simd

/// Standalone Spheres authoring state. Colors are stored in linear RGB and exposed
/// to the editor as sRGB. Disabled sources keep their authored or edited values.
final class SpheresLightingEdits {
    private static let authored = SpheresScene.authoredTraceLighting

    private struct Angles: Equatable {
        var azimuth: Float
        var elevation: Float

        init(_ direction: V3) {
            azimuth = atan2(direction.x, direction.z) * (180 / .pi)
            if azimuth < 0 { azimuth += 360 }
            elevation = atan2(direction.y, hypot(direction.x, direction.z)) * (180 / .pi)
        }

        /// Azimuth increases from +Z toward +X. The vector points toward the light.
        var direction: V3 {
            if abs(elevation) == 90 { return V3(0, elevation.sign == .minus ? -1 : 1, 0) }
            let azimuth = (azimuth == 360 ? 0 : azimuth) * (.pi / 180)
            let elevation = elevation * (.pi / 180)
            return simd_normalize(V3(sin(azimuth) * cos(elevation), sin(elevation), cos(azimuth) * cos(elevation)))
        }
    }

    private struct Directional: Equatable {
        let authoredDirection: V3
        let authoredAngles: Angles
        var enabled: Bool
        var angles: Angles
        var color: V3
        var intensity: Float = 1

        init(direction: V3, color: V3, enabled: Bool) {
            authoredDirection = direction
            let initial = Angles(direction)
            authoredAngles = initial
            angles = initial
            self.color = color
            self.enabled = enabled
        }

        var radiance: V3 { enabled ? color * intensity : .zero }

        var direction: V3 {
            // Keep inactive directions stable so changes to hidden values retain history.
            radiance == .zero || angles == authoredAngles ? authoredDirection : angles.direction
        }

        var controls: [String: Any] {
            [
                "enabled": enabled, "azimuth": angles.azimuth, "elevation": angles.elevation,
                "color": SpheresLightingEdits.displayColor(color), "intensity": intensity,
            ]
        }

        mutating func apply(_ fields: [String: Any]) throws {
            try SpheresLightingEdits.requireKeys(fields, ["enabled", "azimuth", "elevation", "color", "intensity"])
            if let value = fields["enabled"] { enabled = try SpheresLightingEdits.flag(value) }
            if let value = fields["azimuth"] {
                angles.azimuth = try SpheresLightingEdits.number(value, in: 0...360, field: "azimuth")
            }
            if let value = fields["elevation"] {
                angles.elevation = try SpheresLightingEdits.number(value, in: -90...90, field: "elevation")
            }
            if let value = fields["color"] { color = try SpheresLightingEdits.linearColor(value, field: "color") }
            if let value = fields["intensity"] { intensity = try SpheresLightingEdits.intensity(value) }
        }
    }

    private struct Environment: Equatable {
        var enabled = true
        var skyLow = authored.skyLow
        var skyHigh = authored.skyHigh
        var intensity: Float = 1

        var controls: [String: Any] {
            [
                "enabled": enabled, "skyLow": SpheresLightingEdits.displayColor(skyLow),
                "skyHigh": SpheresLightingEdits.displayColor(skyHigh), "intensity": intensity,
            ]
        }

        mutating func apply(_ fields: [String: Any]) throws {
            try SpheresLightingEdits.requireKeys(fields, ["enabled", "skyLow", "skyHigh", "intensity"])
            if let value = fields["enabled"] { enabled = try SpheresLightingEdits.flag(value) }
            if let value = fields["skyLow"] { skyLow = try SpheresLightingEdits.linearColor(value, field: "skyLow") }
            if let value = fields["skyHigh"] { skyHigh = try SpheresLightingEdits.linearColor(value, field: "skyHigh") }
            if let value = fields["intensity"] { intensity = try SpheresLightingEdits.intensity(value) }
        }
    }

    private struct Settings: Equatable {
        var primary = Directional(direction: authored.direction, color: authored.directional, enabled: true)
        var secondary = Directional(direction: authored.secondaryDirection, color: V3(repeating: 1), enabled: false)
        var environment = Environment()
    }

    private var settings = Settings()
    private(set) var revision: UInt64 = 0

    var controls: [String: Any] {
        [
            "primary": settings.primary.controls, "secondary": settings.secondary.controls,
            "environment": settings.environment.controls,
        ]
    }

    private(set) var lighting = authored

    private func resolveLighting() -> TraceLighting {
        var result = Self.authored
        result.direction = settings.primary.direction
        result.directional = settings.primary.radiance
        result.secondaryDirection = settings.secondary.direction
        result.secondaryDirectional = settings.secondary.radiance
        let environment = settings.environment
        let gain = environment.enabled ? environment.intensity : 0
        result.skyLow = environment.skyLow * gain
        result.skyHigh = environment.skyHigh * gain
        return result
    }

    /// Applies a partial edit atomically. An omitted field keeps its exact value.
    func apply(_ fields: [String: Any]) throws {
        var next = settings
        if fields.count == 1, fields["action"] as? String == "reset" {
            next = Settings()
        } else {
            try Self.requireKeys(fields, ["primary", "secondary", "environment"])
            for (key, value) in fields {
                guard let source = value as? [String: Any] else { throw Self.invalid(key) }
                switch key {
                case "primary": try next.primary.apply(source)
                case "secondary": try next.secondary.apply(source)
                case "environment": try next.environment.apply(source)
                default: throw Self.invalid(key)
                }
            }
        }
        if next != settings {
            settings = next
            lighting = resolveLighting()
            revision &+= 1
        }
    }

    private static func invalid(_ field: String) -> NSError {
        NSError(
            domain: "SpheresLighting", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Invalid Spheres lighting field '\(field)'."])
    }

    private static func requireKeys(_ fields: [String: Any], _ allowed: Set<String>) throws {
        guard !fields.isEmpty else { throw invalid("empty override") }
        if let unknown = fields.keys.sorted().first(where: { !allowed.contains($0) }) { throw invalid(unknown) }
    }

    private static func number(_ value: Any, in range: ClosedRange<Double>, field: String) throws -> Float {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            range.contains(number.doubleValue)
        else { throw invalid(field) }
        return number.floatValue
    }

    private static func intensity(_ value: Any) throws -> Float {
        // Keep radiance within a practical authoring range and avoid overflow in transport.
        try number(value, in: 0...16, field: "intensity")
    }

    private static func flag(_ value: Any) throws -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
        else { throw invalid("enabled") }
        return number.boolValue
    }

    private static func linearColor(_ value: Any, field: String) throws -> V3 {
        guard let channels = value as? [Any], channels.count == 3 else { throw invalid(field) }
        let linear = try channels.map { channel in
            let s = try number(channel, in: 0...1, field: field)
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return V3(linear[0], linear[1], linear[2])
    }

    private static func displayColor(_ linear: V3) -> [Float] {
        (0..<3).map { channel in
            let l = linear[channel]
            return l <= 0.0031308 ? 12.92 * l : min(1, 1.055 * pow(l, 1 / 2.4) - 0.055)
        }
    }
}
