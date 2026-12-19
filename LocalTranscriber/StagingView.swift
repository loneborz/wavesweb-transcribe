import SwiftUI

// The staging view's hero (LTR-106): a tall waveform to click or drag through, with
// played bars in wine, the rest quiet, a wine playhead needle and the recording's
// bookmarks as wine ticks; below it a centered transport (Play/Pause, time / length).
// It loads its input's audio into the window's one player; the window stops it when
// the selection leaves the input. Space plays and pauses unless the title is edited.
struct WaveformPlayer: View {
    let url: URL
    // The player's item id for this input.
    let playerID: String
    let player: AudioReviewPlayer
    let bookmarks: [Double]
    let spaceToggles: Bool

    private static let bins = 160
    @State private var peaks: [Float]?
    // Where a drag is, as a fraction of the width; the seek happens on release.
    @State private var dragFraction: Double?
    @State private var isPlayHovered = false

    private var owns: Bool { player.itemID == playerID }
    private var isReady: Bool { owns && player.isReady }
    private var isPlaying: Bool { owns && player.isPlaying }
    private var duration: Double { isReady ? player.duration : 0 }
    private var time: Double { dragFraction.map { $0 * duration } ?? (isReady ? player.currentTime : 0) }

    var body: some View {
        VStack(spacing: 14) {
            scrubber
                // Tall when the window allows, never clipping at its minimum height.
                .frame(minHeight: 48, idealHeight: 140, maxHeight: 140)
            transport
            if owns, case .unavailable(let availability) = player.phase, let statement = availability.statement {
                Label(statement, systemImage: "speaker.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if owns, let error = player.playbackError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .task(id: playerID) {
            peaks = nil
            dragFraction = nil
            async let decoded = WaveformLoader.peaks(of: url, bins: Self.bins)
            await player.preview(url, id: playerID)
            let result = await decoded
            if !Task.isCancelled { peaks = result }
        }
    }

    private var transport: some View {
        HStack(spacing: 12) {
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : (owns && player.hasFinished ? "arrow.counterclockwise" : "play.fill"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isReady ? Theme.wine : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.primary.opacity(isPlayHovered && isReady ? 0.1 : 0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isPlayHovered = $0 }
            .keyboardShortcut(spaceToggles ? KeyboardShortcut(.space, modifiers: []) : nil)
            .disabled(!isReady)
            .help(isPlaying ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(isPlaying ? "Pause" : "Play")

            Text("\(TimestampFormat.string(time)) / \(isReady ? TimestampFormat.string(duration) : TimestampFormat.unavailable)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var scrubber: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let played = duration > 0 ? min(max(time / duration, 0), 1) : 0
            WaveformCanvas(peaks: peaks, played: played, bookmarks: bookmarks, duration: duration, showsNeedle: isReady)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isReady else { return }
                        dragFraction = min(max(value.location.x / width, 0), 1)
                    }
                    .onEnded { value in
                        guard isReady else { return }
                        player.seek(to: min(max(value.location.x / width, 0), 1) * duration)
                        dragFraction = nil
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(TimestampFormat.string(time)) of \(TimestampFormat.string(duration))")
        .accessibilityAdjustableAction { direction in
            guard isReady else { return }
            player.seek(to: player.currentTime + (direction == .increment ? 5 : -5))
        }
    }
}

// A waveform's bars (LTR-106): up to `played` in wine, the rest quiet; a flat line
// while decoding or when the audio can't be read or is silent. Bookmarks are short
// wine ticks at the top; the needle marks the playhead.
struct WaveformCanvas: View {
    let peaks: [Float]?
    let played: Double
    var bookmarks: [Double] = []
    var duration: Double = 0
    var showsNeedle = false

    var body: some View {
        Canvas { context, size in draw(in: &context, size: size) }
            .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let mid = size.height / 2
        let playedX = size.width * played
        let quiet = GraphicsContext.Shading.color(Theme.secondaryWave.opacity(0.4))
        let wine = GraphicsContext.Shading.color(Theme.wine)
        // Room above for the bookmark ticks.
        let barArea = max(size.height - 16, 2)
        if let peaks, peaks.contains(where: { $0 > 0 }) {
            let step = size.width / CGFloat(peaks.count)
            let barWidth = max(step * 0.6, 1)
            for (index, peak) in peaks.enumerated() {
                let x = CGFloat(index) * step
                let height = max(CGFloat(peak) * barArea, 2)
                let bar = Path(roundedRect: CGRect(x: x + (step - barWidth) / 2, y: mid - height / 2, width: barWidth, height: height),
                               cornerRadius: barWidth / 2)
                context.fill(bar, with: x + step / 2 <= playedX ? wine : quiet)
            }
        } else {
            context.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)), with: quiet)
            context.fill(Path(CGRect(x: 0, y: mid - 0.5, width: playedX, height: 1)), with: wine)
        }
        if duration > 0 {
            for seconds in bookmarks where seconds >= 0 && seconds <= duration {
                let x = size.width * seconds / duration
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: 2, height: 7), cornerRadius: 1), with: wine)
            }
        }
        if showsNeedle {
            let x = min(max(playedX, 1), size.width - 1)
            context.fill(Path(roundedRect: CGRect(x: x - 1, y: 4, width: 2, height: size.height - 8), cornerRadius: 1), with: wine)
        }
    }
}

