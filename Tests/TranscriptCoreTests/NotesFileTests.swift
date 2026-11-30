import XCTest
@testable import TranscriptCore

// LTR-99: notes beside a transcript, written lazily and only by the user.
final class NotesFileTests: ManagedLibraryCase {
    let rtf = Data("{\\rtf1 Takeaway}".utf8)

    func testAnEntryKeepsNotesInItsFolderAndALooseTranscriptBesideIt() throws {
        let entryMD = try makeEntry("Talk", in: "Work")
        try writePair("Loose")
        XCTAssertEqual(NotesFile.url(for: try entry("Talk")), entryMD.deletingLastPathComponent().appendingPathComponent("notes.rtf"))
        XCTAssertEqual(NotesFile.url(for: try entry("Loose")).lastPathComponent, "Loose.notes.rtf")
        XCTAssertEqual(NotesFile.url(for: try entry("Loose")).deletingLastPathComponent().libraryKey, folder.libraryKey)
    }

    func testNothingIsWrittenUntilThereIsContentAndClearingRemovesTheFile() throws {
        try makeEntry("Talk")
        try writePair("Loose")
        for title in ["Talk", "Loose"] {
            let url = NotesFile.url(for: try entry(title))
            let before = try snapshot()
            try NotesFile.save(Data("{\\rtf1 }".utf8), text: " \n\t", to: url)
            XCTAssertEqual(try snapshot(), before, "whitespace never creates a file")
            XCTAssertNil(try NotesFile.read(at: url))

            try NotesFile.save(rtf, text: "Takeaway", to: url)
            XCTAssertEqual(try NotesFile.read(at: url), rtf)
            try NotesFile.save(Data("{\\rtf1 Two}".utf8), text: "Two", to: url)
            XCTAssertEqual(try NotesFile.read(at: url), Data("{\\rtf1 Two}".utf8), "overwrites its own file")

            try NotesFile.save(rtf, text: "  ", to: url)
            XCTAssertFalse(NotesFile.exists(at: url), "cleared notes remove the file")
            // Folder dates change with any file added or removed; the files themselves must not.
            XCTAssertEqual(try snapshot().filter { !$0.value.hasPrefix("dir") }, before.filter { !$0.value.hasPrefix("dir") },
                           "the transcript's own files are untouched")
        }
    }

    func testNotesTravelWithARenamedMovedOrTrashedEntry() throws {
        try makeEntry("Talk")
        _ = try LibraryOperations.createOrganizationFolder(named: "Work", in: folder)
        try NotesFile.save(rtf, text: "Takeaway", to: NotesFile.url(for: try entry("Talk")))

        let renamed = try LibraryOperations.rename(try entry("Talk"), to: "Interview")
        XCTAssertEqual(try NotesFile.read(at: NotesFile.url(for: renamed)), rtf)
        let moved = try LibraryOperations.move(renamed, to: folder.appendingPathComponent("Work"), root: folder)
        XCTAssertEqual(try NotesFile.read(at: NotesFile.url(for: moved)), rtf)

        let work = LibraryFolder(url: folder.appendingPathComponent("Work"))
        XCTAssertEqual(try LibraryOperations.inspect(work), .init(entryCount: 1, unmanaged: []), "notes.rtf is the app's own file")
        var trashed: [URL] = []
        try LibraryOperations.trash(try entry("Interview")) { trashed.append($0) }
        XCTAssertEqual(trashed, [moved.entryFolderURL], "the whole folder, notes included")
    }

    // The app never renames, moves or trashes a loose Markdown file, so its notes
    // can never be left behind by it: every such action is refused for both.
    func testALooseTranscriptAndItsNotesStayTogether() throws {
        try writePair("Loose")
        let item = try entry("Loose")
        try NotesFile.save(rtf, text: "Takeaway", to: NotesFile.url(for: item))
        XCTAssertEqual(try scan().items.map(\.title), ["Loose"], "the notes file is not listed")
        let before = try snapshot()
        XCTAssertThrowsError(try LibraryOperations.rename(item, to: "X"))
        XCTAssertThrowsError(try LibraryOperations.move(item, to: folder, root: folder))
        XCTAssertThrowsError(try LibraryOperations.trash(item) { _ in XCTFail("must not trash") })
        XCTAssertEqual(try snapshot(), before)
    }
}
