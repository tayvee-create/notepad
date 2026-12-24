import CryptoKit
import Foundation

/// Reads and writes note files with file coordination, so iCloud and other apps stay in step.
/// Everything here waits for the file (which can mean waiting for iCloud to download it), so call
/// it off the main thread.
public enum NoteFileAccess {
    public enum WriteResult: Equatable {
        case saved
        /// The file isn't as this app last saw it. Nothing was written; here is what it holds now.
        case changedElsewhere(Data)
    }

    /// Identifies a file's exact contents.
    public static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The file's bytes, downloaded from iCloud first if need be. nil if there's no such file.
    public static func read(_ url: URL, coordinator: NSFileCoordinator = NSFileCoordinator()) throws -> Data? {
        try coordinate(coordinator, url, writing: false) { try contents(of: $0) }
    }

    /// Writes the file, unless what's there now is neither what this app last saw (`expecting`, a
    /// fingerprint) nor already the same as `data`. The check and the write happen together, so
    /// another app can't slip a change in between. A file that has gone is put back.
    public static func write(_ data: Data, to url: URL, expecting: String?,
                             coordinator: NSFileCoordinator = NSFileCoordinator()) throws -> WriteResult {
        try coordinate(coordinator, url, writing: true) { url in
            guard let current = try contents(of: url) else {
                try data.write(to: url, options: .atomic)
                return .saved
            }
            if current == data { return .saved }
            guard fingerprint(current) == expecting else { return .changedElsewhere(current) }
            try replace(url, with: data)
            return .saved
        }
    }

    /// Swaps the new contents in whole (never half a file), keeping the file's tags and creation date.
    private static func replace(_ url: URL, with data: Data) throws {
        let fm = FileManager.default
        if let temp = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true) {
            defer { try? fm.removeItem(at: temp) }
            let new = temp.appendingPathComponent(url.lastPathComponent)
            if (try? data.write(to: new)) != nil, (try? fm.replaceItemAt(url, withItemAt: new)) != nil { return }
        }
        try data.write(to: url, options: .atomic)   // some storage providers don't do swaps
    }

    private static func contents(of url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// Turns NSFileCoordinator's error pointer and callback into a plain throwing call.
    private static func coordinate<T>(_ coordinator: NSFileCoordinator, _ url: URL, writing: Bool,
                                      work: (URL) throws -> T) throws -> T {
        var problem: NSError?
        var result: Result<T, Error>?
        if writing {
            coordinator.coordinate(writingItemAt: url, options: [], error: &problem) { url in result = Result { try work(url) } }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &problem) { url in result = Result { try work(url) } }
        }
        if let result { return try result.get() }
        throw problem ?? CocoaError(.userCancelled)
    }
}
