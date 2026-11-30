import XCTest
@testable import TranscriptCore

// The staging view's waveform peaks (LTR-106).
final class WaveformPeaksTests: XCTestCase {
    func testLoudestSampleOfEachSliceNormalized() {
        let samples: [Float] = [0.1, -0.5, 0.2, 0.25, 0, -0.05]
        XCTAssertEqual(WaveformPeaks.normalizedPeaks(of: samples, binCount: 3), [1, 0.5, 0.1])
    }

    func testSilenceStaysFlat() {
        XCTAssertEqual(WaveformPeaks.normalizedPeaks(of: [0, 0, 0, 0], binCount: 2), [0, 0])
        XCTAssertEqual(WaveformPeaks.normalizedPeaks(of: [], binCount: 2), [0, 0])
    }

    func testChunksMatchOnePass() {
        let samples = (0..<1000).map { Float(sin(Double($0) / 7)) * Float($0 % 13) / 13 }
        var chunked = WaveformPeaks(binCount: 40, totalFrames: samples.count)
        for start in stride(from: 0, to: samples.count, by: 97) {
            chunked.add(samples[start..<min(start + 97, samples.count)])
        }
        XCTAssertEqual(chunked.normalized, WaveformPeaks.normalizedPeaks(of: samples, binCount: 40))
    }

    func testFramesPastTheExpectedLengthLandInTheLastSlice() {
        var peaks = WaveformPeaks(binCount: 2, totalFrames: 2)
        peaks.add([0.2, 0.4, 0.8, 0.6])
        XCTAssertEqual(peaks.normalized, [0.25, 1])
    }

    func testNonFiniteSamplesAreSilence() {
        XCTAssertEqual(WaveformPeaks.normalizedPeaks(of: [.nan, 0.5, .infinity, 0.25], binCount: 2), [1, 0.5])
    }

    func testMoreSlicesThanSamples() {
        XCTAssertEqual(WaveformPeaks.normalizedPeaks(of: [0.5, 1], binCount: 4), [0.5, 0, 1, 0])
    }
}
