import Foundation

// The recognizer a job runs with (doc-3 Addenda 9 and 18): one saved preference, Apple
// Speech by default. Another engine is chosen explicitly; none ever replaces another.
nonisolated enum TranscriptionEngine: String, Sendable, CaseIterable, Identifiable {
    case appleSpeech
    case whisper
    case cohereNano
    case cohere

    var id: String { rawValue }

    static let preferenceKey = "transcriptionEngine"

    // The saved preference; a missing or unknown value is Apple Speech.
    static func preferred(in defaults: UserDefaults = .standard) -> TranscriptionEngine {
        defaults.string(forKey: preferenceKey).flatMap(TranscriptionEngine.init) ?? .appleSpeech
    }

    // Whether a job can be created with this engine now. There is no other engine
    // to try instead: an engine without its model blocks the input. Apple Speech needs
    // none, so it is not asked about.
    func canStartJob(modelInstalled: (TranscriptionEngine) -> Bool) -> Bool {
        self == .appleSpeech || modelInstalled(self)
    }

    // User-facing names (D6; doc-3 Addendum 18).
    var title: String {
        switch self {
        case .appleSpeech: "Apple Speech"
        case .whisper: ModelManifest.whisper.title
        case .cohereNano: ModelManifest.cohereNano.title
        case .cohere: ModelManifest.cohere.title
        }
    }

    // Beside the language in the Queue.
    var shortTitle: String {
        switch self {
        case .appleSpeech: "Apple Speech"
        case .whisper: "Whisper"
        case .cohereNano: "Cohere 2 Nano"
        case .cohere: "Cohere 2"
        }
    }

    // The name a transcript header's Transcriber line is shown with (LTR-101): the
    // engine's own title for a known recognizer, else the recorded text as it is.
    static func displayName(forTranscriber recorded: String) -> String {
        engine(forTranscriber: recorded)?.title ?? recorded
    }

    // The engine behind a transcript header's Transcriber line; nil when it is not known.
    static func engine(forTranscriber recorded: String) -> TranscriptionEngine? {
        switch TranscriptTranscriber(rawValue: recorded) {
        case .whisperLargeV3Turbo?: .whisper
        case .cohereTranscribe2Nano?: .cohereNano
        case .cohereTranscribe2?: .cohere
        case .speechTranscriber?, .dictationTranscriber?: .appleSpeech
        case nil: nil
        }
    }

    // Picks this engine's own transcriber; BatchQueue calls only the one picked,
    // so a failure fails the job instead of reaching another engine.
    func transcriber<T>(appleSpeech: T, whisper: T, cohereNano: T, cohere: T) -> T {
        switch self {
        case .appleSpeech: appleSpeech
        case .whisper: whisper
        case .cohereNano: cohereNano
        case .cohere: cohere
        }
    }

    // The line under a language in Choose Language. Dutch only: measured on a real
    // conversation, where Apple's model wrote about two thirds of the words (LTR-80).
    func caution(for language: TranscriptionLanguage) -> String? {
        self == .appleSpeech && language == .dutch ? "May miss words. Cohere Transcribe 2 is more complete." : nil
    }

    // The language code for a locale identifier ("nl-NL" -> "nl"), or nil when the
    // engine does not support that language. `supported` is the runtime's own list
    // (WhisperKit's Constants.languages values, CohereSpeechModel.supportedLanguageCodes).
    static func languageCode(for identifier: String, supported: Set<String>) -> String? {
        let code = Locale(identifier: identifier).language.languageCode?.identifier
        return code.flatMap { supported.contains($0) ? $0 : nil }
    }
}
