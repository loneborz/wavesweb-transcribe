import CryptoKit
import Foundation

// One downloadable model: a folder of files at a pinned commit, each with its size
// and SHA-256. A different commit or file is never accepted. The app's models are
// in WhisperModelManifest.swift and CohereModelManifest.swift.
nonisolated struct ModelManifest: Sendable {
    struct File: Sendable, Equatable {
        var path: String
        var size: Int64
        var sha256: String
    }

    // User-facing name.
    var title: String
    // The installed folder's name.
    var name: String
    // The files' folder on the server, at the pinned commit.
    var source: URL
    // UserDefaults key: the macOS build this model was last loaded on.
    var preparedKey: String
    var files: [File]

    func remoteURL(for file: File) -> URL { source.appending(path: file.path) }

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    // True when every file is present with its pinned size. Cheap enough for every
    // launch; the hashes were checked when the files were installed.
    func isComplete(at folder: URL) -> Bool {
        files.allSatisfy { file in
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appending(path: file.path).path)
            return (attributes?[.type] as? FileAttributeType) == .typeRegular
                && (attributes?[.size] as? NSNumber)?.int64Value == file.size
        }
    }

    // Every file present with its pinned size and SHA-256.
    static func isVerified(at folder: URL, files: [File]) -> Bool {
        files.allSatisfy { (try? matches(folder.appending(path: $0.path), $0)) == true }
    }

    // Size and SHA-256 of the file on disk against the pin.
    static func matches(_ url: URL, _ file: File) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
            size += Int64(chunk.count)
        }
        return size == file.size && hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
    }
}
