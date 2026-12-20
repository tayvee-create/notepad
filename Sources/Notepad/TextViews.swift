import AppKit

/// The editing view. Dropping files on it opens them (in new tabs) instead of inserting their paths.
final class NotepadTextView: NSTextView {
    /// The document's line break ("\n", "\r\n" or "\r"): Return types it and pasted or dropped
    /// text is converted to it, so editing doesn't mix line break styles into the file.
    var lineBreak = "\n"

    /// Trackpad pinch: called with the gesture's total scale so far (1 = no change) and its phase.
    var onPinch: ((CGFloat, NSEvent.Phase) -> Void)?
    private var pinchScale: CGFloat = 1

    override func magnify(with event: NSEvent) {
        guard let onPinch else { return super.magnify(with: event) }
        if event.phase.contains(.began) { pinchScale = 1 }
        pinchScale = max(0.05, pinchScale * (1 + event.magnification))
        onPinch(pinchScale, event.phase)
    }

    /// ⌘ or ⌃ with the scroll wheel or a two-finger swipe: zoom in (+1) or out (−1), as in Word.
    var onZoomStep: ((Int) -> Void)?
    private var zoomScroll: CGFloat = 0
    /// How far fingers travel on a trackpad for one zoom step.
    static let zoomScrollStep: CGFloat = 24

