import AppKit
import SwiftUI

// What the sidebar has selected. New Transcription and an In progress job both
// show the queue; a transcript shows the Review view. A pinned transcript is
// listed twice (Pinned and its folder): the two rows are one transcript, and
// `.pinned` only says which row carries the highlight. A folder row can be
// selected too (LTR-93), but only in the sidebar: the detail pane keeps showing
// what it showed (ContentView keeps that apart from the folder highlight).
// A waiting input (LTR-106) opens in the staging view and a job in its Transcribing
// view; New Transcription is the composer.
enum SidebarSelection: Hashable {
    case newTranscription
    case pending(PendingInput.ID)
    case job(UUID)
    case transcript(LibraryTranscript.ID)
    case pinned(LibraryTranscript.ID)
    case folder(LibraryFolder.ID)

    var transcriptID: LibraryTranscript.ID? {
        switch self {
        case .transcript(let id), .pinned(let id): id
        case .newTranscription, .pending, .job, .folder: nil
        }
    }

    // The same kind of row for another transcript (after a rename or move).
    func replacingTranscript(with id: LibraryTranscript.ID) -> SidebarSelection {
        if case .pinned = self { .pinned(id) } else { .transcript(id) }
    }
}

// What a menu, a key or the Transcript menu asks the library to do. The window
// carries it out (it owns the prompts, the selection and the player).
enum LibraryRequest {
    case rename(LibraryTranscript)
    case togglePin(LibraryTranscript)
    case toggleArchive(LibraryTranscript)
    // `nil` moves the entry out of its folder, to the top level.
    case move(LibraryTranscript, to: LibraryFolder?)
    case newFolder(moving: LibraryTranscript?)
    case trash(LibraryTranscript)
    case renameFolder(LibraryFolder)
    case editFolderIcon(LibraryFolder)
    case trashFolder(LibraryFolder)
    // A waiting input leaves the queue untranscribed (Keep Audio / Remove from Queue),
    // or a waiting recording goes to the Trash (LTR-106).
    case discardPending(PendingInput)
    case trashRecording(PendingInput)
}

// What the Transcript menu can act on: the open transcript, if any. Equal when the
// menu would show the same, from the same window; `request` is left out, like
// WindowAction's closure (LTR-68).
struct LibraryCommands: Equatable {
    var window: UUID
    var selected: LibraryTranscript?
    var canCreateFolder: Bool
    var request: (LibraryRequest) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.window == b.window && a.selected == b.selected && a.canCreateFolder == b.canCreateFolder
    }
}

// One sidebar for the live queue and the saved transcripts (doc-3). A scroll view,
// not a List (LTR-103): no table row, so no system-blue right-click ring and no
// row insets of its own. Every selectable row is one calm pill (SidebarPill) as wide
// as the section headers, flush with their text and with the Folders + button.
// Clicks, ↑/↓ and Delete are handled here, as the List did them.
// Library: Pinned, Folders (real folders), Recent (not in a folder), Archive.
struct WorkspaceSidebar: View {
    let queue: BatchQueue
    let jobs: [TranscriptionJob]
    let processing: ProcessingActions
    // While this window records: a quiet dot on Transcribe, and, while another view is
    // shown, a compact status with Stop (LTR-95; the full controls are in the composer).
    let isRecording: Bool
    let recordingBanner: AnyView?
    let library: LibraryStore
    let destination: OutputDestination.Status
    @Binding var selection: SidebarSelection?
    let onRefresh: () -> Void
    let onRequest: (LibraryRequest) -> Void

    // Folders the user closed or opened, by path, kept across launches (LTR-93). Any
    // other folder is open when it holds transcripts and closed when it is empty.
    @State private var collapsedFolders = Set(UserDefaults.standard.stringArray(forKey: Self.collapsedFoldersKey) ?? [])
    @State private var expandedFolders = Set(UserDefaults.standard.stringArray(forKey: Self.expandedFoldersKey) ?? [])
    static let collapsedFoldersKey = "sidebarCollapsedFolders"
    static let expandedFoldersKey = "sidebarExpandedFolders"
    // Folder icons (LTR-94), stored in the app's preferences; any window's change shows here.
    @AppStorage(FolderIconStore.defaultsKey) private var iconData = Data()
    @State private var archiveExpanded = false
    @State private var queueExpanded = true
    // The folder a drag is currently over, for the quiet highlight.
    @State private var dropTarget: String?
    // Keys (↑/↓, Delete) go to the sidebar once a row is clicked.
    @FocusState private var isFocused: Bool

