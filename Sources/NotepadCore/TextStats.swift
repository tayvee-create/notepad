import Foundation

/// Small facts about text, worked out the same way everywhere.
public enum TextStats {
    /// Words and characters, for the status bar.
    public static func count(_ str: String) -> (words: Int, chars: Int) {
        var words = 0
        str.enumerateSubstrings(in: str.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in words += 1 }
        return (words, str.count)
    }

    /// The Time/Date command's text, also added by .LOG files: "14:05 24/12/2026".
    public static func timeDate(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm dd/MM/yyyy"
        return f.string(from: date)
    }
}
