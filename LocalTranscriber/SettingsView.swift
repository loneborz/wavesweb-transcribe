import AppKit
import SwiftUI

// A page of the Settings window. Which one shows is kept in memory only (MyApp), so
// the missing-model guidance can open Models and the language menu Languages; no
// preference is added for it.
enum SettingsPage: Hashable {
    case general, models, languages, output
}

// The one Settings window (app menu Settings…, ⌘, and the footer entry): native tabs
// (doc-3 Addendum 9). Controls that would change something a running job or recording
// depends on are locked app-wide while it runs (see OutputDestination), with a note
// that says why.
struct SettingsView: View {
    let destination: OutputDestination
    @Binding var page: SettingsPage

    var body: some View {
        TabView(selection: $page) {
            Tab("General", systemImage: "gearshape", value: SettingsPage.general) {
                GeneralSettings()
            }
            Tab("Models", systemImage: "waveform", value: SettingsPage.models) {
                ModelsSettings()
            }
            Tab("Languages", systemImage: "globe", value: SettingsPage.languages) {
                LanguagesSettings()
            }
            Tab("Output", systemImage: "folder", value: SettingsPage.output) {
                OutputSettings(destination: destination)
            }
        }
        .frame(width: 480)
        .containerBackground(Theme.paper, for: .window)
        // Here and not on the model cards, so it runs when the window opens, as before.
        .onAppear { TranscriptionEngine.allCases.forEach { ModelStore.store(for: $0)?.refresh() } }
    }
}

private struct GeneralSettings: View {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system
    @AppStorage(LiveLevel.preferenceKey) private var showsLiveWaveform = true
    @AppStorage(SmartTitle.preferenceKey) private var namesRecordings = true

    var body: some View {
        // Read here, so the page follows Apple Intelligence being turned on or off.
        let titles = RecordingTitler.availability
        VStack(spacing: 12) {
            SettingsCard {
                SettingRow(symbol: "circle.lefthalf.filled", title: "Appearance", labelsControl: true) {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: appearance) { AppAppearance.apply() }
                }
            }

            SettingsCard {
                let title = "Show Live Waveform While Recording"
                SettingRow(symbol: "waveform.path", title: title, labelsControl: true) {
                    Toggle(title, isOn: $showsLiveWaveform)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                }
            }

            // Smart titles (LTR-126). Read when a recording is saved, so it never needs a lock.
            if titles != .unsupported {
                SettingsCard {
                    let title = "Name Recordings Automatically"
                    SettingRow(symbol: "character.cursor.ibeam", title: title, labelsControl: true) {
                        if case .unavailable(let reason) = titles {
                            Text(reason)
                        } else {
                            Text("New Dutch and English recordings get a short title, made on this Mac.")
                        }
                    } trailing: {
                        Toggle(title, isOn: $namesRecordings)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                    .disabled(titles != .available)
                }
            }
        }
        .settingsPage()
    }
}

private struct ModelsSettings: View {
    // Never locked: a job keeps the engine it was enqueued with (LTR-82).
    @AppStorage(TranscriptionEngine.preferenceKey) private var engine = TranscriptionEngine.appleSpeech