    var body: some View {
        let sections = library.sections
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    // The New Transcription workspace, as a row: selected while that
                    // workspace is shown, and choosing it goes through the same rule.
                    TranscribeRow(isActive: selection == .newTranscription, isRecording: isRecording) {
                        select(.newTranscription)
                    }
                    .id(SidebarSelection.newTranscription)

                    // Inputs waiting for their language, then the jobs (LTR-106).
                    if !jobs.isEmpty || !queue.pending.isEmpty {
                        ProcessingSection(queue: queue, jobs: jobs, actions: processing, isExpanded: $queueExpanded,
                                          selection: selection, select: select) {
                            ForEach(queue.pending) { pendingRow($0) }
                        }
                    }

                    if let recordingBanner {
                        Text("Recording").sidebarHeader()
                        recordingBanner.padding(SidebarPill.contentInsets)
                    }

                    if !sections.pinned.isEmpty {
                        Text("Pinned").sidebarHeader()
                        ForEach(sections.pinned) { row($0, showsFolder: true, tag: .pinned($0.id)) }
                    }

                    if !sections.recent.isEmpty || library.items.isEmpty && sections.folders.isEmpty {
                        // A header's menu covers only the header, so the rows carry it too.
                        Text("Recent").sidebarHeader().contextMenu { refreshMenu }
                        if library.items.isEmpty {
                            Text(emptyMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                                .padding(SidebarPill.contentInsets)
                                .contextMenu { refreshMenu }
                        } else {
                            ForEach(sections.recent) { row($0, showsFolder: false, tag: .transcript($0.id)) }
                        }
                    }

                    // Also without folders, so New Folder stays one click away.
                    if !sections.folders.isEmpty || canAddFolder {
                        foldersHeader
                        ForEach(sections.folders, id: \.folder.id) { folderRows($0) }
                    }

                    if !sections.archived.isEmpty {
                        SidebarDisclosureHeader(isExpanded: $archiveExpanded) { Text("Archive") }
                        if archiveExpanded {
                            ForEach(sections.archived) { row($0, showsFolder: true, tag: .transcript($0.id)) }
                        }
                    }
                }
                // Never wider than the sidebar: a wide row truncates instead of shifting the list.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                // Headers and pills share these edges (LTR-103).
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { step(-1, proxy) }
            .onKeyPress(.downArrow) { step(1, proxy) }
            // The Delete key asks to move the selected transcript to the Trash.
            .onDeleteCommand {
                if let id = selection?.transcriptID,
                   let item = library.items.first(where: { $0.id == id }), item.isManaged {
                    onRequest(.trash(item))
                }
            }
        }
        // One warm ground for both appearances (see Theme.sidebar).
        .background(Theme.sidebar)
        .accessibilityLabel("Transcription sidebar")
        // isTargeted is not always told when a drag ends away from its target (a drop beside
        // the row, a cancel), so the highlight also ends once no mouse button is down.
        .task(id: dropTarget) {
            while dropTarget != nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                if NSEvent.pressedMouseButtons == 0 { dropTarget = nil }
            }
        }
        .onChange(of: collapsedFolders) { _, folders in
            UserDefaults.standard.set(folders.sorted(), forKey: Self.collapsedFoldersKey)
        }
        .onChange(of: expandedFolders) { _, folders in
            UserDefaults.standard.set(folders.sorted(), forKey: Self.expandedFoldersKey)
        }
    }

    // The section's action at the trailing edge, quiet like the header (LTR-96).
    private var foldersHeader: some View {
        HStack(spacing: 8) {
            Text("Folders")
            Spacer(minLength: 0)
            Button { onRequest(.newFolder(moving: nil)) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    // A 24 pt target around the small symbol, without making the header taller.
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                    .padding(.vertical, -5)
            }
            .buttonStyle(.borderless)
            .help("New Folder")
            .accessibilityLabel("New Folder")
        }
        .sidebarHeader()
        // Also offered as the heading's action (and as File › New Folder…, ⇧⌘N).
        .accessibilityAction(named: "New Folder") { onRequest(.newFolder(moving: nil)) }
    }

    private func select(_ tag: SidebarSelection) {
        selection = tag
        isFocused = true
    }

    // ↑/↓ move through the visible rows in order, as the List did.
    private func step(_ offset: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let order = visibleRows
        let index = selection.flatMap { order.firstIndex(of: $0) }
        let next = order[index.map { min(max($0 + offset, 0), order.count - 1) } ?? 0]
        select(next)
        proxy.scrollTo(next)
        return .handled
    }

    // The selectable rows, top to bottom (never empty: Transcribe is always there).
    private var visibleRows: [SidebarSelection] {
        let sections = library.sections
        var rows: [SidebarSelection] = [.newTranscription]
        if queueExpanded { rows += queue.pending.map { .pending($0.id) } + jobs.map { .job($0.id) } }
        rows += sections.pinned.map { .pinned($0.id) }
        rows += sections.recent.map { .transcript($0.id) }
        for group in sections.folders {
            rows.append(.folder(group.folder.id))
            if isOpen(group) { rows += group.entries.map { .transcript($0.id) } }
        }
        if archiveExpanded { rows += sections.archived.map { .transcript($0.id) } }
        return rows
    }

    private var canAddFolder: Bool {
        if case .ready = destination { true } else { false }
    }

    @ViewBuilder
    private func row(_ item: LibraryTranscript, showsFolder: Bool, tag: SidebarSelection, isIndented: Bool = false) -> some View {
        let base = SidebarTranscriptRow(item: item, showsFolder: showsFolder)
            // Inside a folder: indented within the row, so the pill keeps the full width.
            .padding(.leading, isIndented ? Self.folderIndent : 0)
            .modifier(SidebarPill(isActive: selection == tag) { select(tag) })
            .contextMenu { entryMenu(item) }
            .id(tag)
        // The entry's id (its path) is the payload. Legacy v0.6 layouts are never
        // changed by the app, so they are not draggable.
        // A small title-only preview: the default one is the whole row, which covers
        // the folders it is being dragged over.
        if item.isManaged {
            base.draggable(item.id) {
                Text(item.title)
                    .font(.callout)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            }
        } else { base }
    }

    // An input waiting for its language (LTR-106): a click opens it in the staging view.
    private func pendingRow(_ input: PendingInput) -> some View {
        let tag = SidebarSelection.pending(input.id)
        return PendingQueueRow(input: input)
            .modifier(SidebarPill(isActive: selection == tag) { select(tag) })
        .contextMenu {
            if input.recording != nil {
                Button("Keep Audio") { onRequest(.discardPending(input)) }
                Divider()
                Button("Move to Trash…", role: .destructive) { onRequest(.trashRecording(input)) }
            } else {
                Button("Remove from Queue") { onRequest(.discardPending(input)) }
            }
        }
        .id(tag)
    }

    // Transcripts inside a folder start below the folder's name.
    private static let folderIndent: CGFloat = 18

    // The whole row is one target (LTR-93): the chevron selects the folder and opens or
    // closes it at once; a click elsewhere selects an unselected folder and leaves it
    // as it is, and opens or closes the selected one (so a double-click on an
    // unselected folder toggles it too).
    @ViewBuilder
    private func folderRows(_ group: LibrarySections.Group) -> some View {
        let id = group.folder.id
        let isOpen = isOpen(group)
        HStack(spacing: 4) {
            Button {
                setOpen(id, !isOpen)
                select(.folder(id))
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 14, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            folderLabel(group.folder, icon: library.folder.flatMap {
                FolderIconStore(data: iconData).icon(for: group.folder.url, in: $0)
            })
        }
        .modifier(SidebarPill(isActive: selection == .folder(id)) {
            if selection == .folder(id) { setOpen(id, !isOpen) }
            select(.folder(id))
        })
        .contextMenu { folderMenu(group.folder) }
        .id(SidebarSelection.folder(id))
        .accessibilityElement(children: .combine)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityAction(named: isOpen ? "Collapse" : "Expand") { setOpen(id, !isOpen) }

        if isOpen {
            if group.entries.isEmpty {
                Text("No transcripts")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, SidebarPill.contentInsets.leading + Self.folderIndent)
                    .padding(.vertical, 3)
            }
            ForEach(group.entries) { row($0, showsFolder: false, tag: .transcript($0.id), isIndented: true) }
        }
    }

    private func isOpen(_ group: LibrarySections.Group) -> Bool {
        let id = group.folder.id
        return expandedFolders.contains(id) || !collapsedFolders.contains(id) && !group.entries.isEmpty
    }

    private func setOpen(_ id: LibraryFolder.ID, _ open: Bool) {
        if open {
            collapsedFolders.remove(id)
            expandedFolders.insert(id)
        } else {
            expandedFolders.remove(id)
            collapsedFolders.insert(id)
        }
    }

    private func folderLabel(_ folder: LibraryFolder, icon: FolderIcon?) -> some View {
        Label { Text(folder.name) } icon: { FolderBadge(icon: icon) }
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            // The whole row, not just the icon and the name, is the drop target.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(Color.accentColor.opacity(dropTarget == folder.id ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 6))
            // Organization folders are the only drop targets. The drop is the same
            // request as Move to, so its guards, collision rule and errors apply.
            .dropDestination(for: String.self) { ids, _ in
                // A drop ends the targeting whatever the outcome (isTargeted may not report
                // the end when the move raises a prompt right away).
                dropTarget = nil
                guard ids.count == 1,
                      let item = library.items.first(where: { $0.id == ids[0] }), item.isManaged else { return false }
                // Already there: nothing to change on disk.
                if item.group?.standardizedFileURL == folder.url.standardizedFileURL { return false }
                onRequest(.move(item, to: folder))
                return true
            } isTargeted: { targeted in
                if targeted { dropTarget = folder.id } else if dropTarget == folder.id { dropTarget = nil }
            }
    }

    @ViewBuilder
    private func folderMenu(_ folder: LibraryFolder) -> some View {
        Button("Rename Folder…") { onRequest(.renameFolder(folder)) }
        Button("Edit Icon…") { onRequest(.editFolderIcon(folder)) }
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([folder.url])
        }
        Divider()
        Button("Move to Trash…", role: .destructive) { onRequest(.trashFolder(folder)) }
    }

    @ViewBuilder
    private func entryMenu(_ item: LibraryTranscript) -> some View {
        if item.isManaged {
            Button("Rename…") { onRequest(.rename(item)) }
            Button(item.isPinned ? "Unpin" : "Pin") { onRequest(.togglePin(item)) }
            Button(item.isArchived ? "Unarchive" : "Archive") { onRequest(.toggleArchive(item)) }
            Menu("Move to") {
                if item.group != nil {
                    Button("No Folder") { onRequest(.move(item, to: nil)) }
                }
                ForEach(library.folders.filter { $0.url.standardizedFileURL != item.group?.standardizedFileURL }) { folder in
                    Button(folder.name) { onRequest(.move(item, to: folder)) }
                }
                Divider()
                Button("New Folder…") { onRequest(.newFolder(moving: item)) }
            }
            Divider()
        }
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([item.markdownURL])
        }
        if item.isManaged {
            Button("Move to Trash…", role: .destructive) { onRequest(.trash(item)) }
        }
        Divider()
        refreshMenu
    }

    // The same refresh as View › Refresh Transcripts (⌘R).
    private var refreshMenu: some View {
        Button("Refresh Transcripts", action: onRefresh)
    }

    // Quiet and specific: it says why the list is empty, and what fills it.
    private var emptyMessage: String {
        switch destination {
        case .none:
            "Choose an output folder to see saved transcripts here."
        case .unavailable:
            "The output folder is unavailable, so its transcripts can’t be listed."
        case .ready:
            if let error = library.loadError {
                "Couldn’t read the output folder: \(error)"
            } else if library.isLoading {
                "Looking for transcripts…"
            } else {
                "Transcripts saved in this folder appear here."
            }
        }
    }
}

