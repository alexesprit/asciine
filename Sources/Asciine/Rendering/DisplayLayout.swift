import Foundation

/// Desktop points, x right and y up. Frame and backing size are already oriented.
struct DisplayRegion: Codable, Equatable {
    let id: String
    let frame: CGRect
    let pixels: CGSize
    let scale: CGFloat
    let rotation: Int
    var millimeters: CGSize?
    var refreshHz: Double?
}

struct DisplayLayout: Equatable {
    let displays: [DisplayRegion]
    let bounds: CGRect

    init(_ displays: [DisplayRegion]) throws {
        let bounds = displays.reduce(CGRect.null) { $0.union($1.frame) }
        guard !displays.isEmpty, Set(displays.map(\.id)).count == displays.count,
            displays.allSatisfy({ display in
                !display.id.isEmpty && display.frame.size.width > 0 && display.frame.size.height > 0
                    && display.pixels.width >= 16 && display.pixels.height >= 16
                    && display.pixels.width.rounded() == display.pixels.width
                    && display.pixels.height.rounded() == display.pixels.height
                    && display.scale > 0 && [0, 90, 180, 270].contains(display.rotation)
            }), bounds.width.isFinite, bounds.height.isFinite
        else { throw CocoaError(.validationMissingMandatoryProperty) }
        self.displays = displays
        self.bounds = bounds
    }

    init(file: URL) throws {
        try self.init(JSONDecoder().decode([DisplayRegion].self, from: Data(contentsOf: file)))
        // A virtual framebuffer must fit Metal's 2D texture limit and the host's IOSurfaces.
        guard
            displays.allSatisfy({
                $0.pixels.width <= 16384 && $0.pixels.height <= 16384
                    && $0.pixels.width * $0.pixels.height <= 32_000_000
            })
        else { throw CocoaError(.fileReadTooLarge) }

    }
}
