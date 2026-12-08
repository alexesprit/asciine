import Foundation

package enum GlyphStyle: String, CaseIterable {
    case classic, blocks, eighths, dots, lines

    package init(saved: Any?) {
        self = (saved as? String).flatMap(Self.init(rawValue:)) ?? .classic
    }

    var title: String { rawValue.capitalized }
    var isScalar: Bool { self != .classic }

    package static let arguments = allCases.map(\.rawValue).joined(separator: "|")
}
