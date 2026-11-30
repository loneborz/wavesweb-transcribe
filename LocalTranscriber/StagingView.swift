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
            Canvas { context, size in
                draw(in: &context, size: size, played: played)
            }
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

    // Bars to the playhead in wine, the rest quiet; a flat line while decoding or when
    // the audio can't be read or is silent.
    private func draw(in context: inout GraphicsContext, size: CGSize, played: Double) {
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
        // Bookmarks: short wine ticks at the top edge.
        if duration > 0 {
            for seconds in bookmarks where seconds >= 0 && seconds <= duration {
                let x = size.width * seconds / duration
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: 2, height: 7), cornerRadius: 1), with: wine)
            }
        }
        // The playhead needle, whenever the audio is ready.
        if isReady {
            let x = min(max(playedX, 1), size.width - 1)
            context.fill(Path(roundedRect: CGRect(x: x - 1, y: 4, width: 2, height: size.height - 8), cornerRadius: 1), with: wine)
        }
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
