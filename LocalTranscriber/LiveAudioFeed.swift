import AVFoundation

// The recording's audio on its way to Apple Speech (LTR-125): converted to the format it
// takes (16 kHz Int16; a Float32 buffer can crash it) and stamped in frames. It runs on
// the capture queue, so it only converts and hands over, and never waits. If Apple Speech
// falls far behind or a conversion fails, the feed ends and the recording goes on.
nonisolated final class LiveAudioFeed: @unchecked Sendable {
    struct Chunk: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
        let startFrame: Int64
    }

    // About a minute or more of microphone buffers; some megabytes at most.
    static let longestBacklog = 6_000

    let format: AVAudioFormat
    let chunks: AsyncStream<Chunk>
    private let continuation: AsyncStream<Chunk>.Continuation
    private let onFailure: @Sendable () -> Void
    // Touched only on the capture queue.
    private var clock: LiveAudioClock
    private var converter: AVAudioConverter?
    private var isClosed = false

    init(format: AVAudioFormat, longestBacklog: Int = LiveAudioFeed.longestBacklog, onFailure: @escaping @Sendable () -> Void) {
        self.format = format
        self.onFailure = onFailure
        clock = LiveAudioClock(sampleRate: format.sampleRate)
        (chunks, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(longestBacklog))
    }

    // On the capture queue (AudioTrackWriter.onAudio).
    func append(_ sampleBuffer: CMSampleBuffer, at position: Double) {
        guard !isClosed else { return }
        guard let buffer = convert(sampleBuffer) else { return fail() }
        // The converter may hold back the first few samples.
        guard buffer.frameLength > 0 else { return }
        let start = clock.stamp(position: position, frames: Int(buffer.frameLength))
        switch continuation.yield(Chunk(buffer: buffer, startFrame: start)) {
        case .enqueued: break
        case .terminated: isClosed = true
        // A part is missing from here on, so the text can no longer be complete.
        default: fail()
        }
    }

    // No more audio: what was handed over is still recognized. From any thread.
    func finish() { continuation.finish() }

    private func fail() {
        isClosed = true
        continuation.finish()
        onFailure()
    }

    private func convert(_ sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = sampleBuffer.formatDescription else { return nil }
        let source = AVAudioFormat(cmAudioFormatDescription: description)
        if converter?.inputFormat != source {
            converter = AVAudioConverter(from: source, to: format)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount((Double(sampleBuffer.numSamples) * format.sampleRate / source.sampleRate).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let converted = try? sampleBuffer.withAudioBufferList { list, _ in
            guard let input = AVAudioPCMBuffer(pcmFormat: source, bufferListNoCopy: list.unsafePointer) else { return false }
            input.frameLength = AVAudioFrameCount(sampleBuffer.numSamples)
            var isGiven = false
            return converter.convert(to: output, error: nil) { _, status in
                status.pointee = isGiven ? .noDataNow : .haveData
                defer { isGiven = true }
                return isGiven ? nil : input
            } != .error
        }
        return converted == true ? output : nil
    }
}
