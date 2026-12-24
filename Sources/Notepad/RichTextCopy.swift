import AppKit
import NotepadCore

extension MarkdownCommands {
    /// Puts Markdown on the pasteboard as rich text (for Mail, Pages, Word…), as HTML (for web
    /// apps), and as the Markdown itself (for plain-text apps).
    static func copyAsRichText(_ markdown: String, baseURL: URL?, to pb: NSPasteboard = .general) {
        let html = richTextHTML(markdown, baseURL: baseURL)
        let data = Data(html.utf8)
        let rich = NSAttributedString(html: data, options: [.characterEncoding: String.Encoding.utf8.rawValue],
                                      documentAttributes: nil)
        pb.clearContents()
        pb.declareTypes([.rtf, .html, .string], owner: nil)
        if let rich, let rtf = rich.rtf(from: NSRange(location: 0, length: rich.length),
                                        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            pb.setData(rtf, forType: .rtf)
        }
        pb.setString(html, forType: .html)
        pb.setString(markdown, forType: .string)
    }
}
