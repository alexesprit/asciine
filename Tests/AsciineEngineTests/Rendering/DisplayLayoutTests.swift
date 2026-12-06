import Foundation
import Testing

@testable import AsciineEngine

struct DisplayLayoutTests {

    @Test func fractionalGridProjectionUsesBackingAndDesktopOffsets() {
        // In desktop points this screen starts left and above the primary. Its padded
        // grid begins a pixel before the horizontal edge and two before the vertical edge.
        let display = DisplayRegion(
            id: "scaled", frame: CGRect(x: -100, y: 20, width: 101, height: 82),
            pixels: CGSize(width: 202, height: 164), scale: 2, rotation: 0)
        let metrics = GridMetrics(
            cols: 51, rows: 21, cellW: 4, cellH: 8, originX: -1, originY: -2,
            targetSize: display.pixels)
        let lens = display.gridProjection(metrics: metrics, origin: CGPoint(x: -80, y: 62), focalPoints: 100)
        #expect(lens.centerAndFocal == V3(10.25, 10.25, 25))
        #expect(lens.aspect == 2)
    }
}

extension DisplayLayoutTests {
    @Test func cellScaleRoundsTheNormalPixelWidth() {
        let viewports = [CGSize(width: 100, height: 96), CGSize(width: 1920, height: 1040)]
        let widths = viewports.map { size in
            CellScale.allCases.map { GridMetrics.cellWidth(pixels: size, scale: 1, cellScale: $0) }
        }
        #expect(widths == [[4, 3, 2, 1], [9, 7, 5, 2]])
    }

    @Test(arguments: [0.75, 1, 1.5, 2]) func gridRoundsOddWidthsAndPadsTheOrigin(scale: CGFloat) {
        let size = CGSize(width: 1133, height: 863)
        let normal = GridMetrics(
            pixels: size, cellWidth: GridMetrics.cellWidth(pixels: size, scale: scale, cellScale: .normal))
        let dense = GridMetrics(
            pixels: size, cellWidth: GridMetrics.cellWidth(pixels: size, scale: scale, cellScale: .denser))
        #expect([normal.cols, normal.rows, normal.cellW, normal.cellH] == ([162, 62, 7, 14] as [Int]))
        #expect([normal.originX, normal.originY] == ([-1, -3] as [Float]))
        #expect([dense.cols, dense.rows, dense.cellW, dense.cellH] == ([284, 108, 4, 8] as [Int]))
        #expect([dense.originX, dense.originY] == ([-2, -1] as [Float]))
    }

    @Test func eitherAxisBelowSixteenIsUnsupported() {
        #expect(!SceneRenderer.supports(pixels: CGSize(width: 15, height: 900)))
        #expect(!SceneRenderer.supports(pixels: CGSize(width: 900, height: 15)))
        let size = CGSize(width: 16, height: 16)
        #expect(SceneRenderer.supports(pixels: size))
        let grid = GridMetrics(
            pixels: size, cellWidth: GridMetrics.cellWidth(pixels: size, scale: 2, cellScale: .normal))
        #expect([grid.cols, grid.rows, grid.cellW, grid.cellH] == ([4, 2, 4, 8] as [Int]))
        #expect(grid.originX == 0 && grid.originY == 0)
    }
}
