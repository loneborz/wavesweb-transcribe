import AVFoundation
import Foundation
import Observation
import os

struct MediaInfo {
    let type: String
    let duration: String
    let fileSize: String
}

@MainActor @Observable
final class TranscriptionJob: Identifiable {
    enum State {
        case waiting
        case transcribing(TranscriptionPhase?)
        case complete(Transcript, processingDuration: Duration)
        // The stage that failed (prepare, transcribe) and the reason.
        case failed(JobStage, String)
        // Stopped by the user (LTR-81): nothing was saved; Retry starts again.
        case cancelled
    }

    let id = UUID()
    let source: JobSource
    // Chosen for this input before it became a job (LTR-72); never changes.
    let locale: Locale
    // The preference read when it was enqueued (LTR-82); never changes.
    let engine: TranscriptionEngine
    var mediaInfo: MediaInfo?
    var state: State = .waiting
    // Cancel was chosen and the engine is stopping (shown as "Cancelling…").
    var cancelRequested = false
    var savedTranscriptURL: URL?
    // Set when transcription succeeded but the automatic save did not.
    var saveError: String?
    // Set when the Markdown was saved but its timing sidecar was not. The job
    // and the Markdown are unaffected; this is only a notice.
    var sidecarWarning: String?
    // Whether the saved Markdown starts with YAML frontmatter (LTR-37). Fixed
    // when the save is attempted, so later changes to the preference cannot
    // change what Copy or the manual Save writes for this job.
    var exportedWithFrontmatter = false
    // Set for a recording: the entry folder that already holds its audio, and
    // when the recording started (the entry's creation time).
    var recording: (folder: URL, startedAt: Date)?
    // Set when this job makes a saved transcript again, in place (LTR-120).
    var replacing: Retranscription.Target?
    // When processing began (elapsed time is shown from this).
    var startedAt: Date?
    // How far into the audio the recognizer has delivered results (nil until the
    // first result). Coverage of the audio only: no estimate of the work left.
    var progress: RecognitionProgress?
    // The window whose language choice made this job; that window opens the
    // transcript when the request settles (ReviewAutoOpen).
    var requester: UUID?

    init(source: JobSource, locale: Locale, engine: TranscriptionEngine) {
        self.source = source
        self.locale = locale
        self.engine = engine
    }

    var displayName: String {
        switch source { case .file(let url): url.lastPathComponent }
    }

    // "English · Apple Speech": what this job was accepted with, not the current preference.
    var languageLabel: String {
        let title = TranscriptionLanguage.allCases.first { $0.locale == locale }?.title ?? locale.identifier
        return "\(title) · \(engine.shortTitle)"
    }

    // The entry folder's name: the media file's name.
    func entryName(mediaURL: URL) -> String {
        mediaURL.deletingPathExtension().lastPathComponent
    }

    // When the entry was created: the recording's start or, for an imported
    // file, now (the save).
    var createdAt: Date { recording?.startedAt ?? .now }

    var isWaiting: Bool {
        if case .waiting = state { return true }
        return false
    }

    // The state as the job rules see it (JobStatus, tested).
    var status: JobStatus {
        switch state {
        case .waiting: .waiting
        case .transcribing: .running
        case .complete: .complete
        case .failed: .failed
        case .cancelled: .cancelled
        }
    }

    // Failed, cancelled or finished: it stays only while something is left to do.
    var isSettled: Bool { status.isSettled }

    // The one place that decides how this job's transcript is presented:
    // automatic save, manual Save and Copy all use it.
    func markdown(for transcript: Transcript) -> String {
        let body = TranscriptMarkdownRenderer.render(transcript)
        guard exportedWithFrontmatter else { return body }
        return TranscriptMarkdownRenderer.frontmatter(for: transcript, recorded: recording?.startedAt ?? replacing?.item.createdAt) + body
    }

    var canRetry: Bool { status.canRetry }
}

// The app's transcription work. Inputs wait in `pending`, in order, until the user
// chooses each one's language; then they become jobs, which run one at a time in
// order. A job leaves when it has been saved (or when the user dismisses a waiting,
// failed or unsaved one). Owned by the app (MyApp), shared by every window.
@MainActor @Observable
final class BatchQueue {
    private(set) var jobs: [TranscriptionJob] = []
    private(set) var pending: [PendingInput] = []
    // The last job whose transcript was saved automatically.
    private(set) var lastSaved: TranscriptionJob?
    // Most recently chosen first, at most three (RecentChoices), for the language menu.
    // Remembered, never preselected; changed only when a language starts a job.
    // A longer list saved by an earlier build is cut to the limit.
    private(set) var recentLanguages: [TranscriptionLanguage] = Array(
        (UserDefaults.standard.stringArray(forKey: BatchQueue.recentLanguagesKey) ?? [])
            .compactMap(TranscriptionLanguage.init).prefix(RecentChoices.limit))
    static let recentLanguagesKey = "recentLanguages"
    // Recordings removed from `pending` this session. Their entry.json is marked
    // dismissed (LTR-91), so later scans skip them; this also covers a scan that was
    // already running, or a mark that could not be written, until the app quits.
    private var removedRecordings: Set<String> = []
    // UserDefaults key of the "add YAML frontmatter" setting (LTR-37).
    static let frontmatterKey = "markdownFrontmatter"

