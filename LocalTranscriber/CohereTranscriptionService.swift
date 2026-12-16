// Re-exports Speech and has types of the same names: never import both in one file.
import AnySpeechRecognizer
import os

// Cohere Transcribe 2 and 2 Nano through AnySpeechRecognizer on Core ML (doc-3
// Addendum 18). Recognition is fully local: the model comes from ModelStore's folder in
// the app's container, so the package's own download is never used. Neither is the
// cloud client that is part of the package (OpenAISpeechModel). Never falls back to
// another engine.
struct CohereTranscriptionService {
    static let nano = CohereTranscriptionService(variant: .transcribe2Nano, transcriber: .cohereTranscribe2Nano, store: .cohereNano)
    static let large = CohereTranscriptionService(variant: .transcribe2, transcriber: .cohereTranscribe2, store: .cohere)

    private static let log = Logger(subsystem: "nl.wavesweb.LocalTranscriber", category: "cohere")

    let variant: CohereSpeechModel.Variant
    let transcriber: TranscriptTranscriber
    let store: ModelStore

    static func supports(_ language: TranscriptionLanguage) -> Bool {
        TranscriptionEngine.languageCode(for: language.rawValue, supported: CohereSpeechModel.supportedLanguageCodes) != nil
    }

    // Same shape as TranscriptionService.transcribe, so BatchQueue can call either.
    func transcribe(
        url: URL,
        locale: Locale,
        onPhaseChange: @MainActor (TranscriptionPhase) -> Void = { _ in },
        onProgress: @escaping @MainActor (_ position: TimeInterval, _ total: TimeInterval) -> Void = { _, _ in }
    ) async throws -> Transcript {
        let title = store.manifest.title
        let localeIdentifier = locale.identifier.replacingOccurrences(of: "_", with: "-")
        guard let language = TranscriptionEngine.languageCode(for: localeIdentifier, supported: CohereSpeechModel.supportedLanguageCodes) else {
            throw CohereTranscriptionError.unsupportedLanguage(title, localeIdentifier)
        }
        store.refresh()
        guard store.isInstalled else { throw CohereTranscriptionError.modelNotInstalled(title) }

        // Video is exported to audio first, exactly as for Apple Speech.
        let audio = try await TranscriptionService.prepareAudio(for: url, onPhaseChange: onPhaseChange)
        defer { audio.removeTemporaryFile() }
        let file = try audio.open()
        let sampleRate = file.processingFormat.sampleRate
        let duration = sampleRate.isFinite && sampleRate > 0 ? Double(file.length) / sampleRate : nil

        // The package's default compute units on purpose: encoder on the GPU, decoder on the
        // CPU. The conversions square in fp16 with `pow`, which gave garbage on the Neural
        // Engine of an M2 Pro (FluidAudio issue 1242).
        let speechTranscriber = SpeechTranscriber(
            model: CohereSpeechModel(
                variant: variant,
                assets: .directory(store.modelFolder),
                language: Locale.Language(identifier: language),
                transcriptMode: .verbatim
            ),
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )
        let analyzer = SpeechAnalyzer(modules: [speechTranscriber])

        // Loading takes under a second; the GPU then prepares the model during the first
        // segment. So this phase lasts until the first text (or the end of a silent file).
        onPhaseChange(.preparingModel)
        store.preparationStarted()
        var isPreparing = true
        func prepared(_ succeeded: Bool) {
            guard isPreparing else { return }
            isPreparing = false
            store.preparationEnded(succeeded: succeeded)
        }
        defer { prepared(false) }

        let start = ContinuousClock.now
        var segments: [TranscriptSegment] = []
        var recognition = TimedRecognition()
        do {
            async let analysis: Void = Self.analyze(file, with: analyzer)
            for try await result in speechTranscriber.results {
                if isPreparing {
                    prepared(true)
                    onPhaseChange(.transcribing)
                    Self.log.info("first text after \(start.duration(to: .now), privacy: .public)")
                }
                let end = result.range.end.seconds
                let recognized = TranscriptionService.recognitionResult(
                    from: result.text, start: result.range.start.seconds, end: end)
                recognition.results.append(recognized)
                segments += CohereRecognition.segments(recognized)
                if let duration, duration > 0, end.isFinite { onProgress(min(end, duration), duration) }
            }
            try await analysis
            // The result stream ends quietly when cancelled: never return what it collected.
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CohereTranscriptionError.recognitionFailed(title, error.localizedDescription)
        }
        prepared(true)
        Self.log.info("transcribed in \(start.duration(to: .now), privacy: .public)")

        return Transcript(
            sourceURL: url,
            localeIdentifier: localeIdentifier,
            transcriber: transcriber,
            duration: duration,
            segments: segments,
            recognition: recognition
        )
    }

    // Cancelling the job stops the analyzer at once (LTR-81).
    private static func analyze(_ file: AVAudioFile, with analyzer: SpeechAnalyzer) async throws {
        try await withTaskCancellationHandler {
            _ = try await analyzer.analyzeSequence(from: file)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

enum CohereTranscriptionError: LocalizedError {
    case unsupportedLanguage(String, String)
    case modelNotInstalled(String)
    case recognitionFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .unsupportedLanguage(let title, let locale):
            "\(title) doesn’t support \(locale). Choose another language or engine."
        case .modelNotInstalled(let title):
            "\(title) isn’t installed. Download it in Settings › Models, then choose Retry."
        case .recognitionFailed(let title, let reason):
            "\(title) couldn’t transcribe this file: \(reason)"
        }
    }
}
