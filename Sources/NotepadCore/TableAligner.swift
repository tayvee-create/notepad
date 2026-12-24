#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Lines up the columns of Markdown tables on screen only. Extra room is drawn after a character
/// (the kern attribute); no character is added or removed, so what's saved, copied and searched
/// is exactly the text as typed.
public enum TableAligner {
    private static let pipe: unichar = 124, backslash: unichar = 92

    /// Lines up every table in the text.
    public static func alignAll(_ storage: NSTextStorage, font: PlatformFont) {
        align(storage, in: NSRange(location: 0, length: storage.length), font: font)
    }

    /// After an edit: lines up just the table around it, so big files stay quick.
    public static func align(_ storage: NSTextStorage, around edited: NSRange, font: PlatformFont) {
        let s = storage.mutableString
        let start = min(edited.location, s.length)
        var region = s.lineRange(for: NSRange(location: start, length: min(edited.length, s.length - start)))
        while region.location > 0 {
            let above = s.lineRange(for: NSRange(location: region.location - 1, length: 0))
            guard hasPipe(s, above) else { break }
            region = NSUnionRange(above, region)
        }
        while NSMaxRange(region) < s.length {
            let below = s.lineRange(for: NSRange(location: NSMaxRange(region), length: 0))
            guard hasPipe(s, below) else { break }
            region = NSUnionRange(region, below)
        }
        align(storage, in: region, font: font)
    }

    /// Back to normal: the text as it is.
    public static func clear(_ storage: NSTextStorage) {
        apply([], to: storage, in: NSRange(location: 0, length: storage.length))
    }

    // MARK: Working out the room each cell needs

    private typealias Room = (range: NSRange, width: CGFloat)

    /// One line of a table. A cell runs up to the "|" that ends it.
    private struct Row {
        var cells: [NSRange] = []
        var pipes: [Int] = []
        /// Column of the first cell: 0 is whatever comes before a leading "|", 1 the first real column.
        var firstColumn = 0
        var isRule = false
    }

    private static func align(_ storage: NSTextStorage, in region: NSRange, font: PlatformFont) {
        let s = storage.mutableString
        var rooms: [Room] = []
        var measure = Measure(font: font)
        var at = region.location
        while at < NSMaxRange(region) {
            let next = s.range(of: "|", options: .literal, range: NSRange(location: at, length: NSMaxRange(region) - at))
            guard next.location != NSNotFound else { break }
            var rows: [Row] = []
            var line = s.lineRange(for: next)
            while line.length > 0, hasPipe(s, line) {
                rows.append(row(s, line))
                at = NSMaxRange(line)
                guard at < NSMaxRange(region) else { break }
                line = s.lineRange(for: NSRange(location: at, length: 0))
            }
            at = max(at, NSMaxRange(next))
            if isTable(rows) { rooms += room(for: rows, in: s, measure: &measure) }
        }
        apply(rooms, to: storage, in: region)
    }

    /// A header with a |---| line under it, or lines that all start with "|" (a table being built).
    private static func isTable(_ rows: [Row]) -> Bool {
        rows.count > 1 && (rows[1].isRule || rows.allSatisfy { $0.firstColumn == 0 && $0.pipes.count > 1 })
    }

