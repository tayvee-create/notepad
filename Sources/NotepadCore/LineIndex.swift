import Foundation

/// Where each line begins, kept up to date edit by edit so big files stay quick.
/// Owned by the document (it feeds the status bar's Ln/Col too); the line numbers only read it.
public final class LineIndex {
    /// UTF-16 offset where each line begins; always starts with 0.
    public private(set) var starts: [Int] = [0]

    public init() {}

    public var count: Int { starts.count }

    /// Full scan, for a new or reloaded text.
    public func rebuild(_ s: NSString) {
        starts = [0] + Self.breaks(in: s, from: 0, through: s.length - 1)
    }

    /// After an edit: `range` is the edited range in the new text, `delta` the change in length.
    public func edit(_ s: NSString, range: NSRange, changeInLength delta: Int) {
        // Whether a character ends a line depends only on it and the next one,
        // so rescan from just before the edit to just after it.
        let lo = max(0, range.location - 1)
        let newEnd = NSMaxRange(range)              // first unchanged character, new text
        let oldEnd = newEnd - delta                 // the same character in the old text
        let fresh = Self.breaks(in: s, from: lo, through: newEnd)
        // Old starts in (lo, oldEnd + 1] are replaced; later ones shift by delta.
        let first = index(for: lo) + 1
        var last = first
        while last < starts.count && starts[last] <= oldEnd + 1 { last += 1 }
        starts.replaceSubrange(first..<last, with: fresh)
        if delta != 0 {
            for k in (first + fresh.count)..<starts.count { starts[k] += delta }
        }
    }

    /// Index (0-based line) of the line containing offset `loc`.
    public func index(for loc: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= loc { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Line starts produced by the characters in from...through: a line starts after a \n,
    /// or after a \r that isn't followed by \n (so \r\n counts once).
    private static func breaks(in s: NSString, from: Int, through: Int) -> [Int] {
        let len = s.length
        var out: [Int] = []
        var i = from
        while i <= through && i < len {
            let c = s.character(at: i)
            if c == 10 || (c == 13 && !(i + 1 < len && s.character(at: i + 1) == 10)) { out.append(i + 1) }
            i += 1
        }
        return out
    }
}
