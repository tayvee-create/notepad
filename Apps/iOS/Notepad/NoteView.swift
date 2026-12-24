import NotepadCore
import SwiftUI

/// One note. With room (iPad), the text and preview sit side by side; otherwise (iPhone) you switch
/// between them. Both stay in place when hidden, so the text keeps its undo steps and position.
struct NoteView: View {
    @EnvironmentObject private var notebook: Notebook
    @ObservedObject var note: NoteDocument
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage("sideBySidePreview") private var sideBySide = true
    @State private var previewOnly = false
    @State private var asking = false
    @StateObject private var preview = PreviewModel()

    private var roomy: Bool { width == .regular }
    private var showsPreview: Bool { roomy ? sideBySide : previewOnly }
    private var showsText: Bool { roomy || !previewOnly }

    var body: some View {
        VStack(spacing: 0) {
            if let problem = note.problem { banner(problem) }
            switch note.state {
            case .loading:
                Spacer()
                ProgressView("Opening…").padding()
                Text("A note that's only in iCloud is downloaded first.").font(.footnote).foregroundStyle(.secondary)
                Spacer()
            case .failed(let reason):
                Spacer()
                Text("This note can't be opened").font(.headline)
                Text(reason).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                Button("Try Again") { Task { await note.load() } }.buttonStyle(.bordered)
                Spacer()
            case .ready:
                panes
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.note).ignoresSafeArea())
        .navigationTitle(note.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .alert(question.title, isPresented: $asking, presenting: note.problem) { answers($0) } message: { _ in Text(question.detail) }
        .onChange(of: note.problem) { problem in
            switch problem {
            case .changedElsewhere, .cannotEncode: asking = true
            default: break
            }
        }
        .onAppear {
            switch note.problem {
            case .changedElsewhere, .cannotEncode: asking = true
            default: break
            }
        }
    }

    private var panes: some View {
        GeometryReader { area in
            let half = roomy && sideBySide ? (area.size.width / 2).rounded() : area.size.width
            ZStack(alignment: .topLeading) {
                TextEditorView(note: note, reloads: note.reloads, find: notebook.foundWith, isShown: showsText,
                               onChange: { preview.textChanged(note) })
                    .frame(width: half)
                    .opacity(showsText ? 1 : 0)
                    .accessibilityHidden(!showsText)
                PreviewView(model: preview)
                    .frame(width: half)
                    .overlay(alignment: .leading) { if roomy { Rectangle().fill(Color(.separator)).frame(width: 0.5) } }
                    .offset(x: roomy ? area.size.width - half : 0)
                    .opacity(showsPreview ? 1 : 0)
                    .allowsHitTesting(showsPreview)
                    .accessibilityHidden(!showsPreview)
            }
        }
        .onAppear { preview.setShown(showsPreview, note) }
        .onChange(of: showsPreview) { preview.setShown($0, note) }
        .onChange(of: note.reloads) { _ in preview.textChanged(note) }
        .onChange(of: note.url) { _ in preview.textChanged(note) }
        .modifier(LinkQuestion(preview: preview))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if note.state == .ready {
            if roomy {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { sideBySide.toggle() } label: {
                        Label(sideBySide ? "Hide Preview" : "Show Preview", systemImage: sideBySide ? "eye.fill" : "eye")
                    }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                }
            } else {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Picker("Show", selection: $previewOnly) {
                        Text("Text").tag(false)
                        Text("Preview").tag(true)
                    }
                    .pickerStyle(.segmented).fixedSize()
                }
            }
        }
    }

    // MARK: When a note can't be saved

    private func banner(_ problem: NoteDocument.Problem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(bannerText(problem)).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            if case .saveFailed = problem {
                Button("Try Again") { Task { await note.save() } }
            } else {
                Button("Choose…") { asking = true }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.orange.opacity(0.14))
    }

    private func bannerText(_ problem: NoteDocument.Problem) -> String {
        switch problem {
        case .changedElsewhere: return "Not saved: another app or device changed this note."
        case .cannotEncode(let encoding): return "Not saved: some characters don't fit this file's \(encoding.rawValue) format."
        case .saveFailed(let reason): return "Not saved yet, but your text is kept on this device. \(reason)"
        }
    }

    private var question: (title: String, detail: String) {
        switch note.problem {
        case .changedElsewhere:
            return ("“\(note.title)” was changed by another app or device.",
                    "You also have unsaved changes here. Keep your version and save it over theirs, or reload to see theirs (your unsaved changes here will be lost).")
        case .cannotEncode(let encoding):
            return ("Some characters can't be saved as \(encoding.rawValue).",
                    "Save this note as UTF-8 to keep them. Until then the file stays as it was and your text is kept on this device.")
        default: return ("", "")
        }
    }

    @ViewBuilder private func answers(_ problem: NoteDocument.Problem) -> some View {
        switch problem {
        case .changedElsewhere:
            Button("Keep My Version") { Task { await note.keepMine() } }
            Button("Reload", role: .destructive) { note.useTheirs() }
        case .cannotEncode:
            Button("Save as UTF-8") { Task { await note.switchToUTF8() } }
            Button("Not Now", role: .cancel) {}
        case .saveFailed:
            Button("OK") {}
        }
    }
}