    var body: some View {
        VStack(spacing: 12) {
            SettingsCard {
                SettingRow(symbol: "waveform", title: "Transcription Engine", labelsControl: true) {
                    Picker("Transcription Engine", selection: $engine) {
                        ForEach(TranscriptionEngine.allCases) { engine in
                            Text(engine.title).tag(engine)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    note("Engine changes apply when an input is added to the queue. Already queued or running jobs keep their assigned engine.")
                    note("Apple Speech is built into macOS. macOS manages its language files and may download one the first time a language is used.")
                    note("Arabic, Dutch, Greek, Polish, Russian, Swedish, Turkish and Vietnamese use Apple’s dictation model. In Dutch conversations it can miss words.")
                    note("The other models are downloaded from Hugging Face (a fixed version) only when you choose Download, and checked file by file. Transcription itself never uses the network.")
                }
                .cardNote()
            }

            ModelCard(store: .whisper)
            ModelCard(store: .cohereNano)
            ModelCard(store: .cohere, hint: "Needs several gigabytes of memory while it transcribes, and its first text takes a little longer. On a Mac with 16 GB or less, Cohere Transcribe 2 Nano is the better choice.")
        }
        .settingsPage()
    }
}

// Which languages the language menu lists. Jobs keep the language they were given, so
// this is never locked.
private struct LanguagesSettings: View {
    @AppStorage(TranscriptionLanguage.enabledKey) private var stored: String?

    var body: some View {
        let all = TranscriptionLanguage.allCases
        let enabled = TranscriptionLanguage.enabled(from: stored)
        VStack(alignment: .leading, spacing: 12) {
            note("Choose which languages appear in the transcription language menu.")
                .padding(.horizontal, 14)

            SettingsCard {
                // Two columns, each read from top to bottom.
                let half = (all.count + 1) / 2
                HStack(alignment: .top, spacing: 0) {
                    column(all.prefix(half), enabled: enabled)
                    column(all.dropFirst(half), enabled: enabled)
                }
                .padding(6)
            }

            HStack {
                note(enabled.count == all.count ? "All \(all.count) shown" : "\(enabled.count) of \(all.count) shown")
                Spacer()
                Button("Select All") { stored = nil }
                    .controlSize(.small)
                    .disabled(enabled.count == all.count)
            }
            .padding(.horizontal, 14)
        }
        .settingsPage()
    }

    private func column(_ languages: ArraySlice<TranscriptionLanguage>, enabled: Set<TranscriptionLanguage>) -> some View {
        VStack(spacing: 0) {
            ForEach(languages) { language in
                let isLast = enabled == [language]
                Toggle(language.title, isOn: Binding {
                    enabled.contains(language)
                } set: { _ in
                    stored = TranscriptionLanguage.toggling(language, in: stored)
                })
                .toggleStyle(CheckmarkCellStyle())
                .disabled(isLast)
                .help(isLast ? "At least one language is always shown." : "")
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// A whole cell that switches on click: a wine checkmark when on, quieter text when off.
private struct CheckmarkCellStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Cell(configuration: configuration) }

    private struct Cell: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button { configuration.isOn.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.emphasis)
                        .opacity(configuration.isOn ? (isEnabled ? 1 : 0.5) : 0)
                        .frame(width: 16)
                    configuration.label
                        .foregroundStyle(configuration.isOn ? .primary : .secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
            .buttonStyle(RowButtonStyle(inset: 1))
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 10))
            // Read and operated as the checkbox it is.
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .toggleStyle(.checkbox)
            }
        }
    }
}

private struct OutputSettings: View {
    let destination: OutputDestination
    @AppStorage(BatchQueue.frontmatterKey) private var addsFrontmatter = false
    @FocusState private var isRevealFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            SettingsCard {
                // Read-only: the footer stays the one place to change the folder (LTR-64).
                folderRow
                note("Change the output folder in the footer of the main window.")
                    .cardNote()
            }

