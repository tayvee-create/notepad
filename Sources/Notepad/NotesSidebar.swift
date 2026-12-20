import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One text file in the notes folder, as the sidebar shows it.
struct Note: Identifiable, Equatable {
    let url: URL
    let modified: Date
    let snippet: String
    var id: URL { url }
}

/// The notes folder: the default folder from Settings (e.g. iCloud Drive › Notepad) or, if none
/// is set, the folder of the file in the front tab. Watched for changes and shared by every
/// window's sidebar.
final class NotesFolder: ObservableObject {
    static let shared = NotesFolder()

    @Published private(set) var folder: URL?
    @Published private(set) var notes: [Note] = []
    /// True when the folder is the Settings default (so the sidebar can offer to set one when it isn't).
    @Published private(set) var isDefault = false

    private var source: DispatchSourceFileSystemObject?
    private var reloadWork: DispatchWorkItem?
    private let reader = DispatchQueue(label: "notepad.notes", qos: .userInitiated)
    private var generation = 0
    private static let limit = 500

    private init() {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard (note.object as? NSWindow)?.windowController is NotepadWindowController else { return }
            self?.update()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setNeedsReload()      // files may have changed in other apps meanwhile
        }
    }

    /// Picks the folder again (after Settings change, or another tab comes to the front).
    func update() {
        let keyDoc = (NSApp.keyWindow?.windowController?.document ?? NSApp.mainWindow?.windowController?.document) as? NSDocument
        let fallback = keyDoc?.fileURL?.deletingLastPathComponent()
        let chosen = SaveLocation.usableFolder ?? fallback ?? (SaveLocation.usableFolder == nil ? folder : nil)
        isDefault = SaveLocation.usableFolder != nil
        guard chosen?.standardizedFileURL != folder?.standardizedFileURL else { return }
        folder = chosen
        watch()
        notes = []
        setNeedsReload(after: 0)
    }

    /// Lists the folder again a moment from now (a burst of changes counts once).
    func setNeedsReload(after delay: Double = 0.3) {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func watch() {
        source?.cancel()
        source = nil
        guard let folder else { return }
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        src.setEventHandler { [weak self] in self?.setNeedsReload() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    /// Reads the folder off the main thread: newest first, text files only.
    private func reload() {
        guard let folder else { notes = []; return }
        generation += 1
        let wanted = generation
        reader.async { [weak self] in
            let found = Self.scan(folder)
            DispatchQueue.main.async {
                guard let self, self.generation == wanted, self.folder == folder else { return }
                if self.notes != found { self.notes = found }
            }
        }
    }

    private static func scan(_ folder: URL) -> [Note] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .contentTypeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        var notes: [Note] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  let type = v.contentType, type.conforms(to: .text), !type.conforms(to: .rtf) else { continue }
            notes.append(Note(url: url, modified: v.contentModificationDate ?? .distantPast, snippet: ""))
        }
        notes.sort { $0.modified > $1.modified }
        return notes.prefix(limit).map { Note(url: $0.url, modified: $0.modified, snippet: snippet($0.url)) }
    }

    // MARK: Search

    /// File text by URL, kept until the file changes, so searching as you type stays quick.
    /// Only touched on the `reader` queue.
    private var textCache: [URL: (modified: Date, text: String)] = [:]
    private static let searchReadLimit = 4_000_000     // bytes read from one file when searching

    /// Notes whose name or text contains every word of the query (any case, any accents),
    /// newest first, each with the line where the text first matches. Called back on the main thread.
    func search(_ query: String, in notes: [Note], done: @escaping ([SearchHit]) -> Void) {
        let words = SearchHit.words(query)
        guard !words.isEmpty else { return done([]) }
        reader.async { [weak self] in
            guard let self else { return }
            var hits: [SearchHit] = []
            for note in notes {
                let text = self.text(of: note)
                let name = note.url.lastPathComponent
                guard words.allSatisfy({ SearchHit.find($0, in: name) != nil || SearchHit.find($0, in: text) != nil })
                else { continue }
                hits.append(SearchHit(note: note, line: SearchHit.line(in: text, words: words)))
            }
            // Forget files that have gone.
            let present = Set(notes.map(\.url))
            self.textCache = self.textCache.filter { present.contains($0.key) }
            DispatchQueue.main.async { done(hits) }
        }
    }

    private func text(of note: Note) -> String {
        if let hit = textCache[note.url], hit.modified == note.modified { return hit.text }
        guard let handle = try? FileHandle(forReadingFrom: note.url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: Self.searchReadLimit)) ?? Data()
        let text = TextEncoding.decode(data)?.0 ?? String(decoding: data, as: UTF8.self)
        textCache[note.url] = (note.modified, text)
        return text
    }

    /// The first few lines of a file, for its card.
    private static func snippet(_ url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 2048)) ?? Data()
        var text: String
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xEF, 0xBB, 0xBF]) {
            text = TextEncoding.decode(data.count % 2 == 0 || data.starts(with: [0xEF]) ? data : data.dropLast())?.0 ?? ""
        } else {
            text = String(decoding: data, as: UTF8.self)   // a character cut off at the end just shows as �
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.prefix(3).joined(separator: "\n")
    }
}

