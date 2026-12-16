import AppKit
import SwiftUI

// A saved transcript, read-only, in the detail pane. The Markdown file is the
// authority for the text; timestamps appear only when its timing sidecar is
// valid for these exact bytes (see TranscriptReview). Nothing here writes the
// transcript; only the user's notes beside it are saved (NotesFile, LTR-99).
struct TranscriptReviewView: View {
    let item: LibraryTranscript
    // The window's one player; it shows state for this transcript only while it
    // is the one that was prepared (`player.itemID == item.id`).
    let player: AudioReviewPlayer

    private enum Phase {
        case loading
        case loaded(TranscriptReview)
        case failed(String)
    }

    @State private var phase = Phase.loading
    // Confirmation lives in this view only; every click restarts the reset task.
    @State private var copied = false
    @State private var copyClicks = 0
    @State private var copyFailed = false
    // Follow-along: on while playback should keep the active line in view; the
    // user scrolling away turns it off, Jump to Playing (or a new play) turns it on.
    @State private var following = true
    @State private var activeLineVisible = true
    @State private var visibleLines = VisibleLines()
    @State private var scrubbing = false
    @State private var scrubTime = 0.0
    // In-transcript search (LTR-79): held in memory only, never written anywhere.
    @State private var query = ""
    @State private var matches: [TranscriptSearch.Match] = []
    @State private var matchRanges: [Int: [Range<String.Index>]] = [:]
    @State private var currentMatch: Int?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ReviewDisplay.textSizeKey) private var textSize = ReviewDisplay.defaultTextSize
    @AppStorage(ReviewDisplay.timestampsKey) private var showsLineTimestamps = ReviewDisplay.showsTimestampsByDefault
    // The notes pane beside the transcript (LTR-99); the notes themselves are files (NotesFile).
    @AppStorage("reviewShowsNotes") private var showsNotes = false
    @State private var notes = NotesEditor()

    private var transcriptFont: Font { .system(size: CGFloat(textSize.pointSize)) }

    // The one leading and trailing inset of header, toolbar and reader (LTR-102).
    static let inset: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header, notices and player sit on the window ground at the reader's inset;
            // the reader below runs edge-to-edge (LTR-102).
            VStack(alignment: .leading, spacing: 10) {
                header

                if copyFailed {
                    Text("Could not copy the transcript to the clipboard.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                audioStatus
            }
            .padding(.horizontal, Self.inset)

            transcript
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 12)
        // Reloads when another transcript is chosen or the file changed on disk, not
        // when only its library state (pinned, archived) changed: that must not stop playback.
        .task(id: ReloadKey(url: item.markdownURL, savedAt: item.savedAt)) { await load() }
        .onChange(of: query) { updateMatches() }
        .toolbar { actions }
        // Each copy restarts the checkmark's reset.
        .task(id: copyClicks) {
            guard copied else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { copied = false }
        }
        // Notes follow the transcript: unsaved edits are written before another one
        // opens, when the pane closes, the view goes away, or the app is left or quit.
        .onChange(of: NotesFile.url(for: item), initial: true) { _, url in notes.open(url) }
        .onChange(of: showsNotes) { _, shown in if !shown { notes.save() } }
        .onDisappear { notes.save() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in notes.save() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in notes.save() }
    }

    private var loaded: TranscriptReview? {
        if case .loaded(let review) = phase { review } else { nil }
    }

    // One quiet note in the subtitle when the audio or exact timing is missing (LTR-102):
    // a short label, with the full reasons in its tooltip. An audio file that is
    // there but cannot be played keeps its own line under the header.
    private var statusNote: (label: String, detail: String)? {
        var audio: String?
        if loaded != nil, ownsPlayer, case .unavailable(let availability) = player.phase {
            if case .unreadable = availability {} else { audio = availability.statement }
        }
        let timing = loaded?.state.notice
        guard audio != nil || timing != nil else { return nil }
        return (audio != nil ? "No audio" : "Approximate timing", [audio, timing].compactMap { $0 }.joined(separator: "\n"))
    }

    // MARK: header

    // Pure editorial typography: title and metadata. Copy and Reveal in Finder are
    // window toolbar items (LTR-104, see `actions`).
    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(.title3.bold())
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(metadata)
                    .lineLimit(2)
                    .textSelection(.enabled)
                if let note = statusNote {
                    Text("·").accessibilityHidden(true)
                    Label(note.label, systemImage: "info.circle")
                        .labelStyle(.titleAndIcon)
                        .imageScale(.small)
                        .fixedSize()
                        .help(note.detail)
                        .accessibilityHint(note.detail)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Trailing window toolbar items, opposite the context title, only while a
    // transcript is shown (LTR-104): Copy, Reveal in Finder and the Notes pane's switch.
    // Copy turns into a checkmark for a moment; with bookmarks (LTR-36) a menu beside it
    // adds Copy with Bookmarks, standard Copy unchanged.
    @ToolbarContentBuilder
    private var actions: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button(action: copy) {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .help("Copy the transcript as Markdown (⇧⌘C)")
            .accessibilityLabel("Copy transcript as Markdown")
            .accessibilityValue(copied ? "Copied" : "")

            // Beside Copy, not a split button: macOS draws that one's symbol larger and blacker
            // than its neighbours, whatever size or color it is given.
            if !(loaded?.bookmarks.bookmarks.isEmpty ?? true) {
                Menu {
                    Button("Copy", action: copy)
                    Button("Copy with Bookmarks", action: copyWithBookmarks)
                } label: {
                    Label("Copy Options", systemImage: "chevron.down")
                }
                .menuIndicator(.hidden)
                .help("Copy Options")
            }

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.markdownURL])
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal transcript in Finder")

            // The trailing pane's switch, as the sidebar's is at the leading end.
            Toggle(isOn: $showsNotes) {
                Label("Notes", systemImage: "note.text")
                    // A quiet dot while this transcript has saved notes, so closed notes are not forgotten.
                    .overlay(alignment: .topTrailing) {
                        if notes.hasSavedNotes && !showsNotes {
                            Circle()
                                .fill(Theme.emphasis)
                                .frame(width: 5, height: 5)
                                .offset(x: -1, y: 1)
                        }
                    }
            }
            .help((showsNotes ? "Hide Notes" : "Show Notes") + (notes.hasSavedNotes ? ". This transcript has notes." : ""))
            .accessibilityLabel("Notes")
            .accessibilityHint(notes.hasSavedNotes ? "This transcript has notes" : "")
        }
    }

    // "Created <date>" when the entry records one; otherwise "Saved <date>" with the
    // file's save date. Then length, language and transcriber, from the header.
    private var metadata: String {
        let header = loaded?.header ?? item.header
        return ReviewDisplay.metadataLine([
            item.createdAt.map { "Created \($0.formatted(date: .abbreviated, time: .shortened))" }
                ?? "Saved \(item.savedAt.formatted(date: .abbreviated, time: .shortened))",
            header.duration.map(TimestampFormat.string),
            header.language.map { Locale.current.localizedString(forIdentifier: $0) ?? $0 },
            header.transcriber.map(TranscriptionEngine.displayName(forTranscriber:)),
        ])
    }

    // MARK: body

    @ViewBuilder
    private var transcript: some View {
        switch phase {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
        case .loaded(let review):
            ScrollViewReader { proxy in
                let placed = placedBookmarks(in: review)
                let unanchored = placed.filter { $0.line == nil }
                // Edge-to-edge (LTR-102): a full-width hairline under the player, then the
                // transcript pane's flat toolbar continuing the Notes bar beside it (LTR-101).
                // The window clips the bottom corners; there is no card of its own.
                VStack(spacing: 0) {
                    Theme.rule.frame(height: 1).accessibilityHidden(true)
                    HSplitView {
                        VStack(spacing: 0) {
                            searchBar(proxy: proxy)
                                .frame(height: NotesPane.barHeight)
                            Theme.rule.frame(height: 1).accessibilityHidden(true)

                            if !unanchored.isEmpty || review.bookmarks == .unreadable {
                                VStack(alignment: .leading, spacing: 6) {
                                    if !unanchored.isEmpty {
                                        BookmarkStrip(title: "Bookmarks", placed: unanchored, canPlay: canSeek) { seek(to: $0, proxy: proxy) }
                                    }
                                    if review.bookmarks == .unreadable {
                                        Text("This recording’s bookmarks can’t be read.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, Self.inset)
                                .padding(.vertical, 8)
                                Theme.rule.frame(height: 1).opacity(0.6).accessibilityHidden(true)
                            }

                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    switch review.body {
                                    case .timed(let lines):
                                        let anchored = Dictionary(grouping: placed.filter { $0.line != nil }) { $0.line! }
                                        let gutter = ReviewDisplay.gutterTemplate(for: lines.map { $0.start.map(TimestampFormat.string) })
                                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                            // Bookmarks between the lines, outside the row's tap area and
                                            // independent of the timestamp gutter (LTR-53).
                                            bookmarks(anchored[index], gutter: gutter, proxy: proxy)
                                            TimedLineRow(
                                                text: highlighted(line.text, row: index) ?? AttributedString(line.text),
                                                font: transcriptFont,
                                                timestamp: ReviewLineTimestamp(line, playableDuration: canSeek ? player.duration : nil),
                                                showsTimestamp: showsLineTimestamps,
                                                gutter: gutter,
                                                isActive: ownsPlayer && player.activeLine == index,
                                                onSeek: { seek(to: line, proxy: proxy) }
                                            )
                                            .id(index)
                                            .onScrollVisibilityChange(threshold: 0.5) { visible in
                                                noteVisibility(of: index, visible)
                                            }
                                        }
                                        bookmarks(anchored[lines.count], gutter: gutter, proxy: proxy)
                                    case .markdown(let blocks):
                                        if blocks.isEmpty {
                                            emptyTranscript
                                        }
                                        let gutter = ReviewDisplay.gutterTemplate(for: blocks.map { $0.heading.map(ReviewDisplay.headingLabel) })
                                        ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                                            MarkdownBlockRow(
                                                block: block, text: highlighted(block.text, row: index), font: transcriptFont,
                                                showsHeading: showsLineTimestamps, gutter: gutter
                                            )
                                            .id(index)
                                        }
                                    }
                                }
                                // Row text starts at the header's inset; line 1's top sits
                                // ReviewDisplay.firstLineTop under the hairline, level with
                                // the Notes' first line (LTR-104); room below the last line.
                                .padding(.leading, Self.inset - TimedLineRow.leadingInset)
                                .padding(.trailing, Self.inset)
                                .padding(.top, ReviewDisplay.firstLineTop - review.body.rowTopPadding)
                                .padding(.bottom, 36)
                            }
                            // A phase of .interacting or .decelerating is the user's own scrolling;
                            // scrollTo from here reports .animating (or nothing), so it never
                            // turns follow-along off by mistake.
                            .onScrollPhaseChange { _, phase in
                                if phase == .interacting || phase == .decelerating { following = false }
                            }
                            .onChange(of: player.activeLine) { _, line in
                                visibilityChanged()
                                if following, player.isPlaying, let line { scroll(to: line, proxy: proxy) }
                            }
                            .onChange(of: player.isPlaying) { _, playing in
                                if playing { following = true }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(alignment: .bottom) {
                                if showsJump {
                                    Button {
                                        following = true
                                        if let line = player.activeLine { scroll(to: line, proxy: proxy) }
                                    } label: {
                                        Label("Jump to Playing", systemImage: "arrow.down.to.line")
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.bordered)
                                    .background(.regularMaterial, in: Capsule())
                                    .padding(.bottom, 10)
                                    .help("Scroll to the line being played and follow it again")
                                }
                            }
                        }
                        // Wide enough for the whole search row while searching.
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)

                        // An iTerm-style split inside the reader's surface: the transcript
                        // keeps its own scrolling, search and playback on the left.
                        if showsNotes {
                            NotesPane(editor: notes, textSize: textSize)
                                .frame(minWidth: 240, idealWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .background(Theme.raised)
                }
            }
        }
    }

    // MARK: search

    // A field above the transcript, the match count, and previous and next.
    // Typing only highlights and counts, so playback and follow-along carry on;
    // Return or ⌘G moves to the next match, ⇧⌘G to the previous one (both wrap),
    // ⌘F puts the cursor in the field and Escape clears it.
    private func searchBar(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                // Also the ⌘F target; hidden from VoiceOver, which reaches the field itself.
                Button {
                    searchFocused = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut("f")
                .help("Search this transcript (⌘F)")
                .accessibilityHidden(true)

                // Short, so it never clips beside the Notes pane (LTR-102).
                TextField("Search…", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { selectMatch(forward: true, proxy: proxy) }
                    .onExitCommand { query = "" }
                    .accessibilityLabel("Search transcript")
                    .frame(minWidth: 50)

                if !isBlank(query) {
                    // The bare numbers when the Notes pane leaves little room, so the query stays readable.
                    ViewThatFits(in: .horizontal) {
                        Text(TranscriptSearch.status(count: matches.count, current: currentMatch)).fixedSize()
                        Text(currentMatch.map { "\($0 + 1)/\(matches.count)" } ?? "\(matches.count)").fixedSize()
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Matches")
                    .accessibilityValue(TranscriptSearch.status(count: matches.count, current: currentMatch))
                }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Clear the search (Escape)")
                    .accessibilityLabel("Clear search")
                }
            }

            // Only while there is something to step through: an empty search stays quiet.
            if !isBlank(query) {
                HStack(spacing: 2) {
                    Button {
                        selectMatch(forward: false, proxy: proxy)
                    } label: {
                        Image(systemName: "chevron.up").frame(width: 14, height: 14)
                    }
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(matches.isEmpty)
                    .help("Previous match (⇧⌘G)")
                    .accessibilityLabel("Previous match")

                    Button {
                        selectMatch(forward: true, proxy: proxy)
                    } label: {
                        Image(systemName: "chevron.down").frame(width: 14, height: 14)
                    }
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut("g", modifiers: .command)
                    .disabled(matches.isEmpty)
                    .help("Next match (⌘G)")
                    .accessibilityLabel("Next match")
                }

                Theme.rule.frame(width: 1, height: 14).accessibilityHidden(true)
            }

            Menu("View Options") {
                Picker("Text Size", selection: $textSize) {
                    ForEach(ReviewTextSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size)
                    }
                }
                Toggle("Show Line Timestamps", isOn: $showsLineTimestamps)
            }
            .menuStyle(.button)
            .buttonStyle(QuietButtonStyle())
            .fixedSize()
        }
        .padding(.horizontal, Self.inset)
    }

    private func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    // The texts the rows show, in the order they are shown.
    private func rowTexts(_ review: TranscriptReview) -> [String] {
        switch review.body {
        case .timed(let lines): lines.map(\.text)
        case .markdown(let blocks): blocks.map(\.text)
        }
    }

    private func updateMatches() {
        matches = loaded.map { TranscriptSearch.matches(of: query, in: rowTexts($0)) } ?? []
        matchRanges = Dictionary(grouping: matches, by: \.row).mapValues { $0.map(\.range) }
        currentMatch = nil
        if !isBlank(query) { announce() }
    }

    // Selecting a result: scroll to its row and, when the audio is ready and the line
    // has a time, move the playhead to the line's start. Playing or paused stays as it
    // was; when the playhead moved, follow-along keeps the match's line in view.
    private func selectMatch(forward: Bool, proxy: ScrollViewProxy) {
        guard let next = TranscriptSearch.step(from: currentMatch, forward: forward, count: matches.count) else { return }
        currentMatch = next
        let row = matches[next].row
        if case .timed(let lines)? = loaded?.body, canSeek, lines.indices.contains(row),
           let target = LineTimeline.seekTarget(for: lines[row], audioDuration: player.duration) {
            player.seek(to: target)
            following = true
        } else {
            // Following would pull the view back to the playing line.
            following = false
        }
        scroll(to: row, proxy: proxy)
        announce()
    }

    private func announce() {
        AccessibilityNotification.Announcement(TranscriptSearch.status(count: matches.count, current: currentMatch)).post()
    }

    // The row's text with every match tinted and the current one marked strongest.
    private func highlighted(_ text: String, row: Int) -> AttributedString? {
        guard let ranges = matchRanges[row] else { return nil }
        let current = currentMatch.flatMap { matches.indices.contains($0) && matches[$0].row == row ? matches[$0].range : nil }
        let find = Color(nsColor: .findHighlightColor)
        var attributed = AttributedString(text)
        for range in ranges {
            guard let span = Range<AttributedString.Index>(range, in: attributed) else { continue }
            if range == current {
                attributed[span].backgroundColor = find
                attributed[span].foregroundColor = .black
            } else {
                attributed[span].backgroundColor = find.opacity(0.35)
            }
        }
        return attributed
    }

    // MARK: audio

    private var ownsPlayer: Bool { player.itemID == item.id }
    private var canSeek: Bool { ownsPlayer && player.isReady }

    // Visible only when the user has left the playing line behind.
    private var showsJump: Bool {
        ownsPlayer && player.isReady && !following && player.activeLine != nil && !activeLineVisible
    }

    @ViewBuilder
    private var audioStatus: some View {
        if loaded != nil, ownsPlayer {
            switch player.phase {
            case .none:
                EmptyView()
            case .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading audio…")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .unavailable(let availability):
                // Missing audio is the subtitle's note; only a file that won't play gets a line.
                if case .unreadable = availability, let statement = availability.statement {
                    Label {
                        Text(statement).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "speaker.slash").accessibilityHidden(true)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            case .ready:
                playerBar
            }
            if let error = player.playbackError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var playerBar: some View {
        HStack(spacing: 10) {
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : (player.hasFinished ? "arrow.counterclockwise" : "play.fill"))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(QuietButtonStyle())
            .keyboardShortcut("p", modifiers: [.command, .option])
            .help(player.isPlaying ? "Pause (⌥⌘P)" : "Play (⌥⌘P)")
            .accessibilityLabel(player.isPlaying ? "Pause" : (player.hasFinished ? "Play from start" : "Play"))

            Text(TimestampFormat.string(scrubbing ? scrubTime : player.currentTime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)

            Slider(
                // While the mouse drags, only the thumb moves and the seek happens on release.
                // Any other change (VoiceOver, keyboard arrows) is a finished gesture: seek now.
                value: Binding(
                    get: { scrubbing ? scrubTime : player.currentTime },
                    set: { value in
                        if scrubbing { scrubTime = value } else { player.seek(to: value) }
                    }),
                in: 0...max(player.duration, 0.1)
            ) { editing in
                if editing { scrubTime = player.currentTime }
                scrubbing = editing
                if !editing { player.seek(to: scrubTime) }
            }
            .controlSize(.small)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(TimestampFormat.string(scrubbing ? scrubTime : player.currentTime)) of \(TimestampFormat.string(player.duration))")

            Text(TimestampFormat.string(player.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .leading)
        }
        // A borderless strip under the header (LTR-101); the play button's inset is
        // pulled back so its glyph lines up with the title.
        .padding(.leading, -6)
    }

    // Where each bookmark is shown (doc-3 Addendum 12 B.2). Playability needs this
    // view's audio to be ready; the time itself is never changed.
    private func placedBookmarks(in review: TranscriptReview) -> [BookmarkPlacement.Placed] {
        let marks = review.bookmarks.bookmarks
        guard !marks.isEmpty else { return [] }
        var lines: [ReviewLine] = []
        if case .timed(let timed) = review.body { lines = timed }
        return BookmarkPlacement.place(marks, lines: lines, audioDuration: canSeek ? player.duration : nil)
    }

    // The bookmarks that stand at one place in the transcript, if any.
    @ViewBuilder
    private func bookmarks(_ marks: [BookmarkPlacement.Placed]?, gutter: String, proxy: ScrollViewProxy) -> some View {
        if let marks {
            // Starts where the line's text starts (LTR-92).
            HStack(spacing: TimedLineRow.spacing) {
                if showsLineTimestamps { TimedLineRow.gutter(gutter) }
                BookmarkStrip(title: nil, placed: marks, canPlay: canSeek) { seek(to: $0, proxy: proxy) }
            }
            .padding(.leading, TimedLineRow.leadingInset)
        }
    }

    // A click on a bookmark: seek to its exact recorded instant and play, and follow
    // again, as for a line (LTR-36). The search query and match are left alone.
    private func seek(to placed: BookmarkPlacement.Placed, proxy: ScrollViewProxy) {
        guard canSeek, placed.isPlayable else { return }
        player.seek(to: placed.bookmark.seconds)
        player.play()
        following = true
        if let active = player.activeLine { scroll(to: active, proxy: proxy) }
    }

    // A click on a timestamp: seek there and play, and follow again.
    private func seek(to line: ReviewLine, proxy: ScrollViewProxy) {
        guard player.play(from: line) else { return }
        following = true
        if let active = player.activeLine { scroll(to: active, proxy: proxy) }
    }

    private func scroll(to line: Int, proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo(line, anchor: .center)
        } else {
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(line, anchor: .center) }
        }
    }

    // Which rows are on screen, kept outside observation so scrolling does not
    // re-render the list; only the "active line visible" flag is published.
    private func noteVisibility(of index: Int, _ visible: Bool) {
        if visible { visibleLines.rows.insert(index) } else { visibleLines.rows.remove(index) }
        visibilityChanged()
    }

    private func visibilityChanged() {
        let visible = player.activeLine.map { visibleLines.rows.contains($0) } ?? true
        if visible != activeLineVisible { activeLineVisible = visible }
    }

    private var emptyTranscript: some View {
        Text("No speech was recognized in this recording.")
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
            .padding(.leading, TimedLineRow.leadingInset)
    }

    // MARK: actions

    // Reads the file again so the clipboard gets what is on disk now, byte for
    // byte as text without a leading YAML block (LTR-37); nothing is regenerated
    // from the parsed transcript.
    private func copy() {
        copyClicks += 1
        guard let data = try? Data(contentsOf: item.markdownURL),
              let text = String(data: data, encoding: .utf8) else {
            copied = false
            copyFailed = true
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copied = pasteboard.setString(TranscriptMarkdown.withoutFrontmatter(text), forType: .string)
        copyFailed = !copied
    }

    // Standard Copy's text with the bookmarks appended (BookmarkExport); the file on
    // disk is read as for Copy and never changed.
    private func copyWithBookmarks() {
        copyClicks += 1
        guard let review = loaded,
              let data = try? Data(contentsOf: item.markdownURL),
              let text = String(data: data, encoding: .utf8) else {
            copied = false
            copyFailed = true
            return
        }
        let output = BookmarkExport.copyText(
            markdown: text, bookmarks: review.bookmarks.bookmarks, audioDuration: canSeek ? player.duration : nil)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copied = pasteboard.setString(output, forType: .string)
        copyFailed = !copied
    }

    private func load() async {
        phase = .loading
        updateMatches()
        copied = false
        copyFailed = false
        let item = item
        // File reads and the sidecar decode stay off the main thread.
        let result = await Task.detached(priority: .userInitiated) {
            Result { try TranscriptReview.load(item) }
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let review):
            phase = .loaded(review)
            // A query typed earlier stays and is matched against this transcript.
            updateMatches()
            following = true
            visibleLines.rows.removeAll()
            // Only valid, matching timing makes lines seekable; otherwise audio (if any)
            // plays but no line is a seek target.
            var lines: [ReviewLine] = []
            if case .timed(let timed) = review.body { lines = timed }
            await player.prepare(for: item, transcriptDuration: review.header.duration, lines: lines)
            #if DEBUG
            if let demo = DemoScene.current {
                query = demo.query
                player.seek(to: demo.playhead)
            }
            #endif
        case .failure(let error):
            phase = .failed("This transcript can’t be opened: \(error.localizedDescription)")
        }
    }
}

// Numbered bookmark buttons (LTR-36): above their line, or as the compact list of
// unanchored ones. A mark outside the playable audio stays listed, disabled.
private struct BookmarkStrip: View {
    let title: String?
    let placed: [BookmarkPlacement.Placed]
    let canPlay: Bool
    let onSelect: (BookmarkPlacement.Placed) -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let title {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(placed, id: \.bookmark.number) { mark in
                Button {
                    onSelect(mark)
                } label: {
                    Label("\(mark.bookmark.number) · \(TimestampFormat.string(mark.bookmark.seconds))", systemImage: "bookmark.fill")
                        .font(.caption.monospacedDigit())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!(canPlay && mark.isPlayable))
                .help(help(for: mark))
                .accessibilityLabel(mark.bookmark.label)
                .accessibilityHint(help(for: mark))
            }
        }
        .padding(.vertical, 2)
    }

    private func help(for mark: BookmarkPlacement.Placed) -> String {
        if !canPlay { return "Play from this bookmark when the audio is available" }
        return mark.isPlayable ? "Play from this bookmark" : "This bookmark is past the end of the saved audio"
    }
}

// A sidecar-derived line: its start time (a button when the audio can be played
// from there), then the text. The active line is marked with the system accent.
private struct TimedLineRow: View {
    let text: AttributedString
    let font: Font
    let timestamp: ReviewLineTimestamp
    let showsTimestamp: Bool
    // ReviewDisplay.gutterTemplate of the transcript: sizes the timestamp column.
    let gutter: String
    let isActive: Bool
    let onSeek: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    // Clear of the active line's leading bar; also where text starts without timestamps.
    static let leadingInset: CGFloat = 10
    static let spacing: CGFloat = 12
    static let verticalPadding: CGFloat = 4
    static let timestampFont = Font.caption.monospacedDigit()

    // The column's width: the widest timestamp, drawn but never shown or read.
    static func gutter(_ template: String) -> some View {
        Text(template).font(timestampFont).hidden().accessibilityHidden(true)
    }

    private var canSeek: Bool { timestamp.seekLabel != nil }
    private var increasedContrast: Bool { contrast == .increased }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
            if showsTimestamp {
                // Right-aligned in a column as wide as the transcript's widest time (LTR-92).
                ZStack(alignment: .trailing) {
                    Self.gutter(gutter)
                    if let time = timestamp.text, let label = timestamp.seekLabel {
                        playButton(label) { Text(time) }
                            .foregroundStyle(timestampStyle)
                    } else {
                        Text(timestamp.text ?? "")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(timestamp.text == nil)
                    }
                }
                .font(Self.timestampFont)
            }
            Text(text)
                .font(font)
                .lineSpacing(ReviewDisplay.lineSpacing)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !showsTimestamp, let label = timestamp.seekLabel {
                playButton(label) {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .frame(width: 18)
                }
                .foregroundStyle(.primary)
            }
        }
        .padding(.vertical, Self.verticalPadding)
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, 4)
        // A click anywhere on a seekable line plays from it. Dragging to select
        // text is not a tap, so selection is left alone; the extra clicks of a
        // double or triple click (word or line selection) do not seek again.
        // Simultaneous because selectable text swallows a plain onTapGesture.
        .contentShape(Rectangle())
        // The whole line seeks, so hovering it is what brightens its timestamp.
        .onHover { hovering = canSeek && $0 }
        .simultaneousGesture(TapGesture().onEnded {
            if canSeek, (NSApp.currentEvent?.clickCount ?? 1) <= 1 { onSeek() }
        })
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(increasedContrast ? 0.32 : 0.24))
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: increasedContrast ? 5 : 4)
                            .padding(.vertical, 3)
                    }
            }
        }
        .accessibilityElement(children: canSeek ? .contain : .combine)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityValue(isActive ? "Current playback line" : "")
    }

    // Quiet at rest, no underline (doc-2, LTR-92): secondary ink, the primary ink
    // while the line is hovered, and the accent of the active-line bar while it plays.
    private var timestampStyle: AnyShapeStyle {
        if isActive { AnyShapeStyle(Color.accentColor) }
        else if hovering { AnyShapeStyle(.primary) }
        else { AnyShapeStyle(.secondary) }
    }

    private func playButton<Label: View>(_ label: String, @ViewBuilder content: () -> Label) -> some View {
        Button(action: onSeek, label: content)
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(label)
            .accessibilityLabel(label)
    }
}

