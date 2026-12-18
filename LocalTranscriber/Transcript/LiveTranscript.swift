import Foundation

// What Live shows and, at Stop, saves (LTR-125). Apple Speech sends one changing result
// at a time, each replacing the last, until its final form settles it. Only settled
// results are kept for the transcript.
struct LiveTranscript {
    struct Paragraph: Identifiable, Equatable {
        let id: Int
        var settled: String
        var changing = ""
    }

    // A result that starts after this many characters starts a new paragraph.
    static let paragraphLength = 240

    private(set) var segments: [TranscriptSegment] = []
    private(set) var recognition = TimedRecognition()
    private var settled: [Paragraph] = []
    private var changing = ""

    var hasText: Bool { segments.contains { $0.text.contains { $0.isLetter || $0.isNumber } } }

    mutating func change(to text: String) { changing = text }

    mutating func settle(_ segment: TranscriptSegment, _ result: RecognitionResult) {
        segments.append(segment)
        recognition.results.append(result)
        changing = ""
        settled = Self.adding(segment.text, to: settled, at: \.settled)
    }

    // The changing text is placed exactly where it will settle, so settling changes its
    // color and never its line.
    var paragraphs: [Paragraph] { Self.adding(changing, to: settled, at: \.changing) }

    private static func adding(
        _ text: String, to paragraphs: [Paragraph], at part: WritableKeyPath<Paragraph, String>
    ) -> [Paragraph] {
        var paragraphs = paragraphs
        let startsParagraph = (paragraphs.last?.settled.count ?? paragraphLength) >= paragraphLength
        var (mark, text) = TranscriptSegment.splittingLeadingMark(text)
        // A previous sentence's closing mark stays with that sentence.
        if let last = paragraphs.last {
            // Once, also when it comes twice (see reattachingLeadingMarks).
            if !last.settled.hasSuffix(mark) { paragraphs[paragraphs.count - 1][keyPath: part] += mark }
        } else {
            text = mark + text
        }
        // Results bring their own leading space, which must not indent a paragraph.
        text = String(text.drop(while: \.isWhitespace))
        guard !text.isEmpty else { return paragraphs }
        if startsParagraph {
            var paragraph = Paragraph(id: paragraphs.count, settled: "")
            paragraph[keyPath: part] = text
            return paragraphs + [paragraph]
        }
        let last = paragraphs.count - 1
        let before = paragraphs[last].settled + paragraphs[last].changing
        paragraphs[last][keyPath: part] += (TextSpacing.needsSpace(between: before, and: text) ? " " : "") + text
        return paragraphs
    }

    func transcript(audio: URL, localeIdentifier: String, transcriber: TranscriptTranscriber, duration: TimeInterval?) -> Transcript {
        Transcript(
            sourceURL: audio, localeIdentifier: localeIdentifier, transcriber: transcriber, duration: duration,
            segments: transcriber == .dictationTranscriber ? TranscriptSegment.reattachingLeadingMarks(segments) : segments,
            recognition: recognition)
    }
}
