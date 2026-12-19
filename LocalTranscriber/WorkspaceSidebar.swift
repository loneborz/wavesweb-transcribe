import AppKit
import SwiftUI

// What a menu, a key or the Transcript menu asks the library to do. The window
// carries it out (it owns the prompts, the selection and the player).
enum LibraryRequest {
    case rename(LibraryTranscript)
    case togglePin(LibraryTranscript)
    case toggleArchive(LibraryTranscript)
    // `nil` moves the entry out of its folder, to the top level.
    case move(LibraryTranscript, to: LibraryFolder?)
    case newFolder(moving: LibraryTranscript?)
    // Make the transcript again from its recording (LTR-120).
    case retranscribe(LibraryTranscript)
    case trash(LibraryTranscript)
    case renameFolder(LibraryFolder)
    case editFolderIcon(LibraryFolder)
    case trashFolder(LibraryFolder)
    // A waiting input leaves the queue untranscribed (Keep Audio / Remove from Queue),
    // or a waiting recording goes to the Trash (LTR-106).
    case discardPending(PendingInput)
    case trashRecording(PendingInput)
}

// What the Transcript menu can act on: the highlighted folder, else the open
// transcript, never both (LTR-122). Equal when the menu would show the same, from the
// same window; `request` is left out, like WindowAction's closure (LTR-68).
struct LibraryCommands: Equatable {
    var window: UUID
    var selected: LibraryTranscript?
    var folder: LibraryFolder?
    var canCreateFolder: Bool
    // The transcript, or one in the folder, is being made again: it stays where it is.
    var isBusy: Bool
    var request: (LibraryRequest) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.window == b.window && a.selected == b.selected && a.folder == b.folder
            && a.canCreateFolder == b.canCreateFolder && a.isBusy == b.isBusy
    }
}

// One sidebar for the live queue and the saved transcripts (doc-3). A scroll view,
// not a List (LTR-103): no table row, so no system-blue right-click ring and no
// row insets of its own. Every selectable row is one calm pill (SidebarPill) as wide
// as the section headers, flush with their text and with the Folders + button.
// Clicks and keys are handled here, as the List did them (the key rules: SidebarRows).
// Library: Pinned, Folders (real folders), Recent (not in a folder), Archive.
struct WorkspaceSidebar: View {
    let queue: BatchQueue
    let jobs: [TranscriptionJob]
    let processing: ProcessingActions
    // While this window records: a quiet dot on Transcribe or Live, whichever records, and,
    // while another view is shown, a compact status with Stop (LTR-95; the full controls
    // are on that page).
    let recordingPage: SidebarSelection?
    let recordingBanner: AnyView?
    let library: LibraryStore
    let destination: OutputDestination.Status
    // The highlighted row, and what the detail pane shows: the same, unless a folder is highlighted.
    let selection: SidebarSelection?
    let openItem: SidebarSelection?
    let onSelect: (SidebarSelection) -> Void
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
    // Where the open context menu was clicked, in the rows' space (LTR-122).
    @State private var menuPoint: CGPoint?
    // Keys go to the sidebar once a row is clicked.
    @FocusState private var isFocused: Bool

