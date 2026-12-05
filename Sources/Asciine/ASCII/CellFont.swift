import AppKit
import CoreText

enum CellFont {
    private static let advancePerPoint: CGFloat = {
        let probe = font(ofSize: 100) as CTFont
        var zero: UniChar = 48
        var glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(probe, &zero, &glyph, 1) else { return 0.6 }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(probe, .horizontal, &glyph, &advance, 1)
        return advance.width > 1 ? advance.width / 100 : 0.6
    }()

    static func size(forAdvance advance: CGFloat) -> CGFloat {
        advance / advancePerPoint
    }

    static func font(ofSize size: CGFloat) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .medium)
    }
}
