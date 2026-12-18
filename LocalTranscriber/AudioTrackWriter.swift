import AVFoundation
import ScreenCaptureKit
import Synchronization

enum RecorderError: LocalizedError {
    case microphoneDenied
    case screenCaptureDenied
    case appNotCapturable(String)
    case noDisplay
    case microphoneDidNotStart
    case microphoneFailed
    case microphoneDisconnected
    case microphoneStopped
    case appQuit(String)
    case displayOff(String)
    case audioStopped
    case diskFull
    case writeFailed
    case noAudio
    case exportFailed

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            "Wavesweb Transcribe isn’t allowed to use the microphone. Turn it on in System Settings › Privacy & Security › Microphone."
        case .screenCaptureDenied:
            "Wavesweb Transcribe isn’t allowed to record app audio. Turn it on in System Settings › Privacy & Security › Screen & System Audio Recording."
        case .appNotCapturable(let name):
            "\(name) can’t be recorded right now. Make sure it is running and has a window open."
        case .noDisplay: "No display is available for capturing app audio."
        case .microphoneDidNotStart: "The microphone recording didn’t start."
        case .microphoneFailed: "The microphone recording failed."
        case .microphoneDisconnected: "The microphone was disconnected."
        case .microphoneStopped: "The microphone stopped sending audio."
        case .appQuit(let name): "\(name) was closed."
        case .displayOff(let name): "The display turned off or was disconnected, so \(name)’s audio could no longer be recorded."
        case .audioStopped: "No audio arrived for a long time."
        case .diskFull: "There isn’t enough disk space."
        case .writeFailed: "Part of the recording couldn’t be written."
        case .noAudio: "No audio was received."
        case .exportFailed: "The recording couldn’t be converted to M4A."
        }
    }
}

