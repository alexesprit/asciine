import AsciineRenderToolSupport
import Foundation

@testable import AsciineEngine

struct SpheresCaptureMaterials {
    private struct Field: Decodable {
        let value: Any

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            // JSONDecoder rejects numeric literals that underflow to zero even as Double.
            // Keep unsupported values present so the scene validator can name the offending field.
            if let number = try? field.decode(Double.self) {
                value = number
            } else if let channels = try? field.decode([Double].self) {
                value = channels
            } else if let text = try? field.decode(String.self) {
                value = text
            } else {
                value = NSNull()
            }
        }
    }

    let edits = SpheresMaterialEdits()

    init(json: String) throws {
        guard let overrides = try? JSONDecoder().decode([[String: Field]].self, from: Data(json.utf8)),
            !overrides.isEmpty
        else { throw offscreenFailure("--spheres-materials expects a nonempty JSON array of override objects.") }
        var surfaces = Set<SpheresTraceSurface.ID>()
        for (index, entry) in overrides.enumerated() {
            let fields = entry.mapValues(\.value)
            let id: SpheresTraceSurface.ID
            do {
                id = try edits.applyOverride(fields, strict: true)
            } catch {
                let surface = (fields["surface"] as? String).map { " ('\($0)')" } ?? ""
                throw offscreenFailure(
                    "--spheres-materials entry \(index + 1)\(surface): \(error.localizedDescription)")
            }
            guard surfaces.insert(id).inserted else {
                throw offscreenFailure("--spheres-materials repeats surface '\(id.rawValue)'.")
            }
        }
    }

    struct Configuration: Encodable {
        struct Surface: Encodable {
            let slot: Int
            let surface: String
            let overridden: Bool
            let mode: String
            let pigment: [Float]
            var probability: Float?
            var roughness: Float?
            var f0: [Float]?
            var effectiveAlpha: Float?

            init(slot: Int, surface: SpheresTraceSurface, edit: TraceMaterialOverride?) throws {
                self.slot = slot
                self.surface = surface.id.rawValue
                overridden = edit != nil
                let resolvedPigment = edit?.pigment ?? surface.material.pigment
                pigment = [resolvedPigment.x, resolvedPigment.y, resolvedPigment.z]
                let reflection = edit?.reflection ?? surface.material.reflection
                switch reflection {
                case .mirror(let value):
                    mode = value == 0 ? "diffuse" : "mirror"
                    probability = value
                case .ggx(let width, let rgb), .diffuseGGX(let width, let rgb):
                    if case .diffuseGGX = reflection {
                        mode = SpheresMaterialEdits.Mode.diffuseGGX.rawValue
                    } else {
                        mode = SpheresMaterialEdits.Mode.ggx.rawValue
                    }
                    roughness = width
                    f0 = [rgb.x, rgb.y, rgb.z]
                    effectiveAlpha =
                        TraceMaterialUniforms(TraceMaterial(pigment: resolvedPigment, reflection: reflection))
                        .ggx.w
                case .dielectric, .variableGloss:
                    throw offscreenFailure("Unsupported Spheres capture material at slot \(slot).")
                }
            }
        }

        let revision: UInt64
        let surfaces: [Surface]
    }

    /// Serialize the accepted snapshot only after the GPU command completed successfully.
    func resolved(by tracer: PathTracer?) throws -> Configuration {
        let snapshot = edits.snapshot()
        if let failure = tracer?.materialRejection, failure.revision == snapshot.revision {
            throw offscreenFailure("Spheres material revision \(failure.revision) rejected: \(failure.message)")
        }
        guard tracer?.materialRevision == snapshot.revision else {
            throw offscreenFailure("The completed capture did not use Spheres material revision \(snapshot.revision).")
        }
        let surfaces = try SpheresTraceSurface.authored.enumerated().map { slot, surface in
            try Configuration.Surface(slot: slot, surface: surface, edit: snapshot.overrides[slot])
        }
        return Configuration(revision: snapshot.revision, surfaces: surfaces)
    }
}
