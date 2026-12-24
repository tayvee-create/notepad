import AppKit
import SwiftUI

final class NotepadDocument: NSDocument, NSTextViewDelegate, NSTextStorageDelegate {
    private var text = ""
    private var encoding: TextEncoding = .utf8
    /// The file's main line break: what Return and pasted text use. The text keeps the file's own
    /// breaks as they are (mixed ones and stray CRs too) until you pick a style in the status bar.
    private var lineEnding: LineEnding = .lf {
        didSet { (textView as? NotepadTextView)?.lineBreak = lineEnding.characters }
    }
    private var textView: NSTextView!
    private var scrollView: NSScrollView!
    private var split: NSSplitView!               // text on the left, Markdown preview on the right
    private var outer: NSSplitView!               // notes sidebar on the left, then `split`
    private var sidebar: NSView!
    private let sidebarState = SidebarState()
    private var preview: MarkdownPreview?         // made the first time it's shown
    private var previewWork: DispatchWorkItem?
    private var statusBar: StatusBar!
    private var formatBar: FormatBar!
    private var editedSinceAlign: NSRange?     // text changed since its tables were last lined up
    private var ruler: LineNumberRuler!
    private let lines = LineIndex()
    private var statusPending = false
    /// Word and character totals, refreshed after typing pauses (counting is slow in big files).
    private var totals: (words: Int, chars: Int)?
    private var countWork: DispatchWorkItem?
    /// Counts for the current selection; big selections are counted after a pause.
    private var selectionTotals: (range: NSRange, words: Int, chars: Int)?
    private var selectionWork: DispatchWorkItem?

    /// This tab's zoom, in percent (100 = the chosen font size). Not saved: each tab starts at 100%.
    private var zoom = 100
    static let zoomSteps = [10, 25, 50, 75, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400, 500]
    static let zoomRange = 10...500
    private var pinchStartZoom: Int?

    override class var autosavesInPlace: Bool { false }

    // MARK: Window

