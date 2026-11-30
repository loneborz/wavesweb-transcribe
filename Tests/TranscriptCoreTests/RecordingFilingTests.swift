import XCTest
@testable import TranscriptCore

// LTR-105: an optional title and folder for a recording.
final class RecordingFilingTests: ManagedLibraryCase {
    let defaultName = "Recording 2026-11-30 10.00.00 (Microphone)"

    private func savedRecording(_ name: String? = nil, in parent: URL? = nil) throws -> URL {
        let staged = try write("recorded", "staging-\(UUID().uuidString)/recording.m4a")
        return try LibraryOperations.saveRecording(staged, baseName: name ?? defaultName, in: parent ?? folder, startedAt: created)
    }

    private func names(in url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix("staging") }.sorted()
    }

    func testTitlesAreMadeSafeAndBlankKeepsTheDefault() {
        XCTAssertEqual(EntryName.sanitized("  Client call: Q4/plan  ", fallback: defaultName), "Client call- Q4-plan")
        XCTAssertEqual(EntryName.sanitized("..hidden", fallback: defaultName), "hidden")
        XCTAssertEqual(EntryName.sanitized("Line\nbreak", fallback: defaultName), "Line break")
        for blank in ["", "   ", "\n\t ", "..."] {
            XCTAssertEqual(EntryName.sanitized(blank, fallback: defaultName), defaultName, "blank \(blank.debugDescription)")
        }
    }

    func testRoutingUsesALibraryFolderAndFallsBackToRecent() throws {
        let clients = folder.appendingPathComponent("Clients", isDirectory: true)
        try FileManager.default.createDirectory(at: clients, withIntermediateDirectories: false)
        XCTAssertEqual(LibraryOperations.recordingParent(nil, root: folder), folder)
        XCTAssertEqual(LibraryOperations.recordingParent(clients, root: folder), clients)
        XCTAssertEqual(LibraryOperations.recordingParent(folder.appendingPathComponent("Gone"), root: folder), folder, "deleted since")
        let nested = clients.appendingPathComponent("Deeper", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        XCTAssertEqual(LibraryOperations.recordingParent(nested, root: folder), folder, "only folders directly in the library")
        XCTAssertEqual(LibraryOperations.recordingParent(FileManager.default.temporaryDirectory, root: folder), folder)
    }

    func testATitledRecordingIsSavedIntoTheChosenFolderWithoutClobbering() throws {
        let clients = folder.appendingPathComponent("Clients", isDirectory: true)
        try FileManager.default.createDirectory(at: clients, withIntermediateDirectories: false)
        let first = try savedRecording("Standup", in: clients)
        let second = try savedRecording("Standup", in: clients)
        XCTAssertEqual(first.path, clients.appendingPathComponent("Standup/Standup.m4a").path)
        XCTAssertEqual(second.path, clients.appendingPathComponent("Standup 2/Standup 2.m4a").path)
    }

    func testFilingRenamesAndMovesTheWaitingRecording() throws {
        let audio = try savedRecording()
        try Data("{}".utf8).write(to: audio.deletingLastPathComponent().appendingPathComponent(BookmarksFile.fileName))
        let clients = folder.appendingPathComponent("Clients", isDirectory: true)
        try FileManager.default.createDirectory(at: clients, withIntermediateDirectories: false)

        let moved = try LibraryOperations.fileRecording(audio: audio, title: " Acme / kickoff ", in: clients)
        XCTAssertEqual(moved.path, clients.appendingPathComponent("Acme - kickoff/Acme - kickoff.m4a").path)
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "recorded")
        XCTAssertEqual(try names(in: moved.deletingLastPathComponent()),
                       [BookmarksFile.fileName, "Acme - kickoff.m4a", EntryMetadata.fileName].sorted())
        XCTAssertEqual(try names(in: folder), ["Clients"], "nothing left in Recent")

        // The transcript then lands in the same folder.
        let written = try LibraryOperations.writeEntry(
            baseName: "ignored", in: folder, existingFolder: moved.deletingLastPathComponent(),
            markdown: markdown(name: moved.lastPathComponent), createdAt: Date())
        XCTAssertEqual(written.markdown.lastPathComponent, "Acme - kickoff.md")
        XCTAssertEqual(try entry("Acme - kickoff").group?.lastPathComponent, "Clients")
    }

    func testBlankTitleKeepsTheNameAndUnchangedIsANoOp() throws {
        let audio = try savedRecording()
        XCTAssertEqual(try LibraryOperations.fileRecording(audio: audio, title: "   ", in: folder), audio)
        let clients = folder.appendingPathComponent("Clients", isDirectory: true)
        try FileManager.default.createDirectory(at: clients, withIntermediateDirectories: false)
        let moved = try LibraryOperations.fileRecording(audio: audio, title: "", in: clients)
        XCTAssertEqual(moved.lastPathComponent, defaultName + ".m4a", "blank keeps the default name")
        XCTAssertEqual(moved.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "Clients")
    }

    func testFilingNeverOverwritesATakenName() throws {
        try makeEntry("Standup")
        let audio = try savedRecording()
        let moved = try LibraryOperations.fileRecording(audio: audio, title: "Standup", in: folder)
        XCTAssertEqual(moved.deletingLastPathComponent().lastPathComponent, "Standup 2")
        XCTAssertEqual(moved.lastPathComponent, "Standup 2.m4a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Standup/Standup.md").path))
        // Its own name is not a collision: filing again changes nothing.
        XCTAssertEqual(try LibraryOperations.fileRecording(audio: moved, title: "Standup", in: folder), moved)
    }

    func testACaseOnlyRenameWorks() throws {
        let audio = try savedRecording("standup")
        let moved = try LibraryOperations.fileRecording(audio: audio, title: "Standup", in: folder)
        XCTAssertEqual(moved.lastPathComponent, "Standup.m4a")
        XCTAssertEqual(try names(in: folder), ["Standup"])
    }
}
