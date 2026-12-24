import Foundation
import UniformTypeIdentifiers

/// One text file in the notes folder, as the sidebar shows it.
public struct Note: Identifiable, Equatable {
    public let url: URL
    public let modified: Date
    public let snippet: String
    /// False while the file is only in iCloud, so its text can't be shown or searched yet.
    public let isDownloaded: Bool
    public var id: URL { url }

    public init(url: URL, modified: Date, snippet: String, isDownloaded: Bool = true) {
        self.isDownloaded = isDownloaded
        self.url = url
        self.modified = modified
        self.snippet = snippet
    }
}

/// One search result: the note, and the line of its text that matches (nil if only its name does).
public struct SearchHit: Identifiable, Equatable {
    public let note: Note
    public let line: String?
    public var id: URL { note.url }

    public init(note: Note, line: String?) {
        self.note = note
        self.line = line
    }

    public static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public static func words(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func find(_ word: String, in text: String) -> Range<String.Index>? {
        text.range(of: word, options: options)
    }

    /// Where the first match in a whole note is, to show it once the note opens.
    public static func firstMatch(of query: String, in text: String) -> NSRange? {
        words(query).map { (text as NSString).range(of: $0, options: options) }
            .filter { $0.location != NSNotFound }.min { $0.location < $1.location }
    }

    /// Every match in a result's line, to pick them out.
    public static func matches(of query: String, in line: AttributedString) -> [Range<AttributedString.Index>] {
        var found: [Range<AttributedString.Index>] = []
        for word in words(query) {
            var from = line.startIndex
            while from < line.endIndex, let r = line[from...].range(of: word, options: options) {
                found.append(r)
                from = r.upperBound
            }
        }
        return found
    }

    /// The line holding the earliest match, trimmed to a short stretch around it.
    public static func line(in text: String, words: [String]) -> String? {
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

/// Lists and searches the notes in a folder, off the main thread.
public final class NoteLibrary {
    private let reader = DispatchQueue(label: "notepad.notes", qos: .userInitiated)
    private static let limit = 500

    private let fetchesFromCloud: Bool

    /// `fetchesFromCloud`: list files that are only in iCloud straight away, without their text, and
    /// ask for them to be downloaded, rather than waiting for each one.
    public init(fetchesFromCloud: Bool = false) { self.fetchesFromCloud = fetchesFromCloud }

    /// The notes in a folder, newest first; called back on the main thread.
    public func list(_ folder: URL, done: @escaping ([Note]) -> Void) {
        reader.async { [fetchesFromCloud] in
            let found = Self.scan(folder, fetchesFromCloud: fetchesFromCloud)
            DispatchQueue.main.async { done(found) }
        }
    }

    /// Text files only, newest first.
    private static func scan(_ folder: URL, fetchesFromCloud: Bool) -> [Note] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .contentTypeKey]
            + (fetchesFromCloud ? [.ubiquitousItemDownloadingStatusKey, .isHiddenKey] : [])
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: fetchesFromCloud ? [] : [.skipsHiddenFiles])) ?? []
        var notes: [Note] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            if let real = NoteFiles.cloudFile(forPlaceholder: url) {
                guard fetchesFromCloud, let type = UTType(filenameExtension: real.pathExtension),
                      type.conforms(to: .text), !type.conforms(to: .rtf) else { continue }
                notes.append(Note(url: real, modified: v.contentModificationDate ?? .distantPast, snippet: "", isDownloaded: false))
                continue
            }
            guard !(fetchesFromCloud && v.isHidden == true), let type = v.contentType, type.conforms(to: .text), !type.conforms(to: .rtf) else { continue }
            notes.append(Note(url: url, modified: v.contentModificationDate ?? .distantPast, snippet: "",
                              isDownloaded: !fetchesFromCloud || v.ubiquitousItemDownloadingStatus != .notDownloaded))
        }
        notes.sort { $0.modified > $1.modified }
        return notes.prefix(limit).map { note in
            guard note.isDownloaded else {
                try? FileManager.default.startDownloadingUbiquitousItem(at: note.url)
                return note
            }
            return Note(url: note.url, modified: note.modified, snippet: snippet(note.url))
        }
    }

    // MARK: Search

    /// File text by URL, kept until the file changes, so searching as you type stays quick.
    /// Only touched on the `reader` queue.
    private var textCache: [URL: (modified: Date, text: String)] = [:]
    private static let searchReadLimit = 4_000_000     // bytes read from one file when searching

    /// Notes whose name or text contains every word of the query (any case, any accents),
    /// newest first, each with the line where the text first matches. Called back on the main thread.
    public func search(_ query: String, in notes: [Note], done: @escaping ([SearchHit]) -> Void) {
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
        guard note.isDownloaded else { return "" }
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
