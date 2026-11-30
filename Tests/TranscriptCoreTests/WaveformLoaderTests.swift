import AVFoundation
import XCTest
@testable import TranscriptCore

// The staging view's AVAssetReader on real files (LTR-106). An invalid reader setting
// throws an Objective-C exception that aborts the process, so these tests crash rather
// than fail if a setting goes wrong again.
final class WaveformLoaderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WaveformLoaderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // One second of 440 Hz: loud in the first half, quiet in the second.
    private func writeTone(_ name: String, settings: [String: Any], channels: AVAudioChannelCount) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let rate = 44_100.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
        let frames = AVAudioFrameCount(rate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<Int(channels) {
            let samples = try XCTUnwrap(buffer.floatChannelData)[channel]
            for frame in 0..<Int(frames) {
                let amplitude: Float = frame < Int(frames) / 2 ? 0.8 : 0.1
                samples[frame] = amplitude * Float(sin(2 * Double.pi * 440 * Double(frame) / rate))
            }
        }
        var fileSettings = settings
        fileSettings[AVSampleRateKey] = rate
        fileSettings[AVNumberOfChannelsKey] = channels
        let file = try AVAudioFile(forWriting: url, settings: fileSettings)
        try file.write(from: buffer)
        return url
    }

    private func wav(_ name: String, channels: AVAudioChannelCount) throws -> URL {
        try writeTone(name, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], channels: channels)
    }

    private func m4a(_ name: String, channels: AVAudioChannelCount) throws -> URL {
        try writeTone(name, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVEncoderBitRateKey: 64_000], channels: channels)
    }

    private func assertLoudThenQuiet(_ url: URL, file: StaticString = #filePath, line: UInt = #line) async throws {
        let loaded = await WaveformLoader.peaks(of: url, bins: 20)
        let peaks = try XCTUnwrap(loaded, file: file, line: line)
        XCTAssertEqual(peaks.count, 20, file: file, line: line)
        XCTAssertEqual(peaks.max() ?? 0, 1, accuracy: 0.0001, file: file, line: line)
        // Bins away from the switch and the encoder's edges.
        let loud = peaks[2..<8].reduce(0, +) / 6
        let quiet = peaks[12..<18].reduce(0, +) / 6
        XCTAssertGreaterThan(loud, quiet * 3, "\(peaks)", file: file, line: line)
        let length = await WaveformLoader.duration(of: url)
        let duration = try XCTUnwrap(length, file: file, line: line)
        XCTAssertEqual(duration, 1, accuracy: 0.1, file: file, line: line)
    }

    func testStereoWav() async throws {
        try await assertLoudThenQuiet(try wav("tone.wav", channels: 2))
    }

    func testMonoM4A() async throws {
        try await assertLoudThenQuiet(try m4a("tone.m4a", channels: 1))
    }

    // A recording's shape: app audio (stereo) and the microphone (mono) as two tracks.
    func testTwoTrackRecording() async throws {
        let app = AVURLAsset(url: try m4a("app.m4a", channels: 2))
        let mic = AVURLAsset(url: try m4a("mic.m4a", channels: 1))
        let composition = AVMutableComposition()
        for source in [app, mic] {
            let sourceTracks = try await source.loadTracks(withMediaType: .audio)
            let track = try XCTUnwrap(sourceTracks.first)
            let range = try await track.load(.timeRange)
            let target = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try target.insertTimeRange(range, of: track, at: .zero)
        }
        let url = folder.appendingPathComponent("recording.m4a")
        let export = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await export.export(to: url, as: .m4a)
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2)
        try await assertLoudThenQuiet(url)
    }

    func testUnreadableAndMissingFilesGiveNothing() async throws {
        let junk = folder.appendingPathComponent("junk.m4a")
        try Data("not audio".utf8).write(to: junk)
        let junkPeaks = await WaveformLoader.peaks(of: junk, bins: 20)
        XCTAssertNil(junkPeaks)
        let junkDuration = await WaveformLoader.duration(of: junk)
        XCTAssertNil(junkDuration)
        let missing = folder.appendingPathComponent("missing.wav")
        let missingPeaks = await WaveformLoader.peaks(of: missing, bins: 20)
        XCTAssertNil(missingPeaks)
    }
}