    override func makeWindowControllers() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 240, height: 160)
        window.tabbingMode = .preferred          // new documents open as tabs
        window.tabbingIdentifier = "NotepadDocument"
        window.isRestorable = false              // tabs come back through SessionStore instead

        scrollView = NSScrollView(frame: window.contentView!.bounds)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder

        let tv = NotepadTextView(usingTextLayoutManager: false)
        let layout = InvisiblesLayoutManager()
        layout.showsInvisibles = Settings.showInvisibles
        tv.textContainer?.replaceLayoutManager(layout)
        tv.frame = scrollView.bounds
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = Settings.autoCorrect
        tv.isContinuousSpellCheckingEnabled = Settings.spellCheck
        tv.isGrammarCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.textContainerInset = NSSize(width: 2, height: 2)
        tv.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        // System colours: white in Light Mode, dark in Dark Mode, switching live.
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.insertionPointColor = .textColor
        scrollView.backgroundColor = .textBackgroundColor
        tv.font = zoomedFont
        tv.string = text
        tv.textColor = .textColor
        tv.typingAttributes[.foregroundColor] = NSColor.textColor
        tv.delegate = self
        tv.lineBreak = lineEnding.characters
        tv.onPinch = { [weak self] scale, phase in self?.pinched(scale, phase) }
        tv.onZoomStep = { [weak self] step in step > 0 ? self?.zoomIn(nil) : self?.zoomOut(nil) }
        textView = tv

        scrollView.documentView = tv

        alignTables()
        lines.rebuild(tv.textStorage!.mutableString)
        ruler = LineNumberRuler(textView: tv, scrollView: scrollView, lines: lines)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = Settings.lineNumbers
        tv.textStorage?.delegate = self     // keeps `lines` up to date edit by edit

        // Content = text area on top, status bar along the bottom.
        let content = NSView(frame: window.contentView!.bounds)
        statusBar = StatusBar(frame: NSRect(x: 0, y: 0, width: content.bounds.width, height: StatusBar.height))
        statusBar.autoresizingMask = [.width, .maxYMargin]
        split = NSSplitView(frame: content.bounds)
        split.isVertical = true
        split.dividerStyle = .thin
        split.autoresizingMask = [.width, .height]
        split.addArrangedSubview(scrollView)
        // Notes sidebar on the left; it keeps its width as the window resizes.
        outer = NSSplitView(frame: content.bounds)
        outer.isVertical = true
        outer.dividerStyle = .thin
        outer.autoresizingMask = [.width, .height]
        sidebarState.currentFile = fileURL
        sidebarState.open = { url, query in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, error in
                if let error { NSApp.presentError(error) }
                if let query, let doc = doc as? NotepadDocument {
                    DispatchQueue.main.async { doc.reveal(query) }
                }
            }
        }
        sidebar = NSHostingView(rootView: NotesSidebarView(state: sidebarState))
        sidebar.frame = NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: content.bounds.height)
        sidebar.isHidden = true                    // shown by applySidebar, which also sets the divider
        outer.addArrangedSubview(sidebar)
        outer.addArrangedSubview(split)
        outer.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        outer.setHoldingPriority(NSLayoutConstraint.Priority(250), forSubviewAt: 1)
        formatBar = FormatBar(frame: NSRect(x: 0, y: content.bounds.height - FormatBar.height,
                                            width: content.bounds.width, height: FormatBar.height))
        formatBar.autoresizingMask = [.width, .minYMargin]
        formatBar.setTarget(self)
        content.addSubview(outer)
        content.addSubview(statusBar)
        content.addSubview(formatBar)
        window.contentView = content
        applyStatusBar(Settings.statusBar)
        applyFormatBar()
        applySidebar()
        applyPreview()
        applyWordWrap(Settings.wordWrap)

        window.addTitlebarAccessoryViewController(titlebarButtons())
        let controller = NotepadWindowController(window: window)
        addWindowController(controller)
        controller.startTintingTitleBar()

        if let last = NSApp.windows.filter({ $0 !== window && $0.isVisible }).last {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
        } else {
            window.setFrameAutosaveName("NotepadWindow")
            if window.frame.origin == .zero { window.center() }
        }
        statusBar.lineEnding.target = self
        statusBar.lineEnding.action = #selector(chooseLineEnding(_:))
        statusBar.encoding.target = self
        statusBar.encoding.action = #selector(chooseEncoding(_:))
        statusBar.zoom.target = self
        statusBar.zoom.action = #selector(chooseZoom(_:))

        window.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        if fileURL != nil, !isRestored, text.hasPrefix(".LOG") { appendLogTimeStamp() }
        updateStatus()
        watchFile()
        // Coming back to a tab: has another app changed its file meanwhile?
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                             queue: .main) { [weak self] _ in self?.checkForOutsideChange() }
        // Leaving a tab (or the app): autosave it now rather than in a moment.
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                                queue: .main) { [weak self] _ in self?.autosaveNow() }
    }

    /// Windows Notepad's .LOG trick: a file starting with .LOG gets the time and date added at the end on opening.
    private func appendLogTimeStamp() {
        let end = (textView.string as NSString).length
        let br = lineEnding.characters   // the file's own line break, so the stamp doesn't mix styles
        // As Windows: a line break, then the stamp (a blank line if the file already ended with one).
        textView.setSelectedRange(NSRange(location: end, length: 0))
        textView.insertText(br + Self.timeDateString() + br, replacementRange: NSRange(location: end, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    static func timeDateString() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm dd/MM/yyyy"
        return f.string(from: Date())
    }

    private func applyStatusBar(_ show: Bool) {
        guard let content = outer?.superview else { return }
        statusBar.isHidden = !show
        layoutContent(content)
        if show { updateStatus() }
    }

    /// The text area fills what the status bar (bottom) and formatting toolbar (top) leave.
    private func layoutContent(_ content: NSView) {
        let bottom = statusBar.isHidden ? 0 : StatusBar.height
        let top = (formatBar?.isHidden ?? true) ? 0 : FormatBar.height
        outer.frame = NSRect(x: 0, y: bottom, width: content.bounds.width, height: content.bounds.height - bottom - top)
    }

    /// Ln/Col, word and character counts (with "x of y" for a selection), line ending and encoding.
    private func updateStatus() {
        guard let tv = textView, let bar = statusBar, !bar.isHidden else { return }
        let s = tv.textStorage!.mutableString    // no copy of the whole text
        let sel = tv.selectedRange()
        let caret = min(sel.location, s.length)

        let lineIndex = lines.index(for: caret)
        let line = lineIndex + 1
        let lineStart = lines.starts[lineIndex]
        let col = (s.substring(with: NSRange(location: lineStart, length: caret - lineStart)) as String).count + 1

        if totals == nil { totals = Self.count(tv.string) }
        let (totalWords, totalChars) = totals!
        let charNoun = totalChars == 1 ? "character" : "characters"
        let wordNoun = totalWords == 1 ? "word" : "words"
        let n = Self.number
        if sel.length > 0 {
            if let cached = selectionTotals, cached.range == sel {
                bar.counts.stringValue = "\(n(cached.words)) of \(n(totalWords)) \(wordNoun), \(n(cached.chars)) of \(n(totalChars)) \(charNoun)"
            } else if sel.length < 200_000 {
                let selected = Self.count(s.substring(with: sel))
                selectionTotals = (sel, selected.words, selected.chars)
                bar.counts.stringValue = "\(n(selected.words)) of \(n(totalWords)) \(wordNoun), \(n(selected.chars)) of \(n(totalChars)) \(charNoun)"
            } else {
                // Big selection: count once the selection stops changing.
                bar.counts.stringValue = "Counting… of \(n(totalWords)) \(wordNoun)"
                selectionWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, let tv = self.textView, tv.selectedRange() == sel,
                          NSMaxRange(sel) <= tv.textStorage!.length else { return }
                    let selected = Self.count(tv.textStorage!.mutableString.substring(with: sel))
                    self.selectionTotals = (sel, selected.words, selected.chars)
                    self.updateStatus()
                }
                selectionWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
            }
        } else {
            bar.counts.stringValue = "\(n(totalWords)) \(wordNoun), \(n(totalChars)) \(charNoun)"
        }
        bar.position.stringValue = "Ln \(line), Col \(col)"
        bar.lineEnding.setText(lineEnding.rawValue)
        bar.encoding.setText(encoding.rawValue)
        bar.zoom.setText("\(zoom)%")
    }

    private static let numberFormat: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()
    private static func number(_ v: Int) -> String { numberFormat.string(from: NSNumber(value: v)) ?? "\(v)" }

    private static func count(_ str: String) -> (words: Int, chars: Int) {
        var words = 0
        str.enumerateSubstrings(in: str.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in words += 1 }
        return (words, str.count)
    }

    /// Ln/Col and counts once per pass of the run loop, however many edits and selection changes came in.
    private func setNeedsStatus() {
        guard !statusPending else { return }
        statusPending = true
        DispatchQueue.main.async { [weak self] in
            self?.statusPending = false
            self?.updateStatus()
        }
    }

    /// After an edit: recount at once in small files; in big ones, wait until typing pauses
    /// (until then the status bar shows the previous totals).
    private func textChanged() {
        draftOutOfDate = true
        SessionStore.shared.setNeedsSave()
        scheduleAutosave()
        countWork?.cancel()
        selectionTotals = nil
        if (textView.textStorage?.length ?? 0) < 200_000 {
            totals = nil
        } else {
            let work = DispatchWorkItem { [weak self] in
                self?.totals = nil
                self?.updateStatus()
            }
            countWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
        ruler?.refresh()
        setNeedsStatus()
        previewTextChanged()
    }

    // MARK: Line ending and encoding pickers (status bar)

    @objc func chooseLineEnding(_ sender: NSButton) {
        popUpChoices(LineEnding.allCases.map(\.rawValue), current: lineEnding.rawValue,
                     action: #selector(setLineEnding(_:)), from: sender)
    }

    @objc func chooseEncoding(_ sender: NSButton) {
        popUpChoices(TextEncoding.allCases.map(\.rawValue), current: encoding.rawValue,
                     action: #selector(setEncoding(_:)), from: sender)
    }

    private func popUpChoices(_ titles: [String], current: String, action: Selector, from button: NSButton) {
        let menu = NSMenu()
        var currentItem: NSMenuItem?
        for title in titles {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if title == current { item.state = .on; currentItem = item }
            menu.addItem(item)
        }
        menu.popUp(positioning: currentItem, at: NSPoint(x: 0, y: button.bounds.height - 2), in: button)
    }

    @objc func setLineEnding(_ sender: NSMenuItem) {
        if let new = LineEnding(rawValue: sender.title) { changeLineEnding(to: new) }
    }

    @objc func setEncoding(_ sender: NSMenuItem) {
        if let new = TextEncoding(rawValue: sender.title) { changeEncoding(to: new) }
    }

    // Undoable, so ⌘Z puts them back. The document follows the undo manager to mark itself
    // edited (or clean again once undone).
    /// Picking a line ending rewrites every break in the text to it (one undo step with the
    /// setting itself); otherwise the file's own breaks are left exactly as they were.
    private func changeLineEnding(to new: LineEnding) {
        let old = lineEnding
        guard new != old, let tv = textView, let storage = tv.textStorage else { return }
        let current = storage.string
        let converted = LineEnding.convert(current, to: new)
        if converted != current {
            let all = NSRange(location: 0, length: storage.length)
            let caret = tv.selectedRange().location
            tv.breakUndoCoalescing()
            if tv.shouldChangeText(in: all, replacementString: converted) {
                storage.replaceCharacters(in: all, with: converted)
                tv.didChangeText()
                let loc = min(caret, storage.length)
                tv.setSelectedRange(NSRange(location: loc, length: 0))
            }
        }
        setLineEndingSetting(new)
        undoManager?.setActionName("Change Line Ending")
    }

    /// The setting alone (undo of the text change above puts the old text back by itself).
    private func setLineEndingSetting(_ new: LineEnding) {
        let old = lineEnding
        guard new != old else { return }
        lineEnding = new
        recordChange("Change Line Ending") { $0.setLineEndingSetting(old) }
    }

    private func changeEncoding(to new: TextEncoding) {
        let old = encoding
        guard new != old else { return }
        encoding = new
        autosaveFailed = false             // the usual fix for "can't be saved as ANSI": try again
        recordChange("Change Encoding") { $0.changeEncoding(to: old) }
    }

    private func recordChange(_ name: String, undo: @escaping (NotepadDocument) -> Void) {
        SessionStore.shared.setNeedsSave()
        scheduleAutosave()
        undoManager?.registerUndo(withTarget: self, handler: undo)
        undoManager?.setActionName(name)
        updateStatus()
    }

    /// Open in a tab of the front Notepad window (also when several files open at once).
    override func showWindows() {
        if let window = windowControllers.first?.window, !window.isVisible, window.tabbingMode != .disallowed {
            let isNotepad: (NSWindow) -> Bool = { $0 !== window && $0.isVisible && $0.windowController is NotepadWindowController }
            let host = [NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 }.first(where: isNotepad)
                ?? NSApp.orderedWindows.first(where: isNotepad)
            host?.addTabbedWindow(window, ordered: .above)
        }
        super.showWindows()
        // Safari-style: keep the tab bar (and its + button) showing even with one tab.
        if let window = windowControllers.first?.window,
           let group = window.tabGroup, !group.isTabBarVisible {
            window.toggleTabBar(nil)
        }
        // The title bar is laid out lazily, so tint on the next pass.
        DispatchQueue.main.async { [weak self] in
            for w in self?.windowControllers.first?.window?.tabGroup?.windows ?? [] { TitleBarTint.apply(to: w) }
        }
    }

    private func applyWordWrap(_ wrap: Bool) {
        guard let tv = textView, let container = tv.textContainer else { return }
        scrollView.hasHorizontalScroller = !wrap
        scrollView.tile()   // settle ruler and scroller sizes first
        let visibleWidth = scrollView.contentView.bounds.width
        if wrap {
            container.widthTracksTextView = true
            tv.isHorizontallyResizable = false
            tv.frame.size.width = visibleWidth
            container.containerSize = NSSize(width: visibleWidth, height: .greatestFiniteMagnitude)
        } else {
            container.widthTracksTextView = false
            container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            tv.isHorizontallyResizable = true
        }
        tv.layoutManager?.ensureLayout(for: container)
        tv.sizeToFit()
    }

    // MARK: Reading & writing (plain text)

    override func read(from data: Data, ofType typeName: String) throws {
        guard let (decoded, enc) = TextEncoding.decode(data) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadInapplicableStringEncodingError, userInfo: [
                NSLocalizedDescriptionKey: "This file can't be read as text.",
                NSLocalizedRecoverySuggestionErrorKey: "It starts with a Unicode byte-order mark, but the rest of the file doesn't match it.",
            ])
        }
        encoding = enc
        lineEnding = LineEnding.detect(in: decoded) ?? .lf
        text = decoded   // line breaks kept as they are, so the file saves back unchanged
    }

    /// Revert to Saved: show the reloaded text. The old undo steps point at ranges in the
    /// old text, so they go; replaying them would corrupt the new one.
    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        guard let tv = textView else { return }
        tv.string = text
        alignTables()
        undoManager?.removeAllActions()
        textChanged()
    }

    override func data(ofType typeName: String) throws -> Data {
        // The text already holds the file's breaks (and any style picked in the status bar).
        let current = textView?.string ?? text
        guard let data = encoding.encode(current) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInapplicableStringEncodingError, userInfo: [
                NSLocalizedDescriptionKey: "Some characters in this file can't be saved as \(encoding.rawValue).",
                NSLocalizedRecoverySuggestionErrorKey: "Click \(encoding.rawValue) in the status bar, choose UTF-8, then save again.",
            ])
        }
        return data
    }

    /// Typing is one undo step until you pause or move. A save must end that step: otherwise
    /// typing after the save joins the step from before it, the document never hears of a new
    /// change, and the tab looks saved (closing and quitting wouldn't ask) while it isn't.
    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        textView?.breakUndoCoalescing()
        super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
    }

    override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] {
        ["public.plain-text"]
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowedContentTypes = [.plainText]
        savePanel.allowsOtherFileTypes = true
        savePanel.isExtensionHidden = false
        // A new file starts in the default folder (Settings), e.g. iCloud Drive › Notepad.
        if fileURL == nil, let folder = SaveLocation.usableFolder { savePanel.directoryURL = folder }
        return true
    }

    // MARK: Printing

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo
        info.horizontalPagination = .fit
        info.isVerticallyCentered = false
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let pv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        pv.isRichText = false
        pv.font = Settings.font
        pv.string = textView?.string ?? text
        pv.sizeToFit()
        return NSPrintOperation(view: pv, printInfo: info)
    }

    // MARK: Menu actions

    @objc func toggleWordWrap(_ sender: Any?) {
        Settings.wordWrap.toggle()
        for doc in NSDocumentController.shared.documents {
            (doc as? NotepadDocument)?.applyWordWrap(Settings.wordWrap)
        }
    }

    @objc func toggleSpellCheck(_ sender: Any?) {
        Settings.spellCheck.toggle()
        for case let doc as NotepadDocument in NSDocumentController.shared.documents {
            doc.textView?.isContinuousSpellCheckingEnabled = Settings.spellCheck
        }
    }

    @objc func toggleAutoCorrect(_ sender: Any?) {
        Settings.autoCorrect.toggle()
        for case let doc as NotepadDocument in NSDocumentController.shared.documents {
            doc.textView?.isAutomaticSpellingCorrectionEnabled = Settings.autoCorrect
        }
    }

    @objc func toggleLineNumbers(_ sender: Any?) {
        Settings.lineNumbers.toggle()
        for doc in NSDocumentController.shared.documents {
            guard let doc = doc as? NotepadDocument else { continue }
            doc.scrollView?.rulersVisible = Settings.lineNumbers
            doc.applyWordWrap(Settings.wordWrap)
        }
    }

    @objc func toggleInvisibles(_ sender: Any?) {
        Settings.showInvisibles.toggle()
        for case let doc as NotepadDocument in NSDocumentController.shared.documents {
            (doc.textView?.layoutManager as? InvisiblesLayoutManager)?.showsInvisibles = Settings.showInvisibles
        }
    }

    @objc func toggleMarkdownPreview(_ sender: Any?) {
        Settings.markdownPreview.toggle()
        for case let doc as NotepadDocument in NSDocumentController.shared.documents { doc.applyPreview() }
    }

    // MARK: Markdown preview

    /// Shows or hides the preview beside the text, to match the setting. Any file can be
    /// previewed; text without Markdown in it just shows as plain paragraphs.
    private func applyPreview() {
        guard let split else { return }
        let show = Settings.markdownPreview
        if show, preview == nil {
            let pane = MarkdownPreview(frame: NSRect(x: 0, y: 0, width: split.bounds.width / 2, height: split.bounds.height))
            pane.isHidden = true            // shown just below, which also sets the divider
            split.addArrangedSubview(pane)
            preview = pane
        }
        guard let preview, preview.isHidden == show else { return }
        preview.isHidden = !show
        split.adjustSubviews()
        if show {
            split.setPosition(split.bounds.width / 2, ofDividerAt: 0)
            renderPreview()
        }
        applyWordWrap(Settings.wordWrap)
    }

    // MARK: Notes sidebar

    private static let sidebarWidth: CGFloat = 230

    @objc func toggleNotesSidebar(_ sender: Any?) {
        Settings.notesSidebar.toggle()
        for case let doc as NotepadDocument in NSDocumentController.shared.documents { doc.applySidebar() }
    }

    /// The formatting toolbar button in the title bar (lit while the toolbar shows).
    private var formatButton: NSButton?

    /// Buttons beside the window's close/minimise/zoom buttons: show or hide the sidebar, and
    /// switch the formatted view on or off.
    private func titlebarButtons() -> NSTitlebarAccessoryViewController {
        func button(_ symbol: String, _ description: String, _ action: Selector, _ tip: String) -> NSButton {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)!
            let b = NSButton(image: image, target: nil, action: action)   // goes to this tab's document
            b.isBordered = false
            b.bezelStyle = .regularSquare
            b.imageScaling = .scaleProportionallyUpOrDown
            b.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            b.toolTip = tip
            b.autoresizingMask = [.minYMargin, .maxYMargin]
            return b
        }
        let sidebar = button("sidebar.left", "Show or hide the notes sidebar", #selector(toggleNotesSidebar(_:)),
                             "Show or Hide Notes Sidebar (⌃⌘S)")
        sidebar.frame = NSRect(x: 10, y: 0, width: 26, height: 22)
        let format = button("textformat", "Formatting toolbar", #selector(toggleFormatBar(_:)),
                            "Show or Hide Formatting Toolbar (⌥⌘T)")
        format.frame = NSRect(x: 44, y: 0, width: 26, height: 22)
        formatButton = format
        updateFormatButton()
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 76, height: 22))
        holder.addSubview(sidebar)
        holder.addSubview(format)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = holder
        accessory.layoutAttribute = .leading
        return accessory
    }

    private func updateFormatButton() {
        // Lit while on: the accent colour, lighter on the dark title bar so it shows up.
        let lit = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(calibratedRed: 0.62, green: 0.84, blue: 1, alpha: 1) : .controlAccentColor
        }
        formatButton?.contentTintColor = Settings.formatBar ? lit : nil
        formatButton?.setAccessibilityValue(Settings.formatBar ? "On" : "Off")
    }

    // MARK: Formatting toolbar

    @objc func toggleFormatBar(_ sender: Any?) {
        Settings.formatBar.toggle()
        for case let doc as NotepadDocument in NSDocumentController.shared.documents { doc.applyFormatBar() }
    }

    private func applyFormatBar() {
        guard let formatBar, let content = outer?.superview else { return }
        formatBar.isHidden = !Settings.formatBar
        formatBar.frame = NSRect(x: 0, y: content.bounds.height - FormatBar.height,
                                 width: content.bounds.width, height: FormatBar.height)
        layoutContent(content)
        updateFormatButton()
    }

    // MARK: Dictation

    /// Starts dictating at the cursor, or stops.
    @objc func dictate(_ sender: Any?) {
        guard let tv = textView, let window = tv.window else { return }
        if !Dictation.shared.isOn { window.makeKeyAndOrderFront(nil) }
        if !Dictation.shared.toggle(in: tv, from: sender) { NSSound.beep() }
        // The click has already flipped the button. If macOS didn't start (say, dictation is
        // switched off in System Settings), put it back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.updateDictationButton() }
    }

    func updateDictationButton() { formatBar?.updateDictationButton() }

    // MARK: Lining up tables

    /// Shows Markdown tables with their columns lined up, or as typed again. Display only.
    @objc func toggleAlignTables(_ sender: Any?) {
        Settings.alignTables.toggle()
        for case let doc as NotepadDocument in NSDocumentController.shared.documents {
            doc.alignTables()
            doc.formatBar?.updateAlignButton()
        }
    }

    /// The whole note: when it's opened or reloaded, the font or zoom changes, or it's switched on or off.
    private func alignTables() {
        guard let tv = textView, let storage = tv.textStorage else { return }
        editedSinceAlign = nil
        if Settings.alignTables {
            TableAligner.alignAll(storage, font: zoomedFont)
        } else {
            TableAligner.clear(storage)
        }
        tv.typingAttributes[.kern] = nil
    }

    /// After typing: just the table being edited.
    private func alignEditedTable() {
        guard Settings.alignTables, let edited = editedSinceAlign, let tv = textView, let storage = tv.textStorage,
              !tv.hasMarkedText() else { return }      // mid-way through an accented letter: wait for it
        editedSinceAlign = nil
        TableAligner.align(storage, around: edited, font: zoomedFont)
    }

    /// New text never picks up the extra room from the character before it.
    func textView(_ textView: NSTextView, shouldChangeTypingAttributes old: [String: Any],
                  toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var new = new
        new[.kern] = nil
        return new
    }

    // MARK: Format commands (the Format menu and the formatting toolbar)

    /// One undoable change made by a command (not typing).
    @discardableResult
    private func replaceText(_ change: (range: NSRange, text: String, select: NSRange), actionName: String?) -> Bool {
        guard let tv = textView, let storage = tv.textStorage,
              tv.shouldChangeText(in: change.range, replacementString: change.text) else { return false }
        if actionName != nil { tv.breakUndoCoalescing() }
        storage.replaceCharacters(in: change.range, with: change.text)
        tv.didChangeText()
        tv.setSelectedRange(change.select)
        tv.scrollRangeToVisible(change.select)
        if let actionName { undoManager?.setActionName(actionName); tv.breakUndoCoalescing() }
        return true
    }

    /// The Format menu's Markdown commands (the menu item's tag says which).
    @objc func formatMarkdown(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? 0
        guard let tv = textView, tv.isEditable, let kind = MarkdownFormat(rawValue: tag) else { return }
        tv.window?.makeFirstResponder(tv)
        let s = tv.string as NSString
        let sel = tv.selectedRange()
        let change: (range: NSRange, text: String, select: NSRange)?
        switch kind {
        case .bold: change = MarkdownCommands.toggleWrap("**", in: s, selection: sel)
        case .italic: change = MarkdownCommands.toggleWrap("*", in: s, selection: sel)
        case .strike: change = MarkdownCommands.toggleWrap("~~", in: s, selection: sel)
        case .code: change = MarkdownCommands.toggleWrap("`", in: s, selection: sel)
        case .link: change = MarkdownCommands.link(in: s, selection: sel)
        case .heading1: change = MarkdownCommands.setLines(.heading(1), in: s, selection: sel)
        case .heading2: change = MarkdownCommands.setLines(.heading(2), in: s, selection: sel)
        case .heading3: change = MarkdownCommands.setLines(.heading(3), in: s, selection: sel)
        case .body: change = MarkdownCommands.setLines(.heading(0), in: s, selection: sel)
        case .bullets: change = MarkdownCommands.setLines(.bullet, in: s, selection: sel)
        case .numbers: change = MarkdownCommands.setLines(.numbered, in: s, selection: sel)
        case .tasks: change = MarkdownCommands.setLines(.task, in: s, selection: sel)
        case .tick: change = MarkdownCommands.toggleTasks(in: s, selection: sel)
        case .quote: change = MarkdownCommands.setLines(.quote, in: s, selection: sel)
        }
        guard let change else { return NSSound.beep() }
        if s.substring(with: change.range) == change.text { return tv.setSelectedRange(change.select) }
        replaceText(change, actionName: kind.title)
    }

    /// Copies the selection (or the whole note) formatted, for pasting into Mail, Pages, Word…
    @objc func copyAsRichText(_ sender: Any?) {
        guard let tv = textView else { return }
        let sel = tv.selectedRange()
        let markdown = sel.length > 0 ? (tv.string as NSString).substring(with: sel) : tv.string
        MarkdownCommands.copyAsRichText(markdown, baseURL: fileURL?.deletingLastPathComponent())
    }

    /// Edit › Search All Notes: shows the sidebar if it's hidden and puts the cursor in its search box.
    @objc func searchAllNotes(_ sender: Any?) {
        if !Settings.notesSidebar { toggleNotesSidebar(sender) }
        DispatchQueue.main.async { [weak self] in self?.sidebarState.focusSearch += 1 }
    }

    /// After opening a search result: select the first match and flash it.
    func reveal(_ query: String) {
        guard let tv = textView else { return }
        let s = tv.string as NSString
        let found = SearchHit.words(query).map { s.range(of: $0, options: SearchHit.options) }
            .filter { $0.location != NSNotFound }.min { $0.location < $1.location }
        guard let found else { return }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(found)
        tv.scrollRangeToVisible(found)
        tv.showFindIndicator(for: found)
    }

    /// Renamed from the sidebar: move the file and keep this tab on it. A name you chose
    /// sticks (autosave stops naming the note after its first line).
    func renameFile(to target: URL, done: @escaping (Error?) -> Void) {
        guard let url = fileURL else { return done(nil) }
        autoNamed = false
        if url.lastPathComponent.caseInsensitiveCompare(target.lastPathComponent) == .orderedSame {
            // Only the capitals change: NSDocument's move would see the "existing" file and refuse.
            do {
                try NoteActions.moveFile(url, to: target, caseOnly: true)
                fileURL = target
                done(nil)
            } catch { done(error) }
            return
        }
        move(to: target) { done($0) }
    }

    /// Shows or hides the notes sidebar to match the setting.
    private func applySidebar() {
        guard let outer, let sidebar else { return }
        let show = Settings.notesSidebar
        guard sidebar.isHidden == show else { return }
        sidebar.isHidden = !show
        outer.adjustSubviews()
        if show {
            outer.setPosition(min(Self.sidebarWidth, outer.bounds.width / 2), ofDividerAt: 0)
            NotesFolder.shared.update()
        }
        applyWordWrap(Settings.wordWrap)
    }

    private func renderPreview() {
        guard let preview, !preview.isHidden, let tv = textView else { return }
        let folder = fileURL?.deletingLastPathComponent()
        if ["html", "htm", "xhtml"].contains(fileURL?.pathExtension.lowercased() ?? "") {
            preview.showPage(tv.string, folder: folder)
        } else {
            preview.show(MarkdownHTML.render(tv.string, baseURL: folder))
        }
    }

    /// While typing, redraw the preview after a short pause rather than on every key.
    private func previewTextChanged() {
        guard let preview, !preview.isHidden else { return }
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.renderPreview() }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Save As can change the kind of preview (Markdown or HTML page).
    override var fileURL: URL? {
        didSet {
            DispatchQueue.main.async { [weak self] in
                self?.renderPreview()
                self?.watchFile()
                self?.sidebarState.currentFile = self?.fileURL
                NotesFolder.shared.update()             // Save As can be the first file in a new folder
                SessionStore.shared.setNeedsSave()
            }
        }
    }

    /// For the snapshot test aid: the preview's picture and where it sits in the window.
    func previewSnapshot(_ done: @escaping (NSImage?, NSRect) -> Void) {
        guard let preview, !preview.isHidden, let frameView = preview.window?.contentView?.superview else {
            return done(nil, .zero)
        }
        let rect = preview.convert(preview.bounds, to: frameView)
        preview.snapshot { done($0, rect) }
    }

    @objc func toggleStatusBar(_ sender: Any?) {
        Settings.statusBar.toggle()
        for doc in NSDocumentController.shared.documents {
            (doc as? NotepadDocument)?.applyStatusBar(Settings.statusBar)
        }
    }

    @objc func chooseFont(_ sender: Any?) {
        let fm = NSFontManager.shared
        fm.target = self
        fm.action = #selector(fontPicked(_:))
        fm.setSelectedFont(Settings.font, isMultiple: false)
        fm.orderFrontFontPanel(sender)
    }

    @objc func fontPicked(_ sender: NSFontManager) {
        let newFont = sender.convert(Settings.font)
        Settings.font = newFont
        for doc in NSDocumentController.shared.documents {
            guard let doc = doc as? NotepadDocument else { continue }
            doc.textView?.font = doc.zoomedFont
            doc.alignTables()
            doc.ruler?.refresh()
        }
    }

    @objc func insertTimeDate(_ sender: Any?) {
        textView.insertText(Self.timeDateString(), replacementRange: textView.selectedRange())
    }

    @objc func goToLine(_ sender: Any?) {
        guard let window = windowControllers.first?.window else { return }
        let alert = NSAlert()
        alert.messageText = "Go To Line"
        alert.informativeText = "Line number:"
        alert.addButton(withTitle: "Go To")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.stringValue = String(currentLine())
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, let n = Int(field.stringValue), n >= 1 else { return }
            let s = self.textView.string as NSString
            var line = 1, loc = 0
            while line < n && loc < s.length {
                let r = s.lineRange(for: NSRange(location: loc, length: 0))
                loc = NSMaxRange(r); line += 1
            }
            if line < n { NSSound.beep(); return }
            let target = NSRange(location: loc, length: 0)
            self.textView.setSelectedRange(target)
            self.textView.scrollRangeToVisible(target)
        }
    }

    private func currentLine() -> Int {
        let s = textView.string as NSString
        let end = min(textView.selectedRange().location, s.length)
        var line = 1
        s.enumerateSubstrings(in: NSRange(location: 0, length: end), options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            if NSMaxRange(enclosing) <= end, enclosing.length > 0,
               s.character(at: NSMaxRange(enclosing) - 1) == 10 || s.character(at: NSMaxRange(enclosing) - 1) == 13 {
                line += 1
            }
        }
        return line
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleWordWrap(_:)) {
            menuItem.state = Settings.wordWrap ? .on : .off
            return true
        }
        if menuItem.action == #selector(setLineEnding(_:)) || menuItem.action == #selector(setEncoding(_:)) {
            return true
        }
        if menuItem.action == #selector(toggleSpellCheck(_:)) {
            menuItem.state = Settings.spellCheck ? .on : .off
            return true
        }
        if menuItem.action == #selector(toggleAutoCorrect(_:)) {
            menuItem.state = Settings.autoCorrect ? .on : .off
            return true
        }
        if menuItem.action == #selector(toggleLineNumbers(_:)) {
            menuItem.state = Settings.lineNumbers ? .on : .off
            return true
        }
        if menuItem.action == #selector(toggleInvisibles(_:)) {
            menuItem.state = Settings.showInvisibles ? .on : .off
            return true
        }
        if menuItem.action == #selector(toggleNotesSidebar(_:)) {
            menuItem.state = Settings.notesSidebar ? .on : .off
            return true
        }
        if menuItem.action == #selector(toggleFormatBar(_:)) {
            menuItem.state = Settings.formatBar ? .on : .off
            return true
        }
        if menuItem.action == #selector(toggleAlignTables(_:)) {
            menuItem.state = Settings.alignTables ? .on : .off
            return true
        }
        if menuItem.action == #selector(formatMarkdown(_:)) { return textView?.isEditable == true }
        if menuItem.action == #selector(copyAsRichText(_:)) { return textView != nil && !textView.string.isEmpty }
        if menuItem.action == #selector(toggleMarkdownPreview(_:)) {
            menuItem.state = Settings.markdownPreview ? .on : .off
            return true
        }
        if menuItem.action == #selector(toggleStatusBar(_:)) {
            menuItem.state = Settings.statusBar ? .on : .off
            return true
        }
        if menuItem.action == #selector(zoomIn(_:)) { return zoom < Self.zoomSteps.last! }
        if menuItem.action == #selector(zoomOut(_:)) { return zoom > Self.zoomSteps.first! }
        if menuItem.action == #selector(actualSize(_:)) { return zoom != 100 }
        if menuItem.action == #selector(setZoom(_:)) { return true }
        if menuItem.action == #selector(goToLine(_:)) {
            return true
        }
        return super.validateMenuItem(menuItem)
    }

    // MARK: Zoom

    /// The chosen font, scaled by this tab's zoom.
    private var zoomedFont: NSFont {
        let base = Settings.font
        guard zoom != 100 else { return base }
        return NSFont(descriptor: base.fontDescriptor, size: base.pointSize * CGFloat(zoom) / 100) ?? base
    }

    @objc func zoomIn(_ sender: Any?) {
        if let next = Self.zoomSteps.first(where: { $0 > zoom }) { applyZoom(next) }
    }

    @objc func zoomOut(_ sender: Any?) {
        if let next = Self.zoomSteps.last(where: { $0 < zoom }) { applyZoom(next) }
    }

    @objc func actualSize(_ sender: Any?) { applyZoom(100) }

    @objc func chooseZoom(_ sender: NSButton) {
        popUpChoices(Self.zoomSteps.filter { $0 >= 50 }.map { "\($0)%" }, current: "\(zoom)%",
                     action: #selector(setZoom(_:)), from: sender)
    }

    @objc func setZoom(_ sender: NSMenuItem) {
        if let value = Int(sender.title.dropLast()) { applyZoom(value) }
    }

    /// Pinch to zoom: follows your fingers in 5% steps, keeping the line at the top of the
    /// window in place; ⌘+ and ⌘− then step on from wherever the pinch left off.
    private func pinched(_ scale: CGFloat, _ phase: NSEvent.Phase) {
        guard let tv = textView, let layout = tv.layoutManager, let container = tv.textContainer else { return }
        if phase.contains(.began) || pinchStartZoom == nil { pinchStartZoom = zoom }
        let target = Int((CGFloat(pinchStartZoom!) * scale / 5).rounded()) * 5
        let value = min(max(target, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        if value != zoom {
            // The character at the top of the window stays at the top.
            let visible = tv.visibleRect          // in the text view's own coordinates
            let topGlyph = layout.glyphIndex(for: NSPoint(x: 0, y: visible.minY - tv.textContainerOrigin.y), in: container)
            let topChar = layout.characterIndexForGlyph(at: topGlyph)
            zoom = value
            tv.font = zoomedFont
            alignTables()
            ruler?.refresh()
            let glyph = layout.glyphIndexForCharacter(at: topChar)
            let y = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + tv.textContainerOrigin.y
            tv.scroll(NSPoint(x: visible.minX, y: max(0, y)))
            updateStatus()
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            pinchStartZoom = nil
            applyWordWrap(Settings.wordWrap)
            SessionStore.shared.setNeedsSave()
        }
    }

    private func applyZoom(_ value: Int) {
        guard value != zoom, let tv = textView else { return }
        zoom = value
        // Keep the caret's line in view as the text grows or shrinks.
        let caret = tv.selectedRange()
        tv.font = zoomedFont     // display only: the document isn't marked edited, and printing stays at 100%
        alignTables()
        ruler?.refresh()
        applyWordWrap(Settings.wordWrap)
        tv.scrollRangeToVisible(caret)
        updateStatus()
        SessionStore.shared.setNeedsSave()
    }

    // MARK: Session (tabs restored at the next launch; see SessionStore)

    /// Names this tab's draft file in the session folder.
    let sessionID = UUID().uuidString
    /// The text changed since its draft was last written.
    var draftOutOfDate = true
    /// Opened from the saved session (so a .LOG file doesn't get another stamp).
    private var isRestored = false

    /// Unsaved changes, or an untitled tab with something in it, keep their text in a draft.
    var needsDraft: Bool { isDocumentEdited || (fileURL == nil && !sessionText.isEmpty) }
    var sessionText: String { textView?.string ?? text }
    var sessionEncoding: TextEncoding { encoding }
    var sessionLineEnding: LineEnding { lineEnding }
    var sessionZoom: Int { zoom }
    var sessionSelection: NSRange { textView?.selectedRange() ?? NSRange(location: 0, length: 0) }

    /// Before the window is made: the unsaved text and settings from last time (nil text: keep the file's).
    func restoreSession(text draft: String?, encoding: TextEncoding?, lineEnding: LineEnding?, zoom: Int) {
        isRestored = true
        if Self.zoomRange.contains(zoom) { self.zoom = zoom }
        guard let draft else { return }
        text = draft
        if let encoding { self.encoding = encoding }
        if let lineEnding { self.lineEnding = lineEnding }
        updateChangeCount(.changeDone)     // still unsaved: closing the tab asks, as before
        draftOutOfDate = true              // this tab's draft has a new name: write it at the next save
        scheduleAutosave()                 // left unsaved last time: autosave it now if that's on
    }

    func restoreSelection(_ range: NSRange) {
        guard let tv = textView, NSMaxRange(range) <= (tv.string as NSString).length else { return }
        tv.setSelectedRange(range)
        tv.scrollRangeToVisible(range)
    }

    /// Saved, edited, undone back to saved: the session needs to know whether a draft is needed.
    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        SessionStore.shared.setNeedsSave()
        if change == .changeCleared {
            NotesFolder.shared.setNeedsReload()   // saved: new date and first lines
            autosaveFailed = false
        }
    }

    // MARK: Autosave (Settings: "Save changes automatically")

    private var autosaveWork: DispatchWorkItem?
    private var resignObserver: NSObjectProtocol?
    /// The last autosave failed (say, characters the encoding can't hold): don't keep trying, and
    /// telling, on every pause in typing. Cleared by a save that works or a change of encoding.
    private var autosaveFailed = false
    static let autosaveDelay: TimeInterval = 2

    /// The file was made by autosave for a new note, so its name follows the note's first line
    /// (until the tab is closed, or you choose a name with Save As).
    private var autoNamed = false

    /// A tab saves itself a couple of seconds after typing stops. A new note with some text gets a
    /// file in the default folder (Settings), named after its first line; with no default folder
    /// it stays a draft until it's saved once.
    func scheduleAutosave() {
        autosaveWork?.cancel()
        guard Settings.autosave, fileURL != nil || SaveLocation.usableFolder != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.autosaveNow() }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autosaveDelay, execute: work)
    }

    /// Saves now if autosave is on and there's something to save. Undo still works afterwards.
    func autosaveNow() {
        autosaveWork?.cancel()
        if fileURL == nil { return autosaveNewNote() }
        if autoNamed, Settings.autosave, isDocumentEdited, textView?.hasMarkedText() != true { renameToFirstLine() }
        guard Settings.autosave, isDocumentEdited, !autosaveFailed, let url = fileURL, let type = fileType,
              let window = windowControllers.first?.window, window.attachedSheet == nil else { return }
        if textView?.hasMarkedText() == true { return scheduleAutosave() }   // mid-way through typing an accented letter
        // Never save over a change another app just made: if there is one, this asks first.
        checkForOutsideChange()
        guard !askingAboutChange, isDocumentEdited else { return }
        save(to: url, ofType: type, for: .saveOperation) { [weak self] error in
            guard let self, let error else { return }
            self.autosaveFailed = true
            self.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
        }
    }

    /// A new note's first save: into the default folder, named after its first line.
    private func autosaveNewNote() {
        guard Settings.autosave, !autosaveFailed, let window = windowControllers.first?.window,
              window.attachedSheet == nil, let url = Self.newNoteURL(for: sessionText) else { return }
        if textView?.hasMarkedText() == true { return scheduleAutosave() }
        save(to: url, ofType: fileType ?? "public.plain-text", for: .saveAsOperation) { [weak self] error in
            guard let self else { return }
            if let error {
                self.autosaveFailed = true
                self.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
            } else {
                self.autoNamed = true
            }
        }
    }

    /// A file name from a note's first line with any text: "House" → "House.txt" ("House 2.txt"
    /// if that's taken), or nil if the note is blank or there's no default folder.
    static func newNoteURL(for text: String, in folder: URL? = SaveLocation.usableFolder, keeping current: URL? = nil) -> URL? {
        guard let folder, let name = noteName(for: text) else { return nil }
        for n in 1...999 {
            let url = folder.appendingPathComponent(n == 1 ? "\(name).txt" : "\(name) \(n).txt")
            if url.standardizedFileURL == current?.standardizedFileURL { return url }
            if !FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// The first line with any text, made safe for a file name and kept short.
    static func noteName(for text: String) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        var name = String(line.map { "/:\\".contains($0) || $0.isNewline || $0.asciiValue.map { $0 < 32 } == true ? "-" : $0 })
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > 60 { name = String(name.prefix(60)) }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// An autosave-named note whose first line changed: rename its file to match.
    private func renameToFirstLine() {
        guard let url = fileURL, let wanted = Self.newNoteURL(for: sessionText, in: url.deletingLastPathComponent(), keeping: url),
              wanted.standardizedFileURL != url.standardizedFileURL else { return }
        do {
            try FileManager.default.moveItem(at: url, to: wanted)
            fileURL = wanted
        } catch {
            autoNamed = false     // leave the name as it is
        }
    }

    /// Save As with a name you chose: stop renaming after the first line.
    override func runModalSavePanel(for saveOperation: NSDocument.SaveOperationType, delegate: Any?,
                                    didSave didSaveSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        autoNamed = false
        super.runModalSavePanel(for: saveOperation, delegate: delegate, didSave: didSaveSelector, contextInfo: contextInfo)
    }

    /// For quitting: write every autosaving tab straight away, without waiting. False if it failed.
    func autosaveBeforeQuitting() -> Bool {
        autosaveWork?.cancel()
        if fileURL == nil {
            guard Settings.autosave, !autosaveFailed, let url = Self.newNoteURL(for: sessionText) else { return true }
            do {
                try writeSafely(to: url, ofType: fileType ?? "public.plain-text", for: .saveAsOperation)
                fileURL = url
                fileModificationDate = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                updateChangeCount(.changeCleared)
                return true
            } catch {
                return false
            }
        }
        if autoNamed, isDocumentEdited { renameToFirstLine() }
        guard Settings.autosave, isDocumentEdited, !autosaveFailed, let url = fileURL, let type = fileType else { return true }
        let disk = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let disk, let known = fileModificationDate, abs(disk.timeIntervalSince(known)) > 0.001 {
            return false   // changed by another app since: keep both (the draft keeps this tab's text)
        }
        do {
            textView?.breakUndoCoalescing()
            try writeSafely(to: url, ofType: type, for: .saveOperation)
            fileModificationDate = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            updateChangeCount(.changeCleared)
            return true
        } catch {
            return false
        }
    }

    override func close() {
        autosaveWork?.cancel()
        watcher = nil
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        super.close()
        SessionStore.shared.setNeedsSave()
    }

    // MARK: Changes made by other apps

    private var watcher: FileWatcher?
    private var watchedURL: URL?
    private var keyObserver: NSObjectProtocol?
    private var askingAboutChange = false

    /// Watches this tab's file (again, after Save As or a move) for changes made outside Notepad.
    private func watchFile() {
        guard textView != nil, fileURL != watchedURL || watcher == nil else { return }
        watchedURL = fileURL
        watcher = fileURL.map { FileWatcher(url: $0) { [weak self] in self?.checkForOutsideChange() } }
    }

    /// Coordinated changes (other apps that tell the system they're writing) arrive here too.
    override func presentedItemDidChange() {
        super.presentedItemDidChange()
        DispatchQueue.main.async { [weak self] in self?.checkForOutsideChange() }
    }

    /// If the file on disk is newer than what this tab shows: reload it, keeping your place,
    /// or, if the tab has unsaved changes, ask which version to keep. A deleted file is left
    /// alone (the tab keeps its text; saving puts the file back).
    func checkForOutsideChange() {
        guard let url = fileURL, let type = fileType, textView != nil, !askingAboutChange,
              let known = fileModificationDate,
              let disk = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              abs(disk.timeIntervalSince(known)) > 0.001,   // dates kept in the session lose a little precision
              let data = try? Data(contentsOf: url) else { return }
        // Same bytes (touched, or our own save): nothing to do.
        if let mine = try? self.data(ofType: type), mine == data {
            fileModificationDate = disk
            return
        }
        if !isDocumentEdited {
            reloadFromDisk(url, type: type, modified: disk)
            return
        }
        guard let window = windowControllers.first?.window else { return }
        askingAboutChange = true
        let alert = NSAlert()
        alert.messageText = "“\(displayName ?? url.lastPathComponent)” was changed by another app."
        alert.informativeText = "This tab has unsaved changes. Reload the file to see the other app's version "
            + "(your unsaved changes here will be lost), or keep your version and save it over theirs later."
        alert.addButton(withTitle: "Keep My Version")
        alert.addButton(withTitle: "Reload")
        alert.buttons[1].hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.askingAboutChange = false
            if response == .alertSecondButtonReturn {
                self.reloadFromDisk(url, type: type, modified: disk)
            } else {
                self.fileModificationDate = disk     // don't ask again about this version; Save won't warn
            }
            self.checkForOutsideChange()             // in case it changed again while we were asking
        }
    }

    /// Reload from disk (not undoable), keeping the caret and scroll position where they can be.
    private func reloadFromDisk(_ url: URL, type: String, modified: Date) {
        guard let tv = textView else { return }
        let selection = tv.selectedRange()
        let origin = scrollView.contentView.bounds.origin
        do {
            try revert(toContentsOf: url, ofType: type)
        } catch {
            return   // unreadable mid-write: the watcher calls again once the writer is done
        }
        fileModificationDate = modified
        let length = (tv.string as NSString).length
        let loc = min(selection.location, length)
        tv.setSelectedRange(NSRange(location: loc, length: min(selection.length, length - loc)))
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: Text changes

    func textDidChange(_ notification: Notification) {
        text = textView.string
        alignEditedTable()
        textChanged()
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        lines.edit(textStorage.mutableString, range: editedRange, changeInLength: delta)
        guard Settings.alignTables else { return }
        // Several edits can come before the next textDidChange: cover them all.
        if var earlier = editedSinceAlign {
            if earlier.location >= editedRange.location { earlier.location = max(editedRange.location, earlier.location + delta) }
            else { earlier.length = max(0, earlier.length + delta) }
            editedSinceAlign = NSUnionRange(earlier, editedRange)
        } else {
            editedSinceAlign = editedRange
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        setNeedsStatus()
    }
}

/// The formatting toolbar along the top of the text: the Format menu's Markdown commands as
/// buttons, and Copy as Rich Text. Its buttons never take the
/// keyboard focus, so the text keeps its selection.
final class FormatBar: NSView {
    static let height: CGFloat = 32

    /// Stays pressed in while tables are lined up.
    private let alignButton: NSButton = {
        let b = FormatBar.button(symbol: "tablecells", tip: "Line Up Tables: display only, the text isn't changed (⌥⌘A)",
                                 action: #selector(NotepadDocument.toggleAlignTables(_:)))
        b.setButtonType(.pushOnPushOff)
        b.bezelStyle = .accessoryBar
        return b
    }()

    /// Stays pressed in while macOS is dictating, with an orange light beside it.
    private let dictateButton: NSButton = {
        let b = FormatBar.button(symbol: "mic", tip: "Dictate: speak and macOS types it. Click again (or press Esc) to stop",
                                 action: #selector(NotepadDocument.dictate(_:)))
        b.setButtonType(.pushOnPushOff)
        b.bezelStyle = .accessoryBar
        return b
    }()
    private let dictateLight: NSView = {
        let light = NSBox()
        light.boxType = .custom
        light.borderWidth = 0
        light.cornerRadius = 4
        light.fillColor = .systemOrange
        light.toolTip = "Dictating"
        light.translatesAutoresizingMaskIntoConstraints = false
        light.widthAnchor.constraint(equalToConstant: 8).isActive = true
        light.heightAnchor.constraint(equalToConstant: 8).isActive = true
        return light
    }()

    func updateDictationButton() {
        dictateButton.state = Dictation.shared.isOn ? .on : .off
        dictateLight.isHidden = !Dictation.shared.isOn
    }

    func updateAlignButton() { alignButton.state = Settings.alignTables ? .on : .off }

    private static func button(symbol: String? = nil, text: String? = nil, tip: String,
                               action: Selector, tag: Int = 0) -> NSButton {
        let b: NSButton
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) {
            b = NSButton(image: image, target: nil, action: action)
            b.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        } else {
            b = NSButton(title: text ?? "", target: nil, action: action)
            b.font = .systemFont(ofSize: 12, weight: .semibold)
            b.setAccessibilityLabel(tip)
        }
        b.tag = tag
        b.bezelStyle = .accessoryBarAction
        b.showsBorderOnlyWhileMouseInside = true
        b.refusesFirstResponder = true
        b.toolTip = tip
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        return b
    }

    private static func format(_ kind: MarkdownFormat, _ symbol: String?, text: String? = nil, key: String) -> NSButton {
        button(symbol: symbol, text: text, tip: "\(kind.title) (\(key))",
               action: #selector(NotepadDocument.formatMarkdown(_:)), tag: kind.rawValue)
    }

    private static func divider() -> NSView {
        let b = NSBox()
        b.boxType = .separator
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return b
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let views: [NSView] = [
            Self.format(.bold, "bold", key: "⌘B"),
            Self.format(.italic, "italic", key: "⌘I"),
            Self.format(.strike, "strikethrough", key: "⇧⌘X"),
            Self.format(.code, "chevron.left.forwardslash.chevron.right", key: "⇧⌘K"),
            Self.format(.link, "link", key: "⌘K"),
            Self.divider(),
            Self.format(.heading1, nil, text: "H1", key: "⌘1"),
            Self.format(.heading2, nil, text: "H2", key: "⌘2"),
            Self.format(.heading3, nil, text: "H3", key: "⌘3"),
            Self.format(.body, "paragraphsign", key: "⌥⌘0"),
            Self.divider(),
            Self.format(.bullets, "list.bullet", key: "⇧⌘8"),
            Self.format(.numbers, "list.number", key: "⇧⌘7"),
            Self.format(.tasks, "checklist", key: "⇧⌘9"),
            Self.format(.tick, "checkmark.square", key: "⇧⌘U"),
            Self.format(.quote, "text.quote", key: "⌘'"),
            Self.divider(),
            alignButton,
            Self.divider(),
            Self.button(symbol: "doc.on.clipboard", tip: "Copy as Rich Text, for Mail, Pages or Word (⇧⌘C)",
                        action: #selector(NotepadDocument.copyAsRichText(_:))),
            Self.divider(),
            dictateButton,
            dictateLight,
        ]
        updateAlignButton()
        updateDictationButton()
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)   // narrow windows cut off the end
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        addSubview(line)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Every button works on this tab's document (even if its window isn't the active one yet).
    func setTarget(_ target: AnyObject) {
        func walk(_ v: NSView) {
            if let b = v as? NSButton { b.target = target }
            v.subviews.forEach(walk)
        }
        walk(self)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

/// Bottom status bar, Windows Notepad style:
/// Ln/Col | words, characters  ......  line ending | encoding (the last two are clickable).
final class StatusBar: NSView {
    static let height: CGFloat = 24
    let position = StatusBar.label()
    let counts = StatusBar.label()
    let lineEnding = StatusButton()
    let encoding = StatusButton()
    let zoom = StatusButton()

    private static func label() -> NSTextField {
        let l = NSTextField(labelWithString: "")
        l.font = .systemFont(ofSize: 11)
        l.textColor = .secondaryLabelColor
        l.lineBreakMode = .byTruncatingTail
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    private static func separator() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let top = StatusBar.separator()
        let sep1 = StatusBar.separator(), sep2 = StatusBar.separator(), sep3 = StatusBar.separator()
        let sep4 = StatusBar.separator()
        for v in [top, sep1, sep2, sep3, sep4, position, counts, zoom, lineEnding, encoding] { addSubview(v) }
        func vertical(_ b: NSBox) -> [NSLayoutConstraint] {
            [b.widthAnchor.constraint(equalToConstant: 1),
             b.topAnchor.constraint(equalTo: topAnchor, constant: 5),
             b.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)]
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor),
            top.leadingAnchor.constraint(equalTo: leadingAnchor),
            top.trailingAnchor.constraint(equalTo: trailingAnchor),

            position.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            position.centerYAnchor.constraint(equalTo: centerYAnchor),
            sep1.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 130),
            counts.leadingAnchor.constraint(equalTo: sep1.trailingAnchor, constant: 12),
            counts.centerYAnchor.constraint(equalTo: centerYAnchor),
            counts.trailingAnchor.constraint(lessThanOrEqualTo: sep4.leadingAnchor, constant: -8),

            encoding.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            encoding.centerYAnchor.constraint(equalTo: centerYAnchor),
            sep3.trailingAnchor.constraint(equalTo: encoding.leadingAnchor, constant: -6),
            lineEnding.trailingAnchor.constraint(equalTo: sep3.leadingAnchor, constant: -6),
            lineEnding.centerYAnchor.constraint(equalTo: centerYAnchor),
            sep2.trailingAnchor.constraint(equalTo: lineEnding.leadingAnchor, constant: -6),
            zoom.trailingAnchor.constraint(equalTo: sep2.leadingAnchor, constant: -6),
            zoom.centerYAnchor.constraint(equalTo: centerYAnchor),
            sep4.trailingAnchor.constraint(equalTo: zoom.leadingAnchor, constant: -6),
        ] + vertical(sep1) + vertical(sep2) + vertical(sep3) + vertical(sep4))
        counts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

/// A flat, clickable status bar item that pops up a menu of choices.
final class StatusButton: NSButton {
    init() {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = "Click to change"
    }

    required init?(coder: NSCoder) { fatalError() }

    func setText(_ text: String) {
        attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// Shows "Name - Notepad" in the title bar, like Windows Notepad.
final class NotepadWindowController: NSWindowController {
    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        "\(displayName) - Notepad"
    }

    /// Tabs show just the file name.
    override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        window?.tab.title = document?.displayName ?? "Untitled"
    }

    private var tintObservers: [NSObjectProtocol] = []

    deinit { tintObservers.forEach(NotificationCenter.default.removeObserver) }

    /// Re-tint whenever this tab comes to the front or resizes (AppKit may rebuild the title bar).
    func startTintingTitleBar() {
        guard tintObservers.isEmpty else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didResizeNotification] {
            tintObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                TitleBarTint.apply(to: self?.window)
            })
        }
    }

    /// The + button on the tab bar.
    override func newWindowForTab(_ sender: Any?) {
        NSDocumentController.shared.newDocument(sender)
    }
}
