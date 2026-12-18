import AVFoundation
import os
import Speech

// Live's recognizer (LTR-125): Apple Speech on the microphone audio the Recorder is
// saving at the same time. The Recorder never depends on it: whatever goes wrong here
// only ends the live text. One per window, and one session at a time (LiveFlow).
@MainActor @Observable
final class LiveSession {
    // Whether the chosen language can start.
    enum Readiness: Equatable {
        case none
        case checking
        case downloading(Double)
        case ready
        case failed(String)
    }

    // Apple's newer model where it has the language, else its dictation model (Dutch).
    private enum Model {
        case speech(SpeechTranscriber, Locale)
        case dictation(DictationTranscriber, Locale)

        var module: any SpeechModule {
            switch self {
            case .speech(let module, _): module
            case .dictation(let module, _): module
            }
        }
        var locale: Locale {
            switch self { case .speech(_, let locale), .dictation(_, let locale): locale }
        }
        var transcriber: TranscriptTranscriber {
            switch self {
            case .speech: .speechTranscriber
            case .dictation: .dictationTranscriber
            }
        }
    }

    private static let log = Logger(subsystem: "nl.wavesweb.LocalTranscriber", category: "live")
    // How long Stop waits for the last words; they normally take less than half a second.
    private static let longestFinish = 20.0

    private(set) var readiness = Readiness.none
    private(set) var flow = LiveFlow()
    private(set) var text = LiveTranscript()
    // The language being recognized, or the last one prepared.
    private(set) var language: TranscriptionLanguage?

    @ObservationIgnored private var model: Model?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var feed: LiveAudioFeed?
    @ObservationIgnored private var hold: UUID?
    // Tells a late callback of an earlier session that it is stale.
    @ObservationIgnored private var session = 0

    var isActive: Bool { flow.phase != .idle }

    // MARK: before Start

