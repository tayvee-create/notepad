import AppKit
import WebKit

/// Markdown to HTML, using Apple's own Markdown parser (GitHub-flavoured: tables, strikethrough,
/// fenced code). The parser gives styled runs of text, each tagged with the blocks it sits in;
/// this walks the runs, opening and closing HTML blocks as that nesting changes.
enum MarkdownHTML {
    static func render(_ markdown: String, baseURL: URL?) -> String {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard let doc = try? AttributedString(markdown: markdown, options: options, baseURL: baseURL) else {
            return "<pre>" + escape(markdown) + "</pre>"
        }
        var html = ""
        var open: [PresentationIntent.IntentType] = []     // outermost first

        for run in doc.runs {
            let path = Array((run.presentationIntent?.components ?? []).reversed())   // outermost first
            var shared = 0
            while shared < open.count, shared < path.count, open[shared].identity == path[shared].identity { shared += 1 }
            for block in open[shared...].reversed() { html += closeTag(block.kind) }
            for (depth, block) in path.enumerated().dropFirst(shared) {
                html += openTag(block.kind, parents: path[..<depth])
            }
            open = path

            let text = String(doc[run.range].characters)
            if path.contains(where: { if case .thematicBreak = $0.kind { return true }; return false }) { continue }
            if path.contains(where: { if case .codeBlock = $0.kind { return true }; return false }) {
                html += escape(text)
                continue
            }
            html += inline(text, run: run, baseURL: baseURL)
        }
        for block in open.reversed() { html += closeTag(block.kind) }
        return html
    }

    private static func inline(_ text: String, run: AttributedString.Runs.Run, baseURL: URL?) -> String {
        let style = run.inlinePresentationIntent ?? []
        if style.contains(.softBreak) { return "\n" }
        if style.contains(.lineBreak) { return "<br>" }
        if style.contains(.inlineHTML) || style.contains(.blockHTML) { return text }   // the file's own HTML

        if let image = run.imageURL {
            return "<img src=\"\(attr(imageSource(image, baseURL: baseURL)))\" alt=\"\(attr(text))\">"
        }
        var out = escape(text)
        if style.contains(.code) { out = "<code>\(out)</code>" }
        if style.contains(.stronglyEmphasized) { out = "<strong>\(out)</strong>" }
        if style.contains(.emphasized) { out = "<em>\(out)</em>" }
        if style.contains(.strikethrough) { out = "<del>\(out)</del>" }
        if let link = run.link { out = "<a href=\"\(attr(link.absoluteString))\">\(out)</a>" }
        return out
    }

    /// Local pictures are put inline (the preview page can't read files from disk itself).
    private static func imageSource(_ url: URL, baseURL: URL?) -> String {
        let file = url.isFileURL ? url : (url.scheme == nil ? baseURL.map { URL(fileURLWithPath: url.relativePath, relativeTo: $0) } : nil)
        guard let file, let data = try? Data(contentsOf: file), data.count < 20_000_000 else { return url.absoluteString }
        let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                     "svg": "image/svg+xml", "webp": "image/webp", "heic": "image/heic"]
        let type = types[file.pathExtension.lowercased()] ?? "application/octet-stream"
        return "data:\(type);base64," + data.base64EncodedString()
    }

    private static func openTag(_ kind: PresentationIntent.Kind, parents: ArraySlice<PresentationIntent.IntentType>) -> String {
        switch kind {
        case .paragraph: return "<p>"
        case .header(let level): return "<h\(level)>"
        case .orderedList: return "<ol>"
        case .unorderedList: return "<ul>"
        case .listItem: return "<li>"
        case .codeBlock: return "<pre><code>"
        case .blockQuote: return "<blockquote>"
        case .thematicBreak: return "<hr>"
        case .table: return "<table>"
        case .tableHeaderRow: return "<thead><tr>"
        case .tableRow: return "<tr>"
        case .tableCell(let column):
            let inHeader = parents.contains { if case .tableHeaderRow = $0.kind { return true }; return false }
            var align = ""
            for parent in parents {
                if case .table(let columns) = parent.kind, column < columns.count {
                    switch columns[column].alignment {
                    case .center: align = " style=\"text-align:center\""
                    case .right: align = " style=\"text-align:right\""
                    default: break
                    }
                }
            }
            return inHeader ? "<th\(align)>" : "<td\(align)>"
        @unknown default: return "<div>"
        }
    }

    private static func closeTag(_ kind: PresentationIntent.Kind) -> String {
        switch kind {
        case .paragraph: return "</p>\n"
        case .header(let level): return "</h\(level)>\n"
        case .orderedList: return "</ol>\n"
        case .unorderedList: return "</ul>\n"
        case .listItem: return "</li>\n"
        case .codeBlock: return "</code></pre>\n"
        case .blockQuote: return "</blockquote>\n"
        case .thematicBreak: return "\n"
        case .table: return "</tbody></table>\n"
        case .tableHeaderRow: return "</tr></thead><tbody>\n"
        case .tableRow: return "</tr>\n"
        case .tableCell: return ""      // the next cell or row closes it (works for th and td)
        @unknown default: return "</div>"
        }
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func attr(_ s: String) -> String { escape(s).replacingOccurrences(of: "\"", with: "&quot;") }
}

