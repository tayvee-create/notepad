import AppKit
import NotepadCore

/// Restoring tabs, as Windows 11 Notepad does: quitting keeps every tab, unsaved text included,
/// and the next launch puts them back in their windows. Unsaved text is also written to disk a
/// moment after you stop typing, so it survives a crash or a forced quit too.
///
/// Kept in ~/Library/Application Support/wales.rowlands.notepad/Session: session.json lists the
/// windows and their tabs; each tab with unsaved changes has its text in a draft file beside it.
final class SessionStore {
    static let shared = SessionStore()

    /// Off in test runs and when the setting is off; then nothing is read or written.
    var isEnabled = false

    private struct Tab: Codable {
        var path: String?          // the tab's file, if it has one
        var draft: String?         // file name of its unsaved text, if it has unsaved changes
        var encoding: String
        var lineEnding: String
        var zoom: Int
        var selection: [Int]       // location, length
        var modified: Double?      // the file's date when its draft was taken (to spot changes made while quit)
    }
    private struct Window: Codable {
        var frame: String
        var selected: Int
        var tabs: [Tab]
    }
    private struct Session: Codable {
        var windows: [Window]      // front to back
    }

    private let queue = DispatchQueue(label: "notepad.session")   // file writes, in order
    private var saveWork: DispatchWorkItem?
    /// Set once the session is saved for quitting: AppKit then closes the documents, which mustn't
    /// be saved over it as "no tabs".
    private var savedForQuit = false

