import SwiftUI

// Live (LTR-125): speak, and read your own words as they are recognized. Before Start one
// centred choice, the language; then the controls on top and, under one hairline, large
// text in a narrow column. No bottom bar (doc-2, section 6).
struct LiveView<Messages: View>: View {
    typealias Menu = (recent: [TranscriptionLanguage], others: [TranscriptionLanguage])

    let live: LiveSession
    let recorder: Recorder
    let menu: Menu
    @Binding var language: TranscriptionLanguage?
    // Why nothing can start now, when another recording or the folder is in the way.
    let blocked: String?
    let start: () -> Void
    let customize: () -> Void
    // The recorder's errors and notices.
    @ViewBuilder let messages: Messages

    var body: some View {
        if live.isActive { session } else { opening }
    }

    // MARK: before Start

    private var opening: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text("Speak and read along")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Your words appear as you speak using Apple Speech and your microphone. Stop saves the transcript with its audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                languageMenu
                Button("Start", action: start)
                    .primaryAction()
                    .buttonBorderShape(.roundedRectangle(radius: 10))
                    .disabled(live.readiness != .ready || blocked != nil || recorder.unsavedRecording != nil)
            }
            .controlSize(.large)
            // Room for two lines, also when it is empty, so nothing above it moves.
            readiness
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minHeight: 32, alignment: .top)
            messages
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 480, maxHeight: .infinity)
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
    }

    private var languageMenu: some View {
        SwiftUI.Menu(language?.title ?? "Choose Language") {
            languagePicker(menu.recent)
            if !menu.recent.isEmpty { Divider() }
            languagePicker(menu.others)
            Divider()
            Button("Customize Languages…", action: customize)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .fixedSize()
        .accessibilityLabel("Language you speak")
        .accessibilityValue(language?.title ?? "Not chosen")
    }

    private func languagePicker(_ languages: [TranscriptionLanguage]) -> some View {
        Picker("Language", selection: $language) {
            ForEach(languages) { Text($0.title).tag(TranscriptionLanguage?.some($0)) }
        }
        .labelsHidden()
        .pickerStyle(.inline)
    }

    @ViewBuilder
    private var readiness: some View {
        if let blocked {
            Text(blocked)
        } else {
            switch live.readiness {
            case .none:
                EmptyView()
            case .ready:
                if let tip = TranscriptionLanguage.liveTip(for: language, cohereSupports: CohereTranscriptionService.supports) {
                    Text(tip)
                }
            case .checking:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Checking \(language?.title ?? "language")…")
                }
            case .downloading(let fraction):
                HStack(spacing: 8) {
                    ProgressView(value: min(max(fraction, 0), 1))
                        .tint(Theme.wine)
                        .frame(width: 120)
                        .controlSize(.small)
                    Text("Downloading \(language?.title ?? "language")… \(fraction, format: .percent.precision(.fractionLength(0)))")
                        .monospacedDigit()
                }
            case .failed(let reason):
                VStack(spacing: 6) {
                    Text("\(language?.title ?? "This language") couldn’t be prepared: \(RecordingMessage.sentence(reason))")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { Task { await live.prepare(language) } }
                        .controlSize(.small)
                }
            }
        }
    }

    // MARK: while it runs

    private var session: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    clock
                    status
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                if case .recording = recorder.state {
                    BookmarkButton(recorder: recorder)
                    StopButton(recorder: recorder)
                }
            }
            .frame(minHeight: 36)
            .padding(.horizontal, TranscriptReviewView.inset)
            .padding(.vertical, 10)
            // Only when the recording could not be saved: what happened, and the way out.
            if recorder.unsavedRecording != nil {
                messages
                    .padding(.horizontal, TranscriptReviewView.inset)
                    .padding(.bottom, 10)
            }
            Theme.rule.frame(height: 1).accessibilityHidden(true)
            Teleprompter(paragraphs: live.text.paragraphs, isListening: live.flow.phase == .listening && live.flow.text == .following)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var clock: some View {
        if case .recording(let since) = recorder.state {
            HStack(spacing: 6) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text(since, style: .timer)
                    .font(.title3.bold().monospacedDigit())
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Recording")
        } else if recorder.unsavedRecording != nil {
            Text("Not saved yet").font(.title3.bold())
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(live.flow.phase == .starting ? "Starting…" : "Saving…")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if live.flow.text == .lost {
            Text("Live text stopped. Recording continues; Stop sends it to the Queue.")
                .foregroundStyle(.orange)
        } else if recorder.silenceWarning != nil {
            Text("No sound from the microphone. Check that it isn’t muted.")
                .foregroundStyle(.orange)
        } else {
            Text(ReviewDisplay.metadataLine([live.language?.title, "Apple Speech", recorder.lastBookmark?.label]))
        }
    }
}

// The live text. It follows the last line until the user scrolls up, as Review follows
// playback; Jump to Live, or scrolling back to the end, follows it again.
private struct Teleprompter: View {
    let paragraphs: [LiveTranscript.Paragraph]
    let isListening: Bool

    private static let end = "end"
    private static let column = 640.0
    @State private var following = true
    @State private var isAtEnd = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { viewport in
            // The last line stays above the lower third, where the eyes are.
            let room = viewport.size.height * 0.35
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            if paragraphs.isEmpty, isListening {
                                Text("Listening…").foregroundStyle(.tertiary)
                            }
                            ForEach(paragraphs) { Text(Self.styled($0)) }
                        }
                        .font(.system(size: 26))
                        .lineSpacing(9)
                        .frame(maxWidth: Self.column, alignment: .leading)
                        .padding(.horizontal, TranscriptReviewView.inset)
                        .padding(.top, 32)
                        Color.clear.frame(height: room).id(Self.end)
                    }
                    .frame(maxWidth: .infinity)
                }
                .onScrollGeometryChange(for: Bool.self) {
                    $0.visibleRect.maxY >= $0.contentSize.height - 60
                } action: { _, atEnd in
                    isAtEnd = atEnd
                }
                // Only a new line changes the height, so the text rests between lines.
                .onScrollGeometryChange(for: Double.self) { $0.contentSize.height } action: { _, _ in
                    if following { follow(proxy) }
                }
                // .interacting and .decelerating are the user's own scrolling (see Review).
                .onScrollPhaseChange { old, new in
                    if new == .interacting || new == .decelerating {
                        following = false
                    } else if new == .idle, old == .interacting || old == .decelerating {
                        following = isAtEnd
                    }
                }
                .overlay(alignment: .bottom) {
                    if !following, !isAtEnd {
                        Button {
                            following = true
                            follow(proxy)
                        } label: {
                            Label("Jump to Live", systemImage: "arrow.down.to.line")
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 10)
                        .help("Scroll to the words being spoken and follow them again")
                    }
                }
            }
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(Self.end, anchor: .bottom) }
    }

    // One text, so settled and changing words share their lines and only differ in color.
    private static func styled(_ paragraph: LiveTranscript.Paragraph) -> AttributedString {
        var changing = AttributedString(paragraph.changing)
        changing.foregroundColor = .secondary
        return AttributedString(paragraph.settled) + changing
    }
}
