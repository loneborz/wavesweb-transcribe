import AVFoundation
import XCTest
@testable import TranscriptCore

// LTR-125: a Live session, the times its audio gets, its text on screen, where a
// recording goes when the live text fails, and what is saved.
final class LiveFlowTests: XCTestCase {
    private func listening() -> LiveFlow {
        var flow = LiveFlow()
        XCTAssertTrue(flow.start())
        flow.captureBegan()
        return flow
    }

    func testASessionThatHearsEverythingBecomesTheTranscript() {
        var flow = LiveFlow()
        XCTAssertTrue(flow.start())
        XCTAssertEqual(flow.phase, .starting)
        XCTAssertFalse(flow.start(), "one session at a time")
        flow.captureBegan()
        XCTAssertEqual(flow.phase, .listening)
        flow.stop()
        XCTAssertEqual(flow.phase, .finishing)
        XCTAssertFalse(flow.start(), "still saving")
        XCTAssertEqual(flow.outcome(hasText: true), .queue, "the last words are not in yet")
        flow.textCompleted()
        XCTAssertEqual(flow.outcome(hasText: true), .transcript)
        flow.reset()
        XCTAssertEqual(flow, LiveFlow())
    }

    func testLostTextKeepsRecordingAndGoesToTheQueueForGood() {
        var flow = listening()
        flow.textLost()
        XCTAssertEqual(flow.phase, .listening, "the recording goes on")
        flow.textCompleted()
        flow.stop()
        flow.textCompleted()
        XCTAssertEqual(flow.outcome(hasText: true), .queue, "partial text is never a finished transcript")
    }

    func testTextThatEndsBeforeTheRecordingIsNotComplete() {
        var flow = listening()
        flow.textCompleted()
        flow.stop()
        XCTAssertEqual(flow.outcome(hasText: true), .queue)
    }

    func testTextLostAfterStopOrWithoutAnyWordsAlsoGoesToTheQueue() {
        var late = listening()
        late.stop()
        late.textLost()
        XCTAssertEqual(late.outcome(hasText: true), .queue)

        var silent = listening()
        silent.stop()
        silent.textCompleted()
        XCTAssertEqual(silent.outcome(hasText: false), .queue)
    }

    func testLateCallbacksChangeNothing() {
        var idle = LiveFlow()
        idle.textLost(); idle.textCompleted(); idle.captureBegan(); idle.stop()
        XCTAssertEqual(idle, LiveFlow())
        // A capture that failed at once is already being saved when Start returns.
        var flow = LiveFlow()
        _ = flow.start()
        flow.stop()
        flow.captureBegan()
        XCTAssertEqual(flow.phase, .finishing)
    }

    func testTheLanguageIsRememberedWhileTheMenuListsIt() {
        let menu: ([TranscriptionLanguage], [TranscriptionLanguage]) = ([.dutch], [.english])
        XCTAssertEqual(TranscriptionLanguage.live(stored: "nl-NL", menu: menu), .dutch)
        XCTAssertEqual(TranscriptionLanguage.live(stored: "en-US", menu: menu), .english)
        XCTAssertNil(TranscriptionLanguage.live(stored: "de-DE", menu: menu), "switched off in Settings › Languages")
        XCTAssertNil(TranscriptionLanguage.live(stored: nil, menu: menu), "nothing is preselected the first time")
    }

    func testALanguageInUseIsNeverReleased() {
        let reserved = ["ru_RU", "nl_NL", "fr_FR", "en_US", "de_DE"]
        let used = ["en-US", "de-DE", "fr-FR", "ru-RU", "nl-NL"]
        func release(_ maximum: Int = 5, inUse: [String]) -> [String] {
            LocaleReservations.toRelease(needed: "es-ES", reserved: reserved, maximum: maximum, recentlyUsed: used, inUse: inUse)
        }
        XCTAssertEqual(release(inUse: []), ["nl_NL"])
        XCTAssertEqual(release(inUse: ["nl-NL"]), ["ru_RU"], "Live keeps Dutch; the next oldest makes way")
        // Too little room: the new language has to fail, not the one that is listening.
        XCTAssertEqual(release(1, inUse: ["nl-NL", "en-US"]), ["ru_RU", "fr_FR", "de_DE"])
    }
}

