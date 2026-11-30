import Foundation

// What a job was created from.
nonisolated enum JobSource {
    case file(URL)
}

// An input that waits for its language (LTR-72). Session only: an imported file
// that was not started is forgotten on quit. A recording's audio is already saved
// in its entry folder, and the library offers it again after a relaunch (`offer`).
// It has no engine: its job takes the saved preference when it is enqueued (LTR-82).
nonisolated struct PendingInput: Identifiable {
    let id = UUID()
    // Var for a recording renamed or moved while it waits (LTR-105).
    var source: JobSource
    var recording: (folder: URL, startedAt: Date)?

    var name: String {
        switch source { case .file(let url): url.lastPathComponent }
    }
}

nonisolated extension [PendingInput] {
    // Queue admission (LTR-82): removes the input and returns it with the engine
    // preference read now, which its job keeps. Nil, with the list unchanged, when
    // the input is no longer here or that engine cannot run.
    mutating func admit(
        _ id: PendingInput.ID, whisperInstalled: @autoclosure () -> Bool, defaults: UserDefaults = .standard
    ) -> (input: PendingInput, engine: TranscriptionEngine)? {
        let engine = TranscriptionEngine.preferred(in: defaults)
        guard engine.canStartJob(whisperInstalled: whisperInstalled()),
              let index = firstIndex(where: { $0.id == id }) else { return nil }
        return (remove(at: index), engine)
    }
}

// Which waiting input the language card shows next (LTR-106) once the shown one left
// the queue (transcribed, kept or trashed): the next one after it that still waits,
// else the nearest one before it; nil when none is left.
nonisolated enum PendingFocus {
    static func successor<ID: Equatable>(of shown: ID, old: [ID], remaining: [ID]) -> ID? {
        guard let index = old.firstIndex(of: shown) else { return remaining.first }
        return old[(index + 1)...].first(where: remaining.contains)
            ?? old[..<index].last(where: remaining.contains)
    }
}
