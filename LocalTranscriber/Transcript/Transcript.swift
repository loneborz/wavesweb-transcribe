import Foundation

enum TranscriptTranscriber: String, Sendable {
    case speechTranscriber = "SpeechTranscriber"
    case dictationTranscriber = "DictationTranscriber"
    // The WhisperKit Core ML model (LTR-76 phase 1). The recorded names are
    // provisional until the owner decides them (doc-3 Addendum 7 F).
    case whisperLargeV3Turbo = "openai_whisper-large-v3-v20240930_turbo"
    // Cohere Transcribe 2 through AnySpeechRecognizer (doc-3 Addendum 18).
    case cohereTranscribe2Nano = "cohere-transcribe-2.0-nano"
    case cohereTranscribe2 = "cohere-transcribe-2.0"

    // The Engine written in the Markdown header and the timing sidecar.
    var engineName: String {
        switch self {
        case .speechTranscriber, .dictationTranscriber: "Apple SpeechAnalyzer"
        case .whisperLargeV3Turbo: "WhisperKit"
        case .cohereTranscribe2Nano, .cohereTranscribe2: "AnySpeechRecognizer"
        }
    }
}

struct Transcript: Sendable {
    let sourceURL: URL
    let localeIdentifier: String
    let transcriber: TranscriptTranscriber
    let duration: TimeInterval?
    let segments: [TranscriptSegment]
    // The recognizer's raw timed output, kept for the timing sidecar. The
    // Markdown is rendered from `segments` only.
    var recognition = TimedRecognition()

    var characterCount: Int {
        segments.reduce(0) { $0 + $1.text.count }
    }
}

struct TranscriptSegment: Sendable {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
}