final class LiveAudioTests: XCTestCase {
    func testJitterNeverMakesBuffersOverlapOrLeaveAGap() {
        var clock = LiveAudioClock(sampleRate: 16_000)
        var next: Int64 = 0
        for index in 0..<56_250 { // 20 min of 1024-frame buffers at 48 kHz
            let position = Double(index) * 1_024 / 48_000 + (index.isMultiple(of: 2) ? 0.004 : -0.004)
            let frames = index % 3 == 0 ? 342 : 341 // 341 1/3 on average
            XCTAssertEqual(clock.stamp(position: position, frames: frames), next)
            next += Int64(frames)
        }
        XCTAssertEqual(Double(next) / 16_000, 1_200, accuracy: 0.001)
    }

    func testOnlyARealHoleMovesTheClockAndAnEarlyBufferNeverMovesItBack() {
        var clock = LiveAudioClock(sampleRate: 16_000)
        XCTAssertEqual(clock.stamp(position: 0, frames: 1_600), 0)
        XCTAssertEqual(clock.stamp(position: 0.149, frames: 1_600), 1_600, "jitter within the writer's tolerance")
        XCTAssertEqual(clock.stamp(position: 5.2, frames: 1_600), 83_200, "a hole")
        XCTAssertEqual(clock.stamp(position: 1, frames: 1_600), 84_800, "never back")
    }

    // The app's own writer and feed on the same buffers.
    func testTheFeedGetsTheRecordingAs16kHzInt16InFileTime() async throws {
        let feed = LiveAudioFeed(format: int16, onFailure: { XCTFail("the feed failed") })
        let (duration, failure) = try await record(seconds: 12, hole: 4..<7, into: feed)
        XCTAssertNil(failure)
        XCTAssertEqual(duration, 12, accuracy: 0.05)

        var end: Int64 = 0, holes: [Double] = [], loudFrom: Double?
        for await chunk in feed.chunks {
            XCTAssertEqual(chunk.buffer.format.commonFormat, .pcmFormatInt16)
            XCTAssertEqual(chunk.buffer.format.sampleRate, 16_000)
            XCTAssertGreaterThanOrEqual(chunk.startFrame, end, "overlap")
            if chunk.startFrame > end { holes.append(Double(chunk.startFrame - end) / 16_000) }
            let samples = UnsafeBufferPointer(start: chunk.buffer.int16ChannelData![0], count: Int(chunk.buffer.frameLength))
            if loudFrom == nil, let index = samples.firstIndex(where: { abs(Int($0)) > 4_000 }) {
                loudFrom = Double(chunk.startFrame + Int64(index)) / 16_000
            }
            end = chunk.startFrame + Int64(chunk.buffer.frameLength)
        }
        XCTAssertEqual(holes.count, 1)
        XCTAssertEqual(try XCTUnwrap(holes.first), 3, accuracy: 0.01)
        XCTAssertEqual(Double(end) / 16_000, 12, accuracy: 0.03) // whole buffers
        XCTAssertEqual(try XCTUnwrap(loudFrom), 9, accuracy: 0.01, "a word's time is its place in the audio file")
    }

    func testAFeedThatFallsBehindFailsOnceAndTheRecordingIsComplete() async throws {
        let failures = Counter()
        let feed = LiveAudioFeed(format: int16, longestBacklog: 10, onFailure: { failures.add() })
        let (duration, failure) = try await record(seconds: 12, into: feed)
        XCTAssertNil(failure)
        XCTAssertEqual(duration, 12, accuracy: 0.05)
        XCTAssertEqual(failures.count, 1)
    }