    private static func room(for rows: [Row], in s: NSString, measure: inout Measure) -> [Room] {
        enum Side { case left, centre, right }
        var sides: [Int: Side] = [:]
        if let rule = rows.first(where: { $0.isRule }) {
            for (i, cell) in rule.cells.enumerated() {
                let t = s.substring(with: cell).trimmingCharacters(in: .whitespacesAndNewlines)
                if t.count > 1, t.hasSuffix(":") { sides[rule.firstColumn + i] = t.hasPrefix(":") ? .centre : .right }
            }
        }
        var out: [Room] = []
        var x = [CGFloat](repeating: 0, count: rows.count)      // where each row has got to
        let columns = rows.map { $0.firstColumn + $0.pipes.count }.max() ?? 0
        let pipeWidth = measure.width("|")
        for column in 0..<columns {
            var ends: [(row: Int, x: CGFloat)] = []
            for (r, row) in rows.enumerated() {
                let i = column - row.firstColumn
                guard i >= 0, i < row.pipes.count else { continue }
                ends.append((r, x[r] + measure.width(s.substring(with: row.cells[i]))))
            }
            guard let target = ends.map(\.x).max() else { continue }
            for end in ends {
                let row = rows[end.row], i = column - row.firstColumn
                let gap = target - end.x
                x[end.row] = target + pipeWidth
                guard gap > 0.01 else { continue }
                let cell = row.cells[i]
                let before = i > 0 ? NSRange(location: row.pipes[i - 1], length: 1) : nil
                // The character just before the closing "|" (the opening "|" if the cell is empty).
                guard let after = cell.length > 0
                        ? s.rangeOfComposedCharacterSequence(at: NSMaxRange(cell) - 1) : before else { continue }
                if row.isRule, cell.length > 0 {
                    // Stretch the dashes themselves, so the line under the header stays a line.
                    let dashes = (cell.location..<NSMaxRange(cell)).filter { s.character(at: $0) == 45 }
                    if !dashes.isEmpty {
                        for d in dashes { out.append((NSRange(location: d, length: 1), gap / CGFloat(dashes.count))) }
                        continue
                    }
                }
                switch (sides[column] ?? .left, before) {
                case (.right, let before?): out.append((before, gap))
                case (.centre, let before?) where before != after:
                    out.append((before, gap / 2))
                    out.append((after, gap / 2))
                default: out.append((after, gap))
                }
            }
        }
        return out
    }

    private static func row(_ s: NSString, _ line: NSRange) -> Row {
        var row = Row()
        var start = line.location, onlySpace = true, i = line.location
        var rule = true, dashes = false
        while i < NSMaxRange(line) {
            let c = s.character(at: i)
            switch c {
            case backslash:
                rule = false; onlySpace = false
                i += 1                                          // \| is text, not the edge of a cell
            case pipe:
                if row.pipes.isEmpty, !onlySpace { row.firstColumn = 1 }
                row.cells.append(NSRange(location: start, length: i - start))
                row.pipes.append(i)
                start = i + 1
            case 32, 9, 10, 13: break
            case 45: dashes = true; onlySpace = false
            case 58: onlySpace = false
            default: rule = false; onlySpace = false
            }
            i += 1
        }
        if start < NSMaxRange(line) { row.cells.append(NSRange(location: start, length: NSMaxRange(line) - start)) }
        row.isRule = rule && dashes
        return row
    }

    /// Whether the line has a "|" that isn't written \|.
    private static func hasPipe(_ s: NSString, _ line: NSRange) -> Bool {
        var i = line.location
        while i < NSMaxRange(line) {
            let c = s.character(at: i)
            if c == pipe { return true }
            i += c == backslash ? 2 : 1
        }
        return false
    }

    /// Widths of cell text in the note's font. Plain letters in a fixed-width font are just counted.
    private struct Measure {
        let font: PlatformFont
        private let advance: CGFloat?
        private var known: [String: CGFloat] = [:]

        init(font: PlatformFont) {
            self.font = font
            let widths = ["i", "W", " ", "|"].map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            advance = widths.allSatisfy { abs($0 - widths[0]) < 0.001 } ? widths[0] : nil
        }

        mutating func width(_ text: String) -> CGFloat {
            if text.isEmpty { return 0 }
            if let advance, text.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) { return CGFloat(text.utf8.count) * advance }
            if let w = known[text] { return w }
            let w = (text as NSString).size(withAttributes: [.font: font]).width
            known[text] = w
            return w
        }
    }

    // MARK: Showing it

    /// Only attributes change, so this is never an edit: nothing to save and nothing to undo.
    private static func apply(_ rooms: [Room], to storage: NSTextStorage, in region: NSRange) {
        // Total room after each character: an opening "|" can hold some for the cells on both sides.
        var wanted: [NSRange: CGFloat] = [:]
        for room in rooms { wanted[room.range, default: 0] += room.width }
        var stale: [NSRange] = []
        storage.enumerateAttribute(.kern, in: region) { value, range, _ in
            guard let value = value as? CGFloat else { return }
            if let w = wanted[range], abs(w - value) < 0.01 { wanted[range] = nil } else { stale.append(range) }
        }
        // Only what's different is touched, so the rest of the table isn't laid out again.
        guard !stale.isEmpty || !wanted.isEmpty else { return }
        storage.beginEditing()
        for range in stale { storage.removeAttribute(.kern, range: range) }
        for (range, width) in wanted { storage.addAttribute(.kern, value: width, range: range) }
        storage.endEditing()
    }
}
