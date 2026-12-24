import Foundation

/// Calls back (on the main queue, after a short pause so a burst of writes counts once)
/// whenever the file at a path is written, replaced, moved or deleted. Apps that save by
/// writing a new file and swapping it in replace the file we were watching, so after a
/// delete or rename it starts watching the path again; while nothing is there it retries.
public final class FileWatcher {
    private let url: URL
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var retry: DispatchWorkItem?

    public init(url: URL, onChange: @escaping () -> Void) {
        self.url = url
        self.onChange = onChange
        watch()
    }

    deinit {
        source?.cancel()
        pending?.cancel()
        retry?.cancel()
    }

    private func watch() {
        source?.cancel()
        source = nil
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            // Nothing at the path (deleted, or mid-swap): look again in a moment.
            let work = DispatchWorkItem { [weak self] in self?.watch() }
            retry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .link, .revoke], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            if !src.data.isDisjoint(with: [.delete, .rename, .revoke]) {
                // The file we had open is gone from the path: watch whatever is there now.
                let work = DispatchWorkItem { [weak self] in self?.watch() }
                self.retry = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            }
            self.changed()
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
        if retry != nil { retry = nil; changed() }   // it came back (or was replaced): check it
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
}