/// One search result: the note, and the line of its text that matches (nil if only its name does).
struct SearchHit: Identifiable, Equatable {
    let note: Note
    let line: String?
    var id: URL { note.url }

    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    static func words(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func find(_ word: String, in text: String) -> Range<String.Index>? {
        text.range(of: word, options: options)
    }

    /// The line holding the earliest match, trimmed to a short stretch around it.
    static func line(in text: String, words: [String]) -> String? {
        guard let first = words.compactMap({ find($0, in: text) }).min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        let lineRange = text.lineRange(for: first)
        var line = String(text[lineRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Long line: keep about 40 characters before the match.
        let offset = text.distance(from: lineRange.lowerBound, to: first.lowerBound)
        if offset > 40, line.count > 90 {
            line = "…" + line.dropFirst(offset - 30)
        }
        return String(line.prefix(160))
    }
}

/// What one window's sidebar needs to know: which file its front tab shows.
final class SidebarState: ObservableObject {
    @Published var currentFile: URL?
    /// Bumped by Edit › Search All Notes to put the cursor in the search box.
    @Published var focusSearch = 0
    /// Opens a note (or goes to its tab); with a search, shows the first match in it.
    var open: (URL, String?) -> Void = { _, _ in }
}

/// The notes sidebar: a card for each file in the notes folder with its name, date and time,
/// and its first lines. Click a card to open it (or go to its tab).
struct NotesSidebarView: View {
    @ObservedObject var notes = NotesFolder.shared
    @ObservedObject var state: SidebarState
    @State private var problem: String?
    @State private var query = ""
    @State private var hits: [SearchHit]?      // nil while not searching (or the search is still running)
    @FocusState private var searchFocused: Bool

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true     // "Today at 18:20"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            header
            if notes.folder != nil { searchField }
            Divider()
            if notes.folder == nil {
                emptyState
            } else if searching {
                if let hits, hits.isEmpty {
                    Spacer()
                    Text("No notes contain “\(query.trimmingCharacters(in: .whitespaces))”.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.callout).padding()
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(hits ?? []) { hit in card(hit.note, matchLine: hit.line) }
                        }
                        .padding(8)
                    }
                }
            } else if notes.notes.isEmpty {
                Spacer()
                Text("No notes here yet.\nSave a file in this folder and it shows up here.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.callout).padding()
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(notes.notes) { note in card(note) }
                    }
                    .padding(8)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        // Search as you type (after a short pause), and again when the notes change.
        .task(id: SearchKey(query: query, notes: notes.notes)) {
            guard searching else { hits = nil; return }
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let asked = query
            NotesFolder.shared.search(asked, in: notes.notes) { found in
                if asked == query { hits = found }
            }
        }
        .onChange(of: state.focusSearch) { _ in searchFocused = true }
    }

    private var searching: Bool { !SearchHit.words(query).isEmpty }

    private struct SearchKey: Equatable {
        let query: String
        let notes: [Note]
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 12))
            TextField("Search all notes", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($searchFocused)
                .onExitCommand { query = "" }
                .onSubmit { if let first = hits?.first { state.open(first.note.url, query) } }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear the search")
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(searchFocused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: searchFocused ? 1.5 : 0.5))
        .padding(.horizontal, 8).padding(.bottom, 8)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: notes.isDefault && notes.folder?.path.contains("com~apple~CloudDocs") == true ? "icloud" : "folder")
                .foregroundStyle(.secondary)
            Text(notes.folder?.lastPathComponent ?? "Notes")
                .font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer()
            if notes.folder != nil {
                Text("\(searching ? (hits?.count ?? 0) : notes.notes.count)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .help(notes.folder.map { SaveLocation.describe($0) } ?? "")
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Text("Choose a folder for your notes").font(.headline)
            Text("New files are saved there, and they all show up here.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.callout)
            Button("Use iCloud Drive") {
                do { try SaveLocation.useICloudDrive(); NotesFolder.shared.update() }
                catch { problem = error.localizedDescription }
            }
            Button("Choose Folder…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.prompt = "Use This Folder"
                if panel.runModal() == .OK, let url = panel.url { SaveLocation.folder = url; NotesFolder.shared.update() }
            }
            if let problem { Text(problem).foregroundStyle(.red).font(.caption).multilineTextAlignment(.center) }
            Spacer()
        }
        .padding()
    }

    /// A search result's line, with the words searched for picked out.
    private func highlighted(_ line: String, current: Bool) -> AttributedString {
        var out = AttributedString(line)
        for word in SearchHit.words(query) {
            var from = out.startIndex
            while from < out.endIndex, let r = out[from...].range(of: word, options: SearchHit.options) {
                out[r].font = .system(size: 11, weight: .bold, design: .monospaced)
                if !current { out[r].foregroundColor = .primary; out[r].backgroundColor = Color.yellow.opacity(0.35) }
                from = r.upperBound
            }
        }
        return out
    }

    private func card(_ note: Note, matchLine: String? = nil) -> some View {
        let current = state.currentFile?.standardizedFileURL == note.url.standardizedFileURL
        return VStack(alignment: .leading, spacing: 3) {
            Text(note.url.lastPathComponent)
                .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Text(Self.dateFormat.string(from: note.modified))
                .font(.system(size: 11)).foregroundStyle(current ? Color.white.opacity(0.85) : .secondary)
            if let matchLine {
                Text(highlighted(matchLine, current: current))
                    .font(.system(size: 11, design: .monospaced)).lineLimit(3)
                    .foregroundStyle(current ? Color.white.opacity(0.85) : .secondary)
                    .padding(.top, 2)
            } else if !note.snippet.isEmpty {
                Text(note.snippet)
                    .font(.system(size: 11, design: .monospaced)).lineLimit(3)
                    .foregroundStyle(current ? Color.white.opacity(0.85) : .secondary)
                    .padding(.top, 2)
            }
        }
        .foregroundStyle(current ? Color.white : .primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8)
            .fill(current ? Color.accentColor : Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor), lineWidth: current ? 0 : 0.5))
        .contentShape(Rectangle())
        .onTapGesture { state.open(note.url, searching ? query : nil) }
        .help(note.url.path)
        .contextMenu {
            Button("Open") { state.open(note.url, searching ? query : nil) }
            Divider()
            Button("Rename…") { NoteActions.rename(note.url) }
            Button("Duplicate") { NoteActions.duplicate(note.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([note.url]) }
            Divider()
            Button("Move to Trash") { NoteActions.trash(note.url) }
        }
    }
}

