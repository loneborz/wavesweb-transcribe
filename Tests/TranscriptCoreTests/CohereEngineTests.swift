import XCTest
@testable import TranscriptCore

final class CohereEngineTests: XCTestCase {
    func testManifestsAreThePinnedModels() {
        XCTAssertEqual(ModelManifest.cohereNano.totalBytes, 941_831_251)
        XCTAssertEqual(ModelManifest.cohere.totalBytes, 2_236_436_492)
        for manifest in [ModelManifest.cohereNano, .cohere] {
            XCTAssertEqual(Set(manifest.files.map(\.path)).count, 19)
            XCTAssertTrue(manifest.files.allSatisfy { $0.sha256.count == 64 })
        }
        XCTAssertEqual(
            ModelManifest.cohereNano.remoteURL(for: ModelManifest.cohereNano.files[0]).absoluteString,
            "https://huggingface.co/mattt/cohere-transcribe-2.0-nano-coreml/resolve/96c4d63d020f86ff192f938621da6b7c321abc2c/AudioEncoder.mlmodelc/analytics/coremldata.bin"
        )
    }

    // Removing or downloading one model must never touch another's folder or state.
    func testEveryModelHasItsOwnFolderAndKey() {
        let stores = TranscriptionEngine.allCases.compactMap { ModelStore.store(for: $0) }
        XCTAssertEqual(stores.count, 3)
        XCTAssertNil(ModelStore.store(for: .appleSpeech))
        XCTAssertEqual(Set(stores.map(\.folder.path)).count, 3)
        XCTAssertEqual(Set(stores.map(\.manifest.preparedKey)).count, 3)
        // Where earlier versions installed Whisper: moving it would cost users a new download.
        XCTAssertTrue(ModelStore.whisper.modelFolder.path.hasSuffix("/Whisper/openai_whisper-large-v3-v20240930_turbo"))
        XCTAssertEqual(ModelManifest.whisper.preparedKey, "whisperPreparedOnOSBuild")
    }

    func testEachEngineAsksAboutItsOwnModel() {
        XCTAssertTrue(TranscriptionEngine.cohereNano.canStartJob { $0 == .cohereNano })
        XCTAssertFalse(TranscriptionEngine.cohere.canStartJob { $0 == .cohereNano })
    }

    private func word(_ text: String, _ start: Double, _ end: Double) -> RecognitionUnit {
        RecognitionUnit(text: text, kind: .word, start: start, end: end)
    }
    private let space = RecognitionUnit(text: " ", kind: .punctuation)

    private func transcript(_ results: [RecognitionResult]) -> Transcript {
        Transcript(sourceURL: URL(fileURLWithPath: "/tmp/a.m4a"), localeIdentifier: "nl-NL", transcriber: .cohereTranscribe2Nano,
                   duration: 90, segments: results.flatMap(CohereRecognition.segments), recognition: TimedRecognition(results: results))
    }

    // A 35 s result that crosses a minute puts each sentence under its own minute.
    func testALongResultIsSplitAtSentencesForTheMinuteHeadings() {
        let result = RecognitionResult(start: 40, end: 70, units: [
            word("Goedemiddag,", 50, 51), space, word("welkom.", 51, 52), space, word("Tot", 61, 62), space, word("slot.", 62, 63),
        ])
        let segments = CohereRecognition.segments(result)
        XCTAssertEqual(segments.map(\.text), ["Goedemiddag, welkom.", "Tot slot."])
        XCTAssertEqual(segments.map(\.startTime), [50, 61])
        let markdown = TranscriptMarkdownRenderer.render(transcript([result]))
        XCTAssertTrue(markdown.contains("### 00:00:50\n\nGoedemiddag, welkom.\n\n### 00:01:01\n\nTot slot."), markdown)
    }

    // Words without a time, or a result without any, keep their place and text.
    func testUntimedSpeechKeepsItsOrder() {
        let half = RecognitionResult(start: 0, end: 30, units: [
            word("Een.", 5, 6), space, RecognitionUnit(text: "Twee.", kind: .word), space, word("Drie.", 8, 9),
        ])
        XCTAssertEqual(CohereRecognition.segments(half).map(\.startTime), [5, 5, 8])
        XCTAssertEqual(CohereRecognition.segments(half).map(\.text), ["Een.", "Twee.", "Drie."])
        let untimed = RecognitionResult(start: 30, end: 60, units: [RecognitionUnit(text: " Te snel gesproken.", kind: .segment)])
        XCTAssertEqual(CohereRecognition.segments(untimed).map(\.startTime), [30])
    }

    // What the app writes is listed by the library and has exact times in Review.
    func testWrittenTranscriptIsRecognizedWithValidTiming() throws {
        let transcript = transcript([
            RecognitionResult(start: 0, end: 31, units: [word("N'est-ce", 1, 2), space, word("pas", 2, 3), RecognitionUnit(text: " ? ", kind: .punctuation), word("Oui.", 4, 5)]),
            RecognitionResult(start: 31, end: 62, units: [space, word("12,5", 59, 60), RecognitionUnit(text: " % ", kind: .punctuation), word("plus.", 61, 62)]),
        ])
        let markdown = Data(TranscriptMarkdownRenderer.render(transcript).utf8)
        let parsed = try XCTUnwrap(TranscriptMarkdown.parse(String(decoding: markdown, as: UTF8.self)))
        XCTAssertEqual(parsed.header.transcriber.map(TranscriptionEngine.displayName(forTranscriber:)), "Cohere Transcribe 2 Nano")
        let sidecar = try TranscriptSidecar(recognition: transcript.recognition, transcriber: transcript.transcriber, locale: transcript.localeIdentifier,
                                            duration: transcript.duration, markdownFileName: "a.md", markdown: markdown).encoded()
        XCTAssertEqual(TranscriptReview.classify(markdown: markdown, blocks: parsed.blocks, sidecar: sidecar).0, .valid)
    }
}
