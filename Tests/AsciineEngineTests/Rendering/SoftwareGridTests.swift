import Testing

@testable import AsciineEngine

struct SoftwareGridTests {
    @Test(arguments: [false, true]) func triangleInterpolatesAtCellCentersAndKeepsNearestDepth(reversed: Bool) {
        let grid = CellBuffer(cols: 4, rows: 4)
        let a = Vtx(s: V3(0, 0, 1), lum: 0, p: V3(1, 0, 0))
        let b = Vtx(s: V3(4, 0, 5), lum: 1, p: V3(0, 1, 0))
        let c = Vtx(s: V3(0, 4, 9), lum: 0.5, p: V3(0, 0, 1))
        grid.plot(V3(1.5, 1.5, 8), 90, .zero, mat: 7, oid: 20)
        grid.tri(a, reversed ? c : b, reversed ? b : c, mat: 3, oid: 141)
        grid.plot(V3(1.5, 1.5, 5.5), 90, .zero, mat: 7, oid: 20)
        #expect(grid.depth[5] == 5.5)
        #expect(grid.mat[5] == 3)
        #expect(grid.oid[5] == 141)
        #expect(grid.lum[5] == 0.5625)
        #expect(grid.par[5] == V3(0.25, 0.375, 0.375))
        #expect(grid.oid[15] == 0)
        grid.clear()
        grid.tri(a, a, c, mat: 3, oid: 141)
        #expect(grid.oid.allSatisfy { $0 == 0 })
    }

    @Test func clippedStrokeInterpolatesDepthAndKeepsExplicitGlyph() {
        let grid = CellBuffer(cols: 4, rows: 2)
        grid.stroke(V3(-1, 0, 1), V3(3, 0, 5), V3(1, 0, 0), mat: 4, oid: 260, glyph: 42)
        #expect(Array(grid.depth[0..<4]) == [2, 3, 4, 5])
        #expect(Array(grid.oid[0..<4]) == [260, 260, 260, 260])
        #expect(grid.glyph == [42, 42, 42, 42, 0, 0, 0, 0])
    }

    @Test func packingClampsColorAndUnsupportedGlyphs() {
        let grid = CPUGrid(cols: 3, rows: 1)
        grid.buf.color[0] = V3(-0.2, 0.5, 1.5)
        grid.buf.glyph = [65, 32, 127]
        _ = grid.pack(compactGlow: true, measure: false, profile: nil)
        #expect(grid.cells == [0, 127, 255, 33, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(grid.text() == "A  \n")
    }

    @Test func scalarPackingPreservesOnlyTheWinningExplicitGlyph() {
        let grid = CPUGrid(cols: 3, rows: 1)
        let tint = V3(0.5, 0.25, 1)
        grid.buf.stroke(V3(0, 0, 2), V3(2, 0, 2), tint, mat: 1, oid: 1, glyph: ch("|") | explicitGlyphBit)
        grid.buf.plot(V3(0, 0, 3), ch("/"), .zero, mat: 1, oid: 2)
        grid.buf.plot(V3(1, 0, 1), ch("/"), tint, mat: 1, oid: 2)
        _ = grid.pack(compactGlow: true, measure: false, profile: nil)
        let cells = grid.cells, glow = grid.glow
        _ = grid.pack(compactGlow: true, measure: false, profile: nil, preserveExplicitGlyphs: true)
        var expected = cells
        expected[3] |= explicitGlyphBit
        expected[11] |= explicitGlyphBit
        #expect(grid.cells == expected)
        #expect(grid.glow == glow)
        #expect(grid.text() == "|/|\n")
    }

    @Test func compactGlowExtendsTwoColumnsAndReplicatesEdges() {
        let grid = CPUGrid(cols: 5, rows: 1)
        grid.buf.color[0] = V3(1, 0, 0)
        grid.buf.glyph[0] = 65
        _ = grid.pack(compactGlow: true, measure: false, profile: nil)
        #expect(grid.glow == [153, 0, 0, 255, 102, 0, 0, 255, 51, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255])
    }

    @Test func seededRandomnessReplaysAtSeedBoundaries() {
        for seed in [UInt64.zero, 7, .max] {
            var first = RNG(seed), second = RNG(seed)
            let values = (0..<32).map { _ in first.next() }
            #expect(values == (0..<32).map { _ in second.next() })
            #expect(Set(values).count == 32)
        }
    }
}
