import Foundation

/// The Format menu's Markdown commands, by menu item tag.
public enum MarkdownFormat: Int, CaseIterable {
    case bold = 1, italic, strike, code, link, heading1, heading2, heading3, body, bullets, numbers, tasks, tick, quote

    /// For Undo ("Undo Bold") and the toolbar's tooltips.
    public var title: String {
        switch self {
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .strike: return "Strikethrough"
        case .code: return "Code"
        case .link: return "Link"
        case .heading1: return "Heading 1"
        case .heading2: return "Heading 2"
        case .heading3: return "Heading 3"
        case .body: return "Body Text"
        case .bullets: return "Bulleted List"
        case .numbers: return "Numbered List"
        case .tasks: return "Checklist"
        case .tick: return "Tick or Untick"
        case .quote: return "Quote"
        }
    }
}

/// Format menu commands: they type the Markdown for you, as one undo step each.
public enum MarkdownCommands {
    /// What a selection becomes when it's wrapped (or unwrapped) with a marker like ** or *.
    /// Returns the replacement range, its new text and what to select afterwards.
    public static func toggleWrap(_ marker: String, in s: NSString, selection sel: NSRange)
        -> (range: NSRange, text: String, select: NSRange) {
        let m = (marker as NSString).length
        let selected = s.substring(with: sel)
        // Already wrapped inside the selection: **text** → text
        if sel.length >= 2 * m, selected.hasPrefix(marker), selected.hasSuffix(marker) {
            let inner = (selected as NSString).substring(with: NSRange(location: m, length: sel.length - 2 * m))
            return (sel, inner, NSRange(location: sel.location, length: (inner as NSString).length))
        }
        // Wrapped just outside the selection: **[text]** → text
        if sel.location >= m, NSMaxRange(sel) + m <= s.length,
           s.substring(with: NSRange(location: sel.location - m, length: m)) == marker,
           s.substring(with: NSRange(location: NSMaxRange(sel), length: m)) == marker,
           !(marker == "*" && sel.location >= 2 && s.substring(with: NSRange(location: sel.location - 2, length: 2)) == "**"
             && !(sel.location >= 3 && s.substring(with: NSRange(location: sel.location - 3, length: 3)) == "***")) {
            let outer = NSRange(location: sel.location - m, length: sel.length + 2 * m)
            return (outer, selected, NSRange(location: outer.location, length: sel.length))
        }
        // Wrap it. Spaces at the ends stay outside, as Markdown needs.
        let core = selected.trimmingCharacters(in: .whitespaces)
        let lead = selected.prefix { $0 == " " || $0 == "\t" }
        let trail = String(selected.reversed().prefix { $0 == " " || $0 == "\t" })
        let text = core.isEmpty ? marker + marker : lead + marker + core + marker + trail
        let innerStart = sel.location + (lead as Substring).utf16.count + m
        return (sel, text, NSRange(location: innerStart, length: (core as NSString).length))
    }

    /// A Markdown link around the selection, with the address selected ready to type over.
    public static func link(in s: NSString, selection sel: NSRange) -> (range: NSRange, text: String, select: NSRange) {
        let label = sel.length > 0 ? s.substring(with: sel) : "link"
        let address = "https://"
        let text = "[\(label)](\(address))"
        let start = sel.location + (label as NSString).length + 3
        return (sel, text, NSRange(location: start, length: (address as NSString).length))
    }

    public enum LineKind { case heading(Int), bullet, numbered, quote, task }

    private static let headingPrefix = try! NSRegularExpression(pattern: "^ {0,3}#{1,6}[ \\t]+")
    private static let listPrefix = try! NSRegularExpression(pattern: "^([ \\t]*)([-*+]|\\d{1,9}[.)])[ \\t]+(\\[[ xX]\\][ \\t]+)?")
    private static let quotePrefix = try! NSRegularExpression(pattern: "^ {0,3}> ?")

    /// Sets (or, if every line already has it, takes off) a heading, list or quote on each
    /// selected line. Blank lines are left alone.
    public static func setLines(_ kind: LineKind, in s: NSString, selection sel: NSRange)
        -> (range: NSRange, text: String, select: NSRange) {
        let block = s.paragraphRange(for: sel)
        var lines: [(content: String, end: String)] = []
        var loc = block.location
        while loc < NSMaxRange(block) {
            let r = s.lineRange(for: NSRange(location: loc, length: 0))
            var contentsEnd = 0
            s.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: r)
            lines.append((s.substring(with: NSRange(location: r.location, length: contentsEnd - r.location)),
                          s.substring(with: NSRange(location: contentsEnd, length: NSMaxRange(r) - contentsEnd))))
            loc = NSMaxRange(r)
        }
        if lines.isEmpty { lines = [("", "")] }     // caret at the very end, on an empty last line