    func testAFeedThatEndedNoLongerMattersToTheRecording() async throws {
        let feed = LiveAudioFeed(format: int16, onFailure: { XCTFail("ending is no failure") })
        feed.finish()
        let (duration, failure) = try await record(seconds: 3, into: feed)
        XCTAssertNil(failure)
        XCTAssertEqual(duration, 3, accuracy: 0.05)
    }

    private nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private let int16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    // Microphone buffers as the Recorder gets them (48 kHz mono Float32, 1024 frames, host
    // times): silence, then a 1 kHz tone from 9 s.
    private func record(seconds: Double, hole: Range<Double>? = nil, into feed: LiveAudioFeed) async throws -> (Double, Error?) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let writer = try AudioTrackWriter(url: url, tracks: [(.microphone, 1, 96_000)], onFailure: {})
        writer.onAudio = feed.append
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: true)!
        let frames = 1_024
        for index in 0..<Int(seconds * 48_000 / Double(frames)) {
            let time = Double(index * frames) / 48_000
            if let hole, hole.contains(time) { continue }
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            pcm.frameLength = AVAudioFrameCount(frames)
            for frame in 0..<frames {
                let now = time + Double(frame) / 48_000
                pcm.floatChannelData![0][frame] = now >= 9 ? 0.5 * Float(sin(2 * .pi * 1_000 * now)) : 0
            }
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: 48_000),
                presentationTimeStamp: CMTime(seconds: 123_456.789 + time, preferredTimescale: 1_000_000_000), decodeTimeStamp: .invalid)
            var result: CMSampleBuffer?
            CMSampleBufferCreate(
                allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                formatDescription: format.formatDescription, sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &result)
            let sample = try XCTUnwrap(result)
            CMSampleBufferSetDataBufferFromAudioBufferList(
                sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList)
            writer.queue.sync { writer.append(sample, to: .microphone) }
            usleep(100)
        }
        let (file, failure) = try await writer.finish()
        feed.finish()
        return (try await AVURLAsset(url: file).load(.duration).seconds, failure)
    }
}

final class LiveTranscriptTests: ManagedLibraryCase {
    private func settle(_ text: String, _ start: Double, _ end: Double, in live: inout LiveTranscript) {
        live.settle(TranscriptSegment(startTime: start, endTime: end, text: text),
                    RecognitionResult(start: start, end: end, units: [RecognitionUnit(text: text, kind: .word, start: start, end: end)]))
    }

    private func layout(_ live: LiveTranscript) -> [String] { live.paragraphs.map { $0.settled + $0.changing } }

    func testSettlingOnlyChangesTheColorNeverTheLayout() {
        var live = LiveTranscript()
        let sentence = " " + String(repeating: "word ", count: 30) + "end."
        for index in 0..<8 {
            live.change(to: sentence)
            let before = layout(live)
            XCTAssertEqual(live.paragraphs.last?.changing.isEmpty, false)
            settle(sentence, Double(index), Double(index) + 1, in: &live)
            XCTAssertEqual(layout(live), before)
            XCTAssertEqual(live.paragraphs.last?.changing, "")
        }
        XCTAssertTrue(live.paragraphs.allSatisfy { $0.settled.hasPrefix("word") }, "no indent")
        XCTAssertEqual(live.paragraphs.count, 4, "two of these to a paragraph")
        XCTAssertEqual(live.paragraphs.map(\.id), [0, 1, 2, 3])
    }

    func testChangingTextReplacesItselfAndIsNotKept() {
        var live = LiveTranscript()
        live.change(to: "Mar")
        live.change(to: "Markering goedemorgen")
        XCTAssertEqual(layout(live), ["Markering goedemorgen"])
        XCTAssertFalse(live.hasText)
        XCTAssertTrue(live.segments.isEmpty)
    }

