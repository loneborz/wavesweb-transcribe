import Accelerate
import AVFoundation
import Foundation

// Reads a waiting input's audio for the staging view and the sidebar's Queue rows
// (LTR-106), off the main thread. Nil when the file can't be read: the views then
// show a flat line or leave the length out. Also measures how loud the player plays a
// file (LTR-34).
nonisolated enum WaveformLoader {
    // Plenty for an envelope, and keeps a long meeting cheap to scan. AVFoundation
    // accepts 8–192 kHz only: anything lower throws an Objective-C exception that
    // Swift can't catch and the app aborts (LTR-106).
    static let sampleRate = 8000.0

    static func duration(of url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(time)
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    // Every audio track mixed to one channel (a recording keeps app audio and the
    // microphone apart), decoded in chunks into `bins` normalized peaks.
    static func peaks(of url: URL, bins: Int) async -> [Float]? {
        guard let seconds = await duration(of: url) else { return nil }
        var peaks = WaveformPeaks(binCount: bins, totalFrames: Int(seconds * sampleRate))
        let tracks = await decode(url, settings: [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1]) { samples, _ in
            peaks.add(samples)
        }
        return tracks == nil ? nil : peaks.normalized
    }

    // The volume that makes a quiet file comfortable to listen to, for the player only
    // (LTR-34); nil when it is played as it is.
    static func leveling(of url: URL) async -> AVAudioMix? {
        var windows: [PlaybackLevel.Window] = []
        var peak: Float = 0, squares: Float = 0, count = 0
        // At the file's own rate and channels: a lower rate would miss peaks.
        let tracks = await decode(url, settings: [:]) { samples, format in
            guard let base = samples.baseAddress else { return }
            let size = max(Int(format.mSampleRate * PlaybackLevel.window) * Int(format.mChannelsPerFrame), 1)
            var index = 0
            while index < samples.count {
                let length = min(size - count, samples.count - index)
                var loudest: Float = 0, sum: Float = 0
                vDSP_maxmgv(base + index, 1, &loudest, vDSP_Length(length))
                vDSP_svesq(base + index, 1, &sum, vDSP_Length(length))
                peak = max(peak, loudest)
                squares += sum
                count += length
                index += length
                if count == size {
                    windows.append(.init(peak: peak, meanSquare: squares / Float(size)))
                    (peak, squares, count) = (0, 0, 0)
                }
            }
        }
        if count > 0 { windows.append(.init(peak: peak, meanSquare: squares / Float(count))) }
        guard let tracks, let curve = PlaybackLevel.curve(windows) else { return nil }

        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(curve[0], at: .zero)
            for index in windows.indices where curve[index] != curve[index + 1] {
                parameters.setVolumeRamp(
                    fromStartVolume: curve[index], toEndVolume: curve[index + 1],
                    timeRange: CMTimeRange(
                        start: CMTime(seconds: Double(index) * PlaybackLevel.window, preferredTimescale: 600),
                        duration: CMTime(seconds: PlaybackLevel.window, preferredTimescale: 600)))
            }
            return parameters
        }
        return mix
    }

    // Decodes the mix of all audio tracks in chunks of interleaved samples. Returns the
    // tracks; nil when the file can't be read to its end or the task was cancelled.
    private static func decode(
        _ url: URL, settings: [String: Any],
        each: (UnsafeBufferPointer<Float>, AudioStreamBasicDescription) -> Void
    ) async -> [AVAssetTrack]? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm.merging(settings) { $1 })
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                return nil
            }
            guard let format = buffer.formatDescription?.audioStreamBasicDescription else { continue }
            try? buffer.withAudioBufferList { buffers, _ in
                for buffer in buffers { each(UnsafeBufferPointer(buffer), format) }
            }
        }
        return reader.status == .completed ? tracks : nil
    }
}
