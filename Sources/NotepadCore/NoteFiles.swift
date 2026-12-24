import Foundation

/// Naming, renaming and copying notes, the same way on every device.
public enum NoteFiles {
    /// A file name from a note's first line with any text: "House" → "House.txt" ("House 2.txt"
    /// if that's taken), or nil if the note is blank or there's no default folder.
    public static func newNoteURL(for text: String, in folder: URL?, keeping current: URL? = nil) -> URL? {
        guard let folder, let name = noteName(for: text) else { return nil }
        for n in 1...999 {
            let url = folder.appendingPathComponent(n == 1 ? "\(name).txt" : "\(name) \(n).txt")
            if url.standardizedFileURL == current?.standardizedFileURL { return url }
            if !isTaken(url) { return url }
        }
        return nil
    }

    /// Whether there's a file at this address, counting one that's only in iCloud so far.
    private static func isTaken(_ url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: placeholder.path)
    }

    /// Older systems stand a hidden ".House.txt.icloud" in for a file that's only in iCloud:
    /// the address of the file it stands for, or nil if it isn't one of those.
    static func cloudFile(forPlaceholder url: URL) -> URL? {
        let name = url.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7)))
    }

    /// The first line with any text, made safe for a file name and kept short.
    public static func noteName(for text: String) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        var name = String(line.map { "/:\\".contains($0) || $0.isNewline || $0.asciiValue.map { $0 < 32 } == true ? "-" : $0 })
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > 60 { name = String(name.prefix(60)) }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// The name to rename to: tidied, with the old extension if none was typed. Nil if it can't be used.
    public static func newName(_ typed: String, for url: URL) -> String? {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains(":"), !name.hasPrefix(".") else { return nil }
        if (name as NSString).pathExtension.isEmpty, !url.pathExtension.isEmpty { name += "." + url.pathExtension }
        return name
    }

    /// Moves a file with file coordination (so iCloud and other apps hear of it). A change of
    /// capitals only goes by way of a temporary name, since the disk treats both names as one.
    public static func moveFile(_ url: URL, to target: URL, caseOnly: Bool) throws {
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

    /// "House copy.txt", then "House copy 2.txt" and so on, as Finder names them.
    public static func copyURL(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        var n = 1
        while true {
            let name = n == 1 ? "\(base) copy\(ext)" : "\(base) copy \(n)\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !isTaken(candidate) { return candidate }
            n += 1
        }
    }
}
