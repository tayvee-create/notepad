import Combine
import Foundation

/// One open note: its text, and getting that text safely to its file. It saves itself shortly after
/// typing stops, never writes over a change made elsewhere without asking, and keeps a draft on this
/// device whenever the file is behind the text.
///
/// The Mac app has its own version of this (NSDocument); this one is for the iPad and iPhone.
@MainActor public final class NoteDocument: ObservableObject, Identifiable {
    public enum State: Equatable { case loading, ready, failed(String) }

    /// Why the text can't be saved just now. It stays in the draft meanwhile.
    public enum Problem: Equatable {
        case changedElsewhere(Data)         // what the file holds now
        case cannotEncode(TextEncoding)
        case saveFailed(String)
    }

    public nonisolated let id: UUID
    @Published public private(set) var url: URL?
    @Published public private(set) var state: State
    @Published public private(set) var problem: Problem?
    @Published public private(set) var isEdited = false
    /// Goes up each time the text is replaced from the file, so the editor knows to show it again.
    @Published public private(set) var reloads = 0

    public private(set) var text = ""
    public private(set) var encoding: TextEncoding = .utf8
    public private(set) var lineEnding: LineEnding = .lf

    /// Where a new note gets its file.
    public var folder: URL?
    /// Called after each save, so lists can refresh.
    public var onSave: () -> Void = {}
    /// Lets the system leave this app's own changes out of what it reports back to it.
    public weak var presenter: NSFilePresenter?

    public static let saveDelay: TimeInterval = 2
    public static let draftDelay: TimeInterval = 0.5

    private let drafts: DraftStore
    private var lastSeen: String?           // fingerprint of the file as last read or saved
    private var autoNamed = false           // the file name follows the first line
    private var revision = 0
    private var draftedRevision = 0
    private var saveTimer: Task<Void, Never>?
    private var draftTimer: Task<Void, Never>?
    private var queue: Task<Void, Never>?   // file work, one step at a time
    private var loading: NSFileCoordinator?

    /// A note that has a file (call `load()`), or a new one (nil).
    public init(url: URL?, folder: URL?, drafts: DraftStore) {
        id = UUID()
        self.url = url
        self.folder = folder
        self.drafts = drafts
        state = url == nil ? .ready : .loading
    }

    /// Unsaved text from last time. If its folder isn't the one in use now, it becomes a new note
    /// rather than going into a file it may not belong to.
    public init(draft: Draft, folder: URL?, drafts: DraftStore) {
        id = draft.id
        self.folder = folder
        self.drafts = drafts
        state = .ready
        text = draft.text
        encoding = TextEncoding(rawValue: draft.encoding) ?? .utf8
        lineEnding = LineEnding(rawValue: draft.lineEnding) ?? .lf
        if let folder, let file = draft.file, draft.folder == folder.standardizedFileURL.path {
            url = folder.appendingPathComponent(file)
            lastSeen = draft.lastSeen
            autoNamed = draft.autoNamed
        }
        isEdited = true
        revision = 1
        draftedRevision = 1
    }

    /// The file's name, or for a new note its first line.
    public var title: String { url?.lastPathComponent ?? NoteFiles.noteName(for: text) ?? "New Note" }

    /// A new note nothing was typed into: not worth keeping.
    public var isBlankNew: Bool { url == nil && text.allSatisfy(\.isWhitespace) }

    // MARK: Editing

    public func textChanged(_ new: String) {
        guard state == .ready else { return }
        text = new
        revision += 1
        if !isEdited { isEdited = true }
        // Not put off by more typing, so steady typing is kept as it goes.
        if draftTimer == nil {
            draftTimer = after(Self.draftDelay) { $0.draftTimer = nil; $0.keepDraft() }
        }
        saveTimer?.cancel()
        saveTimer = after(Self.saveDelay) { note in Task { await note.save() } }
    }

