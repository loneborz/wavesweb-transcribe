import AVFoundation
import XCTest
@testable import TranscriptCore

// Quiet recordings are played louder, never the file itself changed (LTR-34).
final class PlaybackLevelTests: XCTestCase {
    private func windows(_ level: Double, peak: Double, count: Int) -> [PlaybackLevel.Window] {
        let rms = PlaybackLevel.amplitude(level)
        return Array(repeating: .init(peak: PlaybackLevel.amplitude(peak), meanSquare: rms * rms), count: count)
    }

    private func boost(_ windows: [PlaybackLevel.Window]) -> Double? {
        PlaybackLevel.curve(windows).map { PlaybackLevel.decibels($0.max()!) }
    }

    func testQuietSpeechIsRaisedByAtMostTwentyDecibels() throws {
        XCTAssertEqual(try XCTUnwrap(boost(windows(-42, peak: -24, count: 100))), 20, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(boost(windows(-28, peak: -16, count: 100))), 8, accuracy: 0.1, "up to the target")
        XCTAssertEqual(try XCTUnwrap(boost(windows(-35, peak: -10, count: 100))), 8.5, accuracy: 0.1, "up to the ceiling")
    }

    func testPausesDoNotCount() throws {
        let speech = windows(-30, peak: -18, count: 50)
        let paused = speech + windows(-65, peak: -55, count: 500) + windows(-.infinity, peak: -.infinity, count: 500)
        XCTAssertEqual(try XCTUnwrap(boost(paused)), try XCTUnwrap(boost(speech)), accuracy: 0.1)
    }

    func testLoudOrNearlySilentAudioIsLeftAlone() throws {
        XCTAssertNil(boost(windows(-18, peak: -3, count: 100)))
        XCTAssertNil(boost(windows(-30, peak: 3, count: 100)), "already past the ceiling")
        XCTAssertNil(boost(windows(-58, peak: -45, count: 100)), "room noise")
        XCTAssertNil(boost(windows(-.infinity, peak: -.infinity, count: 100)), "silence")
        XCTAssertNil(boost([]))
        XCTAssertEqual(try XCTUnwrap(boost(windows(-50, peak: -38, count: 100))), 10, accuracy: 0.1, "half way the fade")
    }

    func testAKnockDipsOnlyAroundItself() throws {
        var all = windows(-42, peak: -24, count: 200)
        all[100].peak = 0.9
        let curve = try XCTUnwrap(PlaybackLevel.curve(all))
        XCTAssertEqual(curve.count, 201)
        XCTAssertEqual(curve[100...101].max(), 1, "its window is not raised")
        for index in [0, 97, 104, 200] { XCTAssertEqual(curve[index], 10, accuracy: 0.1) }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(curve.min()), 1, "nothing is made quieter")
    }

    // The mix on a real file: quiet tone, a knock at 5 s.
    func testTheMixRaisesARealFileWithoutClipping() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PlaybackLevelTests-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let rate = 48_000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480_000))
        buffer.frameLength = 480_000
        for frame in 0..<480_000 {
            let amplitude: Float = (240_000..<240_480).contains(frame) ? 0.8 : 0.01
            buffer.floatChannelData![0][frame] = amplitude * Float(sin(2 * Double.pi * 440 * Double(frame) / rate))
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let before = try Data(contentsOf: url)

        let measured = await WaveformLoader.leveling(of: url)
        let mix = try XCTUnwrap(measured)
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: try await asset.loadTracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = mix
        reader.add(output)
        reader.startReading()
        var played: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            try sample.withAudioBufferList { buffers, _ in for buffer in buffers { played += UnsafeBufferPointer<Float>(buffer) } }
        }
        func peak(_ seconds: Range<Double>) -> Double {
            PlaybackLevel.decibels(played[Int(seconds.lowerBound * rate)..<Int(seconds.upperBound * rate)].map(abs).max() ?? 0)
        }
        XCTAssertEqual(peak(1..<4), -20, accuracy: 0.5, "-40 raised by 20")
        XCTAssertEqual(peak(6..<9), -20, accuracy: 0.5, "and again after the knock")
        XCTAssertLessThanOrEqual(peak(0..<10), PlaybackLevel.ceiling + 0.1)
        XCTAssertEqual(try Data(contentsOf: url), before, "the file is not changed")
    }
}

final class RecordingMessageTests: XCTestCase {
    func testSilenceNamesWhatToCheck() {
        XCTAssertEqual(RecordingMessage.silence(app: nil, microphone: true, seconds: 14),
                       "No sound from the microphone for 14 seconds. Recording continues. Check that it isn’t muted and is selected in System Settings › Sound.")
        XCTAssertEqual(RecordingMessage.silence(app: "Safari", microphone: false, seconds: 14),
                       "No sound from Safari for 14 seconds. Recording continues. Check that Safari is playing sound.")
        XCTAssertEqual(RecordingMessage.silence(app: "Safari", microphone: true, seconds: 14),
                       "No sound from Safari or the microphone for 14 seconds. Recording continues. Check that Safari is playing sound and the microphone isn’t muted.")
    }

    func testEveryReasonEndsAsASentence() {
        XCTAssertEqual(RecordingMessage.sentence("Failed to find any displays or windows to capture"), "Failed to find any displays or windows to capture.")
        XCTAssertEqual(RecordingMessage.sentence("Safari was closed."), "Safari was closed.")
        XCTAssertEqual(RecordingMessage.sentence("Try again? "), "Try again?")
        XCTAssertEqual(RecordingMessage.sentence(""), "")
    }
}