    private var folder: URL {
        // Testing aid: NOTEPAD_SESSION_DIR keeps a test run's session apart from your own.
        if let dir = ProcessInfo.processInfo.environment["NOTEPAD_SESSION_DIR"] { return URL(fileURLWithPath: dir, isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("wales.rowlands.notepad/Session", isDirectory: true)
    }
    private var sessionFile: URL { folder.appendingPathComponent("session.json") }

    // MARK: Saving

    /// After any change: save once things go quiet for a moment.
    func setNeedsSave() {
        guard isEnabled, !savedForQuit else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in _ = self?.save(wait: false) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Saves for quitting and waits for the files to be written; later changes (AppKit closing
    /// the documents) are ignored. False if it failed. Safe to call more than once.
    func saveForQuit() -> Bool {
        guard isEnabled else { return false }
        if savedForQuit { return true }
        saveWork?.cancel()
        savedForQuit = save(wait: true)
        if savedForQuit {
            // Still running a while later: the quit was cancelled (say, a log out another app stopped).
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.savedForQuit = false
                self?.setNeedsSave()
            }
        }
        return savedForQuit
    }

    /// Takes the state of every window and tab (on the main thread), then writes it in the background.
    private func save(wait: Bool) -> Bool {
        var windows: [Window] = []
        var drafts: [(name: String, text: String)] = []
        var seen = Set<ObjectIdentifier>()

        func tab(_ doc: NotepadDocument) -> Tab {
            seen.insert(ObjectIdentifier(doc))
            var draft: String?
            if doc.needsDraft {
                draft = doc.sessionID + ".txt"
                // Write it if the text changed, or if its file is missing for any reason.
                let missing = !FileManager.default.fileExists(atPath: self.folder.appendingPathComponent(draft!).path)
                if doc.draftOutOfDate || missing { drafts.append((draft!, doc.sessionText)); doc.draftOutOfDate = false }
            }
            let sel = doc.sessionSelection
            return Tab(path: doc.fileURL?.path, draft: draft, encoding: doc.sessionEncoding.rawValue,
                       lineEnding: doc.sessionLineEnding.rawValue, zoom: doc.sessionZoom,
                       selection: [sel.location, sel.length],
                       modified: draft == nil ? nil : doc.fileModificationDate?.timeIntervalSince1970)
        }

        // Windows front to back; each window's tabs in the order they're shown.
        for window in NSApp.orderedWindows where window.windowController is NotepadWindowController {
            let group = window.tabGroup?.windows ?? [window]
            let docs = group.compactMap { $0.windowController?.document as? NotepadDocument }
            guard let first = docs.first, !seen.contains(ObjectIdentifier(first)) else { continue }
            let selected = group.firstIndex { $0 === window.tabGroup?.selectedWindow } ?? 0
            windows.append(Window(frame: NSStringFromRect(window.frame), selected: selected, tabs: docs.map(tab)))
        }
        // Anything not found that way (a minimised window, say) still gets kept.
        for case let doc as NotepadDocument in NSDocumentController.shared.documents where !seen.contains(ObjectIdentifier(doc)) {
            let frame = doc.windowControllers.first?.window?.frame ?? .zero
            windows.append(Window(frame: NSStringFromRect(frame), selected: 0, tabs: [tab(doc)]))
        }

        let session = Session(windows: windows)
        let folder = self.folder, sessionFile = self.sessionFile
        var ok = true
        let write = {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for d in drafts {
                    try Data(d.text.utf8).write(to: folder.appendingPathComponent(d.name), options: .atomic)
                }
                let json = try JSONEncoder().encode(session)
                try json.write(to: sessionFile, options: .atomic)
                // Drafts no tab uses any more (saved or closed) go.
                let used = Set(session.windows.flatMap { $0.tabs.compactMap(\.draft) })
                for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                where file.hasSuffix(".txt") && !used.contains(file) {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
                }
            } catch {
                ok = false
                NSLog("Notepad: couldn't save the session: \(error)")
                // Write every draft again next time, in case one of these was lost.
                DispatchQueue.main.async {
                    for case let doc as NotepadDocument in NSDocumentController.shared.documents { doc.draftOutOfDate = true }
                }
            }
        }
        if wait { queue.sync(execute: write) } else { queue.async(execute: write) }
        return ok
    }

    /// Forgets the saved session (when the setting is turned off).
    func clear() {
        saveWork?.cancel()
        let folder = self.folder
        queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Restoring

    /// Opens the tabs from last time. Returns how many it opened.
    @discardableResult
    func restore() -> Int {
        guard isEnabled, let data = try? Data(contentsOf: sessionFile),
              let session = try? JSONDecoder().decode(Session.self, from: data) else { return 0 }
        var opened = 0
        var front: NSWindow?
        // Back to front, so the window that was in front ends up in front.
        for saved in session.windows.reversed() {
            var groupWindows: [NSWindow] = []
            for tab in saved.tabs {
                guard let doc = makeDocument(tab) else { continue }
                doc.makeWindowControllers()
                guard let window = doc.windowControllers.first?.window else { continue }
                window.tabbingMode = .disallowed      // placed by hand below, not by automatic tabbing
                if let last = groupWindows.last {
                    last.addTabbedWindow(window, ordered: .above)    // after the last one, keeping the order
                } else {
                    let frame = NSRectFromString(saved.frame)
                    if frame.width > 0, frame.height > 0 { window.setFrame(frame, display: false) }
                }
                doc.showWindows()
                window.tabbingMode = .preferred
                doc.restoreSelection(NSRange(location: tab.selection.first ?? 0, length: tab.selection.dropFirst().first ?? 0))
                groupWindows.append(window)
                opened += 1
            }
            if !groupWindows.isEmpty {
                let selected = groupWindows[min(max(saved.selected, 0), groupWindows.count - 1)]
                selected.makeKeyAndOrderFront(nil)
                front = selected
            }
        }
        front?.makeKeyAndOrderFront(nil)
        return opened
    }

    private func makeDocument(_ tab: Tab) -> NotepadDocument? {
        let dc = NSDocumentController.shared
        let draftText = tab.draft.flatMap { try? Data(contentsOf: folder.appendingPathComponent($0)) }
            .flatMap { String(data: $0, encoding: .utf8) }
        let url = tab.path.map { URL(fileURLWithPath: $0) }
        var doc: NotepadDocument?

        if let url, let type = try? dc.typeForContents(of: url) {
            doc = (try? dc.makeDocument(withContentsOf: url, ofType: type)) as? NotepadDocument
        }
        if doc == nil {
            // An untitled tab, or a file that's gone: only worth reopening if there's unsaved text.
            guard draftText != nil || url == nil,
                  let fresh = (try? dc.makeUntitledDocument(ofType: "public.plain-text")) as? NotepadDocument else { return nil }
            if let url, draftText != nil { fresh.fileURL = url; fresh.fileType = "public.plain-text" }   // Save puts the file back
            doc = fresh
        }
        guard let doc else { return nil }
        doc.restoreSession(text: draftText,
                           encoding: TextEncoding(rawValue: tab.encoding),
                           lineEnding: LineEnding(rawValue: tab.lineEnding),
                           zoom: tab.zoom)
        // Unsaved text over a file another app changed while Notepad was quit: let the usual
        // "changed by another app" question come up for it.
        if draftText != nil, let modified = tab.modified, doc.fileURL != nil {
            doc.fileModificationDate = Date(timeIntervalSince1970: modified)
        }
        dc.addDocument(doc)
        return doc
    }
}

/// Quitting keeps unsaved tabs for next time instead of asking about each one (when tab
/// restoring is on). Closing a single tab still asks.
final class NotepadDocumentController: NSDocumentController {
    override func reviewUnsavedDocuments(withAlertTitle title: String?, cancellable: Bool, delegate: Any?,
                                         didReviewAllSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        // Autosaving tabs are written first, so their files are up to date and nothing asks about them.
        for case let doc as NotepadDocument in documents { _ = doc.autosaveBeforeQuitting() }
        guard SessionStore.shared.isEnabled, SessionStore.shared.saveForQuit() else {
            return super.reviewUnsavedDocuments(withAlertTitle: title, cancellable: cancellable, delegate: delegate,
                                                didReviewAllSelector: didReviewAllSelector, contextInfo: contextInfo)
        }
        // Report back that everything is dealt with, so quitting goes ahead.
        guard let target = delegate as? NSObject, let selector = didReviewAllSelector else { return }
        typealias DidReviewAll = @convention(c) (NSObject, Selector, NSDocumentController, Bool, UnsafeMutableRawPointer?) -> Void
        let call = unsafeBitCast(target.method(for: selector), to: DidReviewAll.self)
        call(target, selector, self, true, contextInfo)
    }
}
