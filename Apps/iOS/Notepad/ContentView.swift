import NotepadCore
import SwiftUI

/// iPhone: the notes list, then the note. iPad: the list as a sidebar beside the note.
struct ContentView: View {
    @EnvironmentObject private var notebook: Notebook
    @EnvironmentObject private var notes: NotesFolder
    @State private var choosingFolder = false
    @State private var problem: String?

    var body: some View {
        Group {
            if notes.url != nil {
                NavigationSplitView {
                    NotesList(chooseFolder: { choosingFolder = true })
                        .navigationSplitViewColumnWidth(min: 260, ideal: 310, max: 380)
                } detail: {
                    if let note = notebook.current {
                        NoteView(note: note).id(note.id)
                    } else {
                        Text("Choose a note, or start a new one.").foregroundStyle(.secondary)
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                Welcome(unreachable: notes.access == .unreachable, chooseFolder: { choosingFolder = true })
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                if !notebook.chooseFolder(url) { problem = "Notepad couldn't open that folder. Please try another." }
            case .failure(let error):
                problem = error.localizedDescription
            }
        }
        .alert("That didn't work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
    }
}

/// Before a folder is chosen, or when the chosen one can't be found.
struct Welcome: View {
    let unreachable: Bool
    let chooseFolder: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: unreachable ? "questionmark.folder" : "folder")
                .font(.system(size: 52)).foregroundStyle(.tint)
            Text(unreachable ? "Notepad can't reach your notes folder" : "Choose a folder for your notes")
                .font(.title2.bold())
            Text(unreachable
                 ? "It may have been moved or deleted, or iCloud Drive may be off. Your notes haven't been changed. Choose the folder again to carry on."
                 : "To share notes with your Mac, choose the same folder it uses, such as Notepad in iCloud Drive. New notes are saved there too.")
                .foregroundStyle(.secondary)
            Button("Choose Folder…", action: chooseFolder)
                .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(28)
    }
}