    // Gets the language's files ready, downloading them when this Mac lacks them.
    func prepare(_ language: TranscriptionLanguage?) async {
        guard !isActive else { return }
        self.language = language
        guard let language else { return readiness = .none }
        readiness = .checking
        do {
            let model = try await Self.model(for: language)
            let hold = TranscriptionService.hold(model.locale)
            defer { TranscriptionService.release(hold) }
            var download: Task<Void, Never>?
            defer { download?.cancel() }
            try await TranscriptionService.installAssets(for: model.module, locale: model.locale) { progress in
                download = Task { [weak self] in
                    while !Task.isCancelled, let self, self.language == language {
                        self.readiness = .downloading(progress.fractionCompleted)
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
            }
            download?.cancel()
            // Another language may have been chosen meanwhile.
            if self.language == language, !isActive, !Task.isCancelled { readiness = .ready }
        } catch {
            guard self.language == language, !Task.isCancelled else { return }
            readiness = .failed(error.localizedDescription)
        }
    }

    private static func model(for language: TranscriptionLanguage) async throws -> Model {
        let (speech, dictation) = await TranscriptionService.supportedLocales(for: language.locale)
        if let speech {
            return .speech(SpeechTranscriber(
                locale: speech, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [.audioTimeRange]), speech)
        }
        guard let dictation else { throw TranscriptionError.unsupportedLocale(language.rawValue) }
        return .dictation(DictationTranscriber(
            locale: dictation, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults],
            attributeOptions: [.audioTimeRange]), dictation)
    }

    // MARK: a session

    // Starts Apple Speech and returns the feed for the Recorder. Nil when it can't start:
    // nothing is recorded then, and `readiness` says why.
    func start() async -> LiveAudioFeed? {
        guard let language, readiness == .ready, flow.start() else { return nil }
        session += 1
        let id = session
        text = LiveTranscript()
        do {
            let model = try await Self.model(for: language)
            guard id == session else { return nil }
            // Held until the session ends, so no Queue job can release it.
            hold = TranscriptionService.hold(model.locale)
            // A Queue job may have released it since `prepare`.
            try await TranscriptionService.installAssets(for: model.module, locale: model.locale) { _ in }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [model.module]),
                  format.commonFormat == .pcmFormatInt16 else { throw LiveError.noAudioFormat }
            let analyzer = SpeechAnalyzer(
                modules: [model.module], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
            try await analyzer.prepareToAnalyze(in: format)
            // The window closed meanwhile.
            guard id == session else { return nil }
            let feed = LiveAudioFeed(format: format) { [weak self] in
                Task { @MainActor in self?.lose(LiveError.feedStopped, in: id) }
            }
            (self.model, self.analyzer, self.feed) = (model, analyzer, feed)
            recognize(feed, with: analyzer, model, in: id)
            return feed
        } catch {
            guard id == session else { return nil }
            end()
            readiness = .failed(error.localizedDescription)
            return nil
        }
    }

    private func recognize(_ feed: LiveAudioFeed, with analyzer: SpeechAnalyzer, _ model: Model, in id: Int) {
        var resultsEnded = false
        let results = Task {
            defer { resultsEnded = true }
            switch model {
            case .speech(let module, _):
                for try await result in module.results { receive(result.text, result.range, isFinal: result.isFinal, in: id) }
            case .dictation(let module, _):
                for try await result in module.results { receive(result.text, result.range, isFinal: result.isFinal, in: id) }
            }
        }
        // An error here can come long before the audio ends.
        Task { do { try await results.value } catch { lose(error, in: id) } }
        Task {
            do {
                let rate = CMTimeScale(feed.format.sampleRate)
                let input = feed.chunks.map {
                    AnalyzerInput(buffer: $0.buffer, bufferStartTime: CMTime(value: $0.startFrame, timescale: rate))
                }
                // Returns when the recording has stopped and all of it was read.
                let last = try await analyzer.analyzeSequence(input)
                // Results that end before the audio does mean a recognizer that gave up quietly.
                guard let last, !resultsEnded else { throw LiveError.endedEarly }
                try await analyzer.finalizeAndFinish(through: last)
                try await results.value
                if id == session { flow.textCompleted() }
            } catch {
                lose(error, in: id)
            }
        }
    }

    private func receive(_ text: AttributedString, _ range: CMTimeRange, isFinal: Bool, in id: Int) {
        guard id == session, flow.text == .following else { return }
        let string = String(text.characters)
        guard isFinal else { return self.text.change(to: string) }
        let start = range.start.seconds, end = range.end.seconds
        self.text.settle(TranscriptSegment(startTime: start, endTime: end, text: string),
                         TranscriptionService.recognitionResult(from: text, start: start, end: end))
    }

    // The live text ends here; the recording does not.
    private func lose(_ error: Error, in id: Int) {
        guard id == session, isActive, flow.text == .following else { return }
        Self.log.error("live text stopped: \(error.localizedDescription, privacy: .public)")
        flow.textLost()
        feed?.finish()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
    }

    func captureBegan() { flow.captureBegan() }

    // The recording is saved: the session now only waits for its last words.
    func stop() { flow.stop() }

    // The transcript of the saved audio, or nil when the recording must go to the Queue.
    func finish(audio: URL) async -> Transcript? {
        let id = session
        feed?.finish()
        let deadline = Date.now.addingTimeInterval(Self.longestFinish)
        while flow.text == .following, id == session, Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        lose(LiveError.tooSlow, in: id)
        guard id == session, let model, let language, flow.outcome(hasText: text.hasText) == .transcript else { return nil }
        let file = try? AVAudioFile(forReading: audio)
        return text.transcript(
            audio: audio, localeIdentifier: language.rawValue, transcriber: model.transcriber,
            duration: file.map { Double($0.length) / $0.processingFormat.sampleRate })
    }

    // Ends the session, whatever it was doing. Its text is gone; the audio is the Recorder's.
    func end() {
        session += 1
        feed?.finish()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        if let hold { TranscriptionService.release(hold) }
        (model, analyzer, feed, hold) = (nil, nil, nil, nil)
        flow.reset()
    }

    private enum LiveError: LocalizedError {
        case noAudioFormat, feedStopped, endedEarly, tooSlow

        var errorDescription: String? {
            switch self {
            case .noAudioFormat: "Apple Speech can’t take microphone audio on this Mac."
            case .feedStopped: "The audio could not be passed on in time."
            case .endedEarly: "Recognition ended before the recording did."
            case .tooSlow: "The last words took too long."
            }
        }
    }
}
