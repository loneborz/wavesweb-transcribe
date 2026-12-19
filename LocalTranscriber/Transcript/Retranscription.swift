import Foundation

// Re-transcribing a recording in place (LTR-120, doc-3 Addendum 22): which transcripts
// qualify, what the sheet preselects, and the one operation that replaces a saved
// transcript. Its audio, title, folder, notes, bookmarks and entry.json are never touched.
nonisolated enum Retranscription {
    // The order in which another engine is suggested.
    private static let suggestions: [TranscriptionEngine] = [.cohere, .cohereNano, .whisper, .appleSpeech]

    // What the sheet starts with: the engine from Settings, or, when that one already made
    // this transcript or can't do it, another installed engine that supports the language.
    static func engine(
        preferred: TranscriptionEngine, madeBy: TranscriptionEngine?, isUsable: (TranscriptionEngine) -> Bool
    ) -> TranscriptionEngine {
        let usable = ([preferred] + suggestions).filter(isUsable)
        return usable.first { $0 != madeBy } ?? usable.first ?? .appleSpeech
    }

    // The languages to choose from: those the menu lists for the engine, and the transcript's
    // own when Settings › Languages hides it but the engine supports it.
    static func languages(
        listed: [TranscriptionLanguage], original: TranscriptionLanguage?, isSupported: (TranscriptionLanguage) -> Bool
    ) -> [TranscriptionLanguage] {
        guard let original, isSupported(original), !listed.contains(original) else { return listed }
        return [original] + listed
    }

    // What a job has to replace, as it was when the job was made.
    struct Target: Equatable, Sendable {
        var item: LibraryTranscript
        // The entry folder's identity on disk: another folder at its path is not replaced.
        var folderNumber: UInt64?

        init(_ item: LibraryTranscript) {
            self.item = item
            folderNumber = item.entryFolderURL.fileNumber
        }

        // Whether this is the transcript, or inside the folder, with this library id.
        func isAt(_ id: String) -> Bool { item.id == id || item.id.hasPrefix(id + "/") }
    }

    // Replaces the Markdown and timing sidecar. In this order, so that every failure leaves
    // the old transcript as it was: the new files are written under temporary names, a copy
    // of the old pair goes to the Trash, and only then each file is replaced in one step. If
    // the second step fails the first is undone.
    static func replace(
        _ target: Target, markdown: Data, sidecar: Data,
        trasher: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        swap: (_ new: URL, _ old: URL) throws -> Void = swapFile
    ) throws {
        let files = FileManager.default
        let item = target.item, folder = item.entryFolderURL
        guard item.isManaged else { throw LibraryError.notManaged }
        guard let number = target.folderNumber, folder.fileNumber == number,
              files.fileExists(atPath: item.markdownURL.path) else { throw LibraryError.movedMeanwhile(item.title) }
        let hadSidecar = files.fileExists(atPath: item.sidecarURL.path)

        let work = folder.appendingPathComponent(".LocalTranscriber-\(UUID().uuidString).tmp", isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: work) }

        let newMarkdown = work.appendingPathComponent("new.md"), newSidecar = work.appendingPathComponent("new.json")
        try markdown.write(to: newMarkdown, options: .withoutOverwriting)
        try sidecar.write(to: newSidecar, options: .withoutOverwriting)

        // One copy to go back to, and one for the Trash, under a name that says what it is.
        let undo = work.appendingPathComponent("undo.md")
        try files.copyItem(at: item.markdownURL, to: undo)
        let old = try LibraryOperations.createFolder(named: "\(item.title) (old transcript)", in: folder)
        // Already gone once it is in the Trash.
        defer { try? files.removeItem(at: old) }
        try files.copyItem(at: item.markdownURL, to: old.appendingPathComponent(item.markdownURL.lastPathComponent))
        if hadSidecar { try files.copyItem(at: item.sidecarURL, to: old.appendingPathComponent(item.sidecarURL.lastPathComponent)) }
        try trasher(old)

        // Between the two steps the sidecar belongs to other Markdown, which Review reports
        // and never shows as exact times.
        try swap(newMarkdown, item.markdownURL)
        do {
            try swap(newSidecar, item.sidecarURL)
        } catch {
            try swapFile(undo, item.markdownURL)
            throw error
        }
    }

    // One step on the same volume: there is always a whole file at `old`.
    static func swapFile(_ new: URL, _ old: URL) throws {
        guard rename(new.path, old.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.init(rawValue: errno) ?? .EIO)])
        }
    }
}
