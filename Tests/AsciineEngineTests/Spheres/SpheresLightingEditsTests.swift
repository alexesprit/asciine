import Testing
import simd

@testable import AsciineEngine

struct SpheresLightingEditsTests {
    @Test(arguments: [
        (0.0, 0.0, V3(0, 0, 1)), (90.0, 0.0, V3(1, 0, 0)),
        (180.0, 0.0, V3(0, 0, -1)), (270.0, 0.0, V3(-1, 0, 0)),
        (360.0, 0.0, V3(0, 0, 1)), (123.0, 90.0, V3(0, 1, 0)),
        (321.0, -90.0, V3(0, -1, 0)), (45.0, -45.0, V3(0.5, -0.70710678, 0.5)),
    ])
    func directionsMatchWorldAxes(azimuth: Double, elevation: Double, expected: V3) throws {
        let edits = SpheresLightingEdits()
        try edits.apply(["primary": ["azimuth": azimuth, "elevation": elevation]])
        let direction = edits.lighting.direction
        #expect(simd_distance(direction, expected) < 2e-7)
        #expect(abs(simd_length(direction) - 1) < 2e-7)
    }

    @Test func retainsExactAuthoredValuesUntilTheCorrespondingFieldChanges() throws {
        let edits = SpheresLightingEdits()
        let authored = TraceLighting(direction: SpheresScene.light)
        #expect(edits.lighting == authored)
        try edits.apply(["primary": ["intensity": 2]])
        #expect(edits.lighting.direction == authored.direction)
        #expect(edits.lighting.directional == V3(repeating: 1.64))
        #expect(edits.lighting.secondaryDirectional == .zero)
        #expect(edits.lighting.skyLow == authored.skyLow)
        let primary = try #require(edits.controls["primary"] as? [String: Any])
        let azimuth = try #require(primary["azimuth"] as? Float)
        #expect(abs(azimuth - 309.2894) < 0.001)
        try edits.apply(["primary": ["azimuth": 130, "elevation": -30]])
        try edits.apply(["action": "reset"])
        #expect(edits.lighting == authored)
        let revision = edits.revision
        try edits.apply(["action": "reset"])
        #expect(edits.revision == revision)
    }

    @Test func decodesSRGBAndPreservesSettingsAcrossIndependentToggles() throws {
        let edits = SpheresLightingEdits()
        try edits.apply([
            "primary": ["color": [0.5, 0.03, 1.0], "intensity": 3.0],
            "secondary": ["enabled": true, "color": [0.0, 1.0, 0.0], "azimuth": 90, "elevation": 0, "intensity": 2],
            "environment": ["skyLow": [0, 0, 1], "skyHigh": [1, 0, 0], "intensity": 4],
        ])
        let configured = edits.lighting
        #expect(simd_distance(configured.directional, V3(0.6421234, 0.006965944, 3)) < 1e-6)
        #expect(configured.secondaryDirectional == V3(0, 2, 0))
        #expect(simd_distance(configured.secondaryDirection, V3(1, 0, 0)) < 1e-7)
        #expect(configured.skyLow == V3(0, 0, 4) && configured.skyHigh == V3(4, 0, 0))
        for (source, field) in [
            ("primary", \TraceLighting.directional), ("secondary", \TraceLighting.secondaryDirectional),
            ("environment", \TraceLighting.skyLow),
        ] {
            try edits.apply([source: ["enabled": false]])
            var expected = configured
            expected[keyPath: field] = .zero
            if source == "secondary" { expected.secondaryDirection = V3(0, 1, 0) }
            if source == "environment" { expected.skyHigh = .zero }
            #expect(edits.lighting == expected)
            try edits.apply([source: ["enabled": true]])
            #expect(edits.lighting == configured)
        }
        try edits.apply(["environment": ["intensity": 0], "primary": ["intensity": 0]])
        #expect(edits.lighting.skyLow == .zero && edits.lighting.skyHigh == .zero)
        #expect(edits.lighting.directional == .zero && edits.lighting.secondaryDirectional == V3(0, 2, 0))
    }

    @Test func rejectsInvalidEditsAtomically() {
        let edits = SpheresLightingEdits()
        let invalid: [[String: Any]] = [
            [:], ["extra": ["enabled": true]], ["environment": [:]], ["primary": false],
            ["primary": ["enabled": 1]], ["primary": ["intensity": true]],
            ["primary": ["color": [true, 0, 1]]], ["primary": ["color": [-1, 0, 1]]],
            ["primary": ["color": [0, 1]]], ["primary": ["intensity": "2"]],
            ["primary": ["intensity": -0.1]], ["primary": ["intensity": 17]],
            ["primary": ["azimuth": -1]], ["primary": ["azimuth": 360.1]],
            ["secondary": ["elevation": -91]], ["secondary": ["elevation": 91]],
            ["primary": ["azimuth": Double.nan]], ["environment": ["intensity": Double.infinity]],
            ["environment": ["skyHigh": [0.0, Double.nan, 1.0]]],
            ["primary": ["intensity": 2], "secondary": ["color": [0, 9, 0]]],
        ]
        for fields in invalid {
            #expect(throws: (any Error).self) { try edits.apply(fields) }
            #expect(edits.revision == 0 && edits.lighting == SpheresScene.authoredTraceLighting)
        }
    }
}
