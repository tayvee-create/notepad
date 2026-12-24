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
                    ForEach(notebook.unsaved) { note in UnsavedRow(note: note).tag(notebook.row(for: note)) }
                }
            }
            Section {
                if searching {
                    ForEach(hits ?? []) { hit in
                        NoteRow(note: hit.note, match: hit.line, query: query).tag(notebook.row(for: hit.note.url))
                    }
                } else {
                    ForEach(notes.notes.filter { note in !notebook.unsaved.contains { $0.url?.standardizedFileURL == note.url.standardizedFileURL } }) { note in
                        NoteRow(note: note, match: nil, query: "").tag(notebook.row(for: note.url))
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
