import AsciineRenderToolSupport
import Foundation

@testable import AsciineEngine

struct SpheresCaptureLighting {
    private struct Field: Decodable {
        let value: Any

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let flag = try? field.decode(Bool.self) {
                value = flag
            } else if let number = try? field.decode(Double.self) {
                value = number
            } else if let channels = try? field.decode([Double].self) {
                value = channels
            } else {
                value = NSNull()
            }
        }
    }

    let edits = SpheresLightingEdits()

    init(json: String) throws {
        guard let sources = try? JSONDecoder().decode([String: [String: Field]].self, from: Data(json.utf8))
        else { throw offscreenFailure("--spheres-lighting expects a JSON object with light source overrides.") }
        do {
            try edits.apply(sources.mapValues { $0.mapValues(\.value) })
        } catch {
            throw offscreenFailure("--spheres-lighting: \(error.localizedDescription)")
        }
    }

    struct Configuration: Encodable {
        struct Directional: Encodable {
            let direction: [Float]
            let linearRGB: [Float]

            init(_ direction: V3, _ radiance: V3) {
                self.direction = [direction.x, direction.y, direction.z]
                linearRGB = [radiance.x, radiance.y, radiance.z]
            }
        }

        struct Environment: Encodable {
            let skyLowLinearRGB: [Float]
            let skyHighLinearRGB: [Float]

            init(_ low: V3, _ high: V3) {
                skyLowLinearRGB = [low.x, low.y, low.z]
                skyHighLinearRGB = [high.x, high.y, high.z]
            }
        }

        let primary: Directional
        let secondary: Directional
        let environment: Environment

        init(_ lighting: TraceLighting) {
            primary = Directional(lighting.direction, lighting.directional)
            secondary = Directional(lighting.secondaryDirection, lighting.secondaryDirectional)
            environment = Environment(lighting.skyLow, lighting.skyHigh)
        }
    }

    /// Offscreen authoring state is fixed before tracer construction and the caller
    /// waits for the command to complete before recording its effective values.
    func resolved(by tracer: PathTracer?) throws -> Configuration {
        guard tracer != nil else {
            throw offscreenFailure("The Spheres lighting capture did not complete path tracing.")
        }
        return Configuration(edits.lighting)
    }
}
