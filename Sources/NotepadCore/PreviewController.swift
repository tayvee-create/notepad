import Foundation
import WebKit

/// What to do with a link clicked in the preview.
public enum PreviewLink: Equatable {
    case stay               // a #section of the same page
    case open(URL)          // web and mail links open in the browser or mail app
    case ask(URL)           // a local file or another app's own link: check first
    case refuse             // a file outside the page's folder

    static let fileScheme = "notepad-file"

    /// The address a link gets in the preview: a file's is given a scheme of our own.
    static func address(for link: URL) -> URL { link.isFileURL ? swapScheme(link, to: fileScheme) : link }

    private static func swapScheme(_ url: URL, to scheme: String) -> URL {
        var parts = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true)
        parts?.scheme = scheme
        return parts?.url ?? url
    }

    public static func decide(_ url: URL, page: URL?, server: PreviewPageServer) -> PreviewLink {
        func bare(_ url: URL?) -> URL? {
            var parts = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            parts?.fragment = nil
            return parts?.url
        }
        if url.fragment != nil, url.scheme == "about" || bare(url) == bare(page) { return .stay }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "mailto"].contains(scheme) { return .open(url) }
        if scheme == fileScheme { return .ask(swapScheme(url, to: "file")) }
        guard scheme == PreviewPageServer.scheme else { return .ask(url) }
        return server.fileURL(for: url).map { .ask($0) } ?? .refuse
    }
}

/// Runs the preview's web view. Two kinds of preview share it:
/// - Markdown (and any other text): our own page loads once, then the rendered HTML is swapped in
///   as you type, so it keeps its scroll position.
/// - HTML files: the file's own page, served through a private URL scheme that can read only the
///   file's own folder (its stylesheets and pictures), reloaded as you type with the scroll position put back.
/// Page scripts are off in both.
public final class PreviewController: NSObject, WKNavigationDelegate {
    public let web: WKWebView
    /// A link was clicked that doesn't stay in the page: open it, ask about it or refuse it.
    public var onLink: (PreviewLink) -> Void = { _ in }

    private let pages = PreviewPageServer()
    private enum Mode { case markdown, page }
    private var mode: Mode?             // what's loaded (nil while loading)
    private var pending: String?        // Markdown HTML waiting for our page to finish loading
    private var restoreScroll: Double?  // where to scroll an HTML page back to once reloaded
    private var loadingOurPage = false

    public init(size: CGSize = .zero) {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false   // ours still runs
        config.setURLSchemeHandler(pages, forURLScheme: PreviewPageServer.scheme)
        web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    /// Whether a file previews as its own web page rather than as Markdown.
    public static func isWebPage(_ file: URL?) -> Bool {
        ["html", "htm", "xhtml"].contains(file?.pathExtension.lowercased() ?? "")
    }

    /// Show a note, whichever kind it is.
    public func show(_ text: String, file: URL?) {
        let folder = file?.deletingLastPathComponent()
        if Self.isWebPage(file) {
            showPage(text, folder: folder)
        } else {
            showMarkdown(MarkdownHTML.render(text, baseURL: folder, forPreview: true))
        }
    }

    /// Show rendered Markdown (the body of our own page).
    private func showMarkdown(_ html: String) {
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
    private func showPage(_ html: String, folder: URL?) {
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

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if loadingOurPage {
            loadingOurPage = false
            mode = .markdown
            if let html = pending { pending = nil; showMarkdown(html) }
        } else {
            mode = .page
            if let y = restoreScroll { web.evaluateJavaScript("window.scrollTo(0, \(y))") }
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.navigationType == .linkActivated, let url = action.request.url else {
            return decisionHandler(.allow)
        }
        let link = PreviewLink.decide(url, page: webView.url, server: pages)
        guard link != .stay else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        onLink(link)
    }

    #if os(iOS)
    /// iOS can stop the page's process while the app is in the background, leaving it blank.
    public var onNeedsRedraw: () -> Void = {}

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        mode = nil
        loadingOurPage = false
        onNeedsRedraw()
    }
    #endif
}
