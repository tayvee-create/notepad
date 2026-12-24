import NotepadCore
import SwiftUI

/// The notes that are open: the one on screen, and any whose text hasn't reached its file yet.
@MainActor final class Notebook: ObservableObject {
    let notes = NotesFolder()

    @Published private(set) var current: NoteDocument?
    /// Notes left with unsaved text (a question not answered yet, or a file that can't be reached).
    @Published private(set) var unsaved: [NoteDocument] = []
    /// The chosen row in the list. A note keeps the same row while its file is made or renamed.
    @Published var selection: String? { didSet { if selection != oldValue { selectionChanged() } } }
    /// The search the open note was found with, to show its first match.
    private(set) var foundWith: String?

    private let drafts: DraftStore
    private var rows: [UUID: String] = [:]
    private var watcher: (url: URL, FileWatcher)?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        drafts = DraftStore(folder: support.appendingPathComponent("Drafts", isDirectory: true))
        notes.onFileChanged = { [weak self] _ in self?.checkFiles() }
        notes.onFileMoved = { [weak self] from, to in self?.moved(from, to) }
        // Text that hadn't been saved when the app last stopped.
        unsaved = drafts.all().map { draft in
            let note = NoteDocument(draft: draft, folder: notes.url, drafts: drafts)
            prepare(note, row: note.id.uuidString)
            return note
        }
        saveUnsaved()
    }

    private func prepare(_ note: NoteDocument, row: String) {
        rows[note.id] = row
        note.presenter = notes.presenter
        note.onSave = { [weak self, weak note] in
            self?.notes.setNeedsReload()
            if let note, note === self?.current { self?.watch(note) }
        }
    }

    // MARK: Choosing notes

    /// The list row for a file: an open note keeps the row it was opened with.
    func row(for url: URL) -> String {
        for note in [current].compactMap({ $0 }) + unsaved where note.url?.standardizedFileURL == url.standardizedFileURL {
            return row(for: note)
        }
        return url.absoluteString
    }

    func row(for note: NoteDocument) -> String { rows[note.id] ?? note.id.uuidString }

    func open(_ url: URL) { selection = row(for: url) }

    func newNote() {
        foundWith = nil
        let note = NoteDocument(url: nil, folder: notes.url, drafts: drafts)
        prepare(note, row: note.id.uuidString)
        leaveCurrent()
        current = note
        selection = row(for: note)
    }

    /// What was searched for when a result was tapped (set before the row is chosen).
    func willOpen(from query: String) { foundWith = query.isEmpty ? nil : query }

    private func selectionChanged() {
        if let current, selection == row(for: current) { return }
        leaveCurrent()
        guard let selection else { return }
        if let waiting = unsaved.first(where: { row(for: $0) == selection }) {
            unsaved.removeAll { $0 === waiting }
            current = waiting
            watch(waiting)
            Task { await waiting.save() }
        } else if let url = URL(string: selection), url.isFileURL {
            let note = NoteDocument(url: url, folder: notes.url, drafts: drafts)
            prepare(note, row: selection)
            current = note
            watch(note)
            Task { await note.load() }
        }
    }

    /// Saves the note on screen and puts it away, keeping hold of it if the save doesn't work.
    private func leaveCurrent() {
        guard let note = current else { return }
        current = nil
        watcher = nil
        note.cancelLoading()
        guard note.isEdited, !note.isBlankNew else { rows[note.id] = nil; return }
        note.keepDraft(wait: true)
        unsaved.append(note)
        saveUnsaved()
    }

    private func saveUnsaved() {
        for note in unsaved {
            Task {
                await note.save()
                if !note.isEdited, note !== current {
                    unsaved.removeAll { $0 === note }
                    rows[note.id] = nil
                }
            }
        }
    }

    // MARK: Deleting

    /// Asked only when deleting would lose something for good.
    struct DeleteQuestion {
        enum Reason { case unsavedText, noTrash, failed(String) }
        let note: NoteDocument, reason: Reason
    }
    @Published var deleteQuestion: DeleteQuestion?

    func delete(_ url: URL) {
        let open = ([current].compactMap { $0 } + unsaved).first { $0.url?.standardizedFileURL == url.standardizedFileURL }
        if let open { return delete(open) }
        let note = NoteDocument(url: url, folder: notes.url, drafts: drafts)
        note.presenter = notes.presenter
        delete(note)
    }

    /// Unsaved text is saved first, so what goes to Recently Deleted is the latest version.
    func delete(_ note: NoteDocument, losingText: Bool = false, permanently: Bool = false) {
        note.cancelLoading()
        Task {
            if !losingText {
                await note.save()
                if note.isEdited, !note.isBlankNew {
                    deleteQuestion = DeleteQuestion(note: note, reason: .unsavedText)
                    return
                }
            }
            do {
                try await note.delete(permanently: permanently)
                unsaved.removeAll { $0 === note }
                if note === current { selection = nil }
                rows[note.id] = nil
                if let url = note.url { notes.removed(url) }
            } catch CocoaError.featureUnsupported {
                deleteQuestion = DeleteQuestion(note: note, reason: .noTrash)
            } catch {
                deleteQuestion = DeleteQuestion(note: note, reason: .failed(error.localizedDescription))
            }
        }
    }

    // MARK: Changes made elsewhere

    private func watch(_ note: NoteDocument) {
        guard let url = note.url else { watcher = nil; return }
        if watcher?.url == url { return }
        watcher = (url, FileWatcher(url: url) { [weak note] in Task { await note?.checkForOutsideChange() } })
    }

    private func checkFiles() {
        guard let current else { return }
        Task { await current.checkForOutsideChange() }
    }

    private func moved(_ from: URL, _ to: URL) {
        for note in [current].compactMap({ $0 }) + unsaved where note.url?.standardizedFileURL == from.standardizedFileURL {
            // Moved out of the folder (deleted, say): leave it, so saving puts the file back.
            guard to.deletingLastPathComponent().standardizedFileURL == notes.url?.standardizedFileURL else { continue }
            note.moved(to: to)
            if note === current { watch(note) }
        }
    }

    // MARK: The folder

    func chooseFolder(_ url: URL) -> Bool {
        if let current, current.isEdited, !current.isBlankNew { current.keepDraft(wait: true) }
        selection = nil
        guard notes.choose(url) else { return false }
        adoptFolder()
        return true
    }

    private func adoptFolder() {
        for note in [current].compactMap({ $0 }) + unsaved {
            note.presenter = notes.presenter
            if note.url == nil { note.folder = notes.url }
        }
        saveUnsaved()
    }

    // MARK: Coming and going

    func keepDrafts() {
        for note in [current].compactMap({ $0 }) + unsaved { note.keepDraft(wait: true) }
    }

    func becameActive() {
        if notes.url == nil { notes.openRemembered() }
        notes.startWatching()
        adoptFolder()
        notes.reload()
        checkFiles()
    }

    /// Drafts go to this device at once; then iOS gives us a little time to save the files.
    func wentToBackground() {
        keepDrafts()
        let app = UIApplication.shared
        var job = UIBackgroundTaskIdentifier.invalid
        let finish: @MainActor @Sendable () -> Void = {
            guard job != .invalid else { return }
            app.endBackgroundTask(job)
            job = .invalid
        }
        job = app.beginBackgroundTask(expirationHandler: finish)
        let open = [current].compactMap { $0 } + unsaved
        Task {
            for note in open { await note.save() }
            if app.applicationState == .background { notes.stopWatching() }
            finish()
        }
    }
}
