import AVFoundation
import XCTest
@testable import TranscriptCore

// A recording keeps its timing when a source misses audio, and a full disk is never
// taken for a damaged recording (LTR-34).
final class RecorderResilienceTests: XCTestCase {
    // MARK: the timeline

    func testBuffersThatFollowEachOtherNeedNoSilence() {
        var timeline = TrackTimeline(start: 100)
        for index in 0..<1_000 {
            let jitter = index.isMultiple(of: 2) ? 0.01 : -0.01
            XCTAssertEqual(timeline.add(start: 100 + Double(index) * 0.1 + jitter, duration: 0.1), 0)
        }
        XCTAssertEqual(timeline.end, 200, accuracy: 0.02)
    }

    func testAHoleIsFilledExactly() {
        var timeline = TrackTimeline(start: 0)
        _ = timeline.add(start: 0, duration: 1)
        XCTAssertEqual(timeline.add(start: 31, duration: 1), 30, accuracy: 1e-9)
        XCTAssertEqual(timeline.end, 32, accuracy: 1e-9)
    }

    func testASlowClockNeverDriftsPastTheTolerance() {
        var timeline = TrackTimeline(start: 0)
        for index in 0..<72_000 { // 2 h at 100 ppm
            let start = Double(index) * 0.1 * 1.0001
            let silence = timeline.add(start: start, duration: 0.1)
            XCTAssertLessThanOrEqual(abs(timeline.end - 0.1 - start), TrackTimeline.tolerance + 1e-9)
            XCTAssertLessThan(silence, 0.06)
        }
    }

    // MARK: the written file

    func testAHoleInTheOnlySourceKeepsLaterSoundInPlace() async throws {
        let found = try await record(seconds: 70, microphoneHoles: [20..<50], app: false)
        assertOnsets(found[0], [5, 55, 65])
    }

    func testAHoleInTheMicrophoneKeepsItAlignedWithTheApp() async throws {
        for hole in [0.2, 10] {
            let found = try await record(seconds: 70, microphoneHoles: [20..<(20 + hole)])
            assertOnsets(found[0], [5, 55, 65])
            assertOnsets(found[1], [5, 55, 65])
        }
    }

    func testAHoleInTheAppKeepsItAlignedWithTheMicrophone() async throws {
        let found = try await record(seconds: 70, appHoles: [20..<32.5])
        assertOnsets(found[0], [5, 55, 65])
        assertOnsets(found[1], [5, 55, 65])
    }

    func testASourceThatStartsLaterIsInPlace() async throws {
        let found = try await record(seconds: 70, microphoneHoles: [0..<2])
        assertOnsets(found[0], [5, 55, 65])
        assertOnsets(found[1], [5, 55, 65])
    }

    func testASourceWhoseFirstBufferIsFromBeforeTheStartIsInPlace() async throws {
        let found = try await record(seconds: 70, microphoneOffset: -0.07)
        assertOnsets(found[0], [5, 55, 65])
        assertOnsets(found[1], [5, 55, 65])
    }

    func testASlowMicrophoneStaysAligned() async throws {
        // 1000 ppm over 70 s is the drift of 100 ppm over 12 minutes: 70 ms uncorrected.
        let found = try await record(seconds: 70, microphoneStretch: 1.001)
        assertOnsets(found[1], [5, 55, 65], accuracy: TrackTimeline.tolerance + 0.005)
    }

    func testAHoleThatIsTooLongEndsTheRecordingAndKeepsWhatCameBefore() async throws {
        let (url, failure) = try await capture(seconds: 630, microphoneHoles: [20..<625], app: false)
        guard case RecorderError.audioStopped? = failure else { return XCTFail("\(String(describing: failure))") }
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        XCTAssertEqual(duration, 20, accuracy: 0.1)
    }

    func testAShortBusySpellLosesNothing() async throws {
        // Busy from 50 to 58 s, over the burst at 55 s.
        let (url, failure) = try await capture(seconds: 70, busy: 50..<58)
        XCTAssertNil(failure)
        for found in try await onsets(url) { assertOnsets(found, [5, 55, 65]) }
    }

    func testAWriterThatStaysBusyEndsTheRecordingAndKeepsWhatWaited() async throws {
        let (url, failure) = try await capture(seconds: 70, busy: 50..<64)
        guard case RecorderError.writeFailed? = failure else { return XCTFail("\(String(describing: failure))") }
        for found in try await onsets(url) { assertOnsets(found, [5, 55]) }
    }

    // MARK: full disk

