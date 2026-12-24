import Foundation
import Testing
@testable import NotepadCore

// Opening, saving and never losing text, as the iPad and iPhone app does it.

@MainActor @Suite struct Documents {
    let folder: URL
    let drafts: DraftStore

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteDocumentTests-\(UUID().uuidString)")
        folder = root.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        drafts = DraftStore(folder: root.appendingPathComponent("Drafts"))
    }

    private func open(_ name: String, _ data: Data) async throws -> NoteDocument {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        let note = NoteDocument(url: url, folder: folder, drafts: drafts)
        await note.load()
        #expect(note.state == .ready)
        return note
    }
    private func disk(_ name: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name)) }
    private var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    nonisolated static let files: [Data] = [
        Data("plain\ncafé e\u{301}\n".utf8),
        Data([0xEF, 0xBB, 0xBF]) + Data("bom\r\n".utf8),
        Data([0xFF, 0xFE]) + "wide 😀\r\nb\r\n".data(using: .utf16LittleEndian)!,
        Data([0xFE, 0xFF]) + "wide 😀\nb".data(using: .utf16BigEndian)!,
        Data("mixed\r\none\ntwo\rthree".utf8),
        Data((0...255).map { UInt8($0) }),
        Data(),
    ]

    @Test(arguments: files) func addingAndTakingAwayLeavesEveryByte(_ original: Data) async throws {
        let note = try await open("a.txt", original)
        let text = note.text
        note.textChanged(text + "x")
        await note.save()
        #expect(disk("a.txt") == note.encoding.encode(text)! + Data(note.encoding.encode("x")!.dropFirst(note.encoding.encode("")!.count)))
        note.textChanged(text)
        await note.save()
        #expect(disk("a.txt") == original)
        #expect(!note.isEdited)
        #expect(drafts.all().isEmpty)
    }

    @Test func aDeletedNoteStaysDeleted() async throws {
        let note = try await open("a.txt", Data("a".utf8))
        try Data("b".utf8).write(to: folder.appendingPathComponent("b.txt"))
        note.textChanged("a, with more")
        note.keepDraft(wait: true)
        try await note.delete(permanently: true)
        note.textChanged("typed too late")
        await note.save()
        note.keepDraft(wait: true)
        await note.checkForOutsideChange()
        #expect(names == ["b.txt"])
        #expect(!note.isEdited)
        #expect(drafts.all().isEmpty)
    }

    @Test func deletingANoteThatHasGoneIsFine() async throws {
        let note = try await open("a.txt", Data("a".utf8))
        try FileManager.default.removeItem(at: note.url!)
        try await note.delete()
        #expect(names.isEmpty)
    }

    @Test func aNoteThatCannotBeDeletedIsKept() async throws {
        let note = try await open("a.txt", Data("a".utf8))
        note.textChanged("precious")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        await #expect(throws: (any Error).self) { try await note.delete(permanently: true) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await note.save()
        #expect(disk("a.txt") == Data("precious".utf8))
    }

    @Test func deletingANoteOnlyInTheCloudTakesItsPlaceholder() throws {
        try Data().write(to: folder.appendingPathComponent(".a.txt.icloud"))
        try NoteFiles.delete(folder.appendingPathComponent("a.txt"), permanently: true)
        #expect(names.isEmpty)
    }

    @Test func openingWritesNothing() async throws {
        let note = try await open("a.txt", Data("a".utf8))
        let before = try FileManager.default.attributesOfItem(atPath: note.url!.path)[.systemFileNumber] as? Int
        await note.save()
        #expect(try FileManager.default.attributesOfItem(atPath: note.url!.path)[.systemFileNumber] as? Int == before)
    }

    @Test func newNotesAreNamedFromTheirFirstLine() async throws {
        try Data("other".utf8).write(to: folder.appendingPathComponent("House.txt"))
        let note = NoteDocument(url: nil, folder: folder, drafts: drafts)
        await note.save()
        #expect(names == ["House.txt"])                 // blank: no file
        note.textChanged("House\nroof")
        await note.save()
        #expect(names == ["House 2.txt", "House.txt"])
        note.textChanged("Garden\nroof")
        await note.save()
        #expect(names == ["Garden.txt", "House.txt"])
        #expect(disk("House.txt") == Data("other".utf8))
        let dots = NoteDocument(url: nil, folder: folder, drafts: drafts)
        dots.textChanged("...")
        await dots.save()
        #expect(disk("Untitled.txt") == Data("...".utf8))
    }

    @Test func anotherAppsChangeIsNeverOverwrittenUnasked() async throws {
        let note = try await open("a.txt", Data("one".utf8))
        try Data("theirs".utf8).write(to: note.url!)
        note.textChanged("mine")
        await note.save()
        #expect(disk("a.txt") == Data("theirs".utf8))
        #expect(note.problem == .changedElsewhere(Data("theirs".utf8)))
        #expect(drafts.all().map(\.text) == ["mine"])
        await note.keepMine()
        #expect(disk("a.txt") == Data("mine".utf8))
        #expect(note.problem == nil && drafts.all().isEmpty)

        try Data("again".utf8).write(to: note.url!)
        note.textChanged("mine 2")
        await note.checkForOutsideChange()
        note.useTheirs()
        #expect(note.text == "again" && !note.isEdited)
    }

    @Test func reloadsWhenNothingIsUnsaved() async throws {
        let note = try await open("a.txt", Data("one".utf8))
        let before = note.reloads
        await note.checkForOutsideChange()
        #expect(note.reloads == before)
        try Data("two".utf8).write(to: note.url!)
        await note.checkForOutsideChange()
        #expect(note.text == "two" && note.reloads == before + 1)
    }

    @Test func textSurvivesTheAppBeingKilled() async throws {
        let note = try await open("a.txt", Data("one\r\n".utf8))
        note.textChanged("one\r\ntwo")
        note.keepDraft(wait: true)
        // A new launch: the file is as it was, so the text goes in.
        let back = NoteDocument(draft: try #require(drafts.all().first), folder: folder, drafts: drafts)
        #expect(back.text == "one\r\ntwo" && back.lineEnding == .crlf)
        await back.save()
        #expect(disk("a.txt") == Data("one\r\ntwo".utf8))
        #expect(drafts.all().isEmpty)
    }

    @Test func steadyTypingIsKeptAsItGoes() async throws {
        let note = try await open("a.txt", Data("one".utf8))
        for n in 0..<8 {
            note.textChanged("one \(n)")
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(!drafts.all().isEmpty)          // never paused for as long as the draft delay
    }

    @Test func aDraftAsksIfTheFileChangedMeanwhile() async throws {
        let note = try await open("a.txt", Data("one".utf8))
        note.textChanged("mine")
        note.keepDraft(wait: true)
        try Data("theirs".utf8).write(to: note.url!)
        let back = NoteDocument(draft: try #require(drafts.all().first), folder: folder, drafts: drafts)
        await back.save()
        #expect(disk("a.txt") == Data("theirs".utf8))
        #expect(back.problem == .changedElsewhere(Data("theirs".utf8)))
    }

    @Test func aDraftFromAnotherFolderBecomesANewNote() async throws {
        let note = try await open("a.txt", Data("one".utf8))
        note.textChanged("Mine")
        note.keepDraft(wait: true)
        let other = folder.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("unrelated".utf8).write(to: other.appendingPathComponent("a.txt"))
        let back = NoteDocument(draft: try #require(drafts.all().first), folder: other, drafts: drafts)
        await back.save()
        #expect(try Data(contentsOf: other.appendingPathComponent("a.txt")) == Data("unrelated".utf8))
        #expect(try Data(contentsOf: other.appendingPathComponent("Mine.txt")) == Data("Mine".utf8))
    }

    @Test func textThatWontFitAsksRatherThanDropping() async throws {
        let note = try await open("a.txt", Data([0xE9]))
        note.textChanged("é日本")
        await note.save()
        #expect(note.problem == .cannotEncode(.ansi))
        #expect(disk("a.txt") == Data([0xE9]))
        #expect(drafts.all().map(\.text) == ["é日本"])
        await note.switchToUTF8()
        #expect(disk("a.txt") == Data("é日本".utf8))
    }

    @Test func aDeletedOrUnreachableFileKeepsTheText() async throws {
        let note = try await open("a.txt", Data("one".utf8))
        try FileManager.default.removeItem(at: note.url!)
        await note.checkForOutsideChange()
        #expect(note.text == "one")
        note.textChanged("one more")
        await note.save()
        #expect(disk("a.txt") == Data("one more".utf8))

        try FileManager.default.removeItem(at: folder)
        note.textChanged("still here")
        await note.save()
        guard case .saveFailed = note.problem else { Issue.record("should fail"); return }
        #expect(drafts.all().map(\.text) == ["still here"])
    }

    @Test func unreadableFilesDontOpenBlank() async throws {
        let url = folder.appendingPathComponent("a.txt")
        try Data([0xFF, 0xFE, 0x41]).write(to: url)
        let note = NoteDocument(url: url, folder: folder, drafts: drafts)
        await note.load()
        guard case .failed = note.state else { Issue.record("should fail"); return }
        note.textChanged("")
        await note.save()
        #expect(disk("a.txt") == Data([0xFF, 0xFE, 0x41]))
    }

    @Test func typingDuringASaveIsKept() async throws {
        let note = try await open("a.txt", Data("one".utf8))
        note.textChanged("two")
        async let saving: Void = note.save()
        await Task.yield()
        note.textChanged("three")
        await saving
        await note.save()
        #expect(disk("a.txt") == Data("three".utf8))
    }

    @Test func notesOnlyInICloudAreListedWithoutWaiting() async throws {
        try Data().write(to: folder.appendingPathComponent(".Far.txt.icloud"))
        try Data("near".utf8).write(to: folder.appendingPathComponent("Near.txt"))
        try Data("x".utf8).write(to: folder.appendingPathComponent(".hidden.txt"))
        func list(_ library: NoteLibrary) async -> [Note] { await withCheckedContinuation { c in library.list(folder) { c.resume(returning: $0) } } }
        let found = await list(NoteLibrary(fetchesFromCloud: true))
        #expect(Set(found.map(\.url.lastPathComponent)) == ["Far.txt", "Near.txt"])
        #expect(found.first { !$0.isDownloaded }?.url.lastPathComponent == "Far.txt")
        #expect(await list(NoteLibrary()).map(\.url.lastPathComponent) == ["Near.txt"])     // as the Mac app does
        #expect(NoteFiles.newNoteURL(for: "Far", in: folder)?.lastPathComponent == "Far 2.txt")
    }
}
