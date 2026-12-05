import AppKit
import CoreText
import QuartzCore

final class HUDOverlay {
    private static let font = CellFont.font(ofSize: 12)
    private static let margin: CGFloat = 12
    private static let padding: CGFloat = 8

    let layer = CALayer()
    private let textLayer = CATextLayer()
    private var text = ""
    private var textSize = CGSize.zero

    init() {
        layer.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        layer.masksToBounds = true
        layer.isHidden = true
        layer.addSublayer(textLayer)
    }

    static func fittingLine(_ line: String, in bounds: CGRect) -> String {
        let width = floor(bounds.width - 2 * (margin + padding))
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let text = line as NSString
        guard text.size(withAttributes: attributes).width > width else { return line }

        let ellipsis = "…"
        let ellipsisWidth = (ellipsis as NSString).size(withAttributes: attributes).width
        guard width >= ellipsisWidth else { return "" }
        let attributed = NSAttributedString(string: line, attributes: attributes)
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let end = CTTypesetterSuggestClusterBreak(typesetter, 0, width - ellipsisWidth)
        return text.substring(to: end) + ellipsis
    }

    func update(_ layout: HUDLayout<UInt32>, backingScale: CGFloat, bounds: CGRect) {
        guard layout.height > 0 else {
            layer.isHidden = true
            return
        }
        var lines = [String](repeating: "", count: layout.height)
        layout.writeLines(formatCount: String.init) { lines[$1] = $0 }
        let text = lines.joined(separator: "\n")
        textLayer.contentsScale = backingScale
        if self.text != text {
            self.text = text
            textLayer.string = NSAttributedString(
                string: text, attributes: [.font: Self.font, .foregroundColor: NSColor.white])
            textSize = textLayer.preferredFrameSize()
        }
        let margin = Self.margin
        let padding = Self.padding
        let textWidth = ceil(textSize.width)
        let textHeight = ceil(textSize.height)
        let width = min(textWidth + 2 * padding, max(0, bounds.width - 2 * margin))
        let height = min(textHeight + 2 * padding, max(0, bounds.height - 2 * margin))
        let horizontalPadding = max(0, (width - textWidth) / 2)
        let verticalPadding = max(0, (height - textHeight) / 2)
        layer.frame = CGRect(x: bounds.minX + margin, y: bounds.maxY - margin - height, width: width, height: height)
        textLayer.frame = CGRect(
            x: horizontalPadding, y: height - verticalPadding - textHeight,
            width: textWidth, height: textHeight)
        layer.isHidden = false
    }
}
