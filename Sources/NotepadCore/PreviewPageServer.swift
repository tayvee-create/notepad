import UniformTypeIdentifiers
import WebKit

/// Serves an HTML file's page to the preview from memory, plus files from that page's own folder
/// (and below) for its stylesheets and pictures; nothing outside the folder can be read.
public final class PreviewPageServer: NSObject, WKURLSchemeHandler {
    public static let scheme = "notepad-preview"
    /// The page sits at the top of its folder, so its relative links resolve inside the folder.
    public static let pageURL = URL(string: "\(scheme)://page/__notepad_preview__.html")!

    public var html = ""
    public var folder: URL?
    public override init() { super.init() }

    private var stopped = Set<ObjectIdentifier>()

    /// The file in the page's folder that a preview URL points at, or nil if it's outside the folder.
    public func fileURL(for url: URL) -> URL? {
        guard url.scheme == Self.scheme, let folder else { return nil }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let relative = String(url.path.drop(while: { $0 == "/" }))
        guard !relative.isEmpty else { return nil }
        let file = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        return file.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") ? file : nil
    }

    public func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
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

    public func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    private func respond(_ task: WKURLSchemeTask, url: URL, data: Data, mime: String, encoding: String?) {
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: encoding))
        task.didReceive(data)
        task.didFinish()
    }
}
