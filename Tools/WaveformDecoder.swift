import AVFoundation
import Accelerate
import Foundation

/// Decode exactly one track per process. A CoreMedia abort here cannot terminate the editor.
@main
enum WaveformDecoder {
    static func main() async {
        let owner = getppid()
        guard owner > 1 else { exit(1) }
        let lifetime = DispatchSource.makeProcessSource(identifier: owner, eventMask: .exit, queue: .global())
        lifetime.setEventHandler { exit(1) }
        lifetime.resume()
        defer { lifetime.cancel() }
        var args = Array(CommandLine.arguments.dropFirst())
        let retry = args.first == "--retry"
        if retry { args.removeFirst() }
        guard args.count == 4 || args.count == 6,
              let id = CMPersistentTrackID(args[1]),
              let rate = Double(args[2]), rate.isFinite, rate > 0, rate <= 200 else { exit(2) }
        let source = AVURLAsset(url: URL(fileURLWithPath: args[0]))
        guard let tracks = try? await source.loadTracks(withMediaType: .audio),
              let track = tracks.first(where: { $0.trackID == id }) else { exit(1) }
        var range: CMTimeRange?
        if args.count == 6 {
            guard let start = Double(args[4]), start.isFinite, start >= 0,
                  let duration = Double(args[5]), duration.isFinite, duration > 0 else { exit(2) }
            range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48000),
                                duration: CMTime(seconds: duration, preferredTimescale: 48000))
        }
        var result: Waveform?
        if retry, tracks.count == 1, let span = try? await track.load(.timeRange), span.start == .zero {
            // An independent file decoder avoids repeating a CoreMedia offline-mixer failure.
            result = readAudioFile(source.url, rate: rate, range: range, trackEnd: span.end.seconds)
        }
        if result == nil {
            result = read(asset: source, track: track, peaksPerSecond: rate, timeRange: range)
        }
        guard let result else { exit(1) }
        do { try WaveformFile.save(result, to: URL(fileURLWithPath: args[3])) }
        catch { exit(1) }
    }

    // MARK: Reading

    /// Decodes the sound once and sums it into short stretches. The sums use Accelerate's vector
    /// routines, so they run at full speed whatever the build settings.
    static func read(asset: AVAsset, track: AVAssetTrack, peaksPerSecond: Double = 200, timeRange: CMTimeRange? = nil) -> Waveform? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        if let timeRange { reader.timeRange = timeRange }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        let stall = StallGuard(reader)
        defer { stall.stop() }

        var buckets = Buckets(peaksPerSecond: peaksPerSecond)
        var samples = [Float]()
        while let sample = output.copyNextSampleBuffer() {
            stall.tick()
            guard let block = CMSampleBufferGetDataBuffer(sample),
                  let fmt = CMSampleBufferGetFormatDescription(sample),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee else { continue }
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            let frames = count / channels
            guard frames > 0 else { continue }
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: raw.baseAddress!)
            }
            samples.withUnsafeBufferPointer { buffer in
                buckets.append(buffer.baseAddress!, frames: frames, channels: channels, sampleRate: asbd.mSampleRate)
            }
        }
        return reader.status == .completed ? buckets.waveform : nil
    }

    private static func readAudioFile(_ url: URL, rate: Double, range: CMTimeRange?, trackEnd: Double) -> Waveform? {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true),
              trackEnd.isFinite, trackEnd > 0 else { return nil }
        let format = file.processingFormat
        let start = range?.start.seconds ?? 0
        let end = min(range?.end.seconds ?? trackEnd, trackEnd)
        guard end > start, format.sampleRate > 0, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384) else { return nil }
        file.framePosition = AVAudioFramePosition((start * format.sampleRate).rounded())
        let endFrame = min(file.length, AVAudioFramePosition((end * format.sampleRate).rounded()))
        var buckets = Buckets(peaksPerSecond: rate)
        while file.framePosition < endFrame {
            let frames = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), endFrame - file.framePosition))
            do { try file.read(into: buffer, frameCount: frames) } catch { return nil }
            guard buffer.frameLength > 0, let pcm = buffer.floatChannelData else { return nil }
            buckets.append(pcm[0], frames: Int(buffer.frameLength), channels: Int(format.channelCount), sampleRate: format.sampleRate)
        }
        return buckets.waveform
    }

    private struct Buckets {
        let peaksPerSecond: Double
        var peaks: [Float] = [], left: [Float] = [], right: [Float] = [], rms: [Float] = []
        var peak: Float = 0, l: Float = 0, r: Float = 0, squares: Float = 0, fill = 0.0
        var loudest = [Float]()

        var waveform: Waveform? {
            guard !peaks.isEmpty else { return nil }
            return Waveform(peaksPerSecond: peaksPerSecond, peaks: peaks, left: left, right: right, rms: rms)
        }

        mutating func append(_ src: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Double) {
            let framesPerBucket = sampleRate / peaksPerSecond
            if loudest.count < frames { loudest = [Float](repeating: 0, count: frames) }
            loudest.withUnsafeMutableBufferPointer { buffer in
                let dst = buffer.baseAddress!
                vDSP_vabs(src, vDSP_Stride(channels), dst, 1, vDSP_Length(frames))
                for ch in 1..<channels {
                    vDSP_vmaxmg(src + ch, vDSP_Stride(channels), dst, 1, dst, 1, vDSP_Length(frames))
                }
                let rightChannel = min(1, channels - 1)
                var pos = 0
                while pos < frames {
                    let need = max(1, Int((framesPerBucket - fill).rounded(.up)))
                    let take = min(need, frames - pos)
                    let n = vDSP_Length(take)
                    var v: Float = 0
                    vDSP_maxv(dst + pos, 1, &v, n); peak = max(peak, v)
                    vDSP_svesq(dst + pos, 1, &v, n); squares += v
                    vDSP_maxmgv(src + pos * channels, vDSP_Stride(channels), &v, n); l = max(l, v)
                    vDSP_maxmgv(src + pos * channels + rightChannel, vDSP_Stride(channels), &v, n); r = max(r, v)
                    fill += Double(take)
                    pos += take
                    if fill >= framesPerBucket - 1e-6 {
                        peaks.append(peak)
                        rms.append((squares / Float(max(1, fill))).squareRoot())
                        left.append(l)
                        right.append(r)
                        peak = 0; l = 0; r = 0; squares = 0
                        fill -= framesPerBucket
                    }
                }
            }
        }
    }
}