// A job on its own page (LTR-106), laid out as the staging view: its title and one
// metadata line; then a calm center with the dimmed waveform (the recognized part in
// wine), the stage, a wine progress bar, the elapsed time and the job's own actions.
struct TranscribingView: View {
    let job: TranscriptionJob
    // The library folder the transcript goes to, when not the top level.
    let folderName: String?
    let actions: ProcessingActions
    let nextWaiting: (() -> Void)?

    @State private var peaks: [Float]?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(job.title)
                    .font(.title3.bold())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Text(ReviewDisplay.metadataLine([job.languageTitle, job.engine.title, folderName]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, TranscriptReviewView.inset)
            .padding(.top, 12)

            VStack(spacing: 14) {
                Spacer(minLength: 12)
                WaveformCanvas(peaks: peaks, played: job.progress?.coverage ?? 0)
                    .opacity(0.6)
                    .frame(minHeight: 40, idealHeight: 110, maxHeight: 110)
                status
                jobActions
                Spacer(minLength: 12)
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: job.id) {
            peaks = nil
            if case .file(let url) = job.source {
                let result = await WaveformLoader.peaks(of: url, bins: 160)
                if !Task.isCancelled { peaks = result }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        VStack(spacing: 8) {
            Text(job.stage)
                .font(.headline)
                .foregroundStyle(job.isFailure ? Color.red : Color.primary)
            switch job.state {
            case .waiting:
                Text("Starts when the job before it is done.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .transcribing:
                Group {
                    if let progress = job.progress {
                        ProgressView(value: progress.coverage)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                .controlSize(.small)
                .tint(Theme.wine)
                .frame(maxWidth: 320)
                .accessibilityLabel("Transcription progress")
                HStack(spacing: 10) {
                    if let startedAt = job.startedAt {
                        TimelineView(.periodic(from: startedAt, by: 1)) { context in
                            Text("Elapsed \(TimestampFormat.string(context.date.timeIntervalSince(startedAt)))")
                        }
                    }
                    if let progress = job.progress {
                        Text("·").accessibilityHidden(true)
                        Text("\(TimestampFormat.string(progress.position)) / \(TimestampFormat.string(progress.total)) recognized")
                            .help("Audio recognized so far. This is coverage of the audio, not an estimate of the time left.")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            case .failed(let stage, let reason):
                message("\(stage.failureTitle): \(reason)", color: .red)
                if job.replacing != nil { message("The current transcript is unchanged.", color: .secondary) }
            case .cancelled:
                message(job.replacing == nil ? "Nothing was saved; Retry starts again from the beginning."
                    : "The current transcript is unchanged; Retry starts again from the beginning.", color: .secondary)
            case .complete(let transcript, let processingDuration):
                message(MetricsFormat.completion(for: transcript, processingDuration: processingDuration), color: .secondary)
                if job.savedTranscriptURL == nil, let saveError = job.saveError {
                    message("Not saved: \(saveError)", color: .red)
                    if job.replacing != nil { message("The current transcript is unchanged.", color: .secondary) }
                }
                if let warning = job.sidecarWarning {
                    message(warning, color: .orange)
                }
            }
        }
        .multilineTextAlignment(.center)
    }

    private func message(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .textSelection(.enabled)
            .lineLimit(6)
            .fixedSize(horizontal: false, vertical: true)
    }

    // Centred under the status, as in the staging view: the job's own actions, then the
    // way to the next waiting input. What moves the job on is the primary one.
    private var jobActions: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if job.status.canDismiss {
                    Button("Dismiss") { actions.dismiss(job) }
                        .help("Remove this job from the queue")
                }
                if job.status.canCancel {
                    Button("Cancel") { actions.cancel(job) }
                        .disabled(job.cancelRequested)
                        .help("Stop transcribing. Nothing is saved.")
                }
                if case .complete = job.state {
                    Button("Copy") { _ = actions.copy(job) }
                        .help("Copy transcript as Markdown")
                    if job.saveError != nil, job.savedTranscriptURL == nil {
                        Button("Save Transcript…") { actions.save(job) }
                            .primaryAction()
                    }
                }
                if job.canRetry {
                    Button("Retry") { actions.retry(job) }
                        .primaryAction()
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: 10))
            .controlSize(.large)
            if let nextWaiting {
                Button("Next waiting", action: nextWaiting)
                    .buttonStyle(QuietButtonStyle())
                    .help("Choose the language for the next waiting item")
            }
        }
        .padding(.top, 4)
    }
}

// The staging view's title (LTR-106): editorial type, flush with the metadata, with a
// faint fill on hover and while editing so it reads as editable without a box.
// Return only ends editing; a blank title keeps the placeholder's name (LTR-105).
struct StagingTitleField: View {
    @Binding var title: String
    let placeholder: String
    var isFocused: FocusState<Bool>.Binding
    @State private var isHovered = false

    var body: some View {
        TextField("Title", text: $title, prompt: Text(placeholder))
            .textFieldStyle(.plain)
            .font(.title3.bold())
            .lineLimit(1)
            .focused(isFocused)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(isFocused.wrappedValue ? 0.06 : (isHovered ? 0.04 : 0))))
            // The text stays flush with the metadata below.
            .padding(.horizontal, -6)
            .onHover { isHovered = $0 }
            .help("Optional title. Leave blank to keep “\(placeholder)”.")
            .accessibilityLabel("Title")
    }
}