        func strip(_ line: String, _ re: NSRegularExpression) -> String {
            let ns = line as NSString
            guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return line }
            return ns.substring(from: m.range.length)
        }
        func has(_ line: String, _ re: NSRegularExpression) -> Bool {
            re.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
        }
        let used = lines.filter { !$0.content.trimmingCharacters(in: .whitespaces).isEmpty }
        let already: Bool
        switch kind {
        case .heading(let n):
            already = n > 0 && !used.isEmpty && used.allSatisfy {
                $0.content.trimmingCharacters(in: .whitespaces).hasPrefix(String(repeating: "#", count: n) + " ")
            }
        case .bullet: already = !used.isEmpty && used.allSatisfy { has($0.content, bulletOnly) }
        case .numbered: already = !used.isEmpty && used.allSatisfy { has($0.content, numberOnly) }
        case .task: already = !used.isEmpty && used.allSatisfy { has($0.content, taskOnly) }
        case .quote: already = !used.isEmpty && used.allSatisfy { has($0.content, quotePrefix) }
        }

        var number = 0
        var out = ""
        for line in lines {
            var c = line.content
            if !c.trimmingCharacters(in: .whitespaces).isEmpty {
                switch kind {
                case .heading(let n):
                    c = strip(c, headingPrefix)
                    if n > 0 && !already { c = String(repeating: "#", count: n) + " " + c }
                case .bullet, .numbered, .task:
                    let indent = String(c.prefix { $0 == " " || $0 == "\t" })
                    c = strip(c, listPrefix)
                    if c.hasPrefix(" ") || c.hasPrefix("\t") { c = c.trimmingCharacters(in: .whitespaces) }
                    if !already {
                        number += 1
                        switch kind {
                        case .bullet: c = indent + "- " + c
                        case .numbered: c = indent + "\(number). " + c
                        default: c = indent + "- [ ] " + c
                        }
                    } else {
                        c = indent + c
                    }
                case .quote:
                    c = already ? strip(c, quotePrefix) : "> " + c
                }
            } else if lines.count == 1 {
                // A single empty line: start the heading, list or quote here.
                switch kind {
                case .heading(let n): c = n > 0 ? String(repeating: "#", count: n) + " " : ""
                case .bullet: c = "- "
                case .numbered: c = "1. "
                case .task: c = "- [ ] "
                case .quote: c = "> "
                }
            }
            out += c + line.end
        }
        // Keep the caret at the end of the text it was in when a single line changes; select all of a block.
        let select: NSRange
        if lines.count == 1 {
            let newContent = (out as NSString).length - (lines[0].end as NSString).length
            select = NSRange(location: block.location + newContent, length: 0)
        } else {
            let trailing = (lines.last!.end as NSString).length
            select = NSRange(location: block.location, length: (out as NSString).length - trailing)
        }
        return (block, out, select)
    }

    private static let bulletOnly = try! NSRegularExpression(pattern: "^[ \\t]*[-*+][ \\t]+(?!\\[[ xX]\\])")
    private static let numberOnly = try! NSRegularExpression(pattern: "^[ \\t]*\\d{1,9}[.)][ \\t]+")
    private static let taskOnly = try! NSRegularExpression(pattern: "^[ \\t]*[-*+][ \\t]+\\[[ xX]\\][ \\t]+")

    /// Ticks the task (- [ ]) on each selected line, or unticks them if they're all ticked.
    public static func toggleTasks(in s: NSString, selection sel: NSRange) -> (range: NSRange, text: String, select: NSRange)? {
        let block = s.paragraphRange(for: sel)
        let text = s.substring(with: block)
        let re = try! NSRegularExpression(pattern: "^([ \\t]*[-*+][ \\t]+\\[)([ xX])(\\])", options: .anchorsMatchLines)
        let ns = NSMutableString(string: text)
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        let allDone = matches.allSatisfy { (text as NSString).substring(with: $0.range(at: 2)) != " " }
        for m in matches.reversed() { ns.replaceCharacters(in: m.range(at: 2), with: allDone ? " " : "x") }
        return (block, ns as String, sel)
    }

    /// What a command does to the selection, or nil if there's nothing for it to do.
    public static func change(for kind: MarkdownFormat, in s: NSString, selection sel: NSRange)
        -> (range: NSRange, text: String, select: NSRange)? {
        switch kind {
        case .bold: return MarkdownCommands.toggleWrap("**", in: s, selection: sel)
        case .italic: return MarkdownCommands.toggleWrap("*", in: s, selection: sel)
        case .strike: return MarkdownCommands.toggleWrap("~~", in: s, selection: sel)
        case .code: return MarkdownCommands.toggleWrap("`", in: s, selection: sel)
        case .link: return MarkdownCommands.link(in: s, selection: sel)
        case .heading1: return MarkdownCommands.setLines(.heading(1), in: s, selection: sel)
        case .heading2: return MarkdownCommands.setLines(.heading(2), in: s, selection: sel)
        case .heading3: return MarkdownCommands.setLines(.heading(3), in: s, selection: sel)
        case .body: return MarkdownCommands.setLines(.heading(0), in: s, selection: sel)
        case .bullets: return MarkdownCommands.setLines(.bullet, in: s, selection: sel)
        case .numbers: return MarkdownCommands.setLines(.numbered, in: s, selection: sel)
        case .tasks: return MarkdownCommands.setLines(.task, in: s, selection: sel)
        case .tick: return MarkdownCommands.toggleTasks(in: s, selection: sel)
        case .quote: return MarkdownCommands.setLines(.quote, in: s, selection: sel)
        }
    }

    /// The page behind Copy as Rich Text: the Markdown as HTML, styled for Mail, Pages, Word…
    public static func richTextHTML(_ markdown: String, baseURL: URL?) -> String {
        let body = MarkdownHTML.render(markdown, baseURL: baseURL)
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><style>
        body { font-family: -apple-system, "Helvetica Neue", Helvetica, Arial, sans-serif; font-size: 14px; line-height: 1.4; }
        code, pre { font-family: Menlo, Consolas, monospace; font-size: 13px; }
        pre { background: #f4f4f4; padding: 8px; }
        blockquote { color: #555; border-left: 3px solid #ccc; margin-left: 0; padding-left: 12px; }
        table { border-collapse: collapse; } th, td { border: 1px solid #ccc; padding: 4px 8px; }
        </style></head><body>\(body)</body></html>
        """
    }
}
