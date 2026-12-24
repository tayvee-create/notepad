import AppKit
import os

/// The Mac's own dictation: the same command macOS puts in the Edit menu. macOS handles the
/// microphone, its permission and the language; Notepad never hears anything.
final class Dictation {
    static let shared = Dictation()

    /// Whether macOS is dictating into Notepad, however it was started (the toolbar, the Edit
    /// menu, the keyboard) or stopped (those, Esc, or macOS after a silence).
    private(set) var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            log.notice("dictation \(self.isOn ? "on" : "off", privacy: .public)")
            session += 1
            if !isOn { endedAt = now }
            showState()
            if isOn, stopWhenStarted, now - requestedAt < 10, let textView = requestedIn { stop(textView) }
            stopWhenStarted = false
            requestedAt = -.infinity
        }
    }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var endedAt = -TimeInterval.infinity
    /// Goes up each time it starts or ends, so a late check can tell it's about an earlier dictation.
    private var session = 0
    /// macOS takes about half a second to start: when we asked, and whether a click since means stop.
    private var requestedAt = -TimeInterval.infinity
    private weak var requestedIn: NSTextView?
    private var stopWhenStarted = false
    private let log = Logger(subsystem: "wales.rowlands.notepad", category: "dictation")

    private init() {
        // AppKit posts these within the app; its own glowing cursor follows them. They aren't
        // documented: if they ever go away the button still works, it just doesn't stay in.
        let center = NotificationCenter.default
        for (name, on) in [("_NSTextInputContextDictationDidStartNotification", true),
                           ("_NSTextInputContextDictationDidEndNotification", false)] {
            center.addObserver(forName: NSNotification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.isOn = on
            }
        }
    }

    /// Starts it at the cursor in `textView`, or stops it. False if this Mac has no dictation.
    func toggle(in textView: NSTextView, from sender: Any?) -> Bool {
        log.notice("button clicked, dictation \(self.isOn ? "on" : "off", privacy: .public)")
        if isOn { stop(textView); return true }
        // Pressing the mouse can end it before the click arrives: that click meant stop.
        if now - endedAt < 0.5 {
            showState()          // the click flipped the button: put it back
            return true
        }
        // Clicked again before macOS has started: stop as soon as it does (or, clicked once more, don't).
        if now - requestedAt < 2 {
            stopWhenStarted.toggle()
            return true
        }
        textView.window?.makeFirstResponder(textView)
        requestedAt = now
        requestedIn = textView
        stopWhenStarted = false
        return NSApp.sendAction(NSSelectorFromString("startDictation:"), to: NSApp, from: sender)
    }

    /// NSApplication's stopDictation: only repeats startDictation:, and macOS ignores that while
    /// a mouse press has dictation paused. So use the text field's own stop, as Messages does on Send.
    private func stop(_ textView: NSTextView) {
        let command = NSSelectorFromString("_stopDictation:")
        if let context = NSTextInputContext.current ?? textView.inputContext, context.responds(to: command) {
            context.perform(command, with: nil)
        }
        let stopping = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak textView] in
            guard let self, self.isOn, self.session == stopping, let textView, let window = textView.window else { return }
            // Still going: take the cursor out of the text and put it back, which ends it too.
            self.log.notice("still on: moving the cursor out and back")
            // While a search box is being typed in, the window's responder is its field editor.
            let editor = window.firstResponder as? NSTextView
            let focus = editor?.isFieldEditor == true ? editor?.delegate as? NSResponder : window.firstResponder
            window.makeFirstResponder(nil)
            DispatchQueue.main.async { window.makeFirstResponder(focus ?? textView) }
            // If macOS never says it ended (its dictation process quit, say), don't stay stuck on.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if self.isOn, self.session == stopping { self.isOn = false }
            }
        }
    }

    /// The microphone is the app's, not one tab's, so every tab's toolbar shows the same.
    func showState() {
        for case let doc as NotepadDocument in NSDocumentController.shared.documents { doc.updateDictationButton() }
    }
}
