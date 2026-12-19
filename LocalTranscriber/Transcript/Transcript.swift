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

    var hasWords: Bool { segments.contains { $0.text.contains { $0.isLetter || $0.isNumber } } }

    var characterCount: Int {
        segments.reduce(0) { $0 + $1.text.count }
    }
}

struct TranscriptSegment: Sendable {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
}

extension TranscriptSegment {
    // DictationTranscriber starts each result after the first with the previous
    // sentence's closing mark (". De temperatuur"), or sends that mark by itself.
    // ".." is one mark sent twice (LTR-127); "..." is an ellipsis.
    nonisolated static func splittingLeadingMark(_ text: String) -> (mark: String, text: String) {
        let trimmed = text.drop(while: \.isWhitespace)
        let mark = trimmed.prefix(while: isMark)
        guard !mark.isEmpty else { return ("", text) }
        let isDoubled = mark.count == 2 && mark.first == mark.last
        return (String(isDoubled ? mark.prefix(1) : mark), String(trimmed.dropFirst(mark.count)))
    }

    nonisolated fileprivate static func isMark(_ character: Character) -> Bool { ".,?!;:…،؟؛".contains(character) }

    // Moves those marks back to where they belong. After a long pause the same mark can
    // come twice, each time by itself: it is written once (LTR-125).
    static func reattachingLeadingMarks(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments.reduce(into: []) { result, segment in
            let (mark, text) = splittingLeadingMark(segment.text)
            guard !mark.isEmpty, let previous = result.popLast() else {
                result.append(segment)
                return
            }
            result.append(TranscriptSegment(
                startTime: previous.startTime, endTime: previous.endTime,
                text: previous.text.hasSuffix(mark) ? previous.text : previous.text + mark))
            guard !text.isEmpty else { return }
            result.append(TranscriptSegment(startTime: segment.startTime, endTime: segment.endTime, text: text))
        }
    }
}

nonisolated extension TimedRecognition {
    // The same rule as `reattachingLeadingMarks`, for the raw results in a timing sidecar: a
    // closing mark that came twice stays once, so that Review's lines spell the Markdown (LTR-127).
    var withoutRepeatedMarks: TimedRecognition {
        var previous: String?
        return TimedRecognition(results: results.map { result in
            let whole = result.units.map(\.text).joined()
            let (mark, text) = TranscriptSegment.splittingLeadingMark(whole)
            guard !mark.isEmpty, let before = previous else {
                previous = whole
                return result
            }
            let isRepeated = before.hasSuffix(mark)
            previous = text.isEmpty ? (isRepeated ? before : before + mark) : text

            var result = result
            var keep = isRepeated ? "" : mark
            var atStart = true
            result.units = result.units.compactMap { unit in
                guard atStart else { return unit }
                let space = unit.text.prefix(while: \.isWhitespace)
                let rest = unit.text.dropFirst(space.count)
                let marks = rest.prefix(while: TranscriptSegment.isMark)
                atStart = marks.count == rest.count
                guard !marks.isEmpty else { return unit }
                var unit = unit
                unit.text = space + keep + rest.dropFirst(marks.count)
                keep = ""
                return unit.text.isEmpty ? nil : unit
            }
            return result
        })
    }
}
