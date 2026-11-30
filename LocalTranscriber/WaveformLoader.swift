import AVFoundation
import Foundation

// Reads a waiting input's audio for the staging view and the sidebar's Queue rows
// (LTR-106), off the main thread. Nil when the file can't be read: the views then
// show a flat line or leave the length out.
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
