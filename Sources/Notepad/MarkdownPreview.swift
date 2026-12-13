import AppKit
import UniformTypeIdentifiers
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
    /// The preview re-renders as you type, so each picture is read once and cached until the file
    /// changes; files over the size limit are never read.
    private static func imageSource(_ url: URL, baseURL: URL?) -> String {
        let file = url.isFileURL ? url : (url.scheme == nil ? baseURL.map { URL(fileURLWithPath: url.relativePath, relativeTo: $0) } : nil)
        guard let file,
              let info = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
              info.isRegularFile == true, let size = info.fileSize, size < 20_000_000
        else { return url.absoluteString }
        let key = file.absoluteURL.path as NSString
        let stamp = info.contentModificationDate ?? .distantPast
        if let hit = imageCache.object(forKey: key), hit.size == size, hit.modified == stamp { return hit.source }
        guard let data = try? Data(contentsOf: file) else { return url.absoluteString }
        let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                     "svg": "image/svg+xml", "webp": "image/webp", "heic": "image/heic"]
        let type = types[file.pathExtension.lowercased()] ?? "application/octet-stream"
        let source = "data:\(type);base64," + data.base64EncodedString()
        imageCache.setObject(CachedImage(source: source, size: size, modified: stamp), forKey: key, cost: source.utf8.count)
        return source
    }

    private final class CachedImage {
        let source: String, size: Int, modified: Date
        init(source: String, size: Int, modified: Date) { self.source = source; self.size = size; self.modified = modified }
    }

    private static let imageCache: NSCache<NSString, CachedImage> = {
        let c = NSCache<NSString, CachedImage>()
        c.totalCostLimit = 200_000_000
        return c
    }()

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

/// The preview pane. Two kinds of preview share one web view:
/// - Markdown (and any other text): our own page loads once, then the rendered HTML is swapped in
///   as you type, so it keeps its scroll position.
/// - HTML files: the file's own page, served through a private URL scheme that can read only the
///   file's own folder (its stylesheets and pictures), reloaded as you type with the scroll position put back.
/// Page scripts are off in both. Web and mail links open in your browser or mail app; any other
/// link (a local file, an app's own scheme) asks first.
final class MarkdownPreview: NSView, WKNavigationDelegate {
    private let web: WKWebView
    private let pages = PreviewPageServer()
    private enum Mode { case markdown, page }
    private var mode: Mode?             // what's loaded (nil while loading)
    private var pending: String?        // Markdown HTML waiting for our page to finish loading
    private var restoreScroll: Double?  // where to scroll an HTML page back to once reloaded
    private var loadingOurPage = false

    override init(frame: NSRect) {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false   // ours still runs
        config.setURLSchemeHandler(pages, forURLScheme: PreviewPageServer.scheme)
        web = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: config)
        super.init(frame: frame)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")      // the page paints its own background
        addSubview(web)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Show rendered Markdown (the body of our own page).
    func show(_ html: String) {
        guard mode == .markdown else {
            pending = html
            if !loadingOurPage {
                loadingOurPage = true
                mode = nil
                web.loadHTMLString(Self.page, baseURL: nil)
            }
            return
        }
        let data = try? JSONSerialization.data(withJSONObject: html, options: .fragmentsAllowed)
        let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        web.evaluateJavaScript("document.getElementById('content').innerHTML = \(json);")
    }

    /// Show a whole HTML page as a browser would; `folder` is where its own files live
    /// (nil for an untitled file: then only the page itself loads).
    func showPage(_ html: String, folder: URL?) {
        pending = nil
        let load = { [weak self] in
            guard let self else { return }
            self.mode = nil
            self.loadingOurPage = false
            self.pages.html = html
            self.pages.folder = folder
            self.web.load(URLRequest(url: PreviewPageServer.pageURL))
        }
        guard mode == .page else { restoreScroll = nil; load(); return }
        web.evaluateJavaScript("window.scrollY") { [weak self] y, _ in
            self?.restoreScroll = y as? Double
            load()
        }
    }

    /// For the snapshot test aid: what the page looks like now.
    func snapshot(_ done: @escaping (NSImage?) -> Void) {
        web.takeSnapshot(with: nil) { image, _ in done(image) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if loadingOurPage {
            loadingOurPage = false
            mode = .markdown
            if let html = pending { pending = nil; show(html) }
        } else {
            mode = .page
            if let y = restoreScroll { web.evaluateJavaScript("window.scrollTo(0, \(y))") }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.navigationType == .linkActivated, let url = action.request.url else {
            return decisionHandler(.allow)
        }
        // #section links within the page stay here.
        var bare = URLComponents(url: url, resolvingAgainstBaseURL: false)
        bare?.fragment = nil
        var here = webView.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        here?.fragment = nil
        if url.fragment != nil, url.scheme == "about" || bare?.url == here?.url {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
        } else if let target = scheme == PreviewPageServer.scheme ? pages.fileURL(for: url) : url {
            confirmOpen(target)
        } else {
            NSSound.beep()
        }
    }

    /// Anything other than a web or mail link (a local file, an app's own URL scheme) asks first.
    private func confirmOpen(_ url: URL) {
        let alert = NSAlert()
        alert.messageText = "Open this link?"
        alert.informativeText = (url.isFileURL ? url.path : url.absoluteString)
            + "\n\nIt isn't a web page, so it may open a file or another app."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        let open: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { NSWorkspace.shared.open(url) } }
        if let window { alert.beginSheetModal(for: window, completionHandler: open) } else { open(alert.runModal()) }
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

/// Serves an HTML file's page to the preview from memory, plus files from that page's own folder
/// (and below) for its stylesheets and pictures; nothing outside the folder can be read.
final class PreviewPageServer: NSObject, WKURLSchemeHandler {
    static let scheme = "notepad-preview"
    /// The page sits at the top of its folder, so its relative links resolve inside the folder.
    static let pageURL = URL(string: "\(scheme)://page/__notepad_preview__.html")!

    var html = ""
    var folder: URL?
    private var stopped = Set<ObjectIdentifier>()

    /// The file in the page's folder that a preview URL points at, or nil if it's outside the folder.
    func fileURL(for url: URL) -> URL? {
        guard url.scheme == Self.scheme, let folder else { return nil }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let relative = String(url.path.drop(while: { $0 == "/" }))
        guard !relative.isEmpty else { return nil }
        let file = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        return file.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") ? file : nil
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        if url.path == Self.pageURL.path {
            return respond(task, url: url, data: Data(html.utf8), mime: "text/html", encoding: "utf-8")
        }
        guard let file = fileURL(for: url) else { return task.didFailWithError(URLError(.noPermissionsToReadFile)) }
        let id = ObjectIdentifier(task)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = try? Data(contentsOf: file)
            DispatchQueue.main.async {
                guard let self, self.stopped.remove(id) == nil else { return }
                guard let data else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
                let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                self.respond(task, url: url, data: data, mime: mime, encoding: nil)
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    private func respond(_ task: WKURLSchemeTask, url: URL, data: Data, mime: String, encoding: String?) {
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: encoding))
        task.didReceive(data)
        task.didFinish()
    }
}
