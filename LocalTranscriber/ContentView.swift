import SwiftUI
import AVFoundation
import AppKit
import UniformTypeIdentifiers

extension FocusedValues {
    @Entry var pasteMedia: WindowAction?
    // Add Bookmark (⌘B) for this window's recording, present only while Mark is available (LTR-36).
    @Entry var addBookmark: WindowAction?
    @Entry var refreshTranscripts: WindowAction?
    @Entry var libraryCommands: LibraryCommands?
}

// A window's menu action. Every body pass publishes its focused values again, and a
// closure never equals the previous one: the menus would rebuild, the window would
// update and publish again, every frame, for as long as it is frontmost (LTR-68).
// So a value equals the last one from the same window, and the menu keeps calling
// the first action. That action reads the window's @State live, but any other view
// state (such as @AppStorage) as it was then: such state goes in `inputs`, so a
// change publishes a new action (LTR-70).
struct WindowAction: Equatable {
    let window: UUID
    var inputs: AnyHashable? = nil
    let perform: () -> Void

    func callAsFunction() { perform() }

    static func == (a: Self, b: Self) -> Bool { a.window == b.window && a.inputs == b.inputs }
}

// A question the library asks before it acts, or a failure it reports.
private enum LibraryPrompt {
    case rename(LibraryTranscript)
    case trash(LibraryTranscript)
    case renameFolder(LibraryFolder)
    case trashFolder(LibraryFolder, entries: Int)
    // The folder holds files the app did not create, so it is not trashed from here.
    case folderNeedsReview(LibraryFolder, names: [String])
    case failure(title: String, reason: String)
    // The job's transcript was not saved; dismissing it loses the transcript.
    case discardUnsaved(TranscriptionJob)
    // A waiting recording's folder goes to the Trash (LTR-91).
    case trashRecording(PendingInput)
}

struct ContentView: View {
    // Shared by all windows and Settings; owned by the app.
    let destination: OutputDestination
    // One queue for the whole app (see MyApp); every window shows and feeds it.
    let queue: BatchQueue
    @State private var recorder = Recorder()
    // The Live page's recognizer (LTR-125); it listens along with `recorder`.
    @State private var live = LiveSession()
    @AppStorage(TranscriptionLanguage.liveKey) private var liveLanguage: String?
    // Why a Live recording waits in the Queue, for its staging view, by entry folder.
    @State private var liveNote: (folderKey: String, text: String)?
    @State private var isTargeted = false
    @FocusState private var isImportZoneFocused: Bool
    @State private var notice: String?
    @State private var folderSheet: FolderSheetRequest?
    // The transcript the Re-transcribe sheet is about (LTR-120).
    @State private var retranscribing: LibraryTranscript?
    @State private var library = LibraryStore()
    @State private var selection: SidebarSelection? = .newTranscription
    // Transcribe or Live, whichever was shown last (LTR-127).
    @State private var lastPage = SidebarSelection.newTranscription
    // A folder row the user selected (LTR-93). Only the sidebar shows it: `selection`
    // keeps what the detail pane shows, so browsing folders never closes a transcript.
    @State private var selectedFolder: LibraryFolder.ID?
    // The open transcript's new path while a rename or move takes the selection along.
    @State private var movedTranscript: LibraryTranscript.ID?
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    // The window's only audio player (see AudioReviewPlayer).
    @State private var player = AudioReviewPlayer()
    @State private var prompt: LibraryPrompt?
    @State private var promptText = ""
    // Tells this window's menu actions from another window's (see WindowAction).
    @State private var windowID = UUID()
    // Opens the transcript this window asked for once the request settles (LTR-72).
    @State private var autoOpen = ReviewAutoOpen()
    // The menu languages this Mac's macOS supports for Apple Speech, asked when the menu appears.
    @State private var appleSpeechLanguages: Set<TranscriptionLanguage> = []
    // The languages chosen in Settings › Languages, as stored.
    @AppStorage(TranscriptionLanguage.enabledKey) private var enabledLanguages: String?
    // The waiting recording's title and folder in the language card (LTR-105); nil is Recent.
    @State private var pendingTitle = ""
    @State private var pendingFolder: URL?
    // The input that title and folder were filled in for (the card shows it or last showed it).
    @State private var cardInput: PendingInput.ID?
    // What each recording of this window captured ("Safari + Microphone"), by entry folder.
    @State private var recordedSources: [String: String] = [:]
    // Space plays the staging view's audio unless the title is being typed (LTR-106).
    @FocusState private var isStagingTitleFocused: Bool
    // The transcript of the job this window was showing, opened once the library lists it.
    @State private var followedTranscript: URL?
    // The title typed while recording, for the card of the recording it named.
    @State private var recordedTitle: (folderKey: String, title: String)?
    // Read only here: Settings > Models is the one place that changes it.
    @AppStorage(TranscriptionEngine.preferenceKey) private var engine = TranscriptionEngine.appleSpeech
    @AppStorage(LiveLevel.preferenceKey) private var showsLiveWaveform = true
    @Environment(\.openSettings) private var openSettings
    @Binding private var settingsPage: SettingsPage

    init(destination: OutputDestination, queue: BatchQueue, settingsPage: Binding<SettingsPage>) {
        self.destination = destination
        self.queue = queue
        _settingsPage = settingsPage
    }