    func testDutchClosingMarksStayWithTheirSentence() {
        var live = LiveTranscript()
        settle("Dat was het", 0, 2, in: &live)
        settle(".", 2, 2, in: &live)
        live.change(to: " en nu")
        XCTAssertEqual(layout(live), ["Dat was het. en nu"])
        settle(". En nu verder", 2, 4, in: &live)
        XCTAssertEqual(layout(live), ["Dat was het. En nu verder"], "the same mark twice is written once")
        settle("? Ja", 4, 5, in: &live)
        XCTAssertEqual(layout(live), ["Dat was het. En nu verder? Ja"])
        let transcript = live.transcript(audio: folder, localeIdentifier: "nl-NL", transcriber: .dictationTranscriber, duration: 5)
        XCTAssertEqual(transcript.segments.map(\.text), ["Dat was het.", " En nu verder?", " Ja"])
        XCTAssertEqual(transcript.recognition.results.count, 4, "the raw results stay as they came")
    }

    // Saves what Apple Speech sent, result by result, as Stop does, and classifies it as Review does.
    private func review(_ results: [[String]], markdown edit: (String) -> String = { $0 }) throws -> (markdown: String, state: SidecarState, lines: [String]) {
        var live = LiveTranscript()
        for (index, units) in results.enumerated() {
            let start = Double(index) * 2
            live.settle(
                TranscriptSegment(startTime: start, endTime: start + 2, text: units.joined()),
                RecognitionResult(start: start, end: start + 2, units: units.map { text in
                    let kind = RecognitionUnit.classify(text)
                    return RecognitionUnit(text: text, kind: kind, start: kind == .word ? start : nil, end: kind == .word ? start + 1 : nil)
                }))
        }
        let transcript = live.transcript(audio: folder, localeIdentifier: "nl-NL", transcriber: .dictationTranscriber, duration: 60)
        let markdown = edit(TranscriptMarkdownRenderer.render(transcript))
        let sidecar = TranscriptSidecar(recognition: transcript.recognition, transcriber: .dictationTranscriber, locale: "nl-NL",
                                        duration: 60, markdownFileName: "x.md", markdown: Data(markdown.utf8))
        let blocks = try XCTUnwrap(TranscriptMarkdown.parse(markdown)).blocks
        let (state, lines) = TranscriptReview.classify(markdown: Data(markdown.utf8), blocks: blocks, sidecar: try sidecar.encoded())
        return (blocks.map(\.text).joined(separator: "|"), state, lines.map(\.text))
    }

    // LTR-127: the timing data kept both marks, so Review dropped every timestamp.
    func testAClosingMarkSentTwiceShowsOnceWithExactTimes() throws {
        for results in [
            [["Dat", " was"], ["."], [".", " En", " nu"]],
            [["Dat", " was"], ["."], ["."], [" En", " nu"]],
            [["Dat", " was."], [".", " En", " nu"]],
            [["Dat", " was"], ["..", " En", " nu"]],
            [["Dat", " was"], [".", ".", " En", " nu"]],
            [["Dat", " was"], [" ", "..", " En", " nu"]],
        ] {
            let review = try review(results)
            XCTAssertEqual(review.markdown, "Dat was. En nu", "\(results)")
            XCTAssertEqual(review.state, .valid, "\(results)")
            XCTAssertEqual(review.lines, ["Dat was.", "En nu"], "\(results)")
        }
    }

    func testAnEllipsisAndDifferentMarksStay() throws {
        for (mark, text) in [("...", "Dat was... En nu"), ("…", "Dat was… En nu"), ("?!", "Dat was?! En nu")] {
            let review = try review([["Dat", " was"], [mark, " En", " nu"]])
            XCTAssertEqual(review.markdown, text)
            XCTAssertEqual(review.state, .valid)
        }
    }

