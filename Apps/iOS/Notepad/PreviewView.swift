import NotepadCore
import SwiftUI
import WebKit

/// Keeps the preview in step with the text while it's on screen.
@MainActor final class PreviewModel: ObservableObject {
    let controller = PreviewController()
    @Published var question: URL?       // a link that isn't a web or mail link: ask first
    @Published var refused = false
    private var isShown = false
    private var redraw: Task<Void, Never>?

    init() {
        controller.onLink = { [weak self] link in
            switch link {
            case .stay: break
            case .open(let url): UIApplication.shared.open(url)
            case .ask(let url): self?.question = url
            case .refuse: self?.refused = true
            }
        }
    }

    func setShown(_ shown: Bool, _ note: NoteDocument) {
        isShown = shown
        controller.onNeedsRedraw = { [weak self, weak note] in if let note { self?.draw(note) } }
        draw(note)
    }

    /// While typing, redraw after a short pause rather than on every key.
    func textChanged(_ note: NoteDocument) {
        redraw?.cancel()
        redraw = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled { self?.draw(note) }
        }
    }

    private func draw(_ note: NoteDocument) {
        if isShown { controller.show(note.text, file: note.url) }
    }
}

struct PreviewView: UIViewRepresentable {
    let model: PreviewModel

    func makeUIView(context: Context) -> WKWebView {
        let web = model.controller.web
        web.isOpaque = false                    // no white flash in Dark Mode: the page paints its own
        web.backgroundColor = .note
        web.allowsLinkPreview = false           // a long press would open links without asking
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}
}

/// Asks before following a link that isn't a web or mail link. Another note in the folder opens here;
/// anything else goes to whichever app handles it.
struct LinkQuestion: ViewModifier {
    @EnvironmentObject private var notebook: Notebook
    @EnvironmentObject private var notes: NotesFolder
    @ObservedObject var preview: PreviewModel

    func body(content: Content) -> some View {
        content
            .alert("Open this link?", isPresented: Binding(get: { preview.question != nil }, set: { if !$0 { preview.question = nil } }),
                   presenting: preview.question) { url in
                Button("Open") { open(url) }
                Button("Cancel", role: .cancel) {}
            } message: { url in
                Text("\(url.isFileURL ? url.lastPathComponent : url.absoluteString)\n\nIt isn't a web page, so it may open a file or another app.")
            }
            .alert("Notepad can't open that link", isPresented: $preview.refused) { Button("OK") {} } message: {
                Text("It isn't a note in your notes folder, and no other app on this device can open it.")
            }
    }

    private func open(_ url: URL) {
        guard url.isFileURL else {
            return UIApplication.shared.open(url) { opened in if !opened { preview.refused = true } }
        }
        let wanted = url.standardizedFileURL.resolvingSymlinksInPath()
        if let note = notes.notes.first(where: { $0.url.standardizedFileURL.resolvingSymlinksInPath() == wanted }) {
            notebook.willOpen(from: "")
            notebook.open(note.url)
        } else {
            DispatchQueue.main.async { preview.refused = true }
        }
    }
}
