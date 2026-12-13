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

/// What one window's sidebar needs to know: which file its front tab shows.
final class SidebarState: ObservableObject {
    @Published var currentFile: URL?
    var open: (URL) -> Void = { _ in }
}

/// The notes sidebar: a card for each file in the notes folder with its name, date and time,
/// and its first lines. Click a card to open it (or go to its tab).
struct NotesSidebarView: View {
    @ObservedObject var notes = NotesFolder.shared
    @ObservedObject var state: SidebarState
    @State private var problem: String?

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
            Divider()
            if notes.folder == nil {
                emptyState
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
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: notes.isDefault && notes.folder?.path.contains("com~apple~CloudDocs") == true ? "icloud" : "folder")
                .foregroundStyle(.secondary)
            Text(notes.folder?.lastPathComponent ?? "Notes")
                .font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer()
            if notes.folder != nil {
                Text("\(notes.notes.count)").font(.caption).foregroundStyle(.secondary)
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

    private func card(_ note: Note) -> some View {
        let current = state.currentFile?.standardizedFileURL == note.url.standardizedFileURL
        return VStack(alignment: .leading, spacing: 3) {
            Text(note.url.lastPathComponent)
                .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Text(Self.dateFormat.string(from: note.modified))
                .font(.system(size: 11)).foregroundStyle(current ? Color.white.opacity(0.85) : .secondary)
            if !note.snippet.isEmpty {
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
        .onTapGesture { state.open(note.url) }
        .help(note.url.path)
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([note.url]) }
        }
    }
}
