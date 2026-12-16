import Foundation
import Observation
import os

// One downloadable model's installation in the app's own container (doc-3 Addendum 8,
// D2-D4, D8; Addendum 18). Every model has a folder of its own:
//
//   Library/Application Support/Whisper, Cohere/2.0-nano or Cohere/2.0/
//     <manifest.name>/            the installed model (ModelManifest)
//     .staging/<manifest.name>/   files being downloaded
//
// Nothing is downloaded unless the user starts it. Every file is checked against
// its pinned SHA-256 in the staging folder, and the folder is moved into place
// only when all files passed, so a partial or failed download is never Installed.
// Verified files stay in the staging folder, so a new attempt fetches only the rest.
@MainActor @Observable
final class ModelStore {
    static let whisper = ModelStore(folder: support("Whisper"), manifest: .whisper)
    static let cohereNano = ModelStore(folder: support("Cohere/2.0-nano"), manifest: .cohereNano)
    static let cohere = ModelStore(folder: support("Cohere/2.0"), manifest: .cohere)

    // The model an engine needs; nil for Apple Speech, whose files macOS manages.
    static func store(for engine: TranscriptionEngine) -> ModelStore? {
        switch engine {
        case .appleSpeech: nil
        case .whisper: whisper
        case .cohereNano: cohereNano
        case .cohere: cohere
        }
    }

    private static func support(_ path: String) -> URL {
        URL.applicationSupportDirectory.appending(path: path, directoryHint: .isDirectory)
    }

    enum State: Equatable {
        case notInstalled
        case downloading(received: Int64, total: Int64)
        case verifying
        case installed
        case failed(String)
    }

    private(set) var state: State = .notInstalled
    // A job is loading the model; the first load compiles it for this Mac (D8).
    private(set) var isPreparing = false
    // Loaded at least once on this macOS build, so the next load needs no compile.
    private(set) var isPrepared = false
    // Whether a waiting or running job still needs the model. BatchQueue,
    // which owns the jobs, answers; a job stays unsettled until its transcription
    // has returned, whether it succeeded or failed.
    var jobsNeedModel: () -> Bool = { false }

    // A folder in Application Support for the app; a scratch folder and a small
    // manifest in tests.
    let folder: URL
    let manifest: ModelManifest
    private let defaults: UserDefaults
    var modelFolder: URL { folder.appending(path: manifest.name, directoryHint: .isDirectory) }
    var stagingFolder: URL {
        folder.appending(path: ".staging", directoryHint: .isDirectory)
            .appending(path: manifest.name, directoryHint: .isDirectory)
    }
    var totalBytes: Int64 { manifest.totalBytes }
    private static let log = Logger(subsystem: "nl.wavesweb.LocalTranscriber", category: "models")

    private var work: Task<Void, Never>?
    private var activeDownload: URLSessionDownloadTask?

    init(folder: URL, manifest: ModelManifest, defaults: UserDefaults = .standard) {
        self.folder = folder
        self.manifest = manifest
        self.defaults = defaults
        refresh()
    }

    var isInstalled: Bool { state == .installed }
    var isBusy: Bool {
        switch state {
        case .downloading, .verifying: true
        default: false
        }
    }

    // Removal is refused while this is true.
    var isInUse: Bool { isBusy || isPreparing || jobsNeedModel() }

    func refresh() {
        guard !isBusy else { return }
        let isComplete = manifest.isComplete(at: modelFolder)
        // A failure's reason stays until a new attempt replaces it or the model appears (LTR-84).
        if case .failed = state, !isComplete { return }
        state = isComplete ? .installed : .notInstalled
        isPrepared = state == .installed
            && defaults.string(forKey: manifest.preparedKey) == ProcessInfo.processInfo.operatingSystemVersionString
    }

