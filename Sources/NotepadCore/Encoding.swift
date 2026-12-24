import Foundation

/// File encodings, named as Windows Notepad names them.
public enum TextEncoding: String, CaseIterable {
    case utf8 = "UTF-8"
    case utf8BOM = "UTF-8 with BOM"
    case utf16LE = "UTF-16 LE"
    case utf16BE = "UTF-16 BE"
    case ansi = "ANSI"

    /// Works out the encoding from a byte-order mark, else UTF-8, else ANSI (Windows-1252).
    /// nil when a byte-order mark promises an encoding the rest of the file doesn't match.
    public static func decode(_ data: Data) -> (String, TextEncoding)? {
        let b = [UInt8](data.prefix(3))
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF {
            return String(data: Data(data.dropFirst(3)), encoding: .utf8).map { ($0, .utf8BOM) }
        }
        if b.count >= 2, b[0] == 0xFF, b[1] == 0xFE { return utf16(data, .utf16LittleEndian, .utf16LE) }
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF { return utf16(data, .utf16BigEndian, .utf16BE) }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }
        return (ANSI.decode(data), .ansi)   // every byte has an ANSI meaning, so this can't fail
    }

    /// The text after a UTF-16 byte-order mark, or nil if it isn't valid UTF-16.
    private static func utf16(_ data: Data, _ enc: String.Encoding, _ label: TextEncoding) -> (String, TextEncoding)? {
        guard data.count % 2 == 0 else { return nil }   // Foundation would quietly drop the odd byte
        return String(data: Data(data.dropFirst(2)), encoding: enc).map { ($0, label) }
    }

    /// nil when the text has characters this encoding can't hold (only possible for ANSI).
    public func encode(_ s: String) -> Data? {
        switch self {
        case .utf8: return Data(s.utf8)
        case .utf8BOM: return Data([0xEF, 0xBB, 0xBF]) + Data(s.utf8)
        case .utf16LE: return s.data(using: .utf16LittleEndian).map { Data([0xFF, 0xFE]) + $0 }
        case .utf16BE: return s.data(using: .utf16BigEndian).map { Data([0xFE, 0xFF]) + $0 }
        case .ansi: return ANSI.encode(s)
        }
    }
}

/// Windows-1252 done by hand, as Windows does it: the five bytes the code page leaves
/// undefined (81, 8D, 8F, 90, 9D) map to the matching control characters, so every byte
/// reads in and saves back out unchanged. (Foundation's .windowsCP1252 rejects them.)
public enum ANSI {
    private static let high: [UInt32] = [   // bytes 0x80...0x9F
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
    ]
    private static let reverse: [UInt32: UInt8] = {
        var map: [UInt32: UInt8] = [:]
        for (i, v) in high.enumerated() { map[v] = UInt8(0x80 + i) }
        return map
    }()

    public static func decode(_ data: Data) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(data.count)
        for byte in data {
            let v = (0x80...0x9F).contains(byte) ? high[Int(byte) - 0x80] : UInt32(byte)
            scalars.append(Unicode.Scalar(v)!)
        }
        return String(scalars)
    }

    public static func encode(_ s: String) -> Data? {
        var out = Data()
        out.reserveCapacity(s.utf8.count)
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if let byte = reverse[v] { out.append(byte) }
            else if v < 0x80 || (0xA0...0xFF).contains(v) { out.append(UInt8(v)) }
            else { return nil }
        }
        return out
    }
}

/// Line break styles. The text keeps a file's own breaks exactly as read, so mixed breaks and
/// stray CRs save back unchanged; new breaks (Return, paste) use the file's main style.
public enum LineEnding: String, CaseIterable {
    case crlf = "Windows (CRLF)"
    case lf = "Unix (LF)"
    case cr = "Macintosh (CR)"

    public var characters: String {
        switch self {
        case .crlf: return "\r\n"
        case .lf: return "\n"
        case .cr: return "\r"
        }
    }

    /// The most common line break in the text, or nil if it has none.
    public static func detect(in s: String) -> LineEnding? {
        var crlf = 0, lf = 0, cr = 0
        let u = Array(s.utf16)
        var i = 0
        while i < u.count {
            if u[i] == 13 {
                if i + 1 < u.count, u[i + 1] == 10 { crlf += 1; i += 1 } else { cr += 1 }
            } else if u[i] == 10 {
                lf += 1
            }
            i += 1
        }
        if crlf + lf + cr == 0 { return nil }
        if crlf >= lf && crlf >= cr { return .crlf }
        return lf >= cr ? .lf : .cr
    }

    /// An edit's range, stretched so it never cuts a CRLF in half: Backspace after one takes both
    /// characters, and typing in the middle of one goes before it.
    public static func wholeBreaks(_ range: NSRange, in text: NSString) -> NSRange {
        func splits(_ at: Int) -> Bool {
            at > 0 && at < text.length && text.character(at: at - 1) == 13 && text.character(at: at) == 10
        }
        var start = range.location, end = NSMaxRange(range)
        if splits(start) { start -= 1 }
        if range.length == 0 { end = start } else if splits(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// Every line break in `s` (CRLF, LF or CR) turned into `breakString`.
    public static func convert(_ s: String, to breakString: String) -> String {
        let lf = normalise(s)
        return breakString == "\n" ? lf : lf.replacingOccurrences(of: "\n", with: breakString)
    }

    public static func convert(_ s: String, to ending: LineEnding) -> String { convert(s, to: ending.characters) }

    /// Turns every kind of line break into \n.
    public static func normalise(_ s: String) -> String {
        // Check code units: Swift treats "\r\n" as one Character, so s.contains("\r") misses it.
        guard s.utf16.contains(13) else { return s }
        return s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
