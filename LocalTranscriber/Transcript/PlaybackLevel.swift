import Foundation

// How much louder a quiet recording is played (LTR-34), as Sound Check does: only
// while playing, the file never changes. AVFoundation stays in the app (WaveformLoader).
nonisolated enum PlaybackLevel {
    // The audio is measured in windows this long (seconds).
    static let window = 0.1
    // The most the volume changes in a window. AVFoundation's mixer follows at most 40 a
    // second, however short the ramp (measured on macOS 27.2).
    static let steepest: Float = 3
    // dBFS: the level speech is raised to, and the loudest a boosted peak may get.
    static let target = -20.0
    static let ceiling = -1.5
    static let maximumBoost = 20.0
    // The boost fades out between these levels (dBFS): below them there is little but noise.
    static let fullBoostLevel = -45.0
    static let noBoostLevel = -55.0

    struct Window: Equatable, Sendable {
        var peak: Float        // loudest sample
        var meanSquare: Float
    }

    // The volume at every window boundary (one more than there are windows), to be
    // ramped in between. Nil when the audio is played as it is: loud enough, or too
    // quiet to be speech. Never below 1. A rare loud peak, such as a knock, dips the
    // volume around itself instead of keeping the whole recording quiet.
    static func curve(_ windows: [Window]) -> [Float]? {
        // The level of what is heard: without silence, then without the pauses.
        let sounding = windows.filter { decibels($0.meanSquare.squareRoot()) > -60 }
        guard let average = level(of: sounding) else { return nil }
        let speech = sounding.filter { decibels($0.meanSquare.squareRoot()) > average - 10 }
        guard let level = level(of: speech) else { return nil }

        let usualPeak = usual(speech.map(\.peak))
        let fade = min(max((level - noBoostLevel) / (fullBoostLevel - noBoostLevel), 0), 1)
        let boost = min(target - level, maximumBoost, ceiling - decibels(usualPeak)) * fade
        // Less than 1 dB is not heard.
        guard boost >= 1 else { return nil }

        let gain = amplitude(boost), limit = amplitude(ceiling)
        let allowed = windows.map { $0.peak > 0 ? min(gain, max(1, limit / $0.peak)) : gain }
        // Both ends of a window stay within what its peak allows, so the ramp does too.
        var curve = zip([allowed[0]] + allowed, allowed + [allowed[allowed.count - 1]]).map { min($0, $1) }
        // No steeper than the mixer follows, so it is down in time.
        for index in curve.indices.dropFirst() { curve[index] = min(curve[index], curve[index - 1] + steepest) }
        for index in curve.indices.dropLast().reversed() { curve[index] = min(curve[index], curve[index + 1] + steepest) }
        return curve
    }

    // The mean level, in which a few loud windows count no more than the usual loudest.
    private static func level(of windows: [Window]) -> Double? {
        guard !windows.isEmpty else { return nil }
        let squares = windows.map(\.meanSquare), most = usual(squares)
        let sum = squares.reduce(0.0) { $0 + Double(min($1, most)) }
        return 10 * log10(sum / Double(windows.count))
    }

    // What 95% of the values stay within.
    private static func usual(_ values: [Float]) -> Float { values.sorted()[Int(0.95 * Double(values.count - 1))] }

    static func decibels(_ amplitude: Float) -> Double { amplitude > 0 ? 20 * log10(Double(amplitude)) : -.infinity }
    static func amplitude(_ decibels: Double) -> Float { Float(pow(10, decibels / 20)) }
}
