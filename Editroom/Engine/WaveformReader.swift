import AVFoundation
import Foundation

enum WaveformReader {
    // All windows share this queue. Duplicate full-file requests recheck the disk cache when their turn comes.
    private static let queue = DispatchQueue(label: "editroom.waveforms", qos: .utility)
    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIJianpianMac/Waveforms", isDirectory: true)
    }

    static func cacheURL(for source: URL) -> URL {
        folder.appendingPathComponent(ReverseAudio.cacheName(for: source) + ".wave")
    }

    static func read(url: URL, trackID: CMPersistentTrackID, peaksPerSecond: Double = 200,
                     timeRange: CMTimeRange? = nil) async -> Waveform? {
        await withCheckedContinuation { continuation in
            queue.async {
                let cache = timeRange == nil && peaksPerSecond == 200 ? cacheURL(for: url) : nil
                if let cache, let saved = WaveformFile.load(cache) {
                    continuation.resume(returning: saved)
                    return
                }
                let result = decode(url, trackID: trackID, rate: peaksPerSecond, range: timeRange)
                if let result, let cache, cache == cacheURL(for: url) {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try? WaveformFile.save(result, to: cache)
                }
                continuation.resume(returning: result)
            }
        }
    }

    private static func decode(_ url: URL, trackID: CMPersistentTrackID, rate: Double, range: CMTimeRange?) -> Waveform? {
        guard let tool = Bundle.main.url(forAuxiliaryExecutable: "WaveformDecoder") else { return nil }
        let result = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wave")
        defer { try? FileManager.default.removeItem(at: result) }
        var args = [url.path, String(trackID), String(rate), result.path]
        if let range { args += [String(range.start.seconds), String(range.duration.seconds)] }
        // A system decoder can abort instead of returning an error. Retry a crashed worker once in a new process.
        for attempt in 0..<2 {
            let child = Process()
            child.executableURL = tool
            child.arguments = attempt == 0 ? args : ["--retry"] + args
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = FileHandle.nullDevice
            do { try child.run() } catch { return nil }
            child.waitUntilExit()
            if child.terminationReason == .exit, child.terminationStatus == 0 {
                return WaveformFile.load(result)
            }
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        }
        return nil
    }
}
