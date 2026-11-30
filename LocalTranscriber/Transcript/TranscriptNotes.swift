import Foundation

// The user's notes beside a transcript (LTR-99), as RTF bytes. The app turns them
// into text (AppKit); this file only decides where they live and when a file
// exists. Lazy: a file is written only once the notes hold more than whitespace,
// and removed when they are cleared. The transcript's own files are never touched.
nonisolated enum NotesFile {
    static let fileName = "notes.rtf"
    // A loose `<name>.md` keeps its notes beside it as `<name>.notes.rtf`.
    static let siblingSuffix = ".notes.rtf"

    // An entry (or legacy package) keeps notes in its own folder. A loose Markdown
    // file has no folder of its own, so its notes sit beside it, named after it.
    static func url(for item: LibraryTranscript) -> URL {
        guard item.kind == .flat else { return item.entryFolderURL.appendingPathComponent(fileName) }
        let name = item.markdownURL.deletingPathExtension().lastPathComponent
        return item.markdownURL.deletingLastPathComponent().appendingPathComponent(name + siblingSuffix)
    }

    // Asks the file system each time: a URL caches the resource values it has read.
    static func exists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    // nil when there are no notes yet.
    static func read(at url: URL) throws -> Data? {
        guard exists(at: url) else { return nil }
        return try Data(contentsOf: url)
    }

    // `text` is the plain text of `rtf`: only it decides whether there is anything
    // to keep. Empty notes remove the file; empty notes without a file change nothing.
    static func save(_ rtf: Data, text: String, to url: URL) throws {
        if text.allSatisfy(\.isWhitespace) {
            if exists(at: url) { try FileManager.default.removeItem(at: url) }
        } else {
            try rtf.write(to: url, options: .atomic)
        }
    }
}