    let destination: OutputDestination
    // Names new recordings after they are saved (LTR-126).
    let titler = RecordingTitler()

    init(destination: OutputDestination) {
        self.destination = destination
        // The one answer to whether a model may be removed (LTR-76).
        for engine in TranscriptionEngine.allCases {
            ModelStore.store(for: engine)?.jobsNeedModel = { [weak self] in
                self?.jobs.contains { $0.engine == engine && !$0.isSettled } ?? false
            }
        }
    }
    private var isRunning = false {
        // The Mac does not idle-sleep while the queue works (LTR-81).
        didSet { isRunning ? keepAwake.hold() : keepAwake.release() }
    }
    @ObservationIgnored private let keepAwake = KeepAwake(reason: "Transcribing")
    // The job being processed and its task, so Cancel can stop it.
    @ObservationIgnored private var current: (id: UUID, task: Task<Void, Never>)?
    private static let log = Logger(subsystem: "nl.wavesweb.LocalTranscriber", category: "progress")

    var isProcessing: Bool { isRunning }
    // Nothing is pending, waiting or running; jobs that need attention may remain.
    var isQuiet: Bool { pending.isEmpty && jobs.allSatisfy(\.isSettled) }

    func stage(_ source: JobSource, recording: (folder: URL, startedAt: Date)? = nil) {
        pending.append(PendingInput(source: source, recording: recording))
    }

    // Recordings the library lists without a transcript (after a quit, for example)
    // wait for their language again, unless they are already here, were removed this
    // session, or have been transcribed since that scan.
    func offer(_ recordings: [UntranscribedRecording]) {
        let known = Set((pending.compactMap(\.recording) + jobs.compactMap(\.recording)).map(\.folder.libraryKey))
        for recording in recordings {
            let key = recording.folder.libraryKey
            let transcript = recording.folder.appendingPathComponent(recording.folder.lastPathComponent + ".md")
            guard !known.contains(key), !removedRecordings.contains(key),
                  !FileManager.default.fileExists(atPath: transcript.path) else { continue }
            stage(.file(recording.audio), recording: (recording.folder, recording.createdAt ?? .now))
        }
    }

    // Live saves this recording's transcript itself, moments after its audio: a library
    // scan in between must not offer it here (LTR-125).
    func claim(_ recording: URL) { removedRecordings.insert(recording.libraryKey) }

    // Saves the transcript Live made of a recording (LTR-125), as a job of the queue would
    // be saved. It is listed only while something needs attention: a failed save keeps
    // the transcript here for Save Transcript…, with the audio already safe.
    func saveLive(_ transcript: Transcript, language: TranscriptionLanguage, folder: URL, startedAt: Date) -> TranscriptionJob {
        let job = TranscriptionJob(source: .file(transcript.sourceURL), locale: language.locale, engine: .appleSpeech)
        job.recording = (folder, startedAt)
        job.state = .complete(transcript, processingDuration: .zero)
        save(transcript, for: job, mediaURL: transcript.sourceURL)
        if job.saveError != nil || job.sidecarWarning != nil { jobs.append(job) }
        NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        return job
    }

    // Forgets a pending input. Its media is not touched. A recording is also marked
    // dismissed in its entry.json, so it is not offered at later launches (LTR-91);
    // if that write fails, the input is still gone for this session and the error is thrown.
    func discard(_ input: PendingInput) throws {
        pending.removeAll { $0.id == input.id }
        guard let recording = input.recording else { return }
        removedRecordings.insert(recording.folder.libraryKey)
        try LibraryOperations.dismissRecording(at: recording.folder)
    }

    // A waiting recording was renamed or moved (LTR-105): it waits in the same place
    // with its new audio. Nil when it is no longer pending.
    func relocate(_ input: PendingInput, to audio: URL) -> PendingInput? {
        guard let index = pending.firstIndex(where: { $0.id == input.id }),
              let recording = pending[index].recording else { return nil }
        pending[index].source = .file(audio)
        pending[index].recording = (audio.deletingLastPathComponent(), recording.startedAt)
        return pending[index]
    }

