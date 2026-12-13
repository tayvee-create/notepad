import AppKit

/// Draws faint marks for characters you can't otherwise see:
/// · for a space, → for a tab, ¶ for a line break.
/// Only the visible part of the text is drawn, so big files cost nothing extra.
final class InvisiblesLayoutManager: NSLayoutManager {
    var showsInvisibles = false {
        didSet {
            guard showsInvisibles != oldValue, let ts = textStorage else { return }
            invalidateDisplay(forCharacterRange: NSRange(location: 0, length: ts.length))
        }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard showsInvisibles, let ts = textStorage, ts.length > 0 else { return }
        let s = ts.mutableString
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let font = ts.attribute(.font, at: min(chars.location, ts.length - 1), effectiveRange: nil) as? NSFont
            ?? Settings.font
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]

        for i in chars.location..<NSMaxRange(chars) {
            let mark: String
            switch s.character(at: i) {
            case 32: mark = "·"
            case 9: mark = "→"
            case 13: mark = "¶"
            case 10 where i > 0 && s.character(at: i - 1) == 13: continue   // CRLF: one mark, on the CR
            case 10: mark = "¶"
            default: continue
            }
            let glyph = glyphIndexForCharacter(at: i)
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = line.minX + location(forGlyphAt: glyph).x + origin.x
            (mark as NSString).draw(at: NSPoint(x: x, y: line.minY + origin.y), withAttributes: attrs)
        }
    }
}
