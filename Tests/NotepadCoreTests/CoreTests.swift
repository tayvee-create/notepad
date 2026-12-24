import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
@testable import NotepadCore

// What every version of Notepad (Mac, iPad, iPhone) must do with the same note.

@Suite struct Encodings {
    @Test func everyANSIByteSavesBackUnchanged() throws {
        let all = Data((0...255).map { UInt8($0) })
        let (text, encoding) = try #require(TextEncoding.decode(all))
        #expect(encoding == .ansi)
        #expect(encoding.encode(text) == all)
    }

    @Test(arguments: TextEncoding.allCases) func roundTrip(_ encoding: TextEncoding) throws {
        let data = try #require(encoding.encode("café\r\nnaïve"))
        let (text, found) = try #require(TextEncoding.decode(data))
        #expect(text == "café\r\nnaïve")
        #expect(found == encoding)
    }

    @Test func refusesRatherThanDamages() {
        #expect(TextEncoding.ansi.encode("日本") == nil)
        #expect(TextEncoding.decode(Data([0xFF, 0xFE, 0x41])) == nil)   // half a UTF-16 character
    }

    @Test func lineEndings() {
        #expect(LineEnding.detect(in: "a\r\nb\r\nc\n") == .crlf)
        #expect(LineEnding.detect(in: "a") == nil)
        #expect(LineEnding.convert("a\r\nb\nc\r", to: .crlf) == "a\r\nb\r\nc\r\n")
    }

    @Test(arguments: [(2, 1, 1, 2), (1, 1, 1, 2), (2, 0, 1, 0), (0, 1, 0, 1), (3, 1, 3, 1), (2, 3, 1, 5), (3, 0, 3, 0), (7, 0, 7, 0)])
    func editsNeverSplitACRLF(_ location: Int, _ length: Int, _ start: Int, _ whole: Int) {
        #expect(LineEnding.wholeBreaks(NSRange(location: location, length: length), in: "a\r\nb\r\nc")      // breaks at 1–2 and 4–5
            == NSRange(location: start, length: whole))
    }
}

@Suite struct Formatting {
    private func apply(_ kind: MarkdownFormat, _ text: String, _ location: Int, _ length: Int) -> String? {
        MarkdownCommands.change(for: kind, in: text as NSString, selection: NSRange(location: location, length: length))
            .map { (text as NSString).replacingCharacters(in: $0.range, with: $0.text) }
    }

    @Test func boldGoesOnAndOff() {
        #expect(apply(.bold, "one two", 4, 3) == "one **two**")
        #expect(apply(.bold, "one **two**", 6, 3) == "one two")
    }

    @Test func linesKeepTheirOwnEndings() {
        #expect(apply(.bullets, "a\r\nb\r\n", 0, 6) == "- a\r\n- b\r\n")
        #expect(apply(.numbers, "a\n\nb", 0, 4) == "1. a\n\n2. b")
        #expect(apply(.heading2, "# Title", 0, 0) == "## Title")
    }

    @Test func ticking() {
        #expect(apply(.tick, "- [ ] milk", 0, 0) == "- [x] milk")
        #expect(apply(.tick, "- [x] milk", 0, 0) == "- [ ] milk")
        #expect(apply(.tick, "milk", 0, 0) == nil)
    }
}

@Suite struct Preview {
    @Test func markdown() {
        let html = MarkdownHTML.render("# Hi\n\n**b** ~~s~~ `a<b`\n\n|a|b|\n|-|-:|\n|1|2|", baseURL: nil)
        #expect(html.contains("<h1>Hi</h1>"))
        #expect(html.contains("<strong>b</strong>"))
        #expect(html.contains("<del>s</del>"))
        #expect(html.contains("<code>a&lt;b</code>"))
        #expect(html.contains("text-align:right"))
    }

    @Test func pagesCannotReadOutsideTheirFolder() throws {
        let server = PreviewPageServer()
        server.folder = URL(fileURLWithPath: "/tmp/notes")
        #expect(server.fileURL(for: try #require(URL(string: "notepad-preview://page/style.css"))) != nil)
        #expect(server.fileURL(for: try #require(URL(string: "notepad-preview://page/%2e%2e/secret.txt"))) == nil)
        #expect(server.fileURL(for: try #require(URL(string: "file:///etc/hosts"))) == nil)
    }
}

@Suite struct Tables {
    @Test func liningUpNeverChangesTheText() throws {
        let text = "| Name | N |\n|---|--:|\n| A longer cell | 1 |\n"
        let font = try #require(PlatformFont(name: "Courier New", size: 13))
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        func hasRoom() -> Bool {
            var found = false
            storage.enumerateAttribute(.kern, in: NSRange(location: 0, length: storage.length)) { v, _, _ in if v != nil { found = true } }
            return found
        }
        TableAligner.alignAll(storage, font: font)
        #expect(hasRoom())
        #expect(storage.string == text)
        TableAligner.clear(storage)
        #expect(!hasRoom())
    }
}

