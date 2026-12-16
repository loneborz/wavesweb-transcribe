import Foundation

// Cohere Transcribe gives one result for up to 35 seconds of speech. The Markdown sorts
// text under minute headings by each segment's start, so a result is split into the same
// lines Review shows, each at its own words' time. The raw result stays whole in the sidecar.
nonisolated enum CohereRecognition {
    static func segments(_ result: RecognitionResult) -> [TranscriptSegment] {
        var last = result.start ?? 0
        return ReviewLines.group(TimedRecognition(results: [result])).map { line in
            // A line without a time of its own keeps its place; the renderer sorts by start.
            let start = max(last, line.start ?? last)
            last = start
            return TranscriptSegment(startTime: start, endTime: max(start, line.end ?? start), text: line.text)
        }
    }
}
