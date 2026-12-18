import Foundation

// One Live session (LTR-125), from Start to the saved transcript. The audio and the live
// text are kept apart: losing the text never ends the recording, it only decides where
// the recording goes at Stop.
nonisolated struct LiveFlow: Equatable {
    enum Phase: Equatable { case idle, starting, listening, finishing }
    // `complete`: Apple Speech has finalized everything that was recorded.
    enum Text: Equatable { case following, complete, lost }
    enum Outcome: Equatable { case transcript, queue }

    private(set) var phase = Phase.idle
    private(set) var text = Text.following

    // False when a session is already under way.
    mutating func start() -> Bool {
        guard phase == .idle else { return false }
        self = LiveFlow(phase: .starting)
        return true
    }

    mutating func captureBegan() {
        if phase == .starting { phase = .listening }
    }

    // Text that ends before the recording does has missed the rest of it.
    mutating func textCompleted() {
        if phase != .idle, text == .following { text = phase == .finishing ? .complete : .lost }
    }

    // Final: text that missed a part is never complete again.
    mutating func textLost() {
        if phase != .idle { text = .lost }
    }

    // The audio has been saved; the last words may still be on their way.
    mutating func stop() {
        if phase != .idle { phase = .finishing }
    }

    mutating func reset() { self = LiveFlow() }

    // Only complete text becomes the transcript. Anything else goes to the Queue for a
    // full run, also when nothing was recognized: the recording may well hold speech.
    func outcome(hasText: Bool) -> Outcome {
        text == .complete && hasText ? .transcript : .queue
    }
}

// The times given to Apple Speech, counted in frames (LTR-125). It refuses audio that
// overlaps what it has by even a fraction of a millisecond, which rounded clock times do.
// So buffers follow each other exactly, and only a real hole moves the count forward: the
// same holes, by the same rule, as the recording fills with silence (TrackTimeline), so
// the words' times are positions in the saved audio.
nonisolated struct LiveAudioClock {
    let sampleRate: Double
    private(set) var next: Int64 = 0

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    // The first frame of a buffer that stands at `position` seconds in the saved audio.
    mutating func stamp(position: Double, frames: Int) -> Int64 {
        let expected = Int64((position * sampleRate).rounded())
        if expected - next > Int64(TrackTimeline.tolerance * sampleRate) { next = expected }
        defer { next += Int64(frames) }
        return next
    }
}
