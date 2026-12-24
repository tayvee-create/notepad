import AppKit
import NotepadCore
import WebKit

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
                web.loadHTMLString(MarkdownHTML.previewPage, baseURL: nil)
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

}