    var body: some View {
        let sections = library.sections
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        // The New Transcription workspace, as a row: selected while that
                        // workspace is shown, and choosing it goes through the same rule.
                        workspaceRow("Transcribe", symbol: "waveform", page: .newTranscription)
                        // Speak and read along (LTR-125).
                        workspaceRow("Live", symbol: "text.bubble", page: .live)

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
                            Text("Recent").sidebarHeader().contextMenu { containerMenu }
                            if library.items.isEmpty {
                                Text(emptyMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(4)
                                    .padding(SidebarPill.contentInsets)
                                    .contextMenu { containerMenu }
                            } else {
                                ForEach(sections.recent) { row($0, showsFolder: false, tag: .transcript($0.id)) }
                            }
                        }

                        // Also without folders, so New Folder stays one click away.
                        if !sections.folders.isEmpty || canAddFolder {
                            foldersHeader
                            ForEach(sections.folders, id: \.folder.id) { group in
                                // One workspace ends before the next begins (LTR-123): with the
                                // rows' spacing of 2, 12 after an open folder and 4 after a closed one.
                                let isLast = group.folder.id == sections.folders.last?.folder.id
                                VStack(alignment: .leading, spacing: 2) { folderRows(group) }
                                    .padding(.bottom, isLast ? 0 : isOpen(group) ? 10 : 2)
                            }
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
                    .background { MenuPointReader(point: $menuPoint) }
                    .coordinateSpace(.named(SidebarPill.space))
                    .environment(\.sidebarMenuPoint, menuPoint)
                    // Empty space, down to the footer, has the container's menu. Behind the
                    // rows, so a row without a menu (Transcribe, Live) does not show it.
                    .frame(minHeight: viewport.size.height, alignment: .top)
                    .background { Color.clear.contentShape(Rectangle()).contextMenu { containerMenu } }
                }
                .focusable()
                .focused($isFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: Set(Self.keys.keys), phases: [.down, .repeat]) { press in
                    guard let key = Self.keys[press.key], press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
                    // A held Return or Esc acts once.
                    if press.phase == .repeat, key == .rename || key == .escape { return .handled }
                    return perform(key, proxy)
                }
                .onDeleteCommand { _ = perform(.trash, proxy) }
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

    private func workspaceRow(_ title: String, symbol: String, page: SidebarSelection) -> some View {
        WorkspaceRow(title: title, symbol: symbol, isActive: selection == page, isRecording: recordingPage == page) { select(page) }
            .id(page)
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
        .contextMenu { containerMenu }
        // Also offered as the heading's action (and as File › New Folder…, ⇧⌘N).
        .accessibilityAction(named: "New Folder") { onRequest(.newFolder(moving: nil)) }
    }

    private func select(_ tag: SidebarSelection) {
        onSelect(tag)
        isFocused = true
    }

    private static let keys: [KeyEquivalent: SidebarRows.Key] = [
        .upArrow: .up, .downArrow: .down, .leftArrow: .left, .rightArrow: .right, .return: .rename, .escape: .escape,
    ]

    private func perform(_ key: SidebarRows.Key, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let rows = SidebarRows(
            queue: queueExpanded ? queue.pending.map { .pending($0.id) } + jobs.map { .job($0.id) } : [],
            sections: library.sections, showsArchive: archiveExpanded, isOpen: isOpen)
        switch rows.action(for: key, highlighted: selection, open: openItem) {
        case .highlight(let tag):
            select(tag)
            proxy.scrollTo(tag)
        case .setOpen(let id, let open): setOpen(id, open)
        case .rename(let tag): requests(for: tag).map { onRequest($0.rename) }
        case .trash(let tag): requests(for: tag).map { onRequest($0.trash) }
        // Esc without a highlighted folder is not the sidebar's.
        case nil: return key == .escape ? .ignored : .handled
        }
        return .handled
    }

    // Nothing for a transcript in an older layout, which the app never changes.
    private func requests(for tag: SidebarSelection) -> (rename: LibraryRequest, trash: LibraryRequest)? {
        if case .folder(let id) = tag {
            return library.folders.first { $0.id == id }.map { (.renameFolder($0), .trashFolder($0)) }
        }
        guard let item = library.items.first(where: { $0.id == tag.transcriptID }), item.isManaged else { return nil }
        return (.rename(item), .trash(item))
    }

    private var canAddFolder: Bool { outputFolder != nil }

    private var outputFolder: URL? {
        if case .ready(let url) = destination { url } else { nil }
    }

    @ViewBuilder
    private func row(_ item: LibraryTranscript, showsFolder: Bool, tag: SidebarSelection, isIndented: Bool = false) -> some View {
        let base = SidebarTranscriptRow(item: item, showsFolder: showsFolder)
            // Inside a folder: indented within the row, so the pill keeps the full width.
            .padding(.leading, isIndented ? Self.folderIndent : 0)
            .modifier(SidebarPill(isActive: selection == tag, isOpen: openItem == tag) { select(tag) })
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
                }
                switch input.source {
                case .file(let url): RevealButton(url: url)
                }
                Divider()
                if input.recording != nil {
                    Button("Move to Trash…", role: .destructive) { onRequest(.trashRecording(input)) }
                } else {
                    Button("Remove from Queue") { onRequest(.discardPending(input)) }
                }
            }
            .id(tag)
    }

    // Transcripts inside a folder line up with the folder's icon (LTR-123):
    // the chevron (14) and a gap (2).
    private static let folderIndent: CGFloat = 16

    // The whole row is one target (LTR-93): the chevron selects the folder and opens or
    // closes it at once; a click elsewhere selects an unselected folder and leaves it
    // as it is, and opens or closes the selected one (so a double-click on an
    // unselected folder toggles it too).
    @ViewBuilder
    private func folderRows(_ group: LibrarySections.Group) -> some View {
        let id = group.folder.id
        let isOpen = isOpen(group)
        HStack(spacing: 2) {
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

            folderLabel(group, icon: library.folder.flatMap {
                FolderIconStore(data: iconData).icon(for: group.folder.url, in: $0)
            })
        }
        .modifier(SidebarPill(isActive: selection == .folder(id), isDropTarget: dropTarget == id) {
            if selection == .folder(id) { setOpen(id, !isOpen) }
            select(.folder(id))
        })
        // Organization folders are the only drop targets, over the whole pill. The drop is
        // the same request as Move to, so its guards, collision rule and errors apply.
        .dropDestination(for: String.self) { ids, _ in
            // A drop ends the targeting whatever the outcome (isTargeted may not report
            // the end when the move raises a prompt right away).
            dropTarget = nil
            guard ids.count == 1,
                  let item = library.items.first(where: { $0.id == ids[0] }), item.isManaged else { return false }
            // Already there: nothing to change on disk.
            if item.group?.standardizedFileURL == group.folder.url.standardizedFileURL { return false }
            onRequest(.move(item, to: group.folder))
            return true
        } isTargeted: { targeted in
            if targeted { dropTarget = id } else if dropTarget == id { dropTarget = nil }
        }
        .contextMenu { folderMenu(group.folder) }
        .id(SidebarSelection.folder(id))
        .accessibilityElement(children: .combine)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityAction(named: isOpen ? "Collapse" : "Expand") { setOpen(id, !isOpen) }

        if isOpen {
            VStack(alignment: .leading, spacing: 2) {
                if group.entries.isEmpty {
                    Text("No transcripts")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, SidebarPill.contentInsets.leading + Self.folderIndent)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .contextMenu { containerMenu }
                }
                ForEach(group.entries) { row($0, showsFolder: false, tag: .transcript($0.id), isIndented: true) }
            }
            // What belongs to the folder: one hairline down from its chevron, behind the
            // rows (LTR-123). The chevron's center is 7 into the pill's content.
            .background(alignment: .leading) {
                Theme.rule
                    .frame(width: 1)
                    .padding(.vertical, 4)
                    .padding(.leading, SidebarPill.contentInsets.leading + 6.5)
                    .allowsHitTesting(false)
            }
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

    private func folderLabel(_ group: LibrarySections.Group, icon: FolderIcon?) -> some View {
        HStack(spacing: 6) {
            FolderBadge(icon: icon)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(group.folder.name)
                .fontWeight(.semibold)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            // The rows this folder opens to; nothing to count reads calmer than a 0 (LTR-123).
            if !group.entries.isEmpty {
                let count = group.entries.count
                Text(count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel(count == 1 ? "1 transcript" : "\(count) transcripts")
            }
        }
        .font(.callout)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func folderMenu(_ folder: LibraryFolder) -> some View {
        let isBusy = queue.isRetranscribing(folder.id)
        Button("Rename…") { onRequest(.renameFolder(folder)) }
            .disabled(isBusy)
        Button("Edit Icon…") { onRequest(.editFolderIcon(folder)) }
        Divider()
        RevealButton(url: folder.url)
        Divider()
        Button("Move to Trash…", role: .destructive) { onRequest(.trashFolder(folder)) }
            .disabled(isBusy)
    }

    @ViewBuilder
    private func entryMenu(_ item: LibraryTranscript) -> some View {
        let isBusy = queue.isRetranscribing(item.id)
        if item.isManaged {
            Button("Rename…") { onRequest(.rename(item)) }
                .disabled(isBusy)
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
            .disabled(isBusy)
            Divider()
            if item.recordingURL != nil {
                Button("Re-transcribe…") { onRequest(.retranscribe(item)) }
                    .disabled(isBusy)
                Divider()
            }
        }
        RevealButton(url: item.markdownURL)
        if item.isManaged {
            Divider()
            Button("Move to Trash…", role: .destructive) { onRequest(.trash(item)) }
                .disabled(isBusy)
        }
    }

    // What acts on the library as a whole: empty space, and the Recent and Folders headers.
    @ViewBuilder
    private var containerMenu: some View {
        Button("New Folder…") { onRequest(.newFolder(moving: nil)) }
            .disabled(!canAddFolder)
        Divider()
        RevealButton(title: "Reveal Output Folder in Finder", url: outputFolder)
        // The same refresh as View › Refresh Transcripts (⌘R).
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

// The one Finder action of the sidebar's menus; disabled without a place to show.
struct RevealButton: View {
    var title = "Reveal in Finder"
    let url: URL?

    var body: some View {
        Button(title) {
            if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        .disabled(url == nil)
    }
}

extension EnvironmentValues {
    // Where the open context menu was clicked, in the sidebar rows' space; nil without one.
    @Entry var sidebarMenuPoint: CGPoint?
}

// SwiftUI does not say which row a context menu opened on. The menu's own tracking
// notifications and the click that opened it do (LTR-122): the row under that point
// draws the outline. Not by hover, which is unset until the pointer moves after a menu.
private struct MenuPointReader: NSViewRepresentable {
    @Binding var point: CGPoint?

    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context: Context) { view.report = { point = $0 } }

    final class Reader: NSView {
        var report: (CGPoint?) -> Void = { _ in }
        // The rows' coordinates start at the top.
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
            center.addObserver(self, selector: #selector(menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
        }

        required init?(coder: NSCoder) { nil }

        @objc private func menuOpened() {
            // A right-click or Control-click in this sidebar, not on a row that is scrolled under the footer.
            guard let click = NSApp.currentEvent, [.rightMouseDown, .leftMouseDown].contains(click.type),
                  let window, click.window === window, let scroll = enclosingScrollView,
                  scroll.safeAreaRect.contains(scroll.convert(click.locationInWindow, from: nil)) else { return }
            report(convert(click.locationInWindow, from: nil))
        }

        @objc private func menuClosed() { report(nil) }
    }
}

// Every selectable row (LTR-96, LTR-100, LTR-103, LTR-122): one pill of the sidebar's
// content width, flush with the section headers and the Folders + button, with one set
// of states. The whole pill takes the click and the right-click.
struct SidebarPill: ViewModifier {
    let isActive: Bool
    // The transcript in the detail pane, while a folder is highlighted.
    var isOpen = false
    var isDropTarget = false
    let select: () -> Void
    @State private var isHovered = false
    @Environment(\.sidebarMenuPoint) private var menuPoint
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorSchemeContrast) private var contrast

    // Content inset inside the pill; also used to line up non-pill rows with pill text.
    static let contentInsets = EdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 6)
    static let space = "sidebarRows"

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.contentInsets)
            .background {
                GeometryReader { geometry in
                    let isMenuTarget = menuPoint.map(geometry.frame(in: .named(Self.space)).contains) ?? false
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(fill)
                        .strokeBorder(border(isMenuTarget: isMenuTarget), lineWidth: isMenuTarget ? 1.5 : 1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }

    private var isIncreased: Bool { contrast == .increased }

    private var fill: Color {
        if isDropTarget { return .accentColor.opacity(isIncreased ? 0.36 : 0.28) }
        if isActive {
            return appearsActive ? .accentColor.opacity(isIncreased ? 0.24 : 0.15) : .primary.opacity(isIncreased ? 0.2 : 0.14)
        }
        if isOpen { return .primary.opacity(0.09) }
        return isHovered ? .primary.opacity(0.05) : .clear
    }

    // At most one border: the right-click target's, else Increase Contrast's.
    private func border(isMenuTarget: Bool) -> Color {
        if isMenuTarget { return .accentColor.opacity(isIncreased ? 1 : 0.6) }
        guard isIncreased, isActive || isOpen || isDropTarget else { return .clear }
        return isDropTarget || isActive && appearsActive ? .accentColor : .primary.opacity(0.5)
    }
}

// A section header: quiet, sentence case, flush with the pills' outer edge (LTR-103).
extension View {
    func sidebarHeader() -> some View {
        font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            // With the rows' spacing of 2: 16 above and 4 below.
            .padding(.top, 14)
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

// Transcribe and Live as calm navigation items (LTR-96, LTR-125). They have no menu.
private struct WorkspaceRow: View {
    let title: String
    let symbol: String
    let isActive: Bool
    let isRecording: Bool
    let select: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Label {
                Text(title)
                    .fontWeight(isActive ? .semibold : .regular)
            } icon: {
                Image(systemName: symbol)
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
        .modifier(SidebarPill(isActive: isActive, select: select))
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

// "New": saved by a transcription and not opened yet. Small and quiet.
private struct NewBadge: View {
    var body: some View {
        Text("New")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.accentColor.opacity(0.18), in: Capsule())
            .fixedSize()
    }
}
