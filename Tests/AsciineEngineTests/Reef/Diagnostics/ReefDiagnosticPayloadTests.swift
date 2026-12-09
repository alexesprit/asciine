import Foundation
import Testing

@testable import AsciineEngine

struct ReefDiagnosticPayloadTests {
    @Test func defaultsPreserveSliderPrecisionAndRestoreProductionParameters() {
        let payload = ReefDiagnosticPayload.defaults
        let expected: [String: Double] = [
            "directional": 4, "sky": 0.18, "waterPalette": 1.8, "anemoneBody": 0.7,
            "sand": 2.4, "sandWarmth": 1.6, "keySide": 0.65, "exposure": 0.8,
            "sandRamp": 1, "waterOptics": 1,
        ]
        #expect(payload as? [String: Double] == expected)
        #expect(ReefDiagnosticPayload.decode(payload) == ReefRenderParameters())
    }
}
