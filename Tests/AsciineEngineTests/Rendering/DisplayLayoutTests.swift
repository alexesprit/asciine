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
