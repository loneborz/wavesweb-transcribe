// Where one source's track of a recording ends, against the times its buffers carry
// (LTR-34). AVAssetWriter puts audio buffers end to end and ignores a hole between
// them, so a missing stretch would move everything after it forward, away from the
// bookmarks and the other source. The hole is filled with silence instead.
// ponytail: only late buffers are corrected. A device clock that runs fast drifts ahead
// uncorrected, because fixing that means dropping recorded sound; resample if a long run shows it.
nonisolated struct TrackTimeline {
    // Smaller differences are timestamp jitter. Also the most a slow clock can drift.
    static let tolerance = 0.05

    private(set) var end: Double
    private var isEmpty = true

    init(start: Double) { end = start }

    // Adds a buffer and returns the seconds of silence to write before it.
    mutating func add(start: Double, duration: Double) -> Double {
        // The writer itself trims what a first buffer has from before the session start.
        if isEmpty, start < end { end = start }
        isEmpty = false
        let hole = start - end
        guard hole > Self.tolerance else {
            end += duration
            return 0
        }
        end = start + duration
        return hole
    }
}
