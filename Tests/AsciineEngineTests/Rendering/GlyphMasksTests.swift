import Testing

@testable import AsciineEngine

struct GlyphMasksTests {
    @Test func savedStyleRecognizesCurrentStylesAndDefaultsToClassic() {
        #expect(GlyphStyle(saved: nil) == .classic)
        #expect(GlyphStyle(saved: "future") == .classic)
        #expect(GlyphStyle(saved: "braille") == .classic)
        for style in GlyphStyle.allCases {
            #expect(GlyphStyle(saved: style.rawValue) == style)
        }
    }

    @Test func scalarCandidatesMeasureMonotonicallyAtSeveralCellSizes() {
        for style in GlyphStyle.allCases where style.isScalar {
            for width in [1, 3, 5, 12] {
                let ramp = GlyphMasks.ramp(style, width: width, height: width * 2)
                let coverage = ramp.map(GlyphMasks.ink)
                #expect(coverage.first == 0)
                #expect(coverage.last! > 0)
                #expect(coverage == coverage.sorted())
                #expect(GlyphMasks.nearest(to: 0, sourceMax: 100, candidates: coverage) == 0)
                #expect(coverage[GlyphMasks.nearest(to: 100, sourceMax: 100, candidates: coverage)] == coverage.last)
            }
        }
        #expect(GlyphMasks.nearest(to: 50, sourceMax: 100, candidates: [0, 40, 60, 100]) == 1)
        #expect(
            GlyphMasks.ramp(.eighths, width: 4, height: 8)[1] == [UInt8](repeating: 0, count: 28) + [
                255, 255, 255, 255,
            ])
    }

}
