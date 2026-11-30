import Foundation

// The staging view's waveform (LTR-106): the loudest sample of each of `binCount`
// equal slices of the audio, fed in chunks as the decoder delivers them, so a long
// recording never sits in memory. AVFoundation stays in the app (WaveformLoader).
nonisolated struct WaveformPeaks {
    private(set) var bins: [Float]
    private let totalFrames: Int
    private var frame = 0

    // `totalFrames` is the expected length; frames past it land in the last bin.
    init(binCount: Int, totalFrames: Int) {
        bins = Array(repeating: 0, count: max(binCount, 0))
        self.totalFrames = max(totalFrames, 1)
    }

    mutating func add<Samples: Sequence>(_ samples: Samples) where Samples.Element == Float {
        guard !bins.isEmpty else { return }
        let last = bins.count - 1
        for sample in samples {
            let index = min(frame * bins.count / totalFrames, last)
            frame += 1
            // A non-finite sample counts as silence.
            guard sample.isFinite else { continue }
            bins[index] = max(bins[index], abs(sample))
        }
    }

    // Scaled so the loudest slice is 1; silence stays a flat line of zeros.
    var normalized: [Float] {
        guard let peak = bins.max(), peak > 0 else { return bins }
        return bins.map { $0 / peak }
    }

    static func normalizedPeaks(of samples: [Float], binCount: Int) -> [Float] {
        var peaks = WaveformPeaks(binCount: binCount, totalFrames: samples.count)
        peaks.add(samples)
        return peaks.normalized
    }
}
