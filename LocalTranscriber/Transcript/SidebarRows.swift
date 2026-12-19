import Foundation

// What the sidebar has selected. New Transcription and an In progress job both
// show the queue; a transcript shows the Review view. A pinned transcript is
// listed twice (Pinned and its folder): the two rows are one transcript, and
// `.pinned` only says which row carries the highlight. A folder row can be
// selected too (LTR-93), but only in the sidebar: the detail pane keeps showing
// what it showed (ContentView keeps that apart from the folder highlight).
// A waiting input (LTR-106) opens in the staging view and a job in its Transcribing
// view; New Transcription is the composer and Live the live page (LTR-125).
nonisolated enum SidebarSelection: Hashable {
    case newTranscription
    case live
    case pending(PendingInput.ID)
    case job(UUID)
    case transcript(LibraryTranscript.ID)
    case pinned(LibraryTranscript.ID)
    case folder(LibraryFolder.ID)

    var transcriptID: LibraryTranscript.ID? {
        switch self {
        case .transcript(let id), .pinned(let id): id
        case .newTranscription, .live, .pending, .job, .folder: nil
        }
    }

    // Where the window returns when the open transcript is gone (LTR-127): the page, Transcribe
    // or Live, that was shown last.
    static func lastPage(_ last: SidebarSelection, showing new: SidebarSelection?) -> SidebarSelection {
        new == .newTranscription || new == .live ? new! : last
    }

    // The same kind of row for another transcript (after a rename or move).
    func replacingTranscript(with id: LibraryTranscript.ID) -> SidebarSelection {
        if case .pinned = self { .pinned(id) } else { .transcript(id) }
    }
}

// The sidebar's visible selectable rows, top to bottom, and what a key does there
// (LTR-122). Pure, so it is tested; the sidebar draws the rows in the same order.
nonisolated struct SidebarRows {
    struct Row: Equatable {
        var tag: SidebarSelection
        // Folder rows only.
        var isOpen: Bool?
        // The folder a transcript is listed in, for ←.
        var parent: LibraryFolder.ID?
    }

    enum Key { case up, down, left, right, rename, trash, escape }

    enum Action: Equatable {
        case highlight(SidebarSelection)
        case setOpen(LibraryFolder.ID, Bool)
        case rename(SidebarSelection)
        case trash(SidebarSelection)
    }

    let rows: [Row]

    // `queue` is empty while the Queue section is closed.
    init(queue: [SidebarSelection], sections: LibrarySections, showsArchive: Bool, isOpen: (LibrarySections.Group) -> Bool) {
        var rows = ([.newTranscription, .live] + queue).map { Row(tag: $0) }
        rows += sections.pinned.map { Row(tag: .pinned($0.id)) }
        rows += sections.recent.map { Row(tag: .transcript($0.id)) }
        for group in sections.folders {
            let open = isOpen(group)
            rows.append(Row(tag: .folder(group.folder.id), isOpen: open))
            if open { rows += group.entries.map { Row(tag: .transcript($0.id), parent: group.folder.id) } }
        }
        if showsArchive { rows += sections.archived.map { Row(tag: .transcript($0.id)) } }
        self.rows = rows
    }

    // Nil when the key has nothing to do. `open` is what the detail pane shows: it
    // differs from the highlighted row only while a folder is highlighted.
    func action(for key: Key, highlighted: SidebarSelection?, open: SidebarSelection?) -> Action? {
        if key == .escape {
            guard case .folder? = highlighted, let open else { return nil }
            return .highlight(open)
        }
        // A highlighted row that is hidden in a closed section is never acted on.
        guard let index = rows.firstIndex(where: { $0.tag == highlighted }) else {
            return key == .up || key == .down ? rows.first.map { .highlight($0.tag) } : nil
        }
        let row = rows[index]
        switch key {
        case .up: return .highlight(rows[max(index - 1, 0)].tag)
        case .down: return .highlight(rows[min(index + 1, rows.count - 1)].tag)
        case .right:
            guard case .folder(let id) = row.tag, row.isOpen == false else { return nil }
            return .setOpen(id, true)
        case .left:
            if case .folder(let id) = row.tag { return row.isOpen == true ? .setOpen(id, false) : nil }
            return row.parent.map { .highlight(.folder($0)) }
        case .rename, .trash:
            switch row.tag {
            case .transcript, .pinned, .folder: return key == .rename ? .rename(row.tag) : .trash(row.tag)
            case .newTranscription, .live, .pending, .job: return nil
            }
        case .escape: return nil
        }
    }
}
