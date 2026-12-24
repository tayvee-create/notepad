import Foundation

/// Text that hasn't reached its file yet, kept on this device so it survives the app being closed.
public struct Draft: Codable, Equatable {
    public var id: UUID
    public var folder: String?          // where the note's file is; nil for a new note with no file yet
    public var file: String?
    public var text: String
    public var encoding: String
    public var lineEnding: String
    public var lastSeen: String?        // fingerprint of the file when it was last read or saved
    public var autoNamed: Bool

    public init(id: UUID, folder: String?, file: String?, text: String, encoding: TextEncoding,
                lineEnding: LineEnding, lastSeen: String?, autoNamed: Bool) {
        self.id = id
        self.folder = folder
        self.file = file
        self.text = text
        self.encoding = encoding.rawValue
        self.lineEnding = lineEnding.rawValue
        self.lastSeen = lastSeen
        self.autoNamed = autoNamed
    }
}

/// One small file per draft, in the app's own storage (never in the notes folder).
public final class DraftStore {
    private let folder: URL
    private let queue = DispatchQueue(label: "notepad.drafts", qos: .userInitiated)   // writes, in order

    public init(folder: URL) { self.folder = folder }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }

    /// `wait` returns only once it's safely on disk (for when the app may be about to stop).
    public func save(_ draft: Draft, wait: Bool = false) {
        let write = { [folder, file = file(draft.id)] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try JSONEncoder().encode(draft).write(to: file, options: .atomic)
            } catch { NSLog("Notepad: couldn't keep a draft: \(error)") }
        }
        if wait { queue.sync(execute: write) } else { queue.async(execute: write) }
    }

    public func remove(_ id: UUID) {
        queue.async { [file = file(id)] in try? FileManager.default.removeItem(at: file) }
    }

    public func all() -> [Draft] {
        queue.sync {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "json" }.compactMap { url in
                (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) }
            }
        }
    }
}
