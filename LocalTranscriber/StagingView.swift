import AVFoundation
import SwiftUI

// Reads a waiting input's audio for the staging view and the sidebar's Queue rows
// (LTR-106), off the main thread. Nil when the file can't be read: the views then
// show a flat line or leave the length out.
nonisolated enum WaveformLoader {
    // Plenty for an envelope, and keeps a long meeting cheap to scan.
    private static let sampleRate = 4000.0

    static func duration(of url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(time)
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    // Every audio track mixed to one channel (a recording keeps app audio and the
    // microphone apart), decoded in chunks into `bins` normalized peaks.
    static func peaks(of url: URL, bins: Int) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
              let seconds = await duration(of: url),
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
        ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var peaks = WaveformPeaks(binCount: bins, totalFrames: Int(seconds * sampleRate))
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                return nil
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length >= MemoryLayout<Float>.size else { continue }
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            let status = chunk.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            if status == kCMBlockBufferNoErr { peaks.add(chunk) }
        }
        return reader.status == .completed ? peaks.normalized : nil
    }
}

// The staging view's player (LTR-106): Play/Pause, the time, a waveform to click or
// drag through, the length, and the recording's bookmarks as wine ticks. It loads its
// input's audio into the window's one player; the window stops it when the selection
// leaves the input. Space plays and pauses unless the title is being typed.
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

    private var owns: Bool { player.itemID == playerID }
    private var isReady: Bool { owns && player.isReady }
    private var duration: Double { isReady ? player.duration : 0 }
    private var time: Double { dragFraction.map { $0 * duration } ?? (isReady ? player.currentTime : 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: owns && player.isPlaying ? "pause.fill"
                          : (owns && player.hasFinished ? "arrow.counterclockwise" : "play.fill"))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut(spaceToggles ? KeyboardShortcut(.space, modifiers: []) : nil)
                .disabled(!isReady)
                .help(owns && player.isPlaying ? "Pause (Space)" : "Play (Space)")
                .accessibilityLabel(owns && player.isPlaying ? "Pause" : "Play")

                Text(TimestampFormat.string(time))
                    .frame(minWidth: 40, alignment: .trailing)

                scrubber

                Text(isReady ? TimestampFormat.string(duration) : TimestampFormat.unavailable)
                    .frame(minWidth: 40, alignment: .leading)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            // The play glyph lines up with the title, as in the Review view's player.
            .padding(.leading, -6)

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
        .frame(height: 40)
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
        let quiet = GraphicsContext.Shading.color(Theme.secondaryWave.opacity(0.45))
        let wine = GraphicsContext.Shading.color(Theme.wine)
        if let peaks, peaks.contains(where: { $0 > 0 }) {
            let step = size.width / CGFloat(peaks.count)
            let barWidth = max(step * 0.6, 1)
            for (index, peak) in peaks.enumerated() {
                let x = CGFloat(index) * step
                let height = max(CGFloat(peak) * (size.height - 8), 2)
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
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: 2, height: 6), cornerRadius: 1), with: wine)
            }
        }
        // The playhead, once something has played or been chosen.
        if played > 0 {
            context.fill(Path(CGRect(x: playedX - 0.5, y: 2, width: 1, height: size.height - 4)), with: wine)
        }
    }
}