    // Queue admission asks here (LTR-82): whether the model counts as installed and
    // its files are still there now. Narrower than refresh(): the only change is a
    // stale Installed, removed outside the app, becoming Not Installed, so the
    // guidance shows.
    func verifyInstalled() -> Bool {
        guard state == .installed else { return false }
        if manifest.isComplete(at: modelFolder) { return true }
        state = .notInstalled
        isPrepared = false
        return false
    }

    // Space the installed files take on disk (allocated blocks). An APFS clone
    // shares blocks with its original, so the space a removal frees can be smaller.
    var diskUsage: Int64? {
        guard state == .installed,
              let items = FileManager.default.enumerator(at: modelFolder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        else { return nil }
        var total: Int64 = 0
        for case let url as URL in items {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: Install

    // Downloads the pinned files from Hugging Face (D4). Started only by the user.
    func download() {
        install { [manifest] file, destination, report in
            try await Self.fetch(manifest.remoteURL(for: file), to: destination, report: report) { task in
                await MainActor.run { self.activeDownload = task }
            }
        }
    }

    // Copies the files from a local folder that holds the model folder (Debug
    // builds, for testing). The same verification applies.
    func install(fromFolder source: URL) {
        install { [manifest] file, destination, report in
            let from = source.appending(path: manifest.name).appending(path: file.path)
            try FileManager.default.copyItem(at: from, to: destination)
            report(file.size)
        }
    }

    func cancel() {
        work?.cancel()
        activeDownload?.cancel()
    }

    typealias Fetch = (ModelManifest.File, URL, @escaping @Sendable (Int64) -> Void) async throws -> Void

    // Internal (not private) so tests can pass their own fetch.
    func install(_ fetch: @escaping Fetch) {
        guard !isBusy, state != .installed else { return }
        let total = totalBytes
        state = .downloading(received: 0, total: total)
        let (manifest, staging, model) = (manifest, stagingFolder, modelFolder)
        work = Task {
            do {
                try await Self.stageAndPromote(manifest, staging: staging, model: model, fetch) { received in
                    Task { @MainActor in
                        if case .downloading = self.state {
                            self.state = .downloading(received: received, total: total)
                        }
                    }
                } verifying: {
                    await MainActor.run { self.state = .verifying }
                }
                state = .installed
                isPrepared = false
            } catch is CancellationError {
                state = .notInstalled
            } catch let error as URLError where error.code == .cancelled {
                state = .notInstalled
            } catch {
                Self.log.error("install failed: \(error.localizedDescription, privacy: .public)")
                state = .failed(error.localizedDescription)
            }
            activeDownload = nil
            work = nil
        }
    }

    @concurrent
    private nonisolated static func stageAndPromote(
        _ manifest: ModelManifest,
        staging stagingFolder: URL,
        model modelFolder: URL,
        _ fetch: Fetch,
        progress: @escaping @Sendable (Int64) -> Void,
        verifying: @Sendable () async -> Void
    ) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
        var done: Int64 = 0
        for file in manifest.files {
            try Task.checkCancellation()
            let staged = stagingFolder.appending(path: file.path)
            // A file verified by an earlier, interrupted attempt is kept.
            if (try? ModelManifest.matches(staged, file)) == true {
                done += file.size
                progress(done)
                continue
            }
            try? fileManager.removeItem(at: staged)
            try fileManager.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            let base = done
            try await fetch(file, staged) { progress(base + $0) }
            guard try ModelManifest.matches(staged, file) else {
                try? fileManager.removeItem(at: staged)
                throw ModelStoreError.checksumMismatch(file.path)
            }
            done += file.size
            progress(done)
        }
        await verifying()
        try prune(stagingFolder, keeping: manifest.files)
        guard manifest.isComplete(at: stagingFolder) else { throw ModelStoreError.incomplete }
        // Same volume, so the move is a rename: the model appears complete or not at all.
        try? fileManager.removeItem(at: modelFolder)
        try fileManager.moveItem(at: stagingFolder, to: modelFolder)
        try? fileManager.removeItem(at: stagingFolder.deletingLastPathComponent())
    }

    // Deletes everything in the staging folder that is not a pinned file or a folder
    // above one, such as a partial ".download" left by an interrupted attempt, so
    // only the pinned files move into place.
    private nonisolated static func prune(_ staging: URL, keeping files: [ModelManifest.File]) throws {
        let kept = Set(files.flatMap { file in
            let parts = file.path.split(separator: "/")
            return (1...parts.count).map { parts.prefix($0).joined(separator: "/") }
        })
        guard let items = FileManager.default.enumerator(atPath: staging.path) else { return }
        for case let path as String in items where !kept.contains(path) {
            try FileManager.default.removeItem(at: staging.appending(path: path))
            items.skipDescendants()
        }
    }

    // One file over URLSession, reporting bytes received. The redirect to the CDN is followed.
    private nonisolated static func fetch(
        _ url: URL,
        to destination: URL,
        report: @escaping @Sendable (Int64) -> Void,
        started: @escaping @Sendable (URLSessionDownloadTask) async -> Void
    ) async throws {
        // The task's Progress does not report while a large file arrives, so the
        // received byte count is polled instead.
        final class Poll: @unchecked Sendable { var task: Task<Void, Never>? }
        let poll = Poll()
        let downloaded: URL = try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                poll.task?.cancel()
                if let error { return continuation.resume(throwing: error) }
                guard let location, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    return continuation.resume(throwing: ModelStoreError.http((response as? HTTPURLResponse)?.statusCode ?? 0))
                }
                // The system deletes `location` when this handler returns.
                let kept = destination.appendingPathExtension("download")
                do {
                    try? FileManager.default.removeItem(at: kept)
                    try FileManager.default.moveItem(at: location, to: kept)
                    continuation.resume(returning: kept)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            task.resume()
            poll.task = Task {
                await started(task)
                while !Task.isCancelled {
                    report(task.countOfBytesReceived)
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        try FileManager.default.moveItem(at: downloaded, to: destination)
    }

    // MARK: Remove

    // Deletes the installed model and any staged files, nothing else (D3). The
    // caller confirms first; refused while installing or while a job needs the model.
    func remove() throws {
        guard !isInUse else { throw ModelStoreError.inUse(manifest.title) }
        // Never follow a link that points elsewhere.
        guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
        else { throw ModelStoreError.unexpectedLocation(folder.path) }
        for item in [modelFolder, stagingFolder.deletingLastPathComponent()]
        where FileManager.default.fileExists(atPath: item.path) {
            // removeItem deletes links inside the folder, not what they point to.
            try FileManager.default.removeItem(at: item)
        }
        defaults.removeObject(forKey: manifest.preparedKey)
        isPrepared = false
        state = .notInstalled
    }

    // MARK: Preparation (called by the transcription services)

    func preparationStarted() { isPreparing = true }

    func preparationEnded(succeeded: Bool) {
        isPreparing = false
        if succeeded {
            defaults.set(ProcessInfo.processInfo.operatingSystemVersionString, forKey: manifest.preparedKey)
            isPrepared = true
        }
    }
}

enum ModelStoreError: LocalizedError {
    case checksumMismatch(String)
    case incomplete
    case http(Int)
    case unexpectedLocation(String)
    case inUse(String)

    var errorDescription: String? {
        switch self {
        case .checksumMismatch(let path):
            "The downloaded file \(path) doesn’t match its checksum, so it was deleted. Try again."
        case .incomplete:
            "The download is incomplete. Try again."
        case .http(let status):
            "The model server answered with status \(status). Try again later."
        case .unexpectedLocation(let path):
            "The model folder at \(path) is not where the app keeps it, so nothing was removed."
        case .inUse(let title):
            "\(title) is being installed or is needed by a waiting or running transcription. Try again when that has finished."
        }
    }
}
