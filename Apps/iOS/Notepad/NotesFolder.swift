import Foundation
import NotepadCore

/// The notes folder: chosen once with the system's folder picker, remembered with a bookmark, and
/// watched for changes by other apps and devices.
@MainActor final class NotesFolder: ObservableObject {
    enum Access: Equatable { case notChosen, ready(URL), unreachable }

    @Published private(set) var access: Access = .notChosen
    @Published private(set) var notes: [Note] = []
    @Published private(set) var isListing = false

    /// Passed to file coordination so our own saves aren't reported back to us.
    private(set) var presenter: FolderPresenter?
    var onFileChanged: (URL?) -> Void = { _ in }        // nil: something changed, not known what
    var onFileMoved: (URL, URL) -> Void = { _, _ in }

    private static let bookmarkKey = "notesFolderBookmark"
    private let library = NoteLibrary(fetchesFromCloud: true)
    private var scoped: URL?
    private var watcher: FileWatcher?
    private var reloadTask: Task<Void, Never>?
    private var generation = 0

    var url: URL? { if case .ready(let url) = access { return url } else { return nil } }

    init() { openRemembered() }

    /// Finds the remembered folder again. It can be missing for a while (iCloud Drive switched off, say).
    func openRemembered() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale), use(url) else {
            access = .unreachable
            return
        }
        if stale { remember(url) }
    }

    /// A folder just picked. False if it can't be used.
    func choose(_ url: URL) -> Bool {
        guard use(url) else { return false }
        remember(url)
        return true
    }

    private func remember(_ url: URL) {
        if let data = try? url.bookmarkData() { UserDefaults.standard.set(data, forKey: Self.bookmarkKey) }
    }

    private func use(_ url: URL) -> Bool {
        let granted = url.startAccessingSecurityScopedResource()
        guard (try? url.checkResourceIsReachable()) == true else {
            if granted { url.stopAccessingSecurityScopedResource() }
            return false
        }
        stopWatching()
        scoped?.stopAccessingSecurityScopedResource()
        scoped = granted ? url : nil
        notes = []
        access = .ready(url)
        startWatching()
        reload()
        return true
    }

    // MARK: Watching

    /// iOS wants apps to stop listening for file changes while they're in the background.
    func stopWatching() {
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
        watcher = nil
    }

    func startWatching() {
        guard presenter == nil, let url else { return }
        let presenter = FolderPresenter(folder: url)
        presenter.changed = { [weak self] file in
            Task { @MainActor in self?.setNeedsReload(); self?.onFileChanged(file) }
        }
        presenter.moved = { [weak self] from, to in
            Task { @MainActor in self?.setNeedsReload(); self?.onFileMoved(from, to) }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        self.presenter = presenter
        // Apps that don't tell the system they're writing are noticed this way.
        watcher = FileWatcher(url: url) { [weak self] in self?.setNeedsReload() }
    }

    // MARK: Listing

    /// Lists again in a moment (a burst of changes counts once).
    func setNeedsReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { self?.reload() }
        }
    }

    func reload() {
        guard let url else { return }
        generation += 1
        let wanted = generation
        isListing = true
        library.list(url) { [weak self] found in
            guard let self, self.generation == wanted else { return }
            self.isListing = false
            if self.notes != found { self.notes = found }
        }
    }

    /// Takes a note just deleted off the list at once, without waiting for the next listing.
    func removed(_ url: URL) {
        generation += 1                     // a listing under way may still have it
        notes.removeAll { $0.url.standardizedFileURL == url.standardizedFileURL }
        setNeedsReload()
    }

    func search(_ query: String) async -> [SearchHit] {
        await withCheckedContinuation { c in library.search(query, in: notes) { c.resume(returning: $0) } }
    }
}

/// Hears from the system when other apps or iCloud change something in the notes folder.
final class FolderPresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    var changed: (URL?) -> Void = { _ in }
    var moved: (URL, URL) -> Void = { _, _ in }

    init(folder: URL) { presentedItemURL = folder }

    func presentedItemDidChange() { changed(nil) }
    func presentedSubitemDidAppear(at url: URL) { changed(url) }
    func presentedSubitemDidChange(at url: URL) { changed(url) }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { moved(oldURL, newURL) }
}