    func testAFullDiskIsRecognizedInEveryFormItTakes() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        XCTAssertTrue(StagedRecording.isOutOfSpace(posix))
        XCTAssertTrue(StagedRecording.isOutOfSpace(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertTrue(StagedRecording.isOutOfSpace(AVError(.diskFull)))
        XCTAssertTrue(StagedRecording.isOutOfSpace(NSError(domain: "Other", code: 1, userInfo: [NSUnderlyingErrorKey: posix])))
        XCTAssertFalse(StagedRecording.isOutOfSpace(AVError(.fileFormatNotRecognized)))
        XCTAssertFalse(StagedRecording.isOutOfSpace(CocoaError(.fileNoSuchFile)))
    }

    // MARK: helpers

    private let marks: [Double] = [5, 55, 65]

    private func assertOnsets(_ found: [Double], _ expected: [Double], accuracy: Double = 0.005, line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, "\(found)", line: line)
        for (found, expected) in zip(found, expected) { XCTAssertEqual(found, expected, accuracy: accuracy, line: line) }
    }

    private func record(
        seconds: Double, appHoles: [Range<Double>] = [], microphoneHoles: [Range<Double>] = [],
        microphoneOffset: Double = 0, microphoneStretch: Double = 1, app: Bool = true
    ) async throws -> [[Double]] {
        let (url, failure) = try await capture(
            seconds: seconds, appHoles: appHoles, microphoneHoles: microphoneHoles,
            microphoneOffset: microphoneOffset, microphoneStretch: microphoneStretch, app: app)
        XCTAssertNil(failure)
        return try await onsets(url)
    }

    // Feeds 100 ms buffers with a short burst at each mark. Session times are far from
    // zero, as host-clock timestamps are.
    private func capture(
        seconds: Double, appHoles: [Range<Double>] = [], microphoneHoles: [Range<Double>] = [],
        microphoneOffset: Double = 0, microphoneStretch: Double = 1, app: Bool = true, busy: Range<Double>? = nil
    ) async throws -> (URL, Error?) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let writer = try AudioTrackWriter(
            url: url, tracks: app ? [(.app, 2, 128_000), (.microphone, 1, 64_000)] : [(.microphone, 1, 96_000)], onFailure: {})
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)! // not interleaved, as ScreenCaptureKit's
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: true)!
        let origin = 123_456.789
        for index in 0..<Int(seconds * 10) {
            let time = Double(index) / 10
            if let busy {
                let isBusy = busy.contains(time)
                writer.queue.sync { writer.isReady = { !isBusy && $0.isReadyForMoreMediaData } }
            }
            if app, !appHoles.contains(where: { $0.contains(time) }) {
                let buffer = try sample(stereo, at: time, stamp: origin + time)
                writer.queue.sync { writer.append(buffer, to: .app) }
            }
            if !microphoneHoles.contains(where: { $0.contains(time) }) {
                let shifted = time * microphoneStretch + microphoneOffset
                let buffer = try sample(mono, at: shifted, stamp: origin + shifted)
                writer.queue.sync { writer.append(buffer, to: .microphone) }
            }
            usleep(200)
        }
        let (file, failure) = try await writer.finish()
        return (file, failure)
    }

    private func sample(_ format: AVAudioFormat, at time: Double, stamp: Double) throws -> CMSampleBuffer {
        let frames = 4_800
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        pcm.frameLength = AVAudioFrameCount(frames)
        for buffer in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) {
            let data = try XCTUnwrap(buffer.mData).assumingMemoryBound(to: Float.self)
            memset(data, 0, Int(buffer.mDataByteSize))
            guard marks.contains(where: { time + 0.1 > $0 && time < $0 + 0.05 }) else { continue }
            for frame in 0..<frames {
                let now = time + Double(frame) / 48_000
                let mark = marks.first { now >= $0 && now < $0 + 0.05 }
                data[frame] = mark.map { 0.8 * Float(cos(2 * .pi * 1_000 * (now - $0))) } ?? 0
            }
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: CMTime(seconds: stamp, preferredTimescale: 1_000_000_000), decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &result)
        let sample = try XCTUnwrap(result)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList), noErr)
        return sample
    }

    // Where sound starts after at least a second without, per track.
    private func onsets(_ url: URL) async throws -> [[Double]] {
        let asset = AVURLAsset(url: url)
        var result: [[Double]] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(output)
            reader.startReading()
            var last = -10.0
            var found: [Double] = []
            while let sample = output.copyNextSampleBuffer() {
                guard let data = try sample.dataBuffer?.dataBytes() else { continue }
                let start = sample.presentationTimeStamp.seconds
                data.withUnsafeBytes { bytes in
                    let values = bytes.bindMemory(to: Float.self)
                    for index in stride(from: 0, to: values.count, by: 8) where abs(values[index]) > 0.3 {
                        let now = start + Double(index) / 48_000
                        if now - last > 1 { found.append(now) }
                        last = now
                    }
                }
            }
            result.append(found)
        }
        return result
    }
}