    private func after(_ delay: TimeInterval, _ work: @escaping @MainActor (NoteDocument) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            work(self)
        }
    }

    /// Puts unsaved text in this device's own storage. `wait`: don't return until it's written.
    public func keepDraft(wait: Bool = false) {
        guard isEdited, !isBlankNew, wait || draftedRevision != revision else { return }
        draftedRevision = revision
        drafts.save(Draft(id: id, folder: url?.deletingLastPathComponent().standardizedFileURL.path,
                          file: url?.lastPathComponent, text: text, encoding: encoding, lineEnding: lineEnding,
                          lastSeen: lastSeen, autoNamed: autoNamed), wait: wait)
    }

    // MARK: The file

    /// File work happens in the order it was asked for.
    private func inOrder(_ work: @escaping @MainActor () async -> Void) async {
        let before = queue
        let task = Task { await before?.value; await work() }
        queue = task
        await task.value
    }

    private func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result(catching: work)) }
        }
    }

    public func load() async { await inOrder { await self.performLoad() } }

    /// Stop waiting for a file that's still downloading.
    public func cancelLoading() { loading?.cancel() }

    private func performLoad() async {
        guard let url, state != .ready else { return }
        state = .loading
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        loading = coordinator
        defer { loading = nil }
        do {
            guard let data = try await offMain({ try NoteFileAccess.read(url, coordinator: coordinator) }) else {
                state = .failed("This note is no longer in the folder.")
                return
            }
            guard show(data) else {
                state = .failed("This file can't be read as text.")
                return
            }
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Takes the file's contents as the note's text, line breaks exactly as they are.
    private func show(_ data: Data) -> Bool {
        guard let (decoded, found) = TextEncoding.decode(data) else { return false }
        text = decoded
        encoding = found
        lineEnding = LineEnding.detect(in: decoded) ?? .lf
        lastSeen = NoteFileAccess.fingerprint(data)
        settled()
        reloads += 1
        return true
    }

    /// The text and the file agree: no draft needed.
    private func settled() {
        saveTimer?.cancel()
        draftTimer?.cancel()
        draftTimer = nil
        isEdited = false
        problem = nil
        drafts.remove(id)
    }

    /// Saves now, if there's anything to save.
    public func save() async { await inOrder { await self.performSave() } }

    private func performSave() async {
        guard state == .ready, isEdited, !isBlankNew else { return }
        if case .changedElsewhere = problem { return }      // waiting for an answer
        saveTimer?.cancel()
        guard let data = encoding.encode(text) else {
            problem = .cannotEncode(encoding)
            keepDraft()
            return
        }
        let saving = revision
        do {
            if url != nil { await followFirstLine() }
            guard let target = url ?? newURL() else {
                problem = .saveFailed("There's no notes folder to save in.")
                keepDraft()
                return
            }
            let isNew = url == nil, expecting = lastSeen, presenter = self.presenter
            let result = try await offMain {
                try NoteFileAccess.write(data, to: target, expecting: expecting,
                                         coordinator: NSFileCoordinator(filePresenter: presenter))
            }
            switch result {
            case .saved:
                if isNew { url = target; autoNamed = true }
                lastSeen = NoteFileAccess.fingerprint(data)
                if revision == saving {
                    settled()
                } else {
                    if problem != nil { problem = nil }
                    keepDraft()             // typed more meanwhile: that has its own save coming
                }
                onSave()
            case .changedElsewhere where isNew:
                await performSave()         // someone just took that name: pick the next one
            case .changedElsewhere(let theirs):
                problem = .changedElsewhere(theirs)
                keepDraft()
            }
        } catch {
            problem = .saveFailed(error.localizedDescription)
            keepDraft()
        }
    }

    private func newURL() -> URL? {
        NoteFiles.newNoteURL(for: text, in: folder) ?? NoteFiles.newNoteURL(for: "Untitled", in: folder)
    }

    /// A note this app named keeps its name in step with its first line while it's open.
    private func followFirstLine() async {
        guard autoNamed, let url, let wanted = NoteFiles.newNoteURL(for: text, in: url.deletingLastPathComponent(), keeping: url),
              wanted.standardizedFileURL != url.standardizedFileURL else { return }
        let caseOnly = wanted.lastPathComponent.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame
        do {
            try await offMain { try NoteFiles.moveFile(url, to: wanted, caseOnly: caseOnly) }
            self.url = wanted
        } catch {
            autoNamed = false               // leave the name as it is
        }
    }

    /// Deletes the note's file (see `NoteFiles.delete`) and any unsaved text. After that the note is
    /// finished with, so a save that was on its way can't bring the file back. If it throws, the
    /// note is as it was.
    public func delete(permanently: Bool = false) async throws {
        var failure: Error?
        await inOrder {
            do {
                if let url = self.url {
                    let presenter = self.presenter
                    try await self.offMain {
                        try NoteFiles.delete(url, permanently: permanently, coordinator: NSFileCoordinator(filePresenter: presenter))
                    }
                }
                self.state = .failed("This note was deleted.")
                self.settled()
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    // MARK: Changes made elsewhere

    /// Another app or device moved or renamed the file: stay with it.
    public func moved(to new: URL) {
        guard url != nil, url?.standardizedFileURL != new.standardizedFileURL else { return }
        url = new
        autoNamed = false
        if isEdited { keepDraft(wait: true) }
    }

    /// Looks at the file again. New contents are shown straight away, or, with unsaved changes here,
    /// become a question. A file that has gone is left alone: the next save puts it back.
    public func checkForOutsideChange() async { await inOrder { await self.performCheck() } }

    private func performCheck() async {
        guard state == .ready, let url else { return }
        if case .changedElsewhere = problem { return }
        let presenter = self.presenter
        guard let data = try? await offMain({
            try NoteFileAccess.read(url, coordinator: NSFileCoordinator(filePresenter: presenter))
        }) else { return }
        guard NoteFileAccess.fingerprint(data) != lastSeen else { return }
        if !isEdited {
            _ = show(data)                  // unreadable part-way through a write: keep what we have
        } else if encoding.encode(text) == data {
            lastSeen = NoteFileAccess.fingerprint(data)
            settled()
        } else {
            problem = .changedElsewhere(data)
            keepDraft()
        }
    }

    // MARK: Answers to problems

    /// Save this version over the one from elsewhere.
    public func keepMine() async {
        guard case .changedElsewhere(let theirs) = problem else { return }
        lastSeen = NoteFileAccess.fingerprint(theirs)
        problem = nil
        await save()
    }

    /// Take the version from elsewhere; the unsaved changes here go.
    public func useTheirs() {
        guard case .changedElsewhere(let theirs) = problem else { return }
        if !show(theirs) { problem = .saveFailed("The other version can't be read as text.") }
    }

    public func switchToUTF8() async {
        encoding = .utf8
        problem = nil
        await save()
    }
}