/// The sidebar's right-click commands. Each one also looks after a tab that has the note open.
enum NoteActions {
    private static var window: NSWindow? { NSApp.keyWindow ?? NSApp.mainWindow }

    private static func openDocument(_ url: URL) -> NSDocument? {
        NSDocumentController.shared.documents.first { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }
    }

    private static func tell(_ message: String, _ detail: String = "") {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: Rename

    static func rename(_ url: URL) {
        let alert = NSAlert()
        alert.messageText = "Rename “\(url.lastPathComponent)”"
        alert.informativeText = "New name:"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = url.lastPathComponent
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            perform(rename: url, to: field.stringValue)
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
        // Select the name without its extension, as Finder does.
        DispatchQueue.main.async {
            let base = (url.deletingPathExtension().lastPathComponent as NSString).length
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: base)
        }
    }

    /// The name to rename to: tidied, with the old extension if none was typed. Nil if it can't be used.
    static func newName(_ typed: String, for url: URL) -> String? {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains(":"), !name.hasPrefix(".") else { return nil }
        if (name as NSString).pathExtension.isEmpty, !url.pathExtension.isEmpty { name += "." + url.pathExtension }
        return name
    }

    static func perform(rename url: URL, to typed: String) {
        guard let name = newName(typed, for: url) else {
            return tell("“\(typed)” can't be used as a name.", "Names can't be empty, start with a full stop, or contain / or :.")
        }
        guard name != url.lastPathComponent else { return }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        let sameFile = name.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame   // just a change of capitals
        if !sameFile, FileManager.default.fileExists(atPath: target.path) {
            return tell("There's already a note called “\(name)”.", "Choose a different name.")
        }
        if let doc = openDocument(url) as? NotepadDocument {
            doc.renameFile(to: target) { error in
                if let error { tell("“\(url.lastPathComponent)” couldn't be renamed.", error.localizedDescription) }
                NotesFolder.shared.setNeedsReload()
            }
            return
        }
        do {
            try moveFile(url, to: target, caseOnly: sameFile)
        } catch {
            tell("“\(url.lastPathComponent)” couldn't be renamed.", error.localizedDescription)
        }
        NotesFolder.shared.setNeedsReload()
    }