    // Up to 0.11.0 the Markdown got both marks; such a transcript keeps its times.
    func testMarkdownSavedWithBothMarksKeepsItsTimes() throws {
        let review = try review([["Dat", " was"], ["."], [".", " En", " nu"]]) { $0.replacingOccurrences(of: "was.", with: "was..") }
        XCTAssertEqual(review.state, .valid)
        XCTAssertEqual(review.lines, ["Dat was..", "En nu"])
    }

    // What Stop does: the recording with its bookmarks, then the live text beside it.
    func testStopSavesMarkdownTimingAudioAndBookmarksTogether() throws {
        let staging = folder.appendingPathComponent("staging", isDirectory: true)
        let library = folder.appendingPathComponent("library", isDirectory: true)
        for url in [staging, library] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let staged = staging.appendingPathComponent(StagedRecording.recordingName)
        try Data("audio".utf8).write(to: staged)
        let marks = BookmarksFile(recordingID: UUID()).adding(milliseconds: 1_500).file
        try marks.encoded().write(to: staging.appendingPathComponent(BookmarksFile.fileName))

        let audio = try LibraryOperations.saveRecording(staged, baseName: "Live 2026-12-17 09.00.00", in: library, startedAt: created)
        var live = LiveTranscript()
        settle("Goedemorgen allemaal.", 0, 2, in: &live)
        settle(" Tot morgen.", 61, 63, in: &live)
        live.change(to: " nooit afgemaakt")
        let transcript = live.transcript(audio: audio, localeIdentifier: "nl-NL", transcriber: .dictationTranscriber, duration: 64)
        let saved = try TranscriptSidecar.saveWithSidecar(transcript, markdown: TranscriptMarkdownRenderer.render(transcript), writeMarkdown: {
            try LibraryOperations.writeEntry(
                baseName: "unused", in: library, existingFolder: audio.deletingLastPathComponent(), markdown: $0, createdAt: created).markdown
        })
        XCTAssertNil(saved.sidecarWarning)

        let item = try XCTUnwrap(LibraryScanner.scanLibrary(folder: library).items.first)
        XCTAssertEqual(item.title, "Live 2026-12-17 09.00.00")
        XCTAssertEqual(item.createdAt, created)
        XCTAssertTrue(item.isNew)
        XCTAssertEqual(try LibraryScanner.scanLibrary(folder: library).untranscribed.count, 0)
        let entry = audio.deletingLastPathComponent()
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: entry.path)),
                       ["Live 2026-12-17 09.00.00.md", "Live 2026-12-17 09.00.00.timing.json", "Live 2026-12-17 09.00.00.m4a", "entry.json", "bookmarks.json"])
        let markdown = try String(contentsOf: saved.markdownURL, encoding: .utf8)
        XCTAssertTrue(markdown.contains("### 00:00:00\n\nGoedemorgen allemaal.\n\n### 00:01:01\n\nTot morgen."), markdown)
        XCTAssertFalse(markdown.contains("nooit"))
        XCTAssertEqual(BookmarkState.read(try Data(contentsOf: entry.appendingPathComponent(BookmarksFile.fileName))), .valid(marks))
    }

    // Without a transcript the same recording is offered to the Queue, its bookmarks with it.
    func testARecordingWhoseLiveTextFailedWaitsForAFullRun() throws {
        let staging = folder.appendingPathComponent("staging", isDirectory: true)
        let library = folder.appendingPathComponent("library", isDirectory: true)
        for url in [staging, library] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let staged = staging.appendingPathComponent(StagedRecording.recordingName)
        try Data("audio".utf8).write(to: staged)
        let audio = try LibraryOperations.saveRecording(staged, baseName: "Live", in: library, startedAt: created)
        let listing = try LibraryScanner.scanLibrary(folder: library)
        XCTAssertTrue(listing.items.isEmpty)
        XCTAssertEqual(listing.untranscribed.map(\.audio.lastPathComponent), [audio.lastPathComponent])
    }
}
