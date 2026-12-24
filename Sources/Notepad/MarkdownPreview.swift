import AppKit
import NotepadCore
import WebKit

/// The preview pane: NotepadCore's preview in a Mac view. Web and mail links open in your browser
/// or mail app; any other link (a local file, an app's own scheme) asks first.
final class MarkdownPreview: NSView {
    private let preview: PreviewController

    override init(frame: NSRect) {
        preview = PreviewController(size: frame.size)
        super.init(frame: frame)
        let web = preview.web
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")      // the page paints its own background
        addSubview(web)
        preview.onLink = { [weak self] link in
            switch link {
            case .stay: break
            case .open(let url): NSWorkspace.shared.open(url)
            case .ask(let url): self?.confirmOpen(url)
            case .refuse: NSSound.beep()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Show a note: an HTML file as its own page, anything else as Markdown.
    func show(_ text: String, file: URL?) { preview.show(text, file: file) }

    /// For the snapshot test aid: what the page looks like now.
    func snapshot(_ done: @escaping (NSImage?) -> Void) {
        preview.web.takeSnapshot(with: nil) { image, _ in done(image) }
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
