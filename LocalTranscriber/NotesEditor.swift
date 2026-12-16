import AppKit
import SwiftUI

// Notes beside a transcript (LTR-99): a plain NSTextView with Bold, Italic and
// Underline only. Storage is NotesFile (lazy, beside or inside the transcript);
// the transcript's own files are never written. RTF keeps the three styles but
// no color: text is always drawn in the adaptive ink, so notes written in Light
// read in Dark and back.
@MainActor @Observable
final class NotesEditor {
    struct Format: Equatable {
        var bold = false
        var italic = false
        var underline = false
    }

    private(set) var format = Format()
    private(set) var isEmpty = true
    // The open transcript has a notes file: the Notes toolbar button shows it while the pane is closed.
    private(set) var hasSavedNotes = false
    private(set) var saveError: String?

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    // Made the first time the pane shows; until then nothing is read.
    @ObservationIgnored private var textView: NotesTextView?
    @ObservationIgnored private var scrollView: NSScrollView?

    // Called when another transcript is shown, or this one was renamed or moved.
    func open(_ newURL: URL?) {
        guard newURL != url else { return }
        if dirty, let old = url {
            // A rename or move takes the entry folder, notes included, along: the
            // edits not saved yet belong at the new place, and the text stays as it is.
            if let newURL, !FileManager.default.fileExists(atPath: old.deletingLastPathComponent().path) {
                url = newURL
                save()
                return
            }
            save()
        }
        url = newURL
        hasSavedNotes = newURL.map(NotesFile.exists) ?? false
        if textView != nil { load() }
    }

    func makeScrollView() -> NSScrollView {
        if let scrollView { return scrollView }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        // No automatic insets: line 1 sits exactly ReviewDisplay.firstLineTop below the hairline.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero

        let text = NotesTextView(frame: .zero)
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = NotesTextView.lineFragmentPadding
        text.textContainerInset = NSSize(width: NotesTextView.horizontalInset, height: ReviewDisplay.firstLineTop)
        text.isRichText = true
        text.allowsUndo = true
        text.drawsBackground = false
        text.usesFontPanel = false
        text.usesRuler = false
        text.importsGraphics = false
        text.insertionPointColor = .labelColor
        text.typingAttributes = NotesTextView.baseAttributes
        text.onTextChange = { [weak self] in self?.textChanged() }
        text.onFormatChange = { [weak self] in self?.updateFormat() }
        scroll.documentView = text

        textView = text
        scrollView = scroll
        load()
        return scroll
    }

    // The transcript's text size changed: the notes follow it (LTR-104). Only how
    // they look changes, so nothing is marked for saving.
    func applyTextSize() {
        guard let textView, let storage = textView.textStorage else { return }
        storage.beginEditing()
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, run, _ in
            storage.setAttributes(NotesTextView.styled(attributes), range: run)
        }
        storage.endEditing()
        textView.typingAttributes = NotesTextView.styled(textView.typingAttributes)
    }

    func toggle(_ style: NotesTextView.Style) {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        textView.toggle(style)
    }

    // Writes now: on a pause in typing, closing the pane, switching transcripts,
    // and leaving or quitting the app. Untouched notes are never written.
    func save() {
        pendingSave?.cancel()
        pendingSave = nil
        guard dirty, let url, let storage = textView?.textStorage else { return }
        let copy = NSMutableAttributedString(attributedString: storage)
        let all = NSRange(location: 0, length: copy.length)
        copy.removeAttribute(.foregroundColor, range: all)
        do {
            let data = try copy.data(from: all, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            try NotesFile.save(data, text: storage.string, to: url)
            dirty = false
            saveError = nil
        } catch {
            saveError = "Notes couldn’t be saved: \(error.localizedDescription)"
        }
        hasSavedNotes = NotesFile.exists(at: url)
    }

    // The notes' text for the clipboard (LTR-117): edits not saved yet, else the file.
    // Throws when there are notes that can't be read.
    func plainText() throws -> String {
        if dirty, let textView { return textView.string }
        guard let url, let data = try NotesFile.read(at: url) else { return "" }
        guard let text = NSAttributedString(rtf: data, documentAttributes: nil) else { throw CocoaError(.fileReadCorruptFile) }
        return text.string
    }

    private func load() {
        guard let textView, let storage = textView.textStorage else { return }
        pendingSave?.cancel()
        dirty = false
        saveError = nil
        var text = NSAttributedString()
        if let url {
            do {
                if let data = try NotesFile.read(at: url) {
                    text = NSAttributedString(rtf: data, documentAttributes: nil).map(NotesTextView.normalized) ?? text
                }
            } catch {
                saveError = "Notes couldn’t be read: \(error.localizedDescription)"
            }
        }
        storage.setAttributedString(text)
        textView.typingAttributes = NotesTextView.baseAttributes
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        // Undo must never reach into another transcript's notes.
        textView.undoManager?.removeAllActions()
        isEmpty = storage.string.allSatisfy(\.isWhitespace)
        updateFormat()
    }

    private func textChanged() {
        dirty = true
        isEmpty = textView?.string.allSatisfy(\.isWhitespace) ?? true
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.save() }
        }
    }

    private func updateFormat() {
        guard let textView else { return }
        let attributes = textView.currentAttributes
        let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        format = Format(
            bold: traits.contains(.bold),
            italic: traits.contains(.italic),
            underline: (attributes[.underlineStyle] as? Int ?? 0) != 0
        )
    }
}

final class NotesTextView: NSTextView {
    enum Style { case bold, italic, underline }

