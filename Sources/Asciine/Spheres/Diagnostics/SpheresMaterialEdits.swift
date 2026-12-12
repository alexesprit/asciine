import CoreFoundation
import Foundation

/// Requested overrides for one standalone Spheres session. The trace adapter maps IDs to slots.
final class SpheresMaterialEdits {
    enum Mode: String {
        case diffuse, mirror, ggx
        case diffuseGGX = "diffuse-ggx"
    }

    private struct Edit: Equatable {
        let mode: Mode
        let values: TraceMaterialOverride
    }

    private struct InvalidOverride: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private var edits: [SpheresTraceSurface.ID: Edit] = [:]
    private var current = TraceMaterialSnapshot(revision: 0, overrides: [:])
    var revision: UInt64 { current.revision }

    func snapshot() -> TraceMaterialSnapshot { current }

    private func publish() {
        let overrides = SpheresTraceSurface.authored.enumerated().compactMap { slot, surface in
            edits[surface.id].map { (slot, $0.values) }
        }
        current = TraceMaterialSnapshot(
            revision: revision &+ 1, overrides: Dictionary(uniqueKeysWithValues: overrides))
    }

    func update(_ fields: [String: Any]) {
        if fields["action"] as? String == "resetAll" {
            guard !edits.isEmpty else { return }
            edits.removeAll()
        } else if fields["mode"] as? String == "authored" {
            guard let rawID = fields["surface"] as? String, let id = SpheresTraceSurface.ID(rawValue: rawID),
                edits.removeValue(forKey: id) != nil
            else { return }
        } else {
            _ = try? applyOverride(fields, strict: false)
            return
        }
        publish()
    }

    /// Applies an explicit override. Strict input rejects booleans and fields outside the selected mode.
    func applyOverride(_ fields: [String: Any], strict: Bool) throws -> SpheresTraceSurface.ID {
        guard let rawID = fields["surface"] as? String, let id = SpheresTraceSurface.ID(rawValue: rawID) else {
            let ids = SpheresTraceSurface.authored.map { $0.id.rawValue }.joined(separator: ", ")
            throw InvalidOverride(message: "Expected surface to be one of \(ids).")
        }
        guard let rawMode = fields["mode"] as? String, let mode = Mode(rawValue: rawMode) else {
            throw InvalidOverride(message: "Expected mode to be diffuse, mirror, ggx, or diffuse-ggx.")
        }
        guard let pigment = Self.rgb(fields["pigment"], strict: strict) else {
            throw InvalidOverride(message: "Expected pigment to be three finite linear RGB numbers in [0, 1].")
        }
        let reflection: TraceReflection
        let reflectionFields: Set<String>
        switch mode {
        case .diffuse:
            reflection = .mirror(0)
            reflectionFields = []
        case .mirror:
            guard let probability = Self.unit(fields["probability"], strict: strict) else {
                throw InvalidOverride(message: "Expected probability to be a finite number in [0, 1].")
            }
            reflection = .mirror(probability)
            reflectionFields = ["probability"]
        case .ggx, .diffuseGGX:
            let requestedRoughness = fields["roughness"] as? NSNumber
            guard let roughness = Self.unit(requestedRoughness, strict: strict) else {
                throw InvalidOverride(message: "Expected roughness to be a finite number in [0, 1].")
            }
            if strict, roughness == 0, requestedRoughness?.compare(0) == .orderedDescending {
                throw InvalidOverride(message: "Positive roughness is too small to represent as a Float.")
            }
            guard let f0 = Self.rgb(fields["f0"], strict: strict) else {
                throw InvalidOverride(message: "Expected f0 to be three finite linear RGB numbers in [0, 1].")
            }
            reflection = mode == .ggx ? .ggx(roughness: roughness, f0: f0) : .diffuseGGX(roughness: roughness, f0: f0)
            reflectionFields = ["roughness", "f0"]
        }
        if strict,
            let key = fields.keys.sorted().first(where: {
                !["surface", "mode", "pigment"].contains($0) && !reflectionFields.contains($0)
            })
        {
            throw InvalidOverride(message: "Unexpected field '\(key)' for mode \(mode.rawValue).")
        }
        let edit = Edit(mode: mode, values: TraceMaterialOverride(pigment: pigment, reflection: reflection))
        if edits[id] != edit {
            edits[id] = edit
            publish()
        }
        return id
    }

    func controls() -> [[String: Any]] {
        SpheresTraceSurface.authored.map { surface in
            let edit = edits[surface.id]
            let pigment = edit?.values.pigment ?? surface.material.pigment
            let reflection = edit?.values.reflection ?? surface.material.reflection
            var fields: [String: Any] = [
                "id": surface.id.rawValue, "name": surface.name, "mode": edit?.mode.rawValue ?? "authored",
                "pigment": [pigment.x, pigment.y, pigment.z],
            ]
            switch reflection {
            case .mirror(let probability): fields["probability"] = probability
            case .ggx(let roughness, let f0), .diffuseGGX(let roughness, let f0):
                fields["roughness"] = roughness
                fields["f0"] = [f0.x, f0.y, f0.z]
            case .dielectric, .variableGloss: break
            }
            return fields
        }
    }

    private static func unit(_ value: Any?, strict: Bool) -> Float? {
        guard let number = value as? NSNumber, !strict || CFGetTypeID(number) != CFBooleanGetTypeID(),
            (0...1).contains(number.doubleValue)
        else { return nil }
        return Float(number.doubleValue)
    }

    private static func rgb(_ value: Any?, strict: Bool) -> V3? {
        guard let channels = value as? [NSNumber], channels.count == 3,
            let red = unit(channels[0], strict: strict), let green = unit(channels[1], strict: strict),
            let blue = unit(channels[2], strict: strict)
        else { return nil }
        return V3(red, green, blue)
    }
}