            SettingsCard {
                // Read when a transcript is saved, so it never needs a lock.
                let frontmatter = "Add YAML Frontmatter to New Transcripts"
                SettingRow(symbol: "doc.text", title: frontmatter, labelsControl: true) {
                    Toggle(frontmatter, isOn: $addsFrontmatter)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                }

                if let lockNote {
                    note(lockNote)
                        .cardNote()
                }
            }
        }
        .settingsPage()
    }

    @ViewBuilder
    private var folderRow: some View {
        switch destination.status {
        case .none:
            SettingRow(symbol: "folder", title: "Output Folder") {
                Text("Not chosen")
            } trailing: {
                EmptyView()
            }
        case .ready(let url):
            let path = url.path(percentEncoded: false)
            // Reveal never changes the destination, so it stays available while locked.
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                SettingRow(symbol: "folder", title: "Output Folder") {
                    Text(path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } trailing: {
                    Image(systemName: "arrow.up.forward.square")
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(RowButtonStyle())
            // The system ring is drawn on the rectangle and would stick out past the
            // card's rounded corners, so the row draws it on its own shape.
            .focusEffectDisabled()
            .focused($isRevealFocused)
            .overlay {
                if isRevealFocused {
                    RoundedRectangle(cornerRadius: 10)
                        .inset(by: 4)
                        .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                        .allowsHitTesting(false)
                }
            }
            .help(path)
            .accessibilityLabel("Reveal output folder in Finder")
            .accessibilityValue(path)
        case .unavailable(let message):
            SettingRow(symbol: "folder", title: "Output Folder") {
                Text(message)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                EmptyView()
            }
        }
    }

    private var lockNote: String? {
        destination.isTranscribing ? "This setting can’t change while the queue is running." : nil
    }
}

// An optional model (LTR-76, doc-3 Addendum 8 D2-D4, D8; Addendum 18): status, the
// user-started download, disk use and removal.
private struct ModelCard: View {
    let store: ModelStore
    // What to know before choosing this model; quiet, and always shown.
    var hint: String?
    @State private var confirmsRemoval = false
    @State private var removalError: String?
    private var title: String { store.manifest.title }

    var body: some View {
        SettingsCard {
            SettingRow(symbol: "square.stack.3d.up", title: title, isHeading: true) {
                HStack(spacing: 5) {
                    if let statusColor {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                    Text(summary)
                        .lineLimit(1)
                }
            } trailing: {
                switch store.state {
                case .downloading:
                    Button("Cancel Download") { store.cancel() }
                        .controlSize(.small)
                case .verifying:
                    ProgressView().controlSize(.small)
                case .installed:
                    Button("Remove \(title)", systemImage: "trash") { confirmsRemoval = true }
                        .labelStyle(.iconOnly)
                        .help("Remove \(title)…")
                        .disabled(store.isInUse)
                case .notInstalled, .failed:
                    Button("Download (\(store.totalBytes.formatted(.byteCount(style: .file))))") { store.download() }
                        .controlSize(.small)
                }
            }

            if let hint { note(hint).cardNote() }

            switch store.state {
            case .downloading(let received, let total):
                ProgressView(value: Double(received), total: Double(total)) {
                    Text("\(received.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))")
                        .font(.caption)
                        .monospacedDigit()
                }
                .cardNote()
            case .verifying:
                EmptyView()
            case .installed:
                if store.isInUse {
                    note("The model can’t be removed while a job that uses it is waiting or running.")
                        .cardNote()
                }
            case .notInstalled:
                EmptyView()
            case .failed(let reason):
                // The whole reason, in full contrast (LTR-83); the row above keeps one line.
                Text(reason)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .cardNote()
            }

            if let removalError {
                note(removalError)
                    .cardNote()
            }
        }
        .alert("Remove \(title)?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) {
                do { try store.remove() } catch { removalError = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The downloaded model files are deleted from this Mac. A compiled copy that macOS keeps in its own caches may remain. Transcripts and media stay as they are. You can download the model again later.")
        }
    }

    // The status, and the disk use once installed. The Core ML compile cache is the
    // system's; its size is not shown (LTR-76 F2).
    private var summary: String {
        guard let usage = store.diskUsage else { return status }
        return "\(status) · \(usage.formatted(.byteCount(style: .file)))"
    }

    private var statusColor: Color? {
        switch store.state {
        case .installed where !store.isPreparing: .green
        case .failed: .red
        default: nil
        }
    }

    private var status: String {
        switch store.state {
        case .notInstalled: "Not installed"
        case .downloading: "Downloading"
        case .verifying: "Verifying"
        case .installed where store.isPreparing: "Preparing"
        case .installed where store.isPrepared: "Ready"
        case .installed: "Installed, prepared at first use"
        case .failed: "Failed"
        }
    }
}

// A raised card on the Paper ground, the same surface as the main window's (doc-2).
private struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised)
        .surface()
    }
}

// The one row of every page: a wine symbol, a title with an optional secondary line,
// and a trailing control. With `labelsControl` the control carries the title as its
// accessible name, so the visible title is not read a second time.
private struct SettingRow<Subtitle: View, Trailing: View>: View {
    let symbol: String
    let title: String
    var labelsControl = false
    var isHeading = false
    @ViewBuilder let subtitle: Subtitle
    @ViewBuilder let trailing: Trailing
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.emphasis)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fontWeight(.medium)
                    .foregroundStyle(isEnabled ? .primary : .tertiary)
                    .accessibilityHidden(labelsControl)
                    .accessibilityAddTraits(isHeading ? .isHeader : [])
                subtitle
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

extension SettingRow where Subtitle == EmptyView {
    init(symbol: String, title: String, labelsControl: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.init(symbol: symbol, title: title, labelsControl: labelsControl, subtitle: { EmptyView() }, trailing: trailing)
    }
}

// A whole row that acts as one button, with hover and press feedback.
private struct RowButtonStyle: ButtonStyle {
    var inset: CGFloat = 4

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, inset: inset)
    }

    private struct Row: View {
        let configuration: Configuration
        let inset: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(
                    Color.primary.opacity(configuration.isPressed ? 0.1 : isHovered && isEnabled ? 0.05 : 0),
                    in: RoundedRectangle(cornerRadius: 10).inset(by: inset)
                )
                .onHover { isHovered = $0 }
        }
    }
}

private var rowDivider: some View {
    Theme.rule
        .frame(height: 1)
        .padding(.leading, 44)
        .padding(.trailing, 14)
        .accessibilityHidden(true)
}

private extension View {
    // The one page margin, as tall as its content.
    func settingsPage() -> some View {
        padding(20)
            .fixedSize(horizontal: false, vertical: true)
    }

    // Secondary text or progress at the bottom of a card.
    func cardNote() -> some View {
        padding(.horizontal, 14)
            .padding(.bottom, 12)
    }
}

private func note(_ text: String) -> some View {
    Text(text)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
}
