import Foundation

/// Requested overrides for one standalone Spheres session. The trace adapter maps IDs to slots.
final class SpheresMaterialEdits {
    enum Mode: String {
        case diffuse, mirror, ggx
    }

    private struct Edit: Equatable {
        let mode: Mode
        let values: TraceMaterialOverride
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
        } else {
            guard let rawID = fields["surface"] as? String, let id = SpheresTraceSurface.ID(rawValue: rawID),
                let rawMode = fields["mode"] as? String
            else { return }
            if rawMode == "authored" {
                guard edits.removeValue(forKey: id) != nil else { return }
            } else {
                guard let mode = Mode(rawValue: rawMode), let pigment = Self.rgb(fields["pigment"]) else { return }
                let reflection: TraceReflection
                switch mode {
                case .diffuse: reflection = .mirror(0)
                case .mirror:
                    guard let probability = Self.unit(fields["probability"]) else { return }
                    reflection = .mirror(probability)
                case .ggx:
                    guard let roughness = Self.unit(fields["roughness"]), let f0 = Self.rgb(fields["f0"]) else {
                        return
                    }
                    reflection = .ggx(roughness: roughness, f0: f0)
                }
                let edit = Edit(mode: mode, values: TraceMaterialOverride(pigment: pigment, reflection: reflection))
                guard edits[id] != edit else { return }
                edits[id] = edit
            }
        }
        publish()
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
            case .ggx(let roughness, let f0):
                fields["roughness"] = roughness
                fields["f0"] = [f0.x, f0.y, f0.z]
            case .dielectric, .variableGloss: break
            }
            return fields
        }
    }

    private static func unit(_ value: Any?) -> Float? {
        guard let value = (value as? NSNumber)?.doubleValue, (0...1).contains(value) else { return nil }
        return Float(value)
    }

    private static func rgb(_ value: Any?) -> V3? {
        guard let channels = value as? [NSNumber], channels.count == 3,
            let red = unit(channels[0]), let green = unit(channels[1]), let blue = unit(channels[2])
        else { return nil }
        return V3(red, green, blue)
    }
}