    // Line 1's top is textContainerInset.height down; its text starts inset + padding in.
    static let horizontalInset: CGFloat = 10
    static let lineFragmentPadding: CGFloat = 5
    // The transcript's typography (ReviewDisplay, LTR-104): its text size and line spacing.
    static var baseSize: CGFloat {
        let stored = UserDefaults.standard.string(forKey: ReviewDisplay.textSizeKey) ?? ""
        return CGFloat((ReviewTextSize(rawValue: stored) ?? ReviewDisplay.defaultTextSize).pointSize)
    }
    static var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = ReviewDisplay.lineSpacing
        return [.font: font(bold: false, italic: false), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }

    var onTextChange: (() -> Void)?
    var onFormatChange: (() -> Void)?

    static func font(bold: Bool, italic: Bool) -> NSFont {
        let size = baseSize
        let base = NSFont.systemFont(ofSize: size)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) ?? base
    }

    // Keeps only what the editor offers: the app's font and ink, plus bold,
    // italic and underline. Colors, sizes and fonts from elsewhere are dropped.
    static func normalized(_ source: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(string: source.string, attributes: baseAttributes)
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attributes, range, _ in
            result.setAttributes(styled(attributes), range: range)
        }
        return result
    }

    static func styled(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        var result = baseAttributes
        result[.font] = font(bold: traits.contains(.bold), italic: traits.contains(.italic))
        if (attributes[.underlineStyle] as? Int ?? 0) != 0 { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return result
    }

    // The style at the cursor: the selection's first character, or what typing would use.
    var currentAttributes: [NSAttributedString.Key: Any] {
        let range = selectedRange()
        guard range.length > 0, let textStorage, range.location < textStorage.length else { return typingAttributes }
        return textStorage.attributes(at: range.location, effectiveRange: nil)
    }

    // ⌘B, ⌘I and ⌘U belong to the notes while they have the cursor, whatever the menus say.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "b": toggle(.bold); return true
            case "i": toggle(.italic); return true
            case "u": toggle(.underline); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    // On when the cursor's style lacks it, off otherwise; applied to the selection,
    // or to what is typed next.
    func toggle(_ style: Style) {
        let current = currentAttributes
        let traits = (current[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        let on = switch style {
        case .bold: !traits.contains(.bold)
        case .italic: !traits.contains(.italic)
        case .underline: (current[.underlineStyle] as? Int ?? 0) == 0
        }
        func apply(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            var result = Self.styled(attributes)
            let traits = (result[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
            switch style {
            case .bold: result[.font] = Self.font(bold: on, italic: traits.contains(.italic))
            case .italic: result[.font] = Self.font(bold: traits.contains(.bold), italic: on)
            case .underline: result[.underlineStyle] = on ? NSUnderlineStyle.single.rawValue : nil
            }
            return result
        }

        let range = selectedRange()
        if range.length == 0 {
            typingAttributes = apply(typingAttributes)
        } else if let textStorage, shouldChangeText(in: range, replacementString: nil) {
            textStorage.beginEditing()
            textStorage.enumerateAttributes(in: range) { attributes, run, _ in
                textStorage.setAttributes(apply(attributes), range: run)
            }
            textStorage.endEditing()
            didChangeText()
        }
        onFormatChange?()
    }

    // Pasted text takes the notes' own look; only the three styles are offered.
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func didChangeText() {
        super.didChangeText()
        onTextChange?()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        onFormatChange?()
    }
}

// The right side of the split: a quiet B / I / U bar over the text.
struct NotesPane: View {
    // Shared with the transcript pane's toolbar, so both bars and their hairlines line up (LTR-101).
    static let barHeight: CGFloat = 32

    let editor: NotesEditor
    let textSize: ReviewTextSize

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Text("Notes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                styleButton(.bold, active: editor.format.bold, help: "Bold (⌘B)") { Text("B").bold() }
                styleButton(.italic, active: editor.format.italic, help: "Italic (⌘I)") { Text("I").italic() }
                styleButton(.underline, active: editor.format.underline, help: "Underline (⌘U)") { Text("U").underline() }
            }
            .padding(.horizontal, 12)
            // Trailing at the header's inset (LTR-102).
            .padding(.trailing, TranscriptReviewView.inset - 12)
            .frame(height: Self.barHeight)

            Theme.rule.frame(height: 1).accessibilityHidden(true)

            if let error = editor.saveError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }

            NotesTextHost(editor: editor)
                .overlay(alignment: .topLeading) {
                    if editor.isEmpty {
                        // Where the text view draws its first line: inset plus line padding.
                        Text("Notes…")
                            .font(.system(size: CGFloat(textSize.pointSize)))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, NotesTextView.horizontalInset + NotesTextView.lineFragmentPadding)
                            .padding(.top, ReviewDisplay.firstLineTop)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onChange(of: textSize) { editor.applyTextSize() }
        }
    }

    private func styleButton<Label: View>(
        _ style: NotesTextView.Style, active: Bool, help: String, @ViewBuilder label: () -> Label
    ) -> some View {
        Button { editor.toggle(style) } label: {
            label()
                .font(.system(size: 12, design: .serif))
                .frame(width: 22, height: 20)
                .foregroundStyle(active ? Theme.emphasis : .secondary)
                .background(active ? Theme.rule.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: QuietButtonStyle.cornerRadius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct NotesTextHost: NSViewRepresentable {
    let editor: NotesEditor

    func makeNSView(context: Context) -> NSScrollView { editor.makeScrollView() }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}
