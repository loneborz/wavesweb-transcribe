import Foundation

nonisolated enum ReviewDisplay {
    static let textSizeKey = "reviewTextSize"
    static let timestampsKey = "reviewShowsLineTimestamps"
    static let defaultTextSize = ReviewTextSize.medium
    static let showsTimestampsByDefault = true

    // One typography for the transcript (timed and untimed) and the Notes beside it
    // (LTR-104): the system font at the chosen ReviewTextSize, this extra space between
    // wrapped lines, and line 1's top this far below the bars' shared hairline.
    static let lineSpacing = 4.0
    static let firstLineTop = 16.0

    // The subtitle's parts joined by " · ", skipping missing or blank ones, so a
    // header without a value never leaves a doubled separator (LTR-104).
    static func metadataLine(_ parts: [String?]) -> String {
        parts.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    // The widest of these timestamps with every digit as 0 (LTR-92). Drawn hidden in
    // monospaced digits, it sizes the timestamp column to this transcript: "0:00"
    // for short ones, "0:00:00" from an hour. "0:00" when there is no timestamp.
    static func gutterTemplate(for timestamps: [String?]) -> String {
        let widest = timestamps.compactMap { $0 }.max { $0.count < $1.count } ?? "0:00"
        return String(widest.map { $0.isNumber ? "0" : $0 })
    }

    // A minute heading ("00:01:15") in the reader's own format ("1:15"), so untimed
    // transcripts read like timed ones (LTR-102). Any other heading is shown as written.
    static func headingLabel(_ heading: String) -> String {
        TranscriptMarkdown.clock(heading).map(TimestampFormat.string) ?? heading
    }
}

nonisolated enum ReviewTextSize: String, CaseIterable {
    case small, medium, large

    var title: String { rawValue.capitalized }

    var pointSize: Int {
        switch self {
        case .small: 12
        case .medium: 14
        case .large: 17
        }
    }
}

// A timed line can be labelled even when there is no valid playback target.
nonisolated struct ReviewLineTimestamp: Equatable {
    let text: String?
    let seekLabel: String?

    init(_ line: ReviewLine, playableDuration: Double?) {
        text = line.start.map(TimestampFormat.string)
        if let text, let playableDuration, LineTimeline.seekTarget(for: line, audioDuration: playableDuration) != nil {
            seekLabel = "Play from \(text)"
        } else {
            seekLabel = nil
        }
    }
}