    /// Moves a file with file coordination (so iCloud and other apps hear of it). A change of
    /// capitals only goes by way of a temporary name, since the disk treats both names as one.
    static func moveFile(_ url: URL, to target: URL, caseOnly: Bool) throws {
        var failure: Error?
        var coordError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forMoving,
                                                         writingItemAt: target, options: .forReplacing,
                                                         error: &coordError) { from, to in
            do {
                if caseOnly {
                    let temp = from.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
                    try FileManager.default.moveItem(at: from, to: temp)
                    try FileManager.default.moveItem(at: temp, to: to)
                } else {
                    try FileManager.default.moveItem(at: from, to: to)
                }
            } catch { failure = error }
        }
        if let error = coordError ?? failure { throw error }
    }

    // MARK: Duplicate

    /// "House copy.txt", then "House copy 2.txt" and so on, as Finder names them.
    static func copyURL(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        var n = 1
        while true {
            let name = n == 1 ? "\(base) copy\(ext)" : "\(base) copy \(n)\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    static func duplicate(_ url: URL) {
        // An open note with unsaved changes: copy what's on screen, not the older file.
        if let doc = openDocument(url) as? NotepadDocument, doc.isDocumentEdited {
            doc.autosaveNow()
        }
        do {
            try FileManager.default.copyItem(at: url, to: copyURL(for: url))
        } catch {
            tell("“\(url.lastPathComponent)” couldn't be duplicated.", error.localizedDescription)
        }
        NotesFolder.shared.setNeedsReload()
    }

    // MARK: Move to Trash

    static func trash(_ url: URL) {
        let doc = openDocument(url)
        guard doc?.isDocumentEdited == true else { return moveToTrash(url, closing: doc) }
        // Open with unsaved changes: they'd be lost, so ask first.
        let alert = NSAlert()
        alert.messageText = "“\(url.lastPathComponent)” has unsaved changes."
        alert.informativeText = "Move it to the Trash anyway? Its tab closes and the unsaved changes are lost."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { moveToTrash(url, closing: doc) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
    }

    private static func moveToTrash(_ url: URL, closing doc: NSDocument?) {
        doc?.close()                    // its tab goes; otherwise it would keep editing the file in the Trash
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            tell("“\(url.lastPathComponent)” couldn't be moved to the Trash.", error.localizedDescription)
        }
        NotesFolder.shared.setNeedsReload()
    }
}