@Suite struct Lines {
    @Test func editsMatchAFullScan() {
        let text = NSMutableString(string: "a\r\nb\nc\rd")
        let index = LineIndex()
        index.rebuild(text)
        #expect(index.starts == [0, 3, 5, 7])
        for (at, length, new) in [(1, 1, ""), (0, 0, "\r"), (3, 2, "\r\n\n"), (2, 0, "x\n")] {
            text.replaceCharacters(in: NSRange(location: at, length: length), with: new)
            let n = (new as NSString).length
            index.edit(text, range: NSRange(location: at, length: n), changeInLength: n - length)
            let fresh = LineIndex()
            fresh.rebuild(text)
            #expect(index.starts == fresh.starts)
        }
    }

    @Test func counts() {
        let (words, chars) = TextStats.count("two words\r\n")
        #expect(words == 2)
        #expect(chars == 10)        // a CRLF counts once
    }
}

@Suite struct Notes {
    private func folder(_ files: [String: String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NotepadCoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, text) in files { try text.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        return url
    }

    @Test func namesComeFromTheFirstLine() throws {
        #expect(NoteFiles.noteName(for: "\n  Shopping: food/drink\nmilk") == "Shopping- food-drink")
        #expect(NoteFiles.noteName(for: " \n ") == nil)
        let notes = try folder(["House.txt": ""])
        defer { try? FileManager.default.removeItem(at: notes) }
        #expect(NoteFiles.newNoteURL(for: "House", in: notes)?.lastPathComponent == "House 2.txt")
        #expect(NoteFiles.copyURL(for: notes.appendingPathComponent("House.txt")).lastPathComponent == "House copy.txt")
    }

    @Test func renamingKeepsTheExtension() {
        let url = URL(fileURLWithPath: "/tmp/a.md")
        #expect(NoteFiles.newName(" b ", for: url) == "b.md")
        #expect(NoteFiles.newName("b.txt", for: url) == "b.txt")
        #expect(NoteFiles.newName("a/b", for: url) == nil)
    }

    @Test func searchIgnoresCapitalsAndAccents() async throws {
        let notes = try folder(["One.txt": "First\nthe Café menu", "Two.txt": "nothing", "pic.png": "cafe"])
        defer { try? FileManager.default.removeItem(at: notes) }
        let library = NoteLibrary()
        let found = await withCheckedContinuation { c in library.list(notes) { c.resume(returning: $0) } }
        #expect(Set(found.map(\.url.lastPathComponent)) == ["One.txt", "Two.txt"])
        let hits = await withCheckedContinuation { c in library.search("cafe MENU", in: found) { c.resume(returning: $0) } }
        #expect(hits.map(\.line) == ["the Café menu"])
    }
}

@Suite struct Links {
    @Test func onlyWebAndMailOpenWithoutAsking() throws {
        let server = PreviewPageServer()
        server.folder = URL(fileURLWithPath: "/tmp/notes")
        func decide(_ s: String) throws -> PreviewLink {
            PreviewLink.decide(try #require(URL(string: s)), page: PreviewPageServer.pageURL, server: server)
        }
        let page = PreviewPageServer.pageURL.absoluteString
        #expect(try decide("https://example.com/#a") == .open(try #require(URL(string: "https://example.com/#a"))))
        #expect(try decide("mailto:a@example.com") == .open(try #require(URL(string: "mailto:a@example.com"))))
        #expect(try decide(page + "#part") == .stay)
        #expect(try decide("about:blank#part") == .stay)
        #expect(try decide("tel:123") == .ask(try #require(URL(string: "tel:123"))))
        #expect(try decide("file:///etc/hosts") == .ask(URL(fileURLWithPath: "/etc/hosts")))
        #expect(try decide("notepad-preview://page/%2e%2e/secret.txt") == .refuse)
        guard case .ask(let file) = try decide("notepad-preview://page/b.html") else { Issue.record("should ask"); return }
        #expect(file.lastPathComponent == "b.html" && file.isFileURL)
    }

    @Test func linksToOtherNotesAskInThePreview() throws {
        let folder = URL(fileURLWithPath: "/tmp/my notes", isDirectory: true)
        let html = MarkdownHTML.render("[a](Shopping%20list.txt)", baseURL: folder, forPreview: true)
        #expect(html.contains("href=\"notepad-file:///tmp/my%20notes/Shopping%20list.txt\""))
        let link = try #require(URL(string: "notepad-file:///tmp/my%20notes/Shopping%20list.txt"))
        #expect(PreviewLink.decide(link, page: nil, server: PreviewPageServer()) == .ask(URL(fileURLWithPath: "/tmp/my notes/Shopping list.txt")))
        #expect(MarkdownHTML.render("[a](b.txt)", baseURL: folder).contains("href=\"file:///"))    // copying as rich text
    }

    @Test func searchMatches() {
        #expect(SearchHit.firstMatch(of: "menu CAFE", in: "the Café menu") == NSRange(location: 4, length: 4))
        #expect(SearchHit.firstMatch(of: "x", in: "the") == nil)
        #expect(SearchHit.matches(of: "a", in: AttributedString("banana")).count == 3)
    }
}