    override func scrollWheel(with event: NSEvent) {
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard let onZoomStep, !held.isEmpty, held.isSubset(of: [.command, .control]) else {
            return super.scrollWheel(with: event)
        }
        guard event.momentumPhase.isEmpty else { return }       // no coasting on after the fingers lift
        // The way the wheel or fingers actually moved (up = zoom in), whatever the scroll direction setting.
        let up = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            if event.phase.contains(.began) { zoomScroll = 0 }
            zoomScroll += up
            while zoomScroll >= Self.zoomScrollStep { zoomScroll -= Self.zoomScrollStep; onZoomStep(1) }
            while zoomScroll <= -Self.zoomScrollStep { zoomScroll += Self.zoomScrollStep; onZoomStep(-1) }
        } else if up != 0 {
            onZoomStep(up > 0 ? 1 : -1)                         // a mouse wheel: one step a notch
        }
    }

    override func insertNewline(_ sender: Any?) {
        insertText(lineBreak, replacementRange: selectedRange())
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        insertNewline(sender)
    }

    /// Paste and text drops both come through here.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let s = pboard.string(forType: .string),
              s.utf16.contains(where: { $0 == 10 || $0 == 13 }) else {
            return super.readSelection(from: pboard, type: type)
        }
        let range = rangeForUserTextChange
        guard range.location != NSNotFound else { return false }
        insertText(LineEnding.convert(s, to: lineBreak), replacementRange: range)
        return true
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func pasteAsPlainText(_ sender: Any?) {
        let pb = NSPasteboard.general
        if pb.string(forType: .string) != nil {
            _ = readSelection(from: pb, type: .string)
        } else {
            super.pasteAsPlainText(sender)
        }
    }

    /// Dropped files (folders left out, so a folder-only drag falls back to the normal behaviour).
    private func droppedFileURLs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFileURLs(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFileURLs(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        droppedFileURLs(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFileURLs(sender)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        // Make this window the target so the files open as tabs here.
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for url in urls {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        }
        return true
    }
}

/// Where each line begins, kept up to date edit by edit so big files stay quick.
/// Owned by the document (it feeds the status bar's Ln/Col too); the ruler only reads it.
final class LineIndex {
    /// UTF-16 offset where each line begins; always starts with 0.
    private(set) var starts: [Int] = [0]

    var count: Int { starts.count }

    /// Full scan, for a new or reloaded text.
    func rebuild(_ s: NSString) {
        starts = [0] + Self.breaks(in: s, from: 0, through: s.length - 1)
    }

    /// After an edit: `range` is the edited range in the new text, `delta` the change in length.
    func edit(_ s: NSString, range: NSRange, changeInLength delta: Int) {
        // Whether a character ends a line depends only on it and the next one,
        // so rescan from just before the edit to just after it.
        let lo = max(0, range.location - 1)
        let newEnd = NSMaxRange(range)              // first unchanged character, new text
        let oldEnd = newEnd - delta                 // the same character in the old text
        let fresh = Self.breaks(in: s, from: lo, through: newEnd)
        // Old starts in (lo, oldEnd + 1] are replaced; later ones shift by delta.
        let first = index(for: lo) + 1
        var last = first
        while last < starts.count && starts[last] <= oldEnd + 1 { last += 1 }
        starts.replaceSubrange(first..<last, with: fresh)
        if delta != 0 {
            for k in (first + fresh.count)..<starts.count { starts[k] += delta }
        }
    }

    /// Index (0-based line) of the line containing offset `loc`.
    func index(for loc: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= loc { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Line starts produced by the characters in from...through: a line starts after a \n,
    /// or after a \r that isn't followed by \n (so \r\n counts once).
    private static func breaks(in s: NSString, from: Int, through: Int) -> [Int] {
        let len = s.length
        var out: [Int] = []
        var i = from
        while i <= through && i < len {
            let c = s.character(at: i)
            if c == 10 || (c == 13 && !(i + 1 < len && s.character(at: i + 1) == 10)) { out.append(i + 1) }
            i += 1
        }
        return out
    }
}

/// Line numbers down the left of the text. Wrapped lines get one number, on their first row.
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?
    private let lines: LineIndex

    init(textView: NSTextView, scrollView: NSScrollView, lines: LineIndex) {
        self.textView = textView
        self.lines = lines
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        updateThickness()

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
                                               name: NSView.frameDidChangeNotification, object: textView)
    }

    required init(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func redraw() { needsDisplay = true }

    /// Call after the text or font changes (the width follows the number of digits).
    func refresh() {
        updateThickness()
        needsDisplay = true
    }

    private var numberFont: NSFont {
        let base = textView?.font ?? Settings.font
        return NSFont(descriptor: base.fontDescriptor, size: max(9, base.pointSize * 0.85)) ?? base
    }

    private func updateThickness() {
        let digits = max(3, String(lines.count).count)
        let w = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let thickness = ceil(CGFloat(digits) * w + 18)
        if abs(ruleThickness - thickness) > 0.5 { ruleThickness = thickness }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer,
              let sv = scrollView else { return }
        let s = tv.string as NSString
        let visible = sv.contentView.bounds
        let attrs: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: NSColor.secondaryLabelColor]
        let numberHeight = ("8" as NSString).size(withAttributes: attrs).height

        func drawNumber(_ n: Int, fragmentRect: NSRect) {
            let yInText = fragmentRect.minY + tv.textContainerOrigin.y
            let y = convert(NSPoint(x: 0, y: yInText), from: tv).y
            let label = String(n) as NSString
            let size = label.size(withAttributes: attrs)
            let top = y + (fragmentRect.height - numberHeight) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: top), withAttributes: attrs)
        }

        if s.length > 0 {
            let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
            let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            var line = lines.index(for: chars.location)
            while line < lines.count {
                let start = lines.starts[line]
                if start >= s.length { break }               // empty last line: handled below
                if start > NSMaxRange(chars) { break }
                let glyph = lm.glyphIndexForCharacter(at: start)
                let frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                drawNumber(line + 1, fragmentRect: frag)
                line += 1
            }
        }
        // The empty line after a final line break (or an empty document).
        let lastStart = lines.starts.last ?? 0
        if lastStart >= s.length {
            var frag = lm.extraLineFragmentRect
            if frag.height == 0 {
                frag = NSRect(x: 0, y: 0, width: 0, height: lm.defaultLineHeight(for: tv.font ?? Settings.font))
            }
            drawNumber(lines.count, fragmentRect: frag)
        }
    }
}
