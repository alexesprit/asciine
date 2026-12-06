import Foundation
import Testing

@testable import AsciineEngine

struct SpanningTests {
    private let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("layouts")

    private func metrics(_ display: DisplayRegion, cellScale: CellScale = .normal) -> GridMetrics {
        GridMetrics(
            pixels: display.pixels,
            cellWidth: GridMetrics.cellWidth(pixels: display.pixels, scale: display.scale, cellScale: cellScale))
    }

    private func requireSpan(_ condition: Bool, _ message: String, source: SourceLocation = #_sourceLocation) throws {
        try #require(condition, Comment(rawValue: message), sourceLocation: source)
    }

    @Test func allViewportProjectionsAgreeInDesktopPoints() throws {
        for name in ["single", "horizontal", "vertical", "laptop", "mixed", "portrait", "offset"] {
            let url = fixtures.appendingPathComponent("\(name).json")
            let layout = try DisplayLayout(file: url)
            let world = SpheresWorld(layout: layout)
            world.seek(to: 93)
            let center = world.centers[0]
            var reference: CGPoint?
            for display in layout.displays {
                for cellScale in [CellScale.normal, .denser] {
                    let grid = metrics(display, cellScale: cellScale)
                    let scene = world.makeView(display: display, metrics: grid)
                    let p = scene.cam.project(center)
                    let px = Double(p.x * Float(grid.cellW) + grid.originX)
                    let py = Double(p.y * Float(grid.cellH) + grid.originY)
                    let desktop = CGPoint(
                        x: display.frame.minX + px * display.frame.width / display.pixels.width,
                        y: display.frame.maxY - py * display.frame.height / display.pixels.height)
                    if let reference {
                        try requireSpan(hypot(reference.x - desktop.x, reference.y - desktop.y) < 0.001, name)
                    }
                    reference = desktop
                    try requireSpan(
                        world.tick == 93 && scene.time == Float(93) / 60 && center == world.centers[0],
                        "view changed revision")
                }
            }
        }
    }

    @Test func routeCrossesBothAxesAndSurvivesLayoutReplacement() throws {
        func region(_ id: String, _ x: Int) -> DisplayRegion {
            let rect = CGRect(x: x, y: 0, width: 320, height: 320)
            return DisplayRegion(id: id, frame: rect, pixels: rect.size, scale: 1, rotation: 0)
        }
        let left = region("left", 0), right = region("right", 320)
        let world = SpheresWorld(layout: try DisplayLayout([left, right]))
        var horizontal = false, vertical = false
        var previous = CGPoint.zero
        let grid = metrics(left)
        let view = world.makeView(display: left, metrics: grid)
        for tick in 0..<1800 {
            world.seek(to: tick)
            let p = view.cam.project(world.centers[0])
            let point = CGPoint(x: Double(p.x) * Double(grid.cellW), y: Double(p.y) * Double(grid.cellH))
            if tick > 0 {
                if previous.x < 320 && point.x >= 320 { horizontal = true }
                if previous.y > 0 && point.y <= 0 { vertical = true }
                try requireSpan(hypot(point.x - previous.x, point.y - previous.y) < 12, "trajectory discontinuity")
            }
            previous = point
        }
        try requireSpan(horizontal && vertical, "missing crossing")
        world.seek(to: 292)
        let before = world.centers
        world.updateLayout(try DisplayLayout([right]))
        world.seek(to: 292)
        try requireSpan(world.centers == before, "removing a display moved geometry")
    }

    @Test func wideDesktopSpheresRetainPhysicalDiameter() throws {
        let layout = try DisplayLayout(file: fixtures.appendingPathComponent("wide-desktop.json"))
        let world = SpheresWorld(layout: layout)
        // At each arrival the blue sphere is fully visible and clear of its neighbors.
        for (display, tick) in zip(layout.displays, [0, 840, 1260]) {
            world.seek(to: tick)
            let grid = metrics(display, cellScale: .denser)
            let scene = world.makeView(display: display, metrics: grid)
            let cpu = try #require(scene.cpuBackend).makeCPU()
            _ = cpu.render(measure: false, profile: nil)
            let owners = cpu.output.buf.oid
            var bounds = CGRect.null
            for i in owners.indices where owners[i] == 3 {
                bounds = bounds.union(CGRect(x: i % grid.cols, y: i / grid.cols, width: 1, height: 1))
            }
            let pitchX = CGFloat(grid.cellW) * display.frame.width / display.pixels.width
            let pitchY = CGFloat(grid.cellH) * display.frame.height / display.pixels.height
            let width = bounds.width * pitchX, height = bounds.height * pitchY
            let diameter: CGFloat = 211.2  // radius 1.1 at 96 points per unit
            try requireSpan(
                !bounds.isNull && abs(width - diameter) <= pitchX && abs(height - diameter) <= pitchY,
                "\(display.id) blue sphere measures \(width) × \(height) desktop points")
        }
    }
}
