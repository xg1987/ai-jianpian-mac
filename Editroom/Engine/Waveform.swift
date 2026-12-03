import Foundation

struct Waveform {
    let peaksPerSecond: Double
    /// Loudest of all channels, for drawing.
    let peaks: [Float]
    /// The first two channels on their own, for left and right meters (the same for mono).
    let left: [Float]
    let right: [Float]
    /// Average loudness (RMS) of each stretch, for drawing: shows the shape of dense music
    /// better than the very top of each peak.
    let rms: [Float]
}

enum WaveformFile {
    // MARK: Cache file: "ERWF", version, peaks per second, count, then peaks, left, right, rms as Float32.

    private static let magic: UInt32 = 0x4657_5245 // "ERWF"
    private static let version: UInt32 = 1

    static func save(_ wf: Waveform, to url: URL) throws {
        var d = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(magic); put(version); put(wf.peaksPerSecond); put(UInt32(wf.peaks.count))
        for arr in [wf.peaks, wf.left, wf.right, wf.rms] {
            guard arr.count == wf.peaks.count else { throw CocoaError(.fileWriteUnknown) }
            arr.withUnsafeBytes { d.append(contentsOf: $0) }
        }
        try d.write(to: url, options: .atomic)
    }

    static func load(_ url: URL) -> Waveform? {
        guard let d = try? Data(contentsOf: url), d.count >= 20 else { return nil }
        return d.withUnsafeBytes { raw -> Waveform? in
            guard raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == magic,
                  raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == version else { return nil }
            let pps = raw.loadUnaligned(fromByteOffset: 8, as: Double.self)
            let n = Int(raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self))
            guard pps.isFinite, pps > 0, n > 0, d.count == 20 + n * 4 * 4 else { return nil }
            func array(_ k: Int) -> [Float] {
                [Float](unsafeUninitializedCapacity: n) { buf, count in
                    _ = memcpy(buf.baseAddress!, raw.baseAddress! + 20 + k * n * 4, n * 4)
                    count = n
                }
            }
            return Waveform(peaksPerSecond: pps, peaks: array(0), left: array(1), right: array(2), rms: array(3))
        }
    }
}
