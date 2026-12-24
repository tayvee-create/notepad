import NotepadCore
import SwiftUI

/// Every note in the folder, newest first, with its name, date and first lines; or, while
/// searching, the notes that match and the line that does.
struct NotesList: View {
    @EnvironmentObject private var notebook: Notebook
    @EnvironmentObject private var notes: NotesFolder
    let chooseFolder: () -> Void
    @State private var query = ""
    @State private var hits: [SearchHit]?       // nil while not searching, or before the first results

    private var searching: Bool { !SearchHit.words(query).isEmpty }

    /// Choosing a row notes what was being searched for first, so the note opens at the match.
    private var selection: Binding<String?> {
        Binding(get: { notebook.selection }, set: { row in
            notebook.willOpen(from: searching ? query : "")
            notebook.selection = row
        })
    }

    var body: some View {
        List(selection: selection) {
            if !searching, !notebook.unsaved.isEmpty {
                Section("Not saved yet") {
                    ForEach(notebook.unsaved) { note in 
                        UnsavedRow(note: note).tag(notebook.row(for: note))
                            .swipeToDelete { notebook.delete(note) }
                    }
                }
            }
            Section {
                if searching {
                    ForEach(hits ?? []) { hit in
                        NoteRow(note: hit.note, match: hit.line, query: query).tag(notebook.row(for: hit.note.url))
                            .swipeToDelete { notebook.delete(hit.note.url) }
                    }
                } else {
                    ForEach(notes.notes.filter { note in !notebook.unsaved.contains { $0.url?.standardizedFileURL == note.url.standardizedFileURL } }) { note in
                        NoteRow(note: note, match: nil, query: "").tag(notebook.row(for: note.url))
                            .swipeToDelete { notebook.delete(note.url) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay { emptyMessage }
        .navigationTitle(notes.url?.lastPathComponent ?? "Notes")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search all notes")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .refreshable { notes.reload() }
        .alert(deleteTitle, isPresented: Binding(get: { notebook.deleteQuestion != nil }, set: { if !$0 { notebook.deleteQuestion = nil } }),
               presenting: notebook.deleteQuestion) { deleteAnswers($0) } message: { Text(deleteDetail($0)) }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("Change Notes Folder…", systemImage: "folder", action: chooseFolder)
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { notebook.newNote() } label: { Label("New Note", systemImage: "square.and.pencil") }
                    .keyboardShortcut("n")
            }
        }
        // Search as you type (after a short pause), and again when the notes change.
        .task(id: SearchKey(query: query, notes: notes.notes)) {
            guard searching else { hits = nil; return }
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let found = await notes.search(query)
            if !Task.isCancelled { hits = found }
        }
    }

    // MARK: Questions about deleting

    private var deleteTitle: String {
        guard let question = notebook.deleteQuestion else { return "" }
        if case .failed = question.reason { return "“\(question.note.title)” couldn't be deleted" }
        return "Delete “\(question.note.title)”?"
    }

    private func deleteDetail(_ question: Notebook.DeleteQuestion) -> String {
        switch question.reason {
        case .unsavedText: return "It has text that hasn't been saved to a file. That text can't be recovered."
        case .noTrash: return "This folder has no Recently Deleted, so the note can't be recovered."
        case .failed(let why): return why
        }
    }

    @ViewBuilder private func deleteAnswers(_ question: Notebook.DeleteQuestion) -> some View {
        switch question.reason {
        case .unsavedText:
            Button("Delete", role: .destructive) { notebook.delete(question.note, losingText: true) }
            Button("Cancel", role: .cancel) {}
        case .noTrash:
            Button("Delete", role: .destructive) { notebook.delete(question.note, losingText: true, permanently: true) }
            Button("Cancel", role: .cancel) {}
        case .failed:
            Button("OK", role: .cancel) {}
        }
    }

    private struct SearchKey: Equatable { let query: String, notes: [Note] }

    @ViewBuilder private var emptyMessage: some View {
        if searching, hits?.isEmpty == true {
            Text("No notes contain “\(query.trimmingCharacters(in: .whitespaces))”.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
        } else if !searching, notes.notes.isEmpty, notebook.unsaved.isEmpty {
            if notes.isListing { ProgressView() } else {
                Text("No notes here yet.\nTap the pencil to write one.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            }
        }
    }
}

private extension View {
    /// Swipe left for Delete, or all the way to delete at once. Tinted red rather than given the
    /// destructive role, which would take the row away before the note has really gone.
    func swipeToDelete(_ delete: @escaping () -> Void) -> some View {
        swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(action: delete) { Label("Delete", systemImage: "trash") }.tint(.red)
        }
    }
}

struct NoteRow: View {
    let note: Note
    let match: String?
    let query: String

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true     // "Today at 18:20"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 5) {
                Text(Self.dateFormat.string(from: note.modified))
                if !note.isDownloaded { Image(systemName: "icloud.and.arrow.down").accessibilityLabel("Not downloaded yet") }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let match {
                Text(highlighted(match)).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
            } else if !note.snippet.isEmpty {
                Text(note.snippet).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .padding(.vertical, 3)
    }

    /// A search result's line, with the words searched for picked out.
    private func highlighted(_ line: String) -> AttributedString {
        var out = AttributedString(line)
        for r in SearchHit.matches(of: query, in: out) {
            out[r].font = .footnote.bold()
            out[r].foregroundColor = .primary
            out[r].backgroundColor = .yellow.opacity(0.35)
        }
        return out
    }
}

struct UnsavedRow: View {
    @ObservedObject var note: NoteDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.title).font(.headline).lineLimit(1).truncationMode(.middle)
            if note.problem == nil {
                Text("Saving…").font(.caption).foregroundStyle(.secondary)
            } else {
                Label("Kept on this device. Open it to sort it out.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 3)
    }
}