    // Moves a waiting recording's entry folder to the Trash (LTR-91; the caller asks
    // first). Refused, with the input still waiting, unless the folder holds only what
    // the app wrote for the recording.
    func trashRecording(_ input: PendingInput) throws {
        guard let recording = input.recording else { return }
        try LibraryOperations.trashRecording(at: recording.folder)
        pending.removeAll { $0.id == input.id }
        removedRecordings.insert(recording.folder.libraryKey)
    }

    // Turns a pending input into a job with the language chosen for it and the engine
    // preference read now. It starts at once, or after the jobs before it. Nil, with
    // nothing changed, if the input is no longer pending or the engine lacks its model.
    func start(_ input: PendingInput, language: TranscriptionLanguage, requester: UUID) -> TranscriptionJob? {
        guard let (queued, engine) = pending.admit(input.id, modelInstalled: { ModelStore.store(for: $0)?.verifyInstalled() == true })
        else { return nil }
        recentLanguages = RecentChoices.choosing(language, in: recentLanguages)
        UserDefaults.standard.set(recentLanguages.map(\.rawValue), forKey: Self.recentLanguagesKey)
        let job = TranscriptionJob(source: queued.source, locale: language.locale, engine: engine)
        job.recording = queued.recording
        job.requester = requester
        jobs.append(job)
        startRunner()
        return job
    }

    // Makes a saved transcript again from its own recording (LTR-120), with the engine and
    // language chosen for this run only: neither Settings nor the recent languages change.
    // Nil, with nothing changed, when it is already under way or the engine lacks its model.
    func retranscribe(
        _ item: LibraryTranscript, engine: TranscriptionEngine, language: TranscriptionLanguage, requester: UUID
    ) -> TranscriptionJob? {
        guard let audio = item.recordingURL, !isRetranscribing(item.id),
              engine.canStartJob(modelInstalled: { ModelStore.store(for: $0)?.verifyInstalled() == true }) else { return nil }
        titler.discard(item.id)
        let job = TranscriptionJob(source: .file(audio), locale: language.locale, engine: engine)
        job.replacing = Retranscription.Target(item)
        job.requester = requester
        jobs.append(job)
        startRunner()
        return job
    }

    // Whether this transcript, or one inside this folder, is being made again. Until that
    // is done the app does not rename, move or trash it.
    func isRetranscribing(_ id: String) -> Bool {
        jobs.contains { !$0.isSettled && $0.replacing?.isAt(id) == true }
    }

    // Removes a job that has not started, failed, or whose transcript was not saved
    // (the caller asks first: the unsaved transcript is lost). A running job cannot be dismissed.
    func dismiss(_ job: TranscriptionJob) {
        guard job.status.canDismiss else { return }
        jobs.removeAll { $0.id == job.id }
    }

    // Stops the running job (LTR-81). The engine is cancelled, nothing is saved, no
    // partial transcript is kept, and the job becomes Cancelled; the next job starts.
    func cancel(_ job: TranscriptionJob) {
        guard job.status.canCancel, let current, current.id == job.id else { return }
        job.cancelRequested = true
        current.task.cancel()
    }

    // Returns one Failed or Cancelled job to Waiting. Complete jobs are never touched, so
    // a retry cannot repeat finished work. The caller starts the queue.
    func retry(_ job: TranscriptionJob) {
        guard job.canRetry else { return }
        job.saveError = nil
        job.sidecarWarning = nil
        job.exportedWithFrontmatter = false
        job.startedAt = nil
        job.progress = nil
        job.cancelRequested = false
        job.state = .waiting
        startRunner()
    }

    private func startRunner() {
        guard !isRunning, jobs.contains(where: \.isWaiting) else { return }
        isRunning = true
        Task { await run() }
    }

    // `isRunning` is cleared with no suspension point after the last check.
    private func run() async {
        while let job = jobs.first(where: \.isWaiting) {
            let task = Task { await process(job) }
            current = (job.id, task)
            await task.value
            current = nil
        }
        isRunning = false
    }

    private func process(_ job: TranscriptionJob) async {
        job.startedAt = .now
        job.progress = nil
        switch job.source {
        case .file(let url):
            await transcribeAndSave(job, mediaURL: url)
        }
    }

