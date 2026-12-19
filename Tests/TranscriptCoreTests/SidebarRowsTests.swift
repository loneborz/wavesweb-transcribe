import XCTest
@testable import TranscriptCore

// LTR-122: the sidebar's row order and what its keys do.
final class SidebarRowsTests: ManagedLibraryCase {
    private var sections: LibrarySections!
    private var work: LibraryFolder.ID!, empty: LibraryFolder.ID!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try makeEntry("Loose")
        try makeEntry("Inside", in: "Work")
        try makeEntry("Star", in: "Work", pinned: true)
        try makeEntry("Old", archived: true)
        let url = folder.appendingPathComponent("Empty")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        sections = LibrarySections(try scan())
        work = folder.appendingPathComponent("Work").libraryKey
        empty = url.libraryKey
    }

    private func id(_ title: String) throws -> LibraryTranscript.ID { try entry(title).id }

    private func rows(queue: [SidebarSelection] = [], archive: Bool = false, open: Set<LibraryFolder.ID>) -> SidebarRows {
        SidebarRows(queue: queue, sections: sections, showsArchive: archive) { open.contains($0.folder.id) }
    }

    func testRowsFollowTheSidebarAndLeaveOutWhatIsClosed() throws {
        let job = SidebarSelection.job(UUID())
        let all = rows(queue: [job], archive: true, open: [work]).rows.map(\.tag)
        XCTAssertEqual(all.prefix(6), [.newTranscription, .live, job, .pinned(try id("Star")), .transcript(try id("Loose")), .folder(empty)])
        XCTAssertEqual(all[6], .folder(work))
        XCTAssertEqual(Set(all[7...8]), [.transcript(try id("Inside")), .transcript(try id("Star"))])
        XCTAssertEqual(all[9...], [.transcript(try id("Old"))])

        XCTAssertEqual(rows(open: []).rows.map(\.tag),
                       [.newTranscription, .live, .pinned(try id("Star")), .transcript(try id("Loose")), .folder(empty), .folder(work)])
    }

    func testUpAndDownStopAtTheEndsAndStartAtTheTop() throws {
        let rows = rows(open: [])
        let star = SidebarSelection.pinned(try id("Star"))
        XCTAssertEqual(rows.action(for: .down, highlighted: .newTranscription, open: nil), .highlight(.live))
        XCTAssertEqual(rows.action(for: .down, highlighted: .live, open: nil), .highlight(star))
        XCTAssertEqual(rows.action(for: .up, highlighted: star, open: nil), .highlight(.live))
        XCTAssertEqual(rows.action(for: .up, highlighted: .newTranscription, open: nil), .highlight(.newTranscription))
        XCTAssertEqual(rows.action(for: .down, highlighted: .folder(work), open: nil), .highlight(.folder(work)))
        // Hidden in a closed folder.
        XCTAssertEqual(rows.action(for: .down, highlighted: .transcript(try id("Inside")), open: nil), .highlight(.newTranscription))
    }

    func testLeftAndRightCloseAndOpenFoldersAndLeftLeadsToTheFolder() throws {
        let closed = rows(archive: true, open: []), open = rows(open: [work])
        XCTAssertEqual(closed.action(for: .right, highlighted: .folder(work), open: nil), .setOpen(work, true))
        XCTAssertNil(closed.action(for: .left, highlighted: .folder(work), open: nil))
        XCTAssertEqual(open.action(for: .left, highlighted: .folder(work), open: nil), .setOpen(work, false))
        XCTAssertNil(open.action(for: .right, highlighted: .folder(work), open: nil))
        XCTAssertEqual(open.action(for: .left, highlighted: .transcript(try id("Inside")), open: nil), .highlight(.folder(work)))
        for tag in [.newTranscription, .pinned(try id("Star")), .transcript(try id("Loose")), .transcript(try id("Old"))] as [SidebarSelection] {
            XCTAssertNil(closed.action(for: .left, highlighted: tag, open: nil))
            XCTAssertNil(closed.action(for: .right, highlighted: tag, open: nil))
        }
    }

    func testRenameAndTrashActOnTheHighlightedVisibleRowOnly() throws {
        let rows = rows(queue: [.job(UUID())], open: [])
        let loose = SidebarSelection.transcript(try id("Loose")), inside = SidebarSelection.transcript(try id("Inside"))
        XCTAssertEqual(rows.action(for: .rename, highlighted: loose, open: loose), .rename(loose))
        XCTAssertEqual(rows.action(for: .trash, highlighted: loose, open: loose), .trash(loose))
        // The folder, never the transcript that is open meanwhile.
        XCTAssertEqual(rows.action(for: .trash, highlighted: .folder(work), open: loose), .trash(.folder(work)))
        XCTAssertEqual(rows.action(for: .rename, highlighted: .folder(work), open: loose), .rename(.folder(work)))
        for tag in [inside, .newTranscription, .live, rows.rows[2].tag] {
            XCTAssertNil(rows.action(for: .trash, highlighted: tag, open: tag))
            XCTAssertNil(rows.action(for: .rename, highlighted: tag, open: tag))
        }
    }

    func testEscapeLeavesOnlyAHighlightedFolder() throws {
        let rows = rows(open: [])
        let inside = SidebarSelection.transcript(try id("Inside"))
        XCTAssertEqual(rows.action(for: .escape, highlighted: .folder(work), open: inside), .highlight(inside))
        XCTAssertNil(rows.action(for: .escape, highlighted: inside, open: inside))
        XCTAssertNil(rows.action(for: .escape, highlighted: .newTranscription, open: .newTranscription))
    }

    // LTR-127: deleting the open transcript returns to the page the user came from.
    func testTheLastPageIsTranscribeOrLiveWhicheverWasShownLast() {
        func last(_ shown: [SidebarSelection?]) -> SidebarSelection {
            shown.reduce(.newTranscription) { .lastPage($0, showing: $1) }
        }
        XCTAssertEqual(last([]), .newTranscription)
        XCTAssertEqual(last([.live, .transcript("/a"), .transcript("/renamed"), .pinned("/b")]), .live)
        XCTAssertEqual(last([.live, .newTranscription, .transcript("/a")]), .newTranscription)
        XCTAssertEqual(last([.live, .pending(UUID()), .job(UUID()), nil]), .live)
    }
}