// The calm selection of Transcribe (LTR-96), on every selectable row (LTR-100): a
// faint accent pill while selected, an optional hover fill otherwise. Every row has
// the same geometry: the pill spans the sidebar's content width, flush with the
// section headers and the Folders + button (LTR-103). The whole pill takes the click
// and the right-click; a right-click draws nothing of its own.
struct SidebarPill: ViewModifier {
    let isActive: Bool
    var isHovered = false
    let select: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    // Content inset inside the pill; also used to line up non-pill rows with pill text.
    static let contentInsets = EdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 6)

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.contentInsets)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fill)
                    .overlay {
                        if isActive && contrast == .increased {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 1)
                        }
                    }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }

    private var fill: Color {
        if isActive { return Color.accentColor.opacity(contrast == .increased ? 0.24 : 0.15) }
        return isHovered ? Color.primary.opacity(0.06) : .clear
    }
}

// A section header: quiet, sentence case, flush with the pills' outer edge (LTR-103).
extension View {
    func sidebarHeader() -> some View {
        font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

// A header that opens and closes its section (Processing, Archive), with the chevron
// where the Folders header has its + button.
struct SidebarDisclosureHeader<Title: View>: View {
    @Binding var isExpanded: Bool
    @ViewBuilder let title: Title

    var body: some View {
        Button { isExpanded.toggle() } label: {
            HStack(spacing: 8) {
                title
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 24)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sidebarHeader()
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

// Transcribe as a calm navigation item (LTR-96), with a hover fill when not shown.
private struct TranscribeRow: View {
    let isActive: Bool
    let isRecording: Bool
    let select: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Label {
                Text("Transcribe")
                    .fontWeight(isActive ? .semibold : .regular)
            } icon: {
                Image(systemName: "waveform")
                    .foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 0)
            if isRecording {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
        }
        .font(.callout)
        .modifier(SidebarPill(isActive: isActive, isHovered: isHovered, select: select))
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isRecording ? "Recording" : "")
    }
}

private struct SidebarTranscriptRow: View {
    let item: LibraryTranscript
    // Pinned and archived entries are listed away from their folder, so they say where it is.
    let showsFolder: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.isNew { NewBadge() }
            }
            Text(detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .help(item.createdAt.map { "Created \($0.formatted(date: .long, time: .shortened))" }
            ?? "Saved \(item.savedAt.formatted(date: .long, time: .shortened))")
        .accessibilityElement(children: .combine)
    }

    // Folder (when away from it), the creation date (else the save date), then the length.
    private var detail: String {
        var parts: [String] = []
        if showsFolder, let group = item.group { parts.append(group.lastPathComponent) }
        parts.append(item.sortDate.formatted(date: .abbreviated, time: .shortened))
        if let duration = item.header.duration { parts.append(TimestampFormat.string(duration)) }
        return parts.joined(separator: " · ")
    }
}

// A waiting input in the Queue (LTR-106): its name, then when it was recorded (or the
// file's type) and its length, loaded off the main thread, so a short test and a long
// meeting tell apart at a glance.
private struct PendingQueueRow: View {
    let input: PendingInput
    @State private var duration: Double?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: input.recording == nil ? "doc" : "mic")
                .foregroundStyle(.secondary)
                .frame(width: 14, height: 14)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                // A recording by its entry's name; a file by its own.
                Text(input.recording?.folder.lastPathComponent ?? input.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .help(input.name)
        .accessibilityElement(children: .combine)
        .task(id: url) {
            duration = nil
            if let url { duration = await WaveformLoader.duration(of: url) }
        }
    }

    private var url: URL? {
        switch input.source { case .file(let url): url }
    }

    // "21:11 · 0:08" today, "28 Nov, 21:11 · 42:15" before; "MP4 · 3:02" for a file.
    private var detail: String {
        let when = input.recording.map { recording in
            Calendar.current.isDateInToday(recording.startedAt)
                ? recording.startedAt.formatted(date: .omitted, time: .shortened)
                : recording.startedAt.formatted(.dateTime.day().month().hour().minute())
        }
        return ReviewDisplay.metadataLine([
            when ?? url?.pathExtension.uppercased(),
            duration.map(TimestampFormat.string),
        ])
    }
}

// "New": saved by a transcription and not opened yet. Small and quiet; on a row with
// the system highlight it turns white so it stays readable on the selection colour.
private struct NewBadge: View {
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Text("New")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(prominence == .increased ? Color.white : Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                (prominence == .increased ? Color.white : Color.accentColor).opacity(0.18),
                in: Capsule())
            .fixedSize()
    }
}