// Rows on screen. A reference type held in @State: mutating it publishes nothing.
private final class VisibleLines {
    var rows = Set<Int>()
}

// The Markdown as saved, in the timed rows' two columns (LTR-102): the minute heading
// in the quiet timestamp column, the block's text beside it with a little more air.
// A minute heading marks the block's minute, never a sentence time, so it is no button.
private struct MarkdownBlockRow: View {
    let block: TranscriptMarkdown.Block
    // The text with search highlights; nil when the block has no match.
    let text: AttributedString?
    let font: Font
    let showsHeading: Bool
    let gutter: String

    static let verticalPadding: CGFloat = 8

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: TimedLineRow.spacing) {
            if showsHeading {
                ZStack(alignment: .trailing) {
                    TimedLineRow.gutter(gutter)
                    if let heading = block.heading {
                        Text(ReviewDisplay.headingLabel(heading))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .font(TimedLineRow.timestampFont)
            }
            Text(text ?? AttributedString(block.text))
                .font(font)
                .lineSpacing(ReviewDisplay.lineSpacing)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Self.verticalPadding)
        .padding(.leading, TimedLineRow.leadingInset)
        .padding(.trailing, 4)
    }
}

private extension TranscriptReview.Body {
    // The space a row keeps above its text, taken off the list's top padding.
    var rowTopPadding: CGFloat {
        switch self {
        case .timed: TimedLineRow.verticalPadding
        case .markdown: MarkdownBlockRow.verticalPadding
        }
    }
}

private struct ReloadKey: Equatable {
    var url: URL
    var savedAt: Date
}