    private func transcribeAndSave(_ job: TranscriptionJob, mediaURL: URL) async {
        let clock = ContinuousClock()
        let startedAt = clock.now
        let locale = job.locale
        job.state = .transcribing(nil)

        // This job's own engine; never another one as a fallback.
        let transcribe = job.engine.transcriber(
            appleSpeech: TranscriptionService.transcribe, whisper: WhisperTranscriptionService.transcribe,
            cohereNano: CohereTranscriptionService.nano.transcribe, cohere: CohereTranscriptionService.large.transcribe)

        do {
            try Task.checkCancellation()
            if let item = job.replacing?.item { try await checkRecording(mediaURL, of: item) }
            let transcript = try await transcribe(
                mediaURL,
                locale,
                { job.state = .transcribing($0) },
                { position, total in
                    // Late or overlapping results never move the position back.
                    if job.progress == nil {
                        job.progress = RecognitionProgress(position: position, total: total)
                    } else {
                        job.progress?.report(position: position, total: total)
                    }
                    Self.log.info("recognized \(position, format: .fixed(precision: 1)) of \(total, format: .fixed(precision: 1)) s")
                }
            )
            // Cancelled while the transcript was arriving: discard it, save nothing.
            try Task.checkCancellation()
            // Never put nothing in the place of a transcript.
            if job.replacing != nil, !transcript.hasWords { throw RetranscriptionError.noWords }
            job.state = .complete(transcript, processingDuration: startedAt.duration(to: clock.now))
            save(transcript, for: job, mediaURL: mediaURL)
            if job.savedTranscriptURL != nil { lastSaved = job }
            // Saved without a warning: nothing is left to do, the slot is free. The
            // new transcript reaches every window's library by notification.
            if job.saveError == nil, job.sidecarWarning == nil {
                jobs.removeAll { $0.id == job.id }
            }
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        } catch {
            switch RunEnd.of(taskCancelled: Task.isCancelled, threw: true) {
            case .cancelled:
                job.state = .cancelled
            default:
                var phase: TranscriptionPhase?
                if case .transcribing(let current) = job.state { phase = current }
                job.state = .failed(TranscriptionPhase.failureStage(phase), error.localizedDescription)
            }
        }
    }

    // The file must still be the recording the transcript was made from, as for playback.
    private func checkRecording(_ audio: URL, of item: LibraryTranscript) async throws {
        let length = try await AVURLAsset(url: audio).load(.duration).seconds
        guard AudioResolution.durationsAgree(audio: length, transcript: item.header.duration) else {
            throw RetranscriptionError.otherRecording(audio.lastPathComponent)
        }
    }

    private enum RetranscriptionError: LocalizedError {
        case noWords
        case otherRecording(String)

        var errorDescription: String? {
            switch self {
            case .noWords: "No words were recognized."
            case .otherRecording(let name): "“\(name)” is not the recording this transcript was made from."
            }
        }
    }

    // A failed save never fails the job: it stays Complete with its transcript
    // in memory, and the error is recorded for the manual Save fallback.
    private func save(_ transcript: Transcript, for job: TranscriptionJob, mediaURL: URL) {
        // Decided before the write, so it is also set when the write fails.
        job.exportedWithFrontmatter = UserDefaults.standard.bool(forKey: Self.frontmatterKey)

        job.sidecarWarning = nil
        if let target = job.replacing { return replace(target, with: transcript, for: job) }
        var metadataWarning: String?

        do {
            let saved = try TranscriptSidecar.saveWithSidecar(
                transcript,
                markdown: job.markdown(for: transcript),
                writeMarkdown: { markdown in
                    // One folder per job, named after the media.
                    let written = try destination.writeEntry(
                        baseName: job.entryName(mediaURL: mediaURL),
                        existingFolder: job.recording?.folder,
                        markdown: markdown,
                        createdAt: job.createdAt
                    )
                    metadataWarning = written.metadataWarning
                    job.savedTranscriptURL = written.markdown
                    return written.markdown
                },
                // The sidecar goes next to the file actually written.
                writeSidecar: { try destination.writeSidecar($0, besides: $1) }
            )
            job.saveError = nil
            job.sidecarWarning = [saved.sidecarWarning, metadataWarning].compactMap { $0 }.joined(separator: "\n")
            if job.sidecarWarning?.isEmpty == true { job.sidecarWarning = nil }
            titler.name(job, transcript)
        } catch {
            job.saveError = error.localizedDescription
        }
    }

    // In place of the transcript it was made again from (LTR-120). It keeps its title, so
    // none is made. When this fails the old transcript is still there.
    private func replace(_ target: Retranscription.Target, with transcript: Transcript, for job: TranscriptionJob) {
        do {
            let markdown = Data(job.markdown(for: transcript).utf8)
            let sidecar = TranscriptSidecar(
                recognition: transcript.recognition, transcriber: transcript.transcriber, locale: transcript.localeIdentifier,
                duration: transcript.duration, markdownFileName: target.item.markdownURL.lastPathComponent, markdown: markdown)
            try destination.replaceTranscript(target, markdown: markdown, sidecar: try sidecar.encoded())
            job.savedTranscriptURL = target.item.markdownURL
            job.saveError = nil
        } catch {
            job.saveError = error.localizedDescription
        }
    }
}
