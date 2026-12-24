import NotepadCore
import SwiftUI

extension UIColor {
    /// The paper: white, or in Dark Mode the same dark grey as the preview.
    static let note = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 30 / 255, alpha: 1) : .white }
}

/// The plain-text editor. The text goes in and comes out exactly as it is in the file; Return and
/// Paste use the file's own line break.
struct TextEditorView: UIViewRepresentable {
    let note: NoteDocument
    let reloads: Int            // changes when the note's text was replaced from its file
    let find: String?           // opened from a search: start at the first match
    let isShown: Bool
    let onChange: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(note) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: UIFont(name: "Courier New", size: 17) ?? .monospacedSystemFont(ofSize: 17, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.backgroundColor = .note
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 24, right: 10)
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        // Curly quotes, long dashes and helpful spaces would change what you typed.
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.allowsEditingTextAttributes = false
        if #available(iOS 18.0, *) { view.supportsAdaptiveImageGlyph = false }
        view.accessibilityLabel = "Note text"
        view.text = note.text
        context.coordinator.shown = reloads
        if let find, let match = SearchHit.firstMatch(of: find, in: note.text) {
            DispatchQueue.main.async {
                view.selectedRange = match
                view.becomeFirstResponder()
                view.scrollRangeToVisible(match)
            }
        } else if note.url == nil {
            DispatchQueue.main.async { view.becomeFirstResponder() }    // a new note: ready to type
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onChange = onChange
        if !isShown, view.isFirstResponder { DispatchQueue.main.async { view.resignFirstResponder() } }
        guard context.coordinator.shown != reloads else { return }
        // Changed elsewhere: show the new text, keeping your place. Old undo steps don't fit it.
        context.coordinator.shown = reloads
        let selection = view.selectedRange, offset = view.contentOffset
        view.text = note.text
        view.undoManager?.removeAllActions()
        let length = (note.text as NSString).length
        let start = min(selection.location, length)
        view.selectedRange = NSRange(location: start, length: min(selection.length, length - start))
        view.layoutIfNeeded()
        let lowest = max(-view.adjustedContentInset.top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
        view.setContentOffset(CGPoint(x: 0, y: min(offset.y, lowest)), animated: false)
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        let note: NoteDocument
        var shown = 0
        var onChange: () -> Void = {}
        private var converting = false

        init(_ note: NoteDocument) { self.note = note }

        /// Typed, pasted or dropped line breaks become the file's own kind, and a CRLF is deleted
        /// whole (left to itself, Backspace takes only half of it).
        func textView(_ view: UITextView, shouldChangeTextIn asked: NSRange, replacementText text: String) -> Bool {
            guard !converting else { return true }
            let range = LineEnding.wholeBreaks(asked, in: view.textStorage.mutableString)
            let hasBreaks = text.utf16.contains { $0 == 10 || $0 == 13 }
            let wanted = hasBreaks ? LineEnding.convert(text, to: note.lineEnding) : text
            guard range != asked || !(wanted as NSString).isEqual(to: text),
                  let start = view.position(from: view.beginningOfDocument, offset: range.location),
                  let end = view.position(from: start, offset: range.length),
                  let target = view.textRange(from: start, to: end) else { return true }
            converting = true
            view.replace(target, withText: wanted)      // undoes in one step, like typing
            converting = false
            view.scrollRangeToVisible(view.selectedRange)
            textViewDidChange(view)
            return false
        }

        func textViewDidChange(_ view: UITextView) {
            guard !converting else { return }
            note.textChanged(view.text)
            onChange()
        }
    }
}