/// The preview pane: a web view that loads its page once, then swaps in new HTML as you type
/// (so it keeps its scroll position). Links open in your browser.
final class MarkdownPreview: NSView, WKNavigationDelegate {
    private let web: WKWebView
    private var loaded = false
    private var pending: String?

    override init(frame: NSRect) {
        web = WKWebView(frame: NSRect(origin: .zero, size: frame.size))
        super.init(frame: frame)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")      // the page paints its own background
        addSubview(web)
        web.loadHTMLString(Self.page, baseURL: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ html: String) {
        guard loaded else { pending = html; return }
        let data = try? JSONSerialization.data(withJSONObject: html, options: .fragmentsAllowed)
        let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        web.evaluateJavaScript("document.getElementById('content').innerHTML = \(json);")
    }

    /// For the snapshot test aid: what the page looks like now.
    func snapshot(_ done: @escaping (NSImage?) -> Void) {
        web.takeSnapshot(with: nil) { image, _ in done(image) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        if let html = pending { pending = nil; show(html) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            if url.scheme == "about" {          // #heading links within the page
                decisionHandler(.allow)
            } else {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            }
            return
        }
        decisionHandler(.allow)
    }

    private static let page = """
    <!DOCTYPE html><html><head><meta charset="utf-8"><style>
    :root { color-scheme: light dark; }
    body { font: 14px/1.55 -apple-system, sans-serif; margin: 0; padding: 14px 22px 40px;
           background: #fff; color: #1f2328; word-wrap: break-word; }
    h1, h2 { border-bottom: 1px solid #d1d9e0; padding-bottom: .3em; }
    h1 { font-size: 1.9em; } h2 { font-size: 1.45em; } h3 { font-size: 1.2em; }
    h1, h2, h3, h4, h5, h6 { margin: 1.2em 0 .6em; line-height: 1.25; }
    #content > :first-child { margin-top: 0; }
    a { color: #0969da; text-decoration: none; } a:hover { text-decoration: underline; }
    code, pre { font-family: "Courier New", ui-monospace, monospace; font-size: 13px; }
    code { background: rgba(129,139,152,.15); padding: .15em .35em; border-radius: 5px; }
    pre { background: #f6f8fa; padding: 12px 14px; border-radius: 6px; overflow-x: auto; line-height: 1.4; }
    pre code { background: none; padding: 0; }
    blockquote { margin: 0 0 1em; padding: 0 1em; color: #59636e; border-left: 4px solid #d1d9e0; }
    table { border-collapse: collapse; margin: 0 0 1em; display: block; overflow-x: auto; }
    th, td { border: 1px solid #d1d9e0; padding: 5px 12px; }
    th { background: #f6f8fa; font-weight: 600; text-align: left; }
    hr { border: 0; border-top: 2px solid #d1d9e0; margin: 1.5em 0; }
    img { max-width: 100%; }
    ul, ol { padding-left: 2em; } li > p { margin: .25em 0; }
    @media (prefers-color-scheme: dark) {
      body { background: #1e1e1e; color: #e6edf3; }
      h1, h2, th, td, hr, blockquote { border-color: #3d444d; }
      a { color: #4493f8; } blockquote { color: #9198a1; }
      pre, th { background: #161b22; }
    }
    </style></head><body><div id="content"></div></body></html>
    """
}