    private let supportedExtensions = [
        "mp4",
        "mov",
        "m4a",
        "mp3",
        "wav"
    ]

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            WorkspaceSidebar(
                queue: queue,
                jobs: queue.jobs,
                processing: processingActions,
                recordingPage: recorder.isIdle ? nil : recordingPage,
                // Not beside its own page, which has the full controls (LTR-95).
                recordingBanner: recorder.isIdle || selection == recordingPage ? nil : AnyView(sidebarRecordingStatus),
                library: library,
                destination: destination.status,
                selection: highlightedFolder.map { .folder($0.id) } ?? selection,
                openItem: selection,
                onSelect: sidebarSelects,
                onRefresh: { refreshLibrary() },
                onRequest: handle
            )
            .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
            // Fixed under the list, so the composer never shares its height (LTR-100).
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .frame(minWidth: 640, minHeight: 368)
                // The selected waiting input was transcribed, kept or trashed: the card moves on
                // to the next one, or back to New Transcription when none is left (LTR-106).
                .onChange(of: queue.pending.map(\.id)) { old, new in
                    guard case .pending(let id) = selection, !new.contains(id) else { return }
                    selection = PendingFocus.successor(of: id, old: old, remaining: new).map { .pending($0) } ?? .newTranscription
                }
                .onChange(of: recorder.isIdle) { endLiveWithoutRecording() }
                // The shown job left the queue: its saved transcript opens, else the composer (LTR-106).
                .onChange(of: queue.jobs.map(\.id)) { _, new in
                    guard case .job(let id) = selection, !new.contains(id) else { return }
                    jobLeft(id)
                }
        }
        // The title bar says where the user is (see `contextTitle`).
        .navigationTitle(contextTitle)
        // The paper continues under the title bar.
        .containerBackground(Theme.paper, for: .window)
        // Fullscreen moves the toolbar into a window of its own with the system's
        // opaque bar; the same paper keeps it seamless there too (LTR-104).
        .toolbarBackground(Theme.paper, for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .contentShape(Rectangle())
        // Closing the window while it records asks first (RecordingCloseGuard).
        .background(RecordingCloseGuard(recorder: recorder))
        .dropDestination(for: URL.self) { urls, _ in
            addInput(urls)
        } isTargeted: { targeted in
            isTargeted = targeted
        }
        .focusedSceneValue(\.pasteMedia, WindowAction(window: windowID, perform: pasteFromClipboard))
        .focusedSceneValue(\.addBookmark, bookmarkCommand)
        .focusedSceneValue(\.refreshTranscripts, WindowAction(window: windowID) { refreshLibrary() })
        .focusedSceneValue(\.libraryCommands, LibraryCommands(
            window: windowID, selected: highlightedFolder == nil ? selectedTranscript : nil, folder: highlightedFolder,
            canCreateFolder: destination.isReady,
            isBusy: (highlightedFolder?.id ?? selectedTranscript?.id).map(queue.isRetranscribing) ?? false, request: handle))
        .modifier(LibraryPromptModifier(prompt: $prompt, text: $promptText, commit: commit))
        // New Folder and Edit Icon… (LTR-94): name, icon and tint in one sheet.
        .sheet(item: $folderSheet) { request in
            FolderIconSheet(request: request, initial: { if case .edit(let folder) = request { library.icon(for: folder) } else { nil } }()) { name, icon in
                finishFolderSheet(request, name: name, icon: icon)
            }
        }
        .sheet(item: $retranscribing, content: retranscribeSheet)
        .modifier(LibraryNotifications(didChange: libraryDidChange, renamed: followRename))
        .onAppear {
            // Makes this window's work count in the app-wide guards (Settings, folder).
            destination.register(queue, recorder)
            recorder.refreshApps()
            library.refresh(folder: destination.readyFolder)
            #if DEBUG
            if let demo = DemoScene.current { Task { demo.placeWindow() } }
            #endif
        }
        // Closing the window must not leave a recording running unseen.
        .onDisappear {
            recorder.cancel()
            // One that is saving finishes on its own.
            if live.flow.phase != .finishing { live.end() }
            player.stop()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            recorder.refreshApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            recorder.refreshApps()
        }
        // The library follows the output folder, a saved job, and the app coming
        // back to the front (files may have changed meanwhile).
        .onChange(of: destination.readyFolder) { _, folder in
            library.refresh(folder: folder)
        }
        .onChange(of: folderBlocked) { _, blocked in
            if !blocked && notice == Self.folderBlockedNotice { notice = nil }
        }
        // A saved job of this window's request, the queue settling and a rescan can each
        // be the last thing the automatic open waits for. A rescan also offers
        // recordings that were saved but never transcribed (after a quit, for example).
        .onChange(of: queue.lastSaved?.id) {
            if let job = queue.lastSaved, job.requester == windowID, let url = job.savedTranscriptURL {
                autoOpen.saved(url)
            }
            // Saved with a warning, the job stays listed: its transcript opens all the same.
            if case .job(let id) = selection, id == queue.lastSaved?.id { jobLeft(id) }
            openFinishedTranscript()
        }
        .onChange(of: queue.isQuiet) { openFinishedTranscript() }
        .onChange(of: library.revision) {
            queue.offer(library.untranscribed)
            openFollowedTranscript()
            openFinishedTranscript()
            #if DEBUG
            if let demo = DemoScene.current { show(demo) }
            #endif
        }
        // A transcript is new until it is opened: opening it (and only that) clears the badge.
        .onChange(of: selection) { old, new in
            lastPage = .lastPage(lastPage, showing: new)
            markOpened(new)
            // The app opened something (an automatic open, a vanished item): it is highlighted.
            // The same transcript at a new path or on another row leaves a folder highlighted.
            let isSame = new?.transcriptID.map { $0 == old?.transcriptID || $0 == movedTranscript } ?? false
            if !isSame { selectedFolder = nil }
            movedTranscript = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLibrary()
            // Which apps play sound may have changed while another app was in front (LTR-130).
            recorder.refreshApps()
        }
        // A selection that no longer exists (item removed outside the app, folder changed)
        // goes back to the last page.
        .onChange(of: library.items) { selectionStillExists() }
        // Audio belongs to the open transcript only: any other selection silences it.
        .onChange(of: selection) { _, new in
            if let id = new?.transcriptID, player.itemID == id { return }
            // The staging view loads its input's audio, which replaces any other (LTR-106).
            if case .pending = new { return }
            player.stop()
        }
    }

    #if DEBUG
    // Opens the demo's step once the library is listed.
    private func show(_ demo: DemoScene) {
        switch demo.step {
        case .record:
            guard recorder.isIdle else { return }
            recorder.show(demo, in: library.folders.first { $0.name == "Meetings" }?.url)
        case .review:
            guard let input = queue.pending.first, let folder = input.recording?.folder else { return }
            recordedSources[folder.libraryKey] = "Safari + Microphone"
            recordedTitle = (folder.libraryKey, demo.title)
            selection = .pending(input.id)
        case .read, .note:
            selection = library.items.first { $0.title == demo.title }.map { .transcript($0.id) }
        }
    }
    #endif

    private func refreshLibrary(recheckFolder: Bool = true) {
        // Re-resolves the folder so one that went away shows its unavailable status.
        // Not while any window's queue or recording uses the shared folder.
        if recheckFolder && destination.canChangeFolder { destination.refresh() }
        library.refresh(folder: destination.readyFolder)
    }

    private var selectedTranscript: LibraryTranscript? {
        selection?.transcriptID.flatMap { id in library.items.first { $0.id == id } }
    }

    private var highlightedFolder: LibraryFolder? {
        selectedFolder.flatMap { id in library.folders.first { $0.id == id } }
    }

    // MARK: library actions

    private func handle(_ request: LibraryRequest) {
        // Keys and drags ask too; the menus are already disabled (LTR-120).
        if let name = heldInPlace(request) {
            prompt = .failure(title: "“\(name)” is being transcribed again",
                              reason: "It can be renamed, moved or trashed once that is done. To do it now, cancel the job in the Queue first.")
            return
        }
        // The user decides about this transcript: a title still being made is dropped (LTR-126).
        switch request {
        case .rename(let item), .trash(let item), .move(let item, _), .newFolder(moving: let item?): queue.titler.discard(item.id)
        default: break
        }
        switch request {
        case .rename(let item):
            promptText = item.title
            prompt = .rename(item)
        case .newFolder(let moving):
            folderSheet = .new(moving: moving)
        case .editFolderIcon(let folder):
            folderSheet = .edit(folder)
        case .retranscribe(let item):
            queue.titler.discard(item.id)
            retranscribing = item
        case .trash(let item):
            prompt = .trash(item)
        case .togglePin(let item):
            let verb = item.isPinned ? "unpin" : "pin"
            attempt("Couldn’t \(verb) “\(item.title)”") { try library.setPinned(item, !item.isPinned) }
        case .toggleArchive(let item):
            let verb = item.isArchived ? "unarchive" : "archive"
            attempt("Couldn’t \(verb) “\(item.title)”") { try library.setArchived(item, !item.isArchived) }
        case .move(let item, let folder):
            attempt("Couldn’t move “\(item.title)”") { follow(item, to: try library.move(item, to: folder)) }
        case .renameFolder(let folder):
            promptText = folder.name
            prompt = .renameFolder(folder)
        case .trashFolder(let folder):
            do {
                let contents = try LibraryOperations.inspect(folder)
                prompt = contents.isSafeToTrash
                    ? .trashFolder(folder, entries: contents.entryCount)
                    : .folderNeedsReview(folder, names: contents.unmanaged)
            } catch {
                prompt = .failure(title: "Couldn’t check the folder “\(folder.name)”", reason: error.localizedDescription)
            }
        case .discardPending(let input):
            discardPending(input)
        case .trashRecording(let input):
            prompt = .trashRecording(input)
        }
    }

    // What would be renamed, moved or trashed while its transcript is being made again.
    private func heldInPlace(_ request: LibraryRequest) -> String? {
        switch request {
        case .rename(let item), .trash(let item), .move(let item, _), .newFolder(moving: let item?):
            queue.isRetranscribing(item.id) ? item.title : nil
        case .renameFolder(let folder), .trashFolder(let folder):
            queue.isRetranscribing(folder.id) ? folder.name : nil
        default: nil
        }
    }

    private func retranscribeSheet(_ item: LibraryTranscript) -> some View {
        RetranscribeSheet(
            item: item, preferred: engine,
            languages: { engine in
                let menu = languages(for: engine)
                return menu.recent + menu.others
            },
            supports: supports,
            openModels: openModels,
            start: { retranscribe(item, with: $0, in: $1) })
            .task { appleSpeechLanguages = await TranscriptionService.supportedLanguages() }
    }

    // The job opens in its Transcribing view, and the new transcript when it is done.
    private func retranscribe(_ item: LibraryTranscript, with engine: TranscriptionEngine, in language: TranscriptionLanguage) {
        attempt("Couldn’t re-transcribe “\(item.title)”") {
            // As it is now: another window may have moved it while the sheet was open.
            guard let item = library.items.first(where: { $0.id == item.id }) else { throw LibraryError.missing(item.title) }
            guard let job = queue.retranscribe(item, engine: engine, language: language, requester: windowID) else {
                throw RetranscribeRefusal(engine: engine)
            }
            autoOpen.languageChosen()
            selection = .job(job.id)
        }
    }

    // Keep Audio or Remove (LTR-72, LTR-91): the input is no longer offered. The card's
    // title and folder apply to the recording they were filled in for (LTR-105).
    private func discardPending(_ input: PendingInput) {
        stopPreview(of: input)
        guard let input = input.id == cardInput ? filed(input) : input else { return }
        attempt("“\(input.name)” will be offered again next time") { try queue.discard(input) }
    }

    // The input selected in the Queue, shown in the staging view (LTR-106).
    private var stagedInput: PendingInput? {
        guard case .pending(let id) = selection else { return nil }
        return queue.pending.first { $0.id == id }
    }

    // The window's player while it previews this waiting input.
    private static func previewID(_ input: PendingInput.ID) -> String { "pending:" + input.uuidString }

    // The library folder a job's transcript goes to, when it isn't the top level.
    private func folderName(of job: TranscriptionJob) -> String? {
        if let item = job.replacing?.item { return item.group?.lastPathComponent }
        guard let parent = job.recording?.folder.deletingLastPathComponent(),
              parent.libraryKey != destination.readyFolder?.libraryKey else { return nil }
        return parent.lastPathComponent
    }

    // Its preview stops before the input is transcribed, kept, trashed or its files move.
    private func stopPreview(of input: PendingInput) {
        if player.itemID == Self.previewID(input.id) { player.stop() }
    }

    private func commit(_ prompt: LibraryPrompt) {
        switch prompt {
        case .rename(let item):
            attempt("Couldn’t rename “\(item.title)”") { follow(item, to: try library.rename(item, to: promptText)) }
        case .trash(let item):
            attempt("Couldn’t move “\(item.title)” to the Trash") {
                try library.trash(item)
                if player.itemID == item.id { player.stop() }
                if selection?.transcriptID == item.id { selection = lastPage }
            }
        case .renameFolder(let folder):
            attempt("Couldn’t rename the folder “\(folder.name)”") {
                let renamed = try library.renameFolder(folder, to: promptText)
                followFolder(folder, to: renamed)
            }
        case .trashFolder(let folder, _):
            attempt("Couldn’t move the folder “\(folder.name)” to the Trash") {
                let inside = selection?.transcriptID?.hasPrefix(folder.url.libraryKey + "/") == true
                try library.trashFolder(folder)
                if selectedFolder == folder.id { selectedFolder = nil }
                if inside { player.stop(); selection = lastPage }
            }
        case .folderNeedsReview(let folder, _):
            NSWorkspace.shared.activateFileViewerSelecting([folder.url])
        case .discardUnsaved(let job):
            queue.dismiss(job)
        case .trashRecording(let input):
            attempt("Couldn’t move “\(input.name)” to the Trash") {
                stopPreview(of: input)
                try queue.trashRecording(input)
                refreshLibrary(recheckFolder: false)
            }
        case .failure:
            break
        }
    }

    private func finishFolderSheet(_ request: FolderSheetRequest, name: String, icon: FolderIcon?) {
        switch request {
        case .new(let moving):
            attempt("Couldn’t create the folder") {
                let folder = try library.createFolder(named: name)
                library.setIcon(icon, for: folder)
                if let moving { follow(moving, to: try library.move(moving, to: folder)) }
            }
        case .edit(let folder):
            library.setIcon(icon, for: folder)
        }
    }

    private func attempt(_ title: String, _ work: () throws -> Void) {
        do { try work() } catch {
            // Called from an alert's button, the alert clears `prompt` after the action
            // returns, so the failure is shown on the next turn of the run loop (LTR-91).
            let failure = LibraryPrompt.failure(title: title, reason: error.localizedDescription)
            Task { @MainActor in prompt = failure }
        }
    }

    // A folder was renamed: an open transcript inside it follows to its new path, its
    // audio included.
    private func followFolder(_ old: LibraryFolder, to new: LibraryFolder) {
        if selectedFolder == old.id { selectedFolder = new.id }
        let oldPath = old.url.libraryKey
        guard let id = selection?.transcriptID, id.hasPrefix(oldPath + "/") else { return }
        follow(from: id, to: new.url.libraryKey + String(id.dropFirst(oldPath.count)))
    }

    // A renamed or moved transcript keeps its place in the sidebar and in the
    // queue; its audio plays on (AudioReviewPlayer.follow).
    private func follow(_ old: LibraryTranscript, to new: LibraryTranscript) {
        follow(from: old.id, to: new.id)
    }

    private func follow(from old: LibraryTranscript.ID, to new: LibraryTranscript.ID) {
        guard old != new, let current = selection, current.transcriptID == old else { return }
        player.follow(from: old, to: new)
        movedTranscript = new
        selection = current.replacingTranscript(with: new)
    }

    // Another window changed files: look again.
    private func libraryDidChange(_ note: Notification) {
        if (note.object as? LibraryStore) !== library { refreshLibrary(recheckFolder: false) }
    }

    // The app named a new recording (LTR-126): this window follows it wherever it has it,
    // also when it has yet to open it.
    private func followRename(_ note: Notification) {
        guard let rename = note.object as? TranscriptRename else { return }
        library.follow(rename)
        follow(from: rename.old.libraryKey, to: rename.new.libraryKey)
        autoOpen.renamed(from: rename.old, to: rename.new)
        if followedTranscript?.libraryKey == rename.old.libraryKey { followedTranscript = rename.new }
    }

    private func showNewTranscription() {
        selection = .newTranscription
    }

    // A row the user chose: a folder is only highlighted, anything else is shown.
    private func sidebarSelects(_ chosen: SidebarSelection) {
        if case .folder(let id) = chosen {
            selectedFolder = id
            return
        }
        selectedFolder = nil
        userSelects(chosen)
    }

    // A move the user made: a job finishing later must not take the window elsewhere.
    private func userSelects(_ chosen: SidebarSelection) {
        if chosen != selection {
            autoOpen.userNavigated()
            followedTranscript = nil
        }
        selection = chosen
    }

    // The job shown in its Transcribing view left the queue or was saved (LTR-106): a
    // saved transcript opens as soon as the library lists it; anything else returns to
    // the composer.
    private func jobLeft(_ id: UUID) {
        if let job = queue.lastSaved, job.id == id, let url = job.savedTranscriptURL {
            followedTranscript = url
            openFollowedTranscript()
        } else {
            selection = .newTranscription
        }
    }

    private func openFollowedTranscript() {
        guard let url = followedTranscript, library.items.contains(where: { $0.id == url.libraryKey }) else { return }
        followedTranscript = nil
        selection = .transcript(url.libraryKey)
    }

    // Opens the transcript of this window's settled request once the library lists it.
    private func openFinishedTranscript() {
        let listed = Set(library.items.map(\.id))
        guard let url = autoOpen.transcriptToOpen(isQuiet: queue.isQuiet, isListed: { listed.contains($0.libraryKey) }) else { return }
        selection = .transcript(url.libraryKey)
    }

    // The native title bar says where the user is.
    private var contextTitle: String {
        switch selection {
        case .newTranscription, nil: return "New Transcription"
        case .live: return "Live"
        case .pending, .job: return "Queue"
        case .folder: return "Library"
        case .pinned: return "Library / Pinned"
        case .transcript:
            guard let item = selectedTranscript else { return "Library" }
            if item.isArchived { return "Library / Archive" }
            return "Library / " + (item.group?.lastPathComponent ?? "Recent")
        }
    }

    // ⌘B in the menu reaches this window's recorder only while Mark is available.
    private var bookmarkCommand: WindowAction? {
        guard recorder.canMark else { return nil }
        let recorder = recorder
        return WindowAction(window: windowID) { recorder.addBookmark() }
    }

    private var processingActions: ProcessingActions {
        ProcessingActions(
            save: { job in
                if case .complete(let transcript, _) = job.state { saveTranscript(transcript, for: job) }
            },
            copy: { copyMarkdown(for: $0) },
            retry: { job in
                // The output folder may have gone since; say so instead of failing again.
                guard destination.isReady || destination.choose() else {
                    notice = "Choose an output folder to retry."
                    showNewTranscription()
                    return
                }
                queue.retry(job)
            },
            dismiss: { job in
                if case .complete = job.state, job.savedTranscriptURL == nil {
                    prompt = .discardUnsaved(job)
                } else {
                    // Back to the transcript that is still there (LTR-120).
                    if selection == .job(job.id), let item = job.replacing?.item, library.items.contains(where: { $0.id == item.id }) {
                        selection = .transcript(item.id)
                    }
                    queue.dismiss(job)
                }
            },
            cancel: { queue.cancel($0) }
        )
    }

    private func markOpened(_ selection: SidebarSelection?) {
        guard let id = selection?.transcriptID,
              let item = library.items.first(where: { $0.id == id }), item.isNew else { return }
        try? library.markOpened(item)
    }

    private func selectionStillExists() {
        switch selection {
        case .pinned(let id), .transcript(let id):
            // Keep the highlight on a row that exists: a pinned entry that was unpinned
            // or archived leaves Pinned; a loose entry that was pinned leaves Recent.
            guard let item = library.items.first(where: { $0.id == id }) else {
                selection = lastPage
                return
            }
            let inPinned = item.isPinned && !item.isArchived
            let hasListRow = item.isArchived || item.group != nil || !item.isPinned
            if case .pinned = selection, !inPinned { selection = .transcript(id) }
            if case .transcript = selection, !hasListRow { selection = .pinned(id) }
        default:
            break
        }
    }

    // New Transcription and a live job show the queue; a transcript opens inline.
    @ViewBuilder
    private var detail: some View {
        if let id = selection?.transcriptID, let item = library.items.first(where: { $0.id == id }) {
            TranscriptReviewView(item: item, player: player)
        } else if let input = stagedInput {
            stagingView(input)
        } else if case .job(let id) = selection {
            // Empty while a finished job's transcript is on its way into the library.
            if let job = queue.jobs.first(where: { $0.id == id }) {
                TranscribingView(job: job, folderName: folderName(of: job), actions: processingActions,
                                 nextWaiting: queue.pending.first.map { next in { userSelects(.pending(next.id)) } })
            } else {
                Color.clear
            }
        } else if selection == .live {
            liveView
        } else {
            content
        }
    }

    // MARK: Live (LTR-125)

    // The page that shows the running or last recording's own controls.
    private var recordingPage: SidebarSelection { recorder.isLive ? .live : .newTranscription }

    private var liveView: some View {
        let menu = languages(for: .appleSpeech)
        let language = TranscriptionLanguage.live(stored: liveLanguage, menu: menu)
        return LiveView(
            live: live, recorder: recorder, menu: menu,
            language: Binding(get: { language }, set: { liveLanguage = $0?.rawValue }),
            blocked: !recorder.isIdle ? "Transcribe is recording. Stop it first to use Live."
                : destination.isRecording ? "Another window is recording."
                : folderBlocked ? Self.folderBlockedNotice : nil,
            start: startLive, customize: customizeLanguages
        ) {
            messages(alignment: .center)
        }
        .task { appleSpeechLanguages = await TranscriptionService.supportedLanguages() }
        .task(id: language) { await live.prepare(language) }
    }

    // Apple Speech first, then the microphone: no word is spoken before it can be heard.
    private func startLive() {
        notice = nil
        Task {
            guard let feed = await live.start() else { return }
            // Something else began to record meanwhile.
            guard !destination.isRecording else { return live.end() }
            await recorder.record(to: destination, live: feed) { saveLive($0, startedAt: $1) }
            if !recorder.isIdle { live.captureBegan() }
            endLiveWithoutRecording()
        }
    }

    // No capture and nothing left to save: there is nothing to be live about.
    private func endLiveWithoutRecording() {
        guard recorder.isIdle, recorder.unsavedRecording == nil,
              live.flow.phase == .starting || live.flow.phase == .listening else { return }
        live.end()
    }

    // The recording is in the library folder. Its live text becomes the transcript beside
    // it and opens in Review; without complete text it waits in the Queue, like any recording.
    private func saveLive(_ audio: URL, startedAt: Date) {
        let folder = audio.deletingLastPathComponent()
        let interruption = recorder.interruption
        queue.claim(folder)
        live.stop()
        Task {
            guard let transcript = await live.finish(audio: audio), let language = live.language else {
                let lost = live.flow.text == .lost
                live.end()
                addRecording(audio, startedAt: startedAt)
                liveNote = (folder.libraryKey, lost
                    ? "Live text stopped during this recording. Choose its language to transcribe all of it."
                    : "Live recognized no words in this recording. Choose its language to try again.")
                return
            }
            let job = queue.saveLive(transcript, language: language, folder: folder, startedAt: startedAt)
            if let saved = job.savedTranscriptURL {
                followedTranscript = saved
                openFollowedTranscript()
                // The text stays on screen until the library lists its transcript.
                for _ in 0..<40 where selection == .live { try? await Task.sleep(for: .milliseconds(50)) }
            } else {
                selection = .job(job.id)
            }
            live.end()
            if let interruption { prompt = .failure(title: "The recording stopped early", reason: interruption) }
        }
    }

    // New Transcription is one composer: a single centered surface, the drop area
    // on top and a compact record toolbar below it (LTR-55, LTR-113). Heights come
    // from the content. The work itself is listed in the sidebar's Processing section.
    private var content: some View {
        // Gaps shrink from 20 to 8 before anything clips at the minimum height (LTR-100).
        VStack(spacing: 0) {
            gap
            VStack(spacing: 0) {
                // Waiting inputs open in the staging view, jobs in their Transcribing view (LTR-106).
                dropZone
                Theme.rule.frame(height: 1).accessibilityHidden(true)
                recordBar
                    .background(Theme.raised)
            }
            .surface()
            .frame(maxWidth: 480)
            gap

            // Beside the drop area and while recording it keeps a line for the bookmark
            // confirmation, so neither Record nor the first bookmark moves anything (LTR-95).
            // The taller language question shows only real messages, to fit the minimum height.
            messages(alignment: .center)
                .multilineTextAlignment(.center)
            gap
        }
        .frame(maxWidth: 560, maxHeight: .infinity)
        .padding(.horizontal, 40)
    }

    private var gap: some View {
        Spacer(minLength: 8).frame(maxHeight: 20)
    }

    private var hasMessages: Bool {
        recorder.silenceWarning != nil || recorder.lastBookmark != nil || recorder.interruption != nil || recorder.error != nil || recorder.unsavedRecording != nil || notice != nil
    }

    // Recorder messages and the notice read as one group below the inputs.
    private func messages(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            recorderMessages

            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var importBackground: AnyShapeStyle {
        isTargeted ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(Theme.recessed)
    }

    // The drop target is also the file picker.
    private var dropZone: some View {
        Button(action: chooseFiles) {
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
                    .accessibilityHidden(true)
                Text(isTargeted ? "Drop to add" : "Drop media here")
                    .font(.headline)
                Text("or click to choose files")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("⌘V pastes a media file")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Hidden, not removed, under the waveform or the saving state: the card keeps its size (LTR-98).
            .opacity(showsWaveform || isFinishing ? 0 : 1)
            .padding(.vertical, 20)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(importBackground)
            .contentShape(Rectangle())
        }
        // The system ring is drawn on the button's rectangle and would stick out
        // past the surface's rounded corners, so the zone draws it on its own shape.
        .focusEffectDisabled()
        .focused($isImportZoneFocused)
        .overlay {
            if isImportZoneFocused {
                UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .disabled(!recorder.isIdle)
        // Outside the disabled button, so it is not dimmed with it.
        .overlay {
            if showsWaveform {
                LiveWaveform(recorder: recorder)
                    .allowsHitTesting(false)
            } else if isFinishing {
                // From Stop until the saved recording asks for its language (LTR-100).
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Saving recording…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .allowsHitTesting(false)
            }
        }
        .accessibilityLabel("Choose files")
        .accessibilityHint("Or drop media, or press Command V to paste a media file")
        // Last, so it is a control of its own; also there when the waveform is turned off.
        .overlay(alignment: .bottomLeading) {
            if isRecording {
                BookmarkButton(recorder: recorder)
                    .padding(.leading, 8)
                    .padding(.bottom, 3)
            }
        }
    }

    // A waiting input on its own page (LTR-106): the Review view's editorial header
    // (title, editable for a recording, and one metadata line); the waveform as the
    // flexible hero; and centred under it what to do with it and where it goes. No bar
    // and no dividers: the page runs on to the window's edge. Removal is the window
    // toolbar's trailing item. No language is preselected and there is no Start button:
    // the menu's choice starts it.
    private func stagingView(_ input: PendingInput) -> some View {
        let needsModel = !engine.canStartJob { ModelStore.store(for: $0)?.isInstalled == true }
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                if let recording = input.recording {
                    StagingTitleField(title: $pendingTitle, placeholder: recording.folder.lastPathComponent,
                                      isFocused: $isStagingTitleFocused)
                } else {
                    Text(input.name)
                        .font(.title3.bold())
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(stagingMetadata(input))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, TranscriptReviewView.inset)
            .padding(.top, 12)

            VStack(spacing: 12) {
                Spacer(minLength: 12)
                if case .file(let url) = input.source {
                    WaveformPlayer(url: url, playerID: Self.previewID(input.id), player: player,
                                   bookmarks: bookmarkTimes(input), spaceToggles: !isStagingTitleFocused)
                }
                stagingActions(input, needsModel: needsModel)
                if needsModel { modelMissingNotice }
                // Why this recording ended early; Stop opens this page, not the composer (LTR-34).
                if let interruption = recorder.interruption, let saved = recorder.lastSavedAudio,
                   input.recording?.folder.libraryKey == saved.deletingLastPathComponent().libraryKey {
                    Text(interruption)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let liveNote, input.recording?.folder.libraryKey == liveNote.folderKey {
                    Text(liveNote.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Trailing window toolbar item, as Copy and Reveal in Finder are for a transcript (LTR-104).
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if input.recording != nil {
                    Button { prompt = .trashRecording(input) } label: {
                        Label("Move to Trash…", systemImage: "trash")
                    }
                    .help("Move to Trash…")
                    .accessibilityHint("Moves the recording’s folder to the Trash. You can restore it from the Trash.")
                } else {
                    Button { discardPending(input) } label: {
                        Label("Remove from Queue", systemImage: "minus.circle")
                    }
                    .help("Remove from Queue. The original is not changed.")
                }
            }
        }
        // Prefilled per recording with what was typed while it recorded and where it was filed.
        .task(id: input.id) {
            cardInput = input.id
            let folder = input.recording?.folder
            pendingTitle = folder.flatMap { recordedTitle?.folderKey == $0.libraryKey ? recordedTitle?.title : nil } ?? ""
            let parent = folder?.deletingLastPathComponent()
            pendingFolder = parent?.libraryKey == destination.readyFolder?.libraryKey ? nil : parent
        }
    }

    // The choice on one centred row, where a kept or transcribed recording goes below it.
    private func stagingActions(_ input: PendingInput, needsModel: Bool) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if input.recording != nil {
                    Button("Keep Audio") { discardPending(input) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 10))
                        .controlSize(.large)
                        .help("Don’t transcribe it. The .m4a stays in your library folder and isn’t offered again.")
                }
                languageMenu(for: input, disabled: needsModel)
            }
            if input.recording != nil {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .accessibilityHidden(true)
                    Text("Save to")
                    folderMenu($pendingFolder)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }

    // "30 Nov 2026 at 21:11 · 12:34 · Safari + Microphone · Whisper Large V3 Turbo", skipping what isn't known.
    private func stagingMetadata(_ input: PendingInput) -> String {
        let previewing = player.itemID == Self.previewID(input.id) && player.isReady
        return ReviewDisplay.metadataLine([
            input.recording?.startedAt.formatted(date: .abbreviated, time: .shortened),
            previewing ? TimestampFormat.string(player.duration) : nil,
            input.recording.flatMap { recordedSources[$0.folder.libraryKey] },
            engine.title,
        ])
    }

    // A recording's bookmarks, in seconds, for the waveform's ticks.
    private func bookmarkTimes(_ input: PendingInput) -> [Double] {
        guard let folder = input.recording?.folder else { return [] }
        let data = try? Data(contentsOf: folder.appendingPathComponent(BookmarksFile.fileName))
        return BookmarkState.read(data).bookmarks.map(\.seconds)
    }

    private var modelMissingNotice: some View {
        HStack(spacing: 6) {
            Text("\(engine.title) isn’t installed.")
                .foregroundStyle(.secondary)
            Button("Open Settings › Models", action: openModels)
                .buttonStyle(.link)
        }
        .font(.caption)
    }

    private func languageMenu(for input: PendingInput, disabled: Bool) -> some View {
        // Prominent like Home: this is the one thing to do here. The recent languages
        // come first, above a divider. Only languages the chosen engine supports, of those
        // enabled in Settings › Languages.
        Menu("Choose Language") {
            let menu = languages(for: engine)
            languageButtons(menu.recent, for: input)
            if !menu.recent.isEmpty { Divider() }
            languageButtons(menu.others, for: input)
            Divider()
            Button("Customize Languages…", action: customizeLanguages)
            // Beside the caution under Dutch (LTR-129).
            if engine == .appleSpeech { Button("Change Engine…", action: openModels) }
        }
        .task { appleSpeechLanguages = await TranscriptionService.supportedLanguages() }
        .menuStyle(.button)
        .primaryAction()
        .buttonBorderShape(.roundedRectangle(radius: 10))   // Home's shape
        .controlSize(.large)
        .fixedSize()
        .padding(.vertical, 2)
        .accessibilityLabel("Choose the language spoken in \(input.name)")
        .disabled(disabled)
    }

    private func languages(for engine: TranscriptionEngine) -> (recent: [TranscriptionLanguage], others: [TranscriptionLanguage]) {
        TranscriptionLanguage.menu(
            enabled: TranscriptionLanguage.enabled(from: enabledLanguages), recent: queue.recentLanguages
        ) { supports(engine, $0) }
    }

    private func supports(_ engine: TranscriptionEngine, _ language: TranscriptionLanguage) -> Bool {
        switch engine {
        // Empty until macOS has answered; a job checks its language again.
        case .appleSpeech: appleSpeechLanguages.isEmpty || appleSpeechLanguages.contains(language)
        case .whisper: WhisperTranscriptionService.supports(language)
        case .cohereNano, .cohere: CohereTranscriptionService.supports(language)
        }
    }

    private func openModels() {
        settingsPage = .models
        openSettings()
    }

    private func customizeLanguages() {
        settingsPage = .languages
        openSettings()
    }

    // Optional title and folder for a recording (LTR-105), one quiet row: a blank
    // title keeps the placeholder's name, Recent is the default folder. Return only
    // ends editing; ⌘V pastes text while the field edits (MyApp's Paste).
    private func filingRow(title: Binding<String>, placeholder: String, folder: Binding<URL?>) -> some View {
        HStack(spacing: 8) {
            TextField("Title", text: title, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .lineLimit(1)
                .help("Optional title. Leave blank to keep “\(placeholder)”.")
                .accessibilityLabel("Title")
            Theme.rule.frame(width: 1, height: 12).accessibilityHidden(true)
            folderPicker(folder)
        }
        .font(.callout)
    }

    // Recent (nil) or one of the library's folders.
    private func folderSelection(_ folder: Binding<URL?>) -> Binding<LibraryFolder.ID?> {
        Binding(
            get: { folder.wrappedValue.map(\.libraryKey).flatMap { key in library.folders.contains { $0.id == key } ? key : nil } },
            set: { id in folder.wrappedValue = library.folders.first { $0.id == id }?.url }
        )
    }

    private func folderChoices(_ selection: Binding<LibraryFolder.ID?>) -> some View {
        Picker("Folder", selection: selection) {
            Text("Recent").tag(String?.none)
            if !library.folders.isEmpty { Divider() }
            ForEach(library.folders) { Text($0.name).tag(String?.some($0.id)) }
        }
        .labelsHidden()
    }

    private func folderPicker(_ folder: Binding<URL?>) -> some View {
        folderChoices(folderSelection(folder))
            .pickerStyle(.menu)
            .fixedSize()
            .help("Folder in your library")
    }

    // The staging view's quiet variant: the folder's name and a chevron, no bezel (LTR-106).
    private func folderMenu(_ folder: Binding<URL?>) -> some View {
        let selection = folderSelection(folder)
        return Menu {
            folderChoices(selection).pickerStyle(.inline)
        } label: {
            Text(library.folders.first { $0.id == selection.wrappedValue }?.name ?? "Recent")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        // Its own width, up to 260: a longer name truncates.
        .frame(maxWidth: 260)
        .fixedSize()
        .help("Folder in your library")
        .accessibilityLabel("Save to folder")
    }

    // Applies the card's title and folder to a waiting recording before it is
    // transcribed or kept (LTR-105). Nil, with a notice, when its files couldn't move.
    private func filed(_ input: PendingInput) -> PendingInput? {
        guard input.recording != nil, case .file(let audio) = input.source else { return input }
        do {
            let moved = try destination.fileRecording(audio, title: pendingTitle, in: pendingFolder)
            return moved == audio ? input : queue.relocate(input, to: moved)
        } catch {
            notice = "“\(input.name)” couldn’t be renamed or moved (\(error.localizedDescription)). It still waits."
            return nil
        }
    }

    private func languageButtons(_ languages: [TranscriptionLanguage], for input: PendingInput) -> some View {
        ForEach(languages) { language in
            // A second text is the menu item's subtitle.
            Button { start(input, in: language) } label: {
                Text(language.title)
                if let caution = engine.caution(for: language) { Text(caution) }
            }
        }
    }

    // Record is one more input: the finished recording is saved to the output
    // folder and then queued exactly like a dropped file. The choice is made
    // inline; nothing is captured or requested before Record.
    // One row: the label, the sources together, Record apart at the trailing edge.
    private var recordBar: some View {
        VStack(spacing: 0) {
            recordRow
            // Name and file the meeting while it records (LTR-105); applied at Stop.
            if isRecording {
                Theme.rule.frame(height: 1).accessibilityHidden(true)
                filingRow(title: $recorder.title, placeholder: recorder.baseName, folder: $recorder.targetFolder)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
    }

    private var recordRow: some View {
        HStack(spacing: 12) {
            Text(isRecording ? "Recording" : "Record audio")
                .font(.headline)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            Group {
                if recorder.isIdle {
                    HStack(spacing: 8) {
                        // Its own width, up to 200: a longer name truncates.
                        appPicker
                            .frame(maxWidth: 200)
                            .fixedSize()
                        micToggle
                        Spacer(minLength: 8)
                        recordButton
                    }
                } else if recorder.isLive {
                    // Its controls are on its own page (LTR-125).
                    HStack(spacing: 8) {
                        Text("Live is recording.")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("Show Live") { sidebarSelects(.live) }
                    }
                } else {
                    recordingStatus
                }
            }
            // The picker's height, so the row keeps its size while starting, recording and saving.
            .frame(minHeight: 24)
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // The composer's own recording, not Live's.
    private var isRecording: Bool {
        if case .recording = recorder.state { !recorder.isLive } else { false }
    }

    private var showsWaveform: Bool { showsLiveWaveform && isRecording }

    private var isFinishing: Bool {
        if case .finishing = recorder.state { !recorder.isLive } else { false }
    }

    // Apps playing sound first, then call apps and browsers, the rest in a submenu (LTR-130).
    // Inline pickers in a menu, as `folderMenu`: a pop-up picker can't hold a submenu.
    private var appPicker: some View {
        let selection = Binding(get: { recorder.selectedAppID }, set: { recorder.chooseApp($0) })
        let groups = recorder.appGroups
        let name = recorder.apps.first { $0.id == recorder.selectedAppID }?.name
        return Menu {
            Picker("App audio", selection: selection) {
                Text("No app audio").tag(String?.none)
                appSection("Playing Now", groups.playing)
                appSection("Calls and Browsers", groups.calls)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if !groups.other.isEmpty {
                Divider()
                Menu("Other Apps") {
                    Picker("Other apps", selection: selection) {
                        ForEach(groups.other) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
        } label: {
            Text(name ?? "No app audio")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.button)
        .accessibilityLabel("App audio")
        .accessibilityValue(name ?? "No app audio")
        // The full name of a selected app, which the menu may truncate.
        .help(name ?? "")
    }

    @ViewBuilder
    private func appSection(_ title: String, _ apps: [RunningApp]) -> some View {
        if !apps.isEmpty {
            Section(title) {
                ForEach(apps) { Text($0.name).tag(String?.some($0.id)) }
            }
        }
    }

    private var micToggle: some View {
        Toggle("Mic", isOn: $recorder.includesMicrophone)
            .toggleStyle(.checkbox)
            .fixedSize()
            .accessibilityLabel("Include microphone")
    }

    // No ready folder while running work uses it: choose() refuses its panel,
    // so Record or Transcribe would silently do nothing. The footer says why.
    private var folderBlocked: Bool { !destination.isReady && !destination.canChangeFolder }
    private static let folderBlockedNotice = "The output folder is unavailable. Choose another one when the running work finishes."

    private var recordButton: some View {
        Button("Record", action: startRecording)
            .primaryAction()
            .disabled(!recorder.canRecord || folderBlocked || destination.isRecording)
            .help(destination.isRecording ? "Another window is recording." : "")
    }

    // Starts from the visible selection; the app list is kept current by the
    // launch and termination notifications.
    private func startRecording() {
        Task {
            await recorder.record(to: destination) { addRecording($0, startedAt: $1) }
            // record() refreshes the folder first. If it vanished while a
            // transcription or recording runs, choose() refuses its panel and nothing starts.
            if recorder.isIdle && recorder.error == nil && folderBlocked {
                notice = Self.folderBlockedNotice
            }
        }
    }

    // The composer's record toolbar while recording; the sidebar shows a compact form
    // only while another view is shown (LTR-95).
    @ViewBuilder
    private var recordingStatus: some View {
        switch recorder.state {
        case .idle:
            EmptyView()
        case .starting:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Starting…")
                    .foregroundStyle(.secondary)
            }
        case .recording(let since):
            HStack(spacing: 6) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                // The header says Recording. The source gives way first; the
                // time and Stop always fit the sidebar.
                Text(recorder.recordingLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(since, style: .timer)
                    .font(.body.monospacedDigit())
                    .fixedSize()
                    .padding(.leading, 6)
                Spacer(minLength: 12)
                StopButton(recorder: recorder)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recording")
        case .finishing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Saving recording…")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // The sidebar's compact status while another view is shown (LTR-95): the dot and
    // time lead back to New Transcription or Live, Stop is that page's Stop.
    @ViewBuilder
    private var sidebarRecordingStatus: some View {
        if case .recording(let since) = recorder.state {
            HStack(spacing: 6) {
                Button { sidebarSelects(recordingPage) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.red)
                        Text(since, style: .timer)
                            .monospacedDigit()
                            .fixedSize()
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(recorder.isLive ? "Show Live" : "Show New Transcription")
                .accessibilityLabel(recorder.isLive ? "Show Live" : "Show New Transcription")
                StopButton(recorder: recorder)
                    .controlSize(.small)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recording")
        } else {
            recordingStatus
        }
    }

    @ViewBuilder
    private var recorderMessages: some View {
        // First and always there (blank until a bookmark), so it never moves the surface.
        Text(recorder.lastBookmark?.label ?? " ")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(recorder.lastBookmark == nil)

        if let warning = recorder.silenceWarning {
            Text(warning)
                .font(.caption)
                .foregroundStyle(.orange)
        }

        if let interruption = recorder.interruption {
            Text(interruption)
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }

        if let error = recorder.error {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }

        if recorder.unsavedRecording != nil {
            Button("Choose Folder and Save Recording…") {
                recorder.chooseFolderAndSave()
            }
            .controlSize(.small)
            .disabled(!destination.canChangeFolder)
        }
    }

    // The recording was saved as an entry folder holding its audio; once its language
    // is chosen, the transcript is written into that same folder. Until then (and if
    // the app quits first) the audio stays there, an entry the library skips.
    private func addRecording(_ url: URL, startedAt: Date) {
        recordedTitle = (url.deletingLastPathComponent().libraryKey, recorder.title)
        recordedSources[url.deletingLastPathComponent().libraryKey] = recorder.recordingLabel
        _ = addInput([url], recording: (url.deletingLastPathComponent(), startedAt))
    }

    // Same path as a drop; the panel offers only the extensions a drop accepts.
    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return }
        _ = addInput(panel.urls)
    }

    // Status, not controls: the destination reads quietly at the sidebar's foot, and
    // preferences live in Settings. Compact enough for the 190 pt sidebar (LTR-100).
    private var footer: some View {
        HStack(spacing: 8) {
            destinationStatus

            Spacer(minLength: 0)

            // Opens the same window as Settings… in the app menu and ⌘,. Never
            // disabled: the controls inside lock themselves while work runs.
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.sidebar)
        .overlay(alignment: .top) {
            Theme.rule.frame(height: 1).accessibilityHidden(true)
        }
    }

    private var folderLockReason: String {
        destination.isRecording ? "The output folder can’t change while recording."
                                : "The output folder can’t change while the queue is running."
    }

    private var destinationStatus: some View {
        HStack(spacing: 6) {
            switch destination.status {
            case .none:
                Button("Choose an output folder…") {
                    destination.choose()
                }
                .buttonStyle(.link)
                .lineLimit(1)
                .disabled(!destination.canChangeFolder)
            case .ready(let url):
                let path = url.path(percentEncoded: false)
                Button {
                    destination.choose()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                        Text(url.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Output folder")
                .disabled(!destination.canChangeFolder)
                .help(destination.canChangeFolder ? "\(path)\nClick to choose another folder." : "\(path)\n\(folderLockReason)")
                .accessibilityValue(path)
                .accessibilityHint(destination.canChangeFolder ? "Chooses another output folder." : folderLockReason)
                .contextMenu {
                    // Reveal never changes the destination, so it stays available while locked.
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            case .unavailable(let message):
                Text(message)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(message)
                Button("Choose…") {
                    destination.choose()
                }
                .buttonStyle(.link)
                .disabled(!destination.canChangeFolder)
            }
        }
    }

    // The one way inputs reach the queue (drop, ⌘V, the file panel, a saved
    // recording). Supported local files wait, in order, for their
    // language on New Transcription; nothing starts here. Anything unsupported is
    // reported with the reason and not added.
    @discardableResult
    private func addInput(_ urls: [URL], recording: (folder: URL, startedAt: Date)? = nil) -> Bool {
        notice = nil
        var sources: [JobSource] = []
        for url in urls {
            // Web links are not taken (doc-3 Addendum 14): local media only.
            guard url.isFileURL else {
                notice = "Links aren’t supported. Drop an MP4, MOV, M4A, MP3 or WAV file."
                continue
            }
            guard supportedExtensions.contains(url.pathExtension.lowercased()) else {
                notice = "Not supported. Drop an MP4, MOV, M4A, MP3 or WAV file."
                continue
            }
            sources.append(.file(url))
        }
        // The notice and the language choice live on the input surface.
        showNewTranscription()
        guard !sources.isEmpty else { return false }

        // No usable output folder yet: ask once; cancelling adds nothing.
        guard destination.isReady || destination.choose() else {
            notice = folderBlocked ? Self.folderBlockedNotice : "Choose an output folder to start transcribing."
            return false
        }

        // The first new input opens in the staging view (LTR-106).
        let waiting = Set(queue.pending.map(\.id))
        for source in sources { queue.stage(source, recording: recording) }
        if let first = queue.pending.first(where: { !waiting.contains($0.id) }) { selection = .pending(first.id) }
        return true
    }

    // The language was chosen for this input: it becomes a job and starts, or waits
    // for the jobs before it. This window opens the transcript when the request settles.
    private func start(_ input: PendingInput, in language: TranscriptionLanguage) {
        stopPreview(of: input)
        guard let input = filed(input), let job = queue.start(input, language: language, requester: windowID) else { return }
        // Armed only for a job that exists; the runner cannot save before this returns.
        autoOpen.languageChosen()
        // The job opens in its Transcribing view (LTR-106).
        selection = .job(job.id)
        if case .file(let url) = job.source {
            Task { job.mediaInfo = await loadMediaInfo(for: url) }
        }
    }

    private func pasteFromClipboard() {
        let pasteboard = NSPasteboard.general
        var urls = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
        if urls.isEmpty, let text = pasteboard.string(forType: .string) {
            urls = text.split(whereSeparator: \.isWhitespace)
                .compactMap { URL(string: String($0)) }
                .filter { ["http", "https"].contains($0.scheme?.lowercased()) }
        }
        guard !urls.isEmpty else {
            notice = "Nothing to paste. Copy a media file first."
            showNewTranscription()
            return
        }
        addInput(urls)
    }

    private func loadMediaInfo(for url: URL) async -> MediaInfo {
        let asset = AVURLAsset(url: url)

        let duration: CMTime

        do {
            duration = try await asset.load(.duration)
        } catch {
            duration = .zero
        }

        let seconds = max(0, CMTimeGetSeconds(duration))

        let resourceValues = try? url.resourceValues(
            forKeys: [.fileSizeKey]
        )

        let bytes = resourceValues?.fileSize ?? 0

        return MediaInfo(
            type: url.pathExtension.uppercased(),
            duration: formatDuration(seconds),
            fileSize: ByteCountFormatter.string(
                fromByteCount: Int64(bytes),
                countStyle: .file
            )
        )
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite else {
            return "Unknown duration"
        }

        let totalSeconds = Int(seconds.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(
                format: "%d:%02d:%02d",
                hours,
                minutes,
                seconds
            )
        }

        return String(
            format: "%d:%02d",
            minutes,
            seconds
        )
    }

    // Read-only: puts the job's Markdown on the pasteboard, without its YAML
    // frontmatter (LTR-37). The result tells the row whether it may show "Copied".
    private static let copyFailedNotice = "Could not copy the transcript to the clipboard."

    private func copyMarkdown(for job: TranscriptionJob) -> Bool {
        guard case .complete(let transcript, _) = job.state else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(TranscriptMarkdown.withoutFrontmatter(job.markdown(for: transcript)), forType: .string) else {
            notice = Self.copyFailedNotice
            return false
        }
        // A success clears only this action's own earlier error, never another notice.
        if notice == Self.copyFailedNotice { notice = nil }
        return true
    }

    private func saveTranscript(_ transcript: Transcript, for job: TranscriptionJob) {
        let panel = NSSavePanel()
        guard let markdownType = UTType(filenameExtension: "md") else {
            notice = "Markdown files are not supported on this Mac."
            return
        }

        panel.allowedContentTypes = [markdownType]
        panel.nameFieldStringValue = "\(transcript.sourceURL.deletingPathExtension().lastPathComponent).md"

        guard panel.runModal() == .OK, let destination = panel.url else {
            return
        }

        do {
            try job.markdown(for: transcript).write(
                to: destination,
                atomically: true,
                encoding: .utf8
            )
            job.savedTranscriptURL = destination
            queue.dismiss(job)   // saved by hand: the slot is free again
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            notice = nil
        } catch {
            job.savedTranscriptURL = nil
            notice = error.localizedDescription
        }
    }
}

// The one way to stop, named and in the recording red, so it is never taken for
// a neutral button. Bookmark stands apart from it, on the waveform (doc-2, section 6).
struct StopButton: View {
    let recorder: Recorder

    var body: some View {
        Button {
            Task { await recorder.stop() }
        } label: {
            Label {
                // The ordinary ink (`.primary` would follow the tint): red text is too light on cream.
                Text("Stop").foregroundStyle(Color.primary)
            } icon: {
                // Red of its own: the tint is gone while another app is in front, as in most meetings.
                Image(systemName: "stop.fill").foregroundStyle(Color.red)
            }
            .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .fixedSize()
        .help("Stop Recording")
        .accessibilityLabel("Stop Recording")
    }
}

// One Mark control (LTR-36), at the bottom leading corner of the waveform area,
// opposite its legend; ⌘B is the Add Bookmark menu command.
struct BookmarkButton: View {
    let recorder: Recorder

    var body: some View {
        Button {
            recorder.addBookmark()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: recorder.lastBookmark == nil ? "bookmark" : "bookmark.fill")
                Text("Bookmark")
                if let count = recorder.bookmarks?.bookmarks.count, count > 0 {
                    Text("\(count)").monospacedDigit()
                }
            }
            .font(.caption)
        }
        .buttonStyle(QuietButtonStyle())
        .disabled(!recorder.canMark)
        .help("Add Bookmark (⌘B)")
        .accessibilityLabel("Add Bookmark")
        .accessibilityValue(recorder.lastBookmark?.label ?? "")
    }
}

// The drop area while recording (LTR-98): each source as a thin flowing line that
// rolls from right to left, settles on the baseline at both edges and fades toward
// the left. Microphone and app audio are metered apart; with both, the microphone is
// wine and app audio taupe, with a small legend. It exists only while shown, so its
// sampling task stops with it: idle, toggle off, or a transcript open instead.
private struct LiveWaveform: View {
    let recorder: Recorder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var microphone = LevelHistory(capacity: 48)
    @State private var app = LevelHistory(capacity: 48)
    @State private var phase = 0.0

    private struct Line {
        let values: [Float]
        let color: Color
        let width: CGFloat
        let cycles: Double
        let phase: Double
        let echoes: [(amplitude: Double, phase: Double)]
    }

    var body: some View {
        let appName = recorder.recordingAppName
        let withMicrophone = recorder.recordingIncludesMicrophone
        let both = appName != nil && withMicrophone
        // One source: one wine line with two echoes. Both: a wine and a taupe line,
        // one echo each, at different cadences so they weave instead of stacking.
        let echoes: [(amplitude: Double, phase: Double)] = both ? [(0.6, 0.9)] : [(0.62, 0.8), (0.38, -1.1)]
        var lines: [Line] = []
        if appName != nil {
            lines.append(Line(values: app.values, color: both ? Theme.secondaryWave : Theme.emphasis, width: both ? 1.5 : 1.75,
                              cycles: both ? 2.3 : 3.1, phase: both ? phase * 0.7 + 1.6 : phase, echoes: echoes))
        }
        if withMicrophone {
            lines.append(Line(values: microphone.values, color: Theme.emphasis, width: 1.75, cycles: 3.1, phase: phase, echoes: echoes))
        }

        return Canvas { context, size in
            for line in lines {
                for echo in line.echoes {
                    Self.stroke(line, amplitude: echo.amplitude, phase: line.phase + echo.phase, width: 0.75, opacity: 0.2, in: &context, size: size)
                }
                Self.stroke(line, amplitude: 1, phase: line.phase, width: line.width, opacity: 1, in: &context, size: size)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .overlay(alignment: .bottomTrailing) {
            if both, let appName {
                HStack(spacing: 10) {
                    legendItem("Mic", color: Theme.emphasis)
                    legendItem(appName, color: Theme.secondaryWave)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.trailing, 14)
                .padding(.bottom, 6)
            }
        }
        // ~18 Hz with a slow drift; with Reduce Motion a 4 Hz step and no drift.
        .task(id: reduceMotion) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 250 : 55))
                let levels = recorder.takeLevels()
                microphone.push(levels.microphone)
                app.push(levels.app)
                if !reduceMotion { phase += 0.12 }
            }
        }
        .accessibilityHidden(true)
    }

    private func legendItem(_ name: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 10, height: 2)
            Text(name).lineLimit(1).truncationMode(.tail)
        }
    }

    // A smooth curve through the sampled wave: quadratic segments between midpoints.
    private static func stroke(_ line: Line, amplitude: Double, phase: Double, width: CGFloat, opacity: Double,
                               in context: inout GraphicsContext, size: CGSize) {
        let middle = size.height / 2
        let steps = 96
        let points = (0...steps).map { step -> CGPoint in
            let t = Double(step) / Double(steps)
            let angle = 2 * .pi * line.cycles * t + phase
            // A second, slower harmonic keeps the carrier from reading as a plain sine.
            let carrier = (sin(angle) + 0.35 * sin(0.53 * angle + 0.7)) / 1.35
            let swing = LiveLevel.envelope(line.values, at: t) * amplitude * 0.92 * middle
            return CGPoint(x: t * size.width, y: middle - swing * carrier)
        }
        var path = Path()
        path.move(to: points[0])
        for index in 1..<points.count - 1 {
            let next = points[index + 1]
            path.addQuadCurve(to: CGPoint(x: (points[index].x + next.x) / 2, y: (points[index].y + next.y) / 2), control: points[index])
        }
        path.addLine(to: points[steps])
        let gradient = Gradient(colors: [line.color.opacity(0.12 * opacity), line.color.opacity(opacity)])
        context.stroke(path, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: size.width * 0.6, y: 0)),
                       style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}

// What the app's other parts tell every window about the library. Apart from
// ContentView's body, which is at the limit of what the compiler can type-check.
private struct LibraryNotifications: ViewModifier {
    let didChange: (Notification) -> Void
    let renamed: (Notification) -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange), perform: didChange)
            .onReceive(NotificationCenter.default.publisher(for: .transcriptRenamed), perform: renamed)
    }
}

// The alerts of the library actions: a name to type, a Trash confirmation, a failure.
private struct LibraryPromptModifier: ViewModifier {
    @Binding var prompt: LibraryPrompt?
    @Binding var text: String
    let commit: (LibraryPrompt) -> Void

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
                      presenting: prompt) { current in
            switch current {
            case .rename, .renameFolder:
                TextField("Name", text: $text)
                Button("Rename") { commit(current) }
                Button("Cancel", role: .cancel) {}
            case .trash, .trashFolder, .trashRecording:
                Button("Move to Trash", role: .destructive) { commit(current) }
                Button("Cancel", role: .cancel) {}
            case .folderNeedsReview:
                Button("Show in Finder") { commit(current) }
                Button("Cancel", role: .cancel) {}
            case .discardUnsaved:
                Button("Discard Transcript", role: .destructive) { commit(current) }
                Button("Cancel", role: .cancel) {}
            case .failure:
                Button("OK", role: .cancel) {}
            }
        } message: { current in
            Text(message(for: current))
        }
    }

    private var title: String {
        switch prompt {
        case .rename: "Rename Transcript"
        case .renameFolder: "Rename Folder"
        case .trash(let item): "Move “\(item.title)” to the Trash?"
        case .trashFolder(let folder, _): "Move the folder “\(folder.name)” to the Trash?"
        case .folderNeedsReview(let folder, _): "“\(folder.name)” Has Other Files"
        case .discardUnsaved: "Discard the unsaved transcript?"
        case .trashRecording(let input): "Move “\(input.name)” to the Trash?"
        case .failure(let title, _): title
        case nil: ""
        }
    }

    private func message(for prompt: LibraryPrompt) -> String {
        switch prompt {
        case .rename: return "Renames the folder and its Markdown file. The transcript itself is not changed."
        case .renameFolder: return "The transcripts inside keep their names and contents."
        case .trash:
            return "The transcript and its timing data and audio go with it. You can restore it from the Trash."
        case .trashFolder(_, let entries):
            let count = entries == 1 ? "its 1 transcript" : "its \(entries) transcripts"
            return "The folder and \(count), with their timing data and audio, go with it. You can restore it from the Trash."
        case .folderNeedsReview(_, let names):
            let shown = names.prefix(4).map { "“\($0)”" }.joined(separator: ", ")
            let more = names.count > 4 ? " and \(names.count - 4) more" : ""
            return "It contains items Wavesweb Transcribe didn’t create: \(shown)\(more). Nothing was moved. Look through the folder in Finder first."
        case .discardUnsaved(let job):
            return "“\(job.displayName)” was transcribed but not saved. Use Save Transcript… to keep it; dismissing it loses the transcript."
        case .trashRecording:
            return "The recording’s folder and its audio go to the Trash without being transcribed. You can restore it from the Trash."
        case .failure(_, let reason): return reason
        }
    }
}
