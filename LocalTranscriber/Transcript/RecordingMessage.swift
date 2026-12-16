import Foundation

// What the recorder tells while or after recording (LTR-34).
nonisolated enum RecordingMessage {
    // `app` is nil for a microphone-only recording.
    static func silence(app: String?, microphone: Bool, seconds: Int) -> String {
        let source: String, check: String
        switch (app, microphone) {
        case (let app?, true):
            source = "\(app) or the microphone"
            check = "Check that \(app) is playing sound and the microphone isn’t muted."
        case (let app?, false):
            source = app
            check = "Check that \(app) is playing sound."
        case (nil, _):
            source = "the microphone"
            check = "Check that it isn’t muted and is selected in System Settings › Sound."
        }
        return "No sound from \(source) for \(seconds) seconds. Recording continues. \(check)"
    }

    // The text with a period when it has no closing punctuation: system errors often lack one.
    static func sentence(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.last.map { ".!?…".contains($0) } ?? true ? text : text + "."
    }
}
