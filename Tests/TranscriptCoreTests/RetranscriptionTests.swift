import XCTest
@testable import TranscriptCore

// LTR-120, doc-3 Addendum 22: a saved recording is transcribed again, in place.
final class RetranscriptionTests: ManagedLibraryCase {
    private struct Refused: Error {}
    private var trashed: [String: Data] = [:]

    private func transcript(_ text: String, audio: URL, by transcriber: TranscriptTranscriber = .dictationTranscriber) -> Transcript {
        let segments = [TranscriptSegment(startTime: 0, endTime: 2, text: text)]
        return Transcript(
            sourceURL: audio, localeIdentifier: "nl-NL", transcriber: transcriber, duration: 5, segments: segments,
            recognition: TimedRecognition(results: [RecognitionResult(start: 0, end: 2, units: [
                RecognitionUnit(text: text, kind: .word, start: 0, end: 2)])]))
    }

    // A recording with a title of its own, notes, bookmarks and a pin, in a folder.
    private func recording(sidecar: Bool = true) throws -> LibraryTranscript {
        let root = folder.appendingPathComponent("Work", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let staged = try write("audio", "staging.m4a")
        let audio = try LibraryOperations.saveRecording(staged, baseName: "Live 2026-12-19 09.00.00", in: root, startedAt: created)
        let entry = audio.deletingLastPathComponent()
        let old = transcript("dit is de oude tekst", audio: audio)
        let written = try LibraryOperations.writeEntry(
            baseName: "unused", in: root, existingFolder: entry, markdown: TranscriptMarkdownRenderer.render(old), createdAt: created)
        if sidecar {
            XCTAssertNil(TranscriptSidecar.save(old, markdown: try Data(contentsOf: written.markdown), markdownURL: written.markdown))
        }
        try Data("{\\rtf1 notes}".utf8).write(to: entry.appendingPathComponent(NotesFile.fileName))
        try BookmarksFile(recordingID: UUID()).adding(milliseconds: 1_500).file.encoded()
            .write(to: entry.appendingPathComponent(BookmarksFile.fileName))
        try EntryMetadata.update(in: entry) { $0.pinned = true }
        let item = try XCTUnwrap(scan().items.first { $0.hasRecording })
        return try LibraryOperations.rename(item, to: "Plan voor het dak")
    }

    private func files(_ item: LibraryTranscript) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: item.entryFolderURL.path).map {
            ($0, try Data(contentsOf: item.entryFolderURL.appendingPathComponent($0)))
        })
    }

    private func new(for item: LibraryTranscript) throws -> (markdown: Data, sidecar: Data) {
        let again = transcript("Dit is de nieuwe tekst.", audio: try XCTUnwrap(item.recordingURL), by: .cohereTranscribe2)
        let markdown = Data(TranscriptMarkdownRenderer.render(again).utf8)
        let sidecar = TranscriptSidecar(
            recognition: again.recognition, transcriber: again.transcriber, locale: again.localeIdentifier, duration: again.duration,
            markdownFileName: item.markdownURL.lastPathComponent, markdown: markdown)
        return (markdown, try sidecar.encoded())
    }

    // Stands in for the Trash: remembers what was in it, and takes the folder away.
    private func trash(_ url: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
            trashed[url.lastPathComponent + "/" + name] = try Data(contentsOf: url.appendingPathComponent(name))
        }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: which transcripts qualify

    func testOnlyAnEntryWithItsOwnRecordingQualifies() throws {
        let item = try recording()
        let listed = try entry("Plan voor het dak")
        XCTAssertEqual(listed.recordingURL?.lastPathComponent, "Live 2026-12-19 09.00.00.m4a", "the audio keeps its name after a rename")
        XCTAssertEqual(listed.recordingURL, item.recordingURL)

        try FileManager.default.removeItem(at: try XCTUnwrap(listed.recordingURL))
        XCTAssertNil(try entry("Plan voor het dak").recordingURL, "its audio is gone")
    }

    func testImportsOlderLayoutsAndOtherAudioDoNotQualify() throws {
        try makeEntry("Import")
        try makeEntry("Package entry", audio: true)
        try writePair("Flat", in: "")
        try write("audio", "Flat.m4a")
        for item in try scan().items { XCTAssertNil(item.recordingURL, item.title) }

        var unknownLength = try recording()
        unknownLength.header.duration = nil
        XCTAssertNil(unknownLength.recordingURL, "there is no length to check the audio against")
    }

    // MARK: what the sheet starts with

    func testTheEngineFromSettingsUnlessItMadeThisTranscript() {
        func engine(_ preferred: TranscriptionEngine, _ madeBy: TranscriptionEngine?, _ usable: Set<TranscriptionEngine>) -> TranscriptionEngine {
            Retranscription.engine(preferred: preferred, madeBy: madeBy) { usable.contains($0) }
        }
        let all = Set(TranscriptionEngine.allCases)
        XCTAssertEqual(engine(.whisper, .appleSpeech, all), .whisper)
        XCTAssertEqual(engine(.appleSpeech, .appleSpeech, all), .cohere)
        XCTAssertEqual(engine(.appleSpeech, .appleSpeech, [.appleSpeech, .whisper, .cohereNano]), .cohereNano)
        XCTAssertEqual(engine(.appleSpeech, .appleSpeech, [.appleSpeech, .whisper]), .whisper, "Russian, or no Cohere")
        XCTAssertEqual(engine(.cohere, .cohere, all), .cohereNano)
        XCTAssertEqual(engine(.cohere, .appleSpeech, [.appleSpeech, .whisper]), .whisper, "the preferred one can't do it")
        XCTAssertEqual(engine(.appleSpeech, .appleSpeech, [.appleSpeech]), .appleSpeech, "nothing else is installed")
        XCTAssertEqual(engine(.appleSpeech, nil, all), .appleSpeech, "an unknown recognizer")
    }

    func testTheTranscriptsOwnLanguageIsOfferedWheneverTheEngineSupportsIt() {
        let noRussian: (TranscriptionLanguage) -> Bool = { $0 != .russian }
        XCTAssertEqual(Retranscription.languages(listed: [.dutch, .english], original: .dutch, isSupported: noRussian), [.dutch, .english])
        XCTAssertEqual(Retranscription.languages(listed: [.english], original: .dutch, isSupported: noRussian), [.dutch, .english], "hidden in Settings")
        XCTAssertEqual(Retranscription.languages(listed: [.english], original: .russian, isSupported: noRussian), [.english])
        XCTAssertEqual(Retranscription.languages(listed: [.english], original: nil, isSupported: noRussian), [.english])
    }

    func testTheEngineIsReadFromTheHeader() {
        XCTAssertEqual(TranscriptionEngine.engine(forTranscriber: "DictationTranscriber"), .appleSpeech)
        XCTAssertEqual(TranscriptionEngine.engine(forTranscriber: "cohere-transcribe-2.0"), .cohere)
        XCTAssertNil(TranscriptionEngine.engine(forTranscriber: "something else"))
    }

    func testATranscriptWithoutWordsIsNoResult() {
        let audio = URL(fileURLWithPath: "/x/a.m4a")
        XCTAssertFalse(transcript(" . … ", audio: audio).hasWords)
        XCTAssertFalse(transcript("", audio: audio).hasWords)
        XCTAssertTrue(transcript("Да.", audio: audio).hasWords)
    }

    // MARK: in place

    func testOnlyTheMarkdownAndSidecarAreReplacedAndTheOldPairIsInTheTrash() throws {
        let item = try recording()
        let before = try files(item), new = try new(for: item)
        try Retranscription.replace(.init(item), markdown: new.markdown, sidecar: new.sidecar, trasher: trash)

        var expected = before
        expected["Plan voor het dak.md"] = new.markdown
        expected["Plan voor het dak.timing.json"] = new.sidecar
        XCTAssertEqual(try files(item), expected, "title, audio, notes, bookmarks and entry.json are untouched, and nothing is left behind")
        XCTAssertEqual(trashed, [
            "Plan voor het dak (old transcript)/Plan voor het dak.md": before["Plan voor het dak.md"]!,
            "Plan voor het dak (old transcript)/Plan voor het dak.timing.json": before["Plan voor het dak.timing.json"]!,
        ])

        let listed = try entry("Plan voor het dak")
        XCTAssertEqual(listed.group?.lastPathComponent, "Work")
        XCTAssertTrue(listed.isPinned)
        XCTAssertEqual(listed.createdAt, created)
        XCTAssertEqual(listed.recordingURL, item.recordingURL)
        XCTAssertEqual(listed.header.title, "Live 2026-12-19 09.00.00", "the heading, as it was")
        let review = try TranscriptReview.load(listed)
        XCTAssertEqual(review.state, .valid)
        XCTAssertNotEqual(review.bookmarks, .none)
        XCTAssertEqual(try scan().untranscribed.count, 0)
    }

    func testATranscriptWithoutASidecarGetsOne() throws {
        let item = try recording(sidecar: false)
        let new = try new(for: item)
        try Retranscription.replace(.init(item), markdown: new.markdown, sidecar: new.sidecar, trasher: trash)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(try TranscriptReview.load(item).state, .valid)
    }

    func testNothingIsReplacedWhenTheOldPairCannotGoToTheTrash() throws {
        let item = try recording()
        let before = try files(item), new = try new(for: item)
        XCTAssertThrowsError(try Retranscription.replace(.init(item), markdown: new.markdown, sidecar: new.sidecar, trasher: { _ in throw Refused() },
                                                         swap: { _, _ in XCTFail("replaced before the old pair was safe") }))
        XCTAssertEqual(try files(item), before)
    }

    func testAFailureHalfwayPutsTheOldTranscriptBack() throws {
        for failing in ["Plan voor het dak.md", "Plan voor het dak.timing.json"] {
            let item = try recording()
            let before = try files(item), new = try new(for: item)
            XCTAssertThrowsError(try Retranscription.replace(
                .init(item), markdown: new.markdown, sidecar: new.sidecar, trasher: trash,
                swap: { new, old in
                    if old.lastPathComponent == failing { throw Refused() }
                    try Retranscription.swapFile(new, old)
                })) { XCTAssertTrue($0 is Refused) }
            XCTAssertEqual(try files(item), before, failing)
            try FileManager.default.removeItem(at: item.entryFolderURL)
        }
    }

    func testATranscriptMovedOrReplacedInFinderIsLeftAlone() throws {
        let item = try recording()
        let target = Retranscription.Target(item), new = try new(for: item)
        let moved = item.entryFolderURL.deletingLastPathComponent().appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: item.entryFolderURL, to: moved)
        let expected = LibraryError.movedMeanwhile("Plan voor het dak")
        XCTAssertThrowsError(try Retranscription.replace(target, markdown: new.markdown, sidecar: new.sidecar, trasher: trash)) {
            XCTAssertEqual($0 as? LibraryError, expected)
        }

        // Another entry that took its path is not the one that was asked for.
        try FileManager.default.copyItem(at: moved, to: item.entryFolderURL)
        let before = try files(item)
        XCTAssertThrowsError(try Retranscription.replace(target, markdown: new.markdown, sidecar: new.sidecar, trasher: trash)) {
            XCTAssertEqual($0 as? LibraryError, expected)
        }
        XCTAssertEqual(try files(item), before)
        XCTAssertTrue(trashed.isEmpty)
    }

    func testATargetIsHeldByItsOwnIdAndItsFolders() throws {
        let item = try recording()
        let target = Retranscription.Target(item)
        XCTAssertTrue(target.isAt(item.id))
        XCTAssertTrue(target.isAt(try XCTUnwrap(scan().folders.first).id))
        XCTAssertFalse(target.isAt(folder.appendingPathComponent("Wor").libraryKey))
        XCTAssertFalse(target.isAt(folder.appendingPathComponent("Other").libraryKey))
    }
}