// Receives ScreenCaptureKit audio and microphone samples on its own queue and
// writes each source as its own AAC track of one staging movie. The movie is
// fragmented every 10 s (LTR-81): after a crash or force-quit it stays readable up
// to the last fragment, where an unfragmented movie had no index at all (LTR-34).
// A hole in a source becomes silence, and a writer that is briefly busy is waited for,
// so neither moves the audio after it nor ends the recording (LTR-34).
nonisolated final class AudioTrackWriter: NSObject, SCStreamOutput, SCStreamDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Track: Hashable { case app, microphone }

    static let fragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

    // A busy writer may fall this many seconds behind before the recording ends.
    static let longestBacklog = 10.0
    // A longer hole is not filled: the recording ends there.
    static let longestHole = 600.0

    // What a track still has to write.
    private enum Piece {
        case sound(CMSampleBuffer)
        case silence(start: Double, frames: Int, format: CMAudioFormatDescription)
    }

    let queue = DispatchQueue(label: "nl.wavesweb.LocalTranscriber.recording")
    private let writer: AVAssetWriter
    private let inputs: [Track: AVAssetWriterInput]
    private let onFailure: @Sendable () -> Void
    // Called once, on `queue`, with the first accepted sample's timestamp (the
    // session start that bookmarks are measured from). Set before capture starts.
    var onSessionStart: (@Sendable (CMTime) -> Void)?
    // A copy of the audio for live text (LTR-125), on `queue`, after the writer has it:
    // each buffer with its place in the file in seconds. It must return at once and
    // cannot fail the recording. Set before capture starts.
    var onAudio: ((CMSampleBuffer, Double) -> Void)?
    // Replaced only by tests: a real writer cannot be made busy on demand.
    var isReady: (AVAssetWriterInput) -> Bool = { $0.isReadyForMoreMediaData }
    // Touched only on `queue`.
    private var isStarted = false
    private var origin = 0.0
    private var isFinishing = false
    private var failure: Error?
    private var lastSound: Date?
    private var timelines: [Track: TrackTimeline] = [:]
    private var pending: [Track: [Piece]] = [:]
    private var lastArrivals: [Track: TimeInterval] = [:]
    private var observers: [NSObjectProtocol] = []
    // The loudest level per source since the UI last read it (LTR-98). A lock, not
    // `queue`, so the UI never waits behind an append.
    private let pendingLevels = Mutex(SourceLevels())

    // Tracks in file order, with their channel counts and AAC bit rates.
    init(url: URL, tracks: [(Track, Int, Int)], onFailure: @escaping @Sendable () -> Void) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = Self.fragmentInterval
        var inputs: [Track: AVAssetWriterInput] = [:]
        for (track, channels, bitRate) in tracks {
            let input = Self.makeInput(channels: channels, bitRate: bitRate)
            writer.add(input)
            inputs[track] = input
        }
        self.inputs = inputs
        self.onFailure = onFailure
    }

    var lastSoundAt: Date? { queue.sync { lastSound } }
    var hasFailed: Bool { queue.sync { failure != nil } }

    // When the source last delivered a buffer, as system uptime; nil when it never did.
    func lastArrival(_ track: Track) -> TimeInterval? { queue.sync { lastArrivals[track] } }

    func takeLevels() -> SourceLevels {
        pendingLevels.withLock { $0.take() }
    }

    // Records the first failure; the recording then ends early and is saved as
    // incomplete with what was written.
    func fail(_ error: Error) {
        queue.async { [self] in latch(error) }
    }

    private func latch(_ error: Error) {
        guard failure == nil, !isFinishing else { return }
        failure = error
        onFailure()
    }

    // A microphone that errors or disconnects ends the recording like a stream error.
    // `session` is nil when ScreenCaptureKit captures the microphone.
    func watch(_ device: AVCaptureDevice, session: AVCaptureSession?) {
        let center = NotificationCenter.default
        var tokens = [
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { [weak self] _ in
                self?.fail(RecorderError.microphoneDisconnected)
            },
        ]
        if let session {
            tokens.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
                self?.fail((note.userInfo?[AVCaptureSessionErrorKey] as? Error) ?? RecorderError.microphoneFailed)
            })
        }
        queue.sync { observers += tokens }
    }

    private static func makeInput(channels: Int, bitRate: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitRate
        ])
        input.expectsMediaDataInRealTime = true
        return input
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .audio: append(sampleBuffer, to: .app)
        case .microphone: append(sampleBuffer, to: .microphone)
        default: return
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        append(sampleBuffer, to: .microphone)
    }

    // On `queue`.
    func append(_ sampleBuffer: CMSampleBuffer, to track: Track) {
        guard !isFinishing, failure == nil, sampleBuffer.isValid, inputs[track] != nil,
              sampleBuffer.numSamples > 0, sampleBuffer.presentationTimeStamp.isNumeric,
              let format = sampleBuffer.formatDescription,
              let rate = format.audioStreamBasicDescription?.mSampleRate, rate > 0 else { return }
        lastArrivals[track] = ProcessInfo.processInfo.systemUptime
        let start = sampleBuffer.presentationTimeStamp.seconds
        if !isStarted {
            guard writer.startWriting() else { return latch(writer.error ?? RecorderError.writeFailed) }
            writer.startSession(atSourceTime: sampleBuffer.presentationTimeStamp)
            isStarted = true
            origin = start
            for track in inputs.keys { timelines[track] = TrackTimeline(start: start) }
            onSessionStart?(sampleBuffer.presentationTimeStamp)
        }
        let written = timelines[track]?.end ?? start
        let duration = Double(sampleBuffer.numSamples) / rate
        let silence = timelines[track]?.add(start: start, duration: duration) ?? 0
        guard silence <= Self.longestHole else { return latch(RecorderError.audioStopped) }
        if silence > 0 {
            pending[track, default: []].append(.silence(start: written, frames: Int((silence * rate).rounded()), format: format))
        }
        pending[track, default: []].append(.sound(sampleBuffer))
        writePending()
        onAudio?(sampleBuffer, (timelines[track]?.end ?? start + duration) - duration - origin)

        if Self.containsSound(sampleBuffer) {
            lastSound = .now
        }
        if let level = Self.level(of: sampleBuffer) {
            pendingLevels.withLock { $0.record(level, fromMicrophone: track == .microphone) }
        }
    }

    private func writePending() {
        for track in inputs.keys { write(track) }
    }

    // Writes what is pending while the writer takes it. The rest waits for the next
    // buffer; a writer that stays behind ends the recording, incomplete.
    private func write(_ track: Track) {
        guard let input = inputs[track] else { return }
        while let piece = pending[track]?.first {
            guard writer.status == .writing else { return latch(writer.error ?? RecorderError.writeFailed) }
            guard isReady(input) else {
                if backlog(track) > Self.longestBacklog { latch(RecorderError.writeFailed) }
                return
            }
            let buffer: CMSampleBuffer?
            var rest: Piece?
            switch piece {
            case .sound(let sound):
                buffer = sound
            case .silence(let start, let frames, let format):
                // A second at a time, so a long hole stays small in memory.
                let rate = format.audioStreamBasicDescription?.mSampleRate ?? 48_000
                let count = min(frames, Int(rate))
                buffer = Self.silence(at: start, frames: count, rate: rate, format: format)
                if frames > count { rest = .silence(start: start + Double(count) / rate, frames: frames - count, format: format) }
            }
            guard let buffer, input.append(buffer) else { return latch(writer.error ?? RecorderError.writeFailed) }
            if let rest { pending[track]?[0] = rest } else { pending[track]?.removeFirst() }
        }
    }

    // Seconds of captured sound that wait; silence does not count.
    private func backlog(_ track: Track) -> Double {
        (pending[track] ?? []).reduce(0) { total, piece in
            guard case .sound(let buffer) = piece, let rate = buffer.formatDescription?.audioStreamBasicDescription?.mSampleRate else { return total }
            return total + Double(buffer.numSamples) / rate
        }
    }

    // In the source's own format: a writer input does not accept a change of format.
    private static func silence(at start: Double, frames: Int, rate: Double, format: CMAudioFormatDescription) -> CMSampleBuffer? {
        guard let pcm = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(cmAudioFormatDescription: format), frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        pcm.frameLength = AVAudioFrameCount(frames)
        for buffer in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
            presentationTimeStamp: CMTime(seconds: start, preferredTimescale: 1_000_000_000),
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format, sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr, let sample,
            CMSampleBufferSetDataBufferFromAudioBufferList(
                sample, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0, bufferList: pcm.audioBufferList) == noErr else { return nil }
        return sample
    }

    // One normalized RMS level from the samples already received: 32-bit float or
    // 16-bit integer PCM, any channel layout. Other formats are not metered.
    private static func level(of sampleBuffer: CMSampleBuffer) -> Float? {
        guard let format = sampleBuffer.formatDescription?.audioStreamBasicDescription,
              format.mFormatID == kAudioFormatLinearPCM else { return nil }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard isFloat ? format.mBitsPerChannel == 32 : format.mBitsPerChannel == 16 else { return nil }
        return try? sampleBuffer.withAudioBufferList { buffers, _ in
            var sum: Float = 0
            var count = 0
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                if isFloat {
                    let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
                    for sample in samples { sum += sample * sample }
                    count += samples.count
                } else {
                    let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: Int(buffer.mDataByteSize) / 2)
                    for sample in samples { let value = Float(sample) / 32_768; sum += value * value }
                    count += samples.count
                }
            }
            return LiveLevel.normalized(rms: LiveLevel.rms(sumOfSquares: sum, count: count))
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fail(error)
    }

    // Digital silence is all-zero samples whatever the sample format.
    private static func containsSound(_ sampleBuffer: CMSampleBuffer) -> Bool {
        (try? sampleBuffer.withAudioBufferList { buffers, _ in
            buffers.contains { buffer in
                guard let data = buffer.mData else { return false }
                return UnsafeRawBufferPointer(start: data, count: Int(buffer.mDataByteSize)).contains { $0 != 0 }
            }
        }) ?? false
    }

    // Finalizes the movie and returns it with the failure that ended the capture,
    // if any. Throws only when nothing was ever written.
    func finish() async throws -> (url: URL, failure: Error?) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                // What a busy writer still has to take, for at most a few seconds.
                let deadline = Date.now.addingTimeInterval(5)
                while pending.values.contains(where: { !$0.isEmpty }), writer.status == .writing {
                    writePending()
                    guard Date.now < deadline else { latch(RecorderError.writeFailed); break }
                    usleep(1_000)
                }
                isFinishing = true
                observers.forEach(NotificationCenter.default.removeObserver)
                observers = []
                guard isStarted else {
                    continuation.resume(throwing: failure ?? writer.error ?? RecorderError.noAudio)
                    return
                }
                guard writer.status == .writing else {
                    // The writer itself failed: the fragments already in the file remain.
                    continuation.resume(returning: (writer.outputURL, failure ?? writer.error ?? RecorderError.writeFailed))
                    return
                }
                for input in inputs.values {
                    input.markAsFinished()
                }
                writer.finishWriting { [self] in
                    queue.async { [self] in
                        let unfinished: Error? = writer.status == .completed ? nil : (writer.error ?? RecorderError.writeFailed)
                        continuation.resume(returning: (writer.outputURL, failure ?? unfinished))
                    }
                }
            }
        }
    }
}
