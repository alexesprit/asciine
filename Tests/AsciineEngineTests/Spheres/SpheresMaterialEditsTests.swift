import Foundation
import Testing

@testable import AsciineEngine

struct SpheresMaterialEditsTests {
    @Test func stableIdentityAndIndependentRestoration() {
        let edits = SpheresMaterialEdits()
        let authored = edits.controls()
        #expect(authored.compactMap { $0["id"] as? String } == ["ground", "coral", "blue", "gold"])
        #expect(authored.compactMap { $0["probability"] as? Float } == [0.48, 0, 0.30, 0.37])

        let ground: [String: Any] = ["surface": "ground", "mode": "diffuse", "pigment": [0.1, 0.8, 0.4]]
        edits.update(ground)
        edits.update(ground)
        #expect(edits.revision == 1)
        edits.update([
            "surface": "gold", "mode": "ggx", "pigment": [0.8, 0.6, 0.3], "roughness": 0.25, "f0": [0.7, 0.2, 0.6],
        ])
        #expect(edits.snapshot().overrides[0]?.reflection == .mirror(0))
        #expect(edits.snapshot().overrides[3]?.reflection == .ggx(roughness: 0.25, f0: V3(0.7, 0.2, 0.6)))
        #expect(edits.snapshot().overrides[1] == nil && edits.snapshot().overrides[2] == nil)

        edits.update(["surface": "ground", "mode": "authored"])
        #expect(edits.snapshot().overrides.keys.sorted() == [3])
        #expect(edits.controls()[0]["pigment"] as? [Float] == authored[0]["pigment"] as? [Float])
        edits.update(["action": "resetAll"])
        edits.update(["action": "resetAll"])
        #expect(edits.snapshot().overrides.isEmpty && edits.revision == 4)
        #expect(edits.controls().compactMap { $0["mode"] as? String } == Array(repeating: "authored", count: 4))
    }

    @Test func invalidRequestsPreserveTheLastValidSnapshot() {
        let edits = SpheresMaterialEdits()
        edits.update(["surface": "blue", "mode": "mirror", "pigment": [0.1, 0.3, 0.6], "probability": 0.7])
        let valid = edits.snapshot()
        for payload: [String: Any] in [
            ["surface": "2", "mode": "authored"],
            ["surface": "blue", "mode": "diffuse", "pigment": [0.5, Float.nan, 0.1]],
            ["surface": "blue", "mode": "mirror", "pigment": [0.1, 0.3, 0.6], "probability": -0.01],
            ["surface": "blue", "mode": "mirror", "pigment": [0.1, 0.3, 0.6], "probability": 1 + 1e-12],
            ["surface": "blue", "mode": "ggx", "pigment": [0.1, 0.3, 0.6], "roughness": 0.25, "f0": [1, 0, 1.1]],
        ] {
            edits.update(payload)
            #expect(edits.revision == valid.revision && edits.snapshot().overrides == valid.overrides)
        }
    }

    @Test func sessionIdentityChangesOnlyWhenSceneChoiceChanges() {
        var diagnostics = DevelopmentSceneDiagnostics()
        diagnostics.selectScene(.spheres)
        let original = diagnostics.spheresMaterials
        diagnostics.selectScene(.spheres)
        #expect(diagnostics.spheresMaterials === original)
        diagnostics.selectScene(.aquarium)
        diagnostics.selectScene(.spheres)
        #expect(diagnostics.spheresMaterials !== original)
    }

    @Test func strictOverridesDistinguishAValidNoOpFromInvalidInput() throws {
        let edits = SpheresMaterialEdits()
        let diffuse: [String: Any] = ["surface": "ground", "mode": "diffuse", "pigment": [0.1, 0.8, 0.4]]
        #expect(try edits.applyOverride(diffuse, strict: true) == .ground)
        #expect(try edits.applyOverride(diffuse, strict: true) == .ground)
        var extraField = diffuse
        extraField["probability"] = 0
        #expect(throws: (any Error).self) { try edits.applyOverride(extraField, strict: true) }
        // The host sends slider fields for every mode, including hidden controls.
        edits.update(extraField)
        #expect(edits.revision == 1)
        #expect(edits.snapshot().overrides[0]?.reflection == .mirror(0))
    }

    @Test func switchesMixedAndExistingModesAtTheSameSlot() throws {
        let edits = SpheresMaterialEdits()
        let pigment = [0.1, 0.8, 0.4], f0 = [0.08, 0.37, 0.66]
        let forms: [([String: Any], TraceReflection)] = [
            (["mode": "diffuse"], .mirror(0)),
            (["mode": "mirror", "probability": 0.4], .mirror(0.4)),
            (["mode": "ggx", "roughness": 0.12, "f0": f0], .ggx(roughness: 0.12, f0: V3(0.08, 0.37, 0.66))),
            (["mode": "diffuse-ggx", "roughness": 0.0, "f0": f0], .diffuseGGX(roughness: 0, f0: V3(0.08, 0.37, 0.66))),
        ]
        for (index, (fields, reflection)) in forms.enumerated() {
            let form = fields.merging(["surface": "blue", "pigment": pigment]) { _, new in new }
            #expect(try edits.applyOverride(form, strict: true) == .blue)
            #expect(edits.revision == UInt64(index + 1))
            #expect(
                edits.snapshot().overrides == [
                    2: TraceMaterialOverride(pigment: V3(0.1, 0.8, 0.4), reflection: reflection)
                ])
            #expect(edits.controls()[2]["mode"] as? String == fields["mode"] as? String)
        }
        let valid = edits.snapshot()
        let mixed: [String: Any] = [
            "surface": "blue", "mode": "diffuse-ggx", "pigment": pigment, "roughness": 0.2, "f0": f0,
        ]
        for invalid: [String: Any] in [
            ["roughness": true], ["roughness": 1e-50], ["f0": [0, 1.1, 0]], ["pigment": [0, 0]], ["probability": 0],
        ] {
            let form = mixed.merging(invalid) { _, new in new }
            #expect(throws: (any Error).self) { try edits.applyOverride(form, strict: true) }
            #expect(edits.snapshot().revision == valid.revision && edits.snapshot().overrides == valid.overrides)
        }
        edits.update(["surface": "blue", "mode": "authored"])
        #expect(edits.snapshot().overrides.isEmpty && edits.revision == 5)
    }
}
