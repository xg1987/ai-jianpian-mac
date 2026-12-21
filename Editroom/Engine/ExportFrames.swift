// Adapted from Editroom f4c78d0, © 2026 Wonder Assembly LLC (MIT, see LICENSE).
import AVFoundation
import os

/// Whether the compositor is drawing a frame for an export right now.
final class DrawingActivity: @unchecked Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    func begin() { count.withLock { $0 += 1 } }
    func end() { count.withLock { $0 -= 1 } }
    var isBusy: Bool { count.withLock { $0 > 0 } }
}

/// An export's composited frames, in order. macOS sometimes stops handing over frames partway through a long read:
/// the call for the next one never returns, with nothing left to draw and no error. So the reading is done on a
/// thread of its own, and when no frame comes the reader is left behind and a new one carries on from the next
/// frame. A reader that fails is replaced the same way.
final class ExportFrames: @unchecked Sendable {
    /// How long to wait for a frame, in seconds, from each reader in a row that gives none. The last is as long as an
    /// export ever waited, so a slow disk that would have got there still does.
    private static let patience: [Double] = [10, 20, 90]
    /// For the self-test: the reader gets stuck, or fails, once the export has this many frames (`dead`: and so does
    /// every one after it).
    enum Trouble { case stuck, failed, dead }

    /// Restarts in one export before giving up, however many frames came between them.
    private static let mostRestarts = 30
    private static let log = Logger(subsystem: "com.editroom.export", category: "frames")

    /// One reader, and the frames it has read that haven't been taken yet.
    private final class Source: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderVideoCompositionOutput
        let condition = NSCondition()
        var ready: [CMSampleBuffer] = []
        var ended = false
        var error: Error?
        /// Nobody wants its frames any more. Its own thread cancels it: cancelling a reader from another thread in the
        /// middle of a read crashes, and a stuck read may never come back.
        var abandoned = false

        init(reader: AVAssetReader, output: AVAssetReaderVideoCompositionOutput) {
            self.reader = reader
            self.output = output
        }

        func abandon() {
            condition.lock()
            abandoned = true
            ready = []
            condition.broadcast()
            condition.unlock()
        }
    }

    private let built: BuiltTimeline
    private let hdr: Bool
    private let drawing = DrawingActivity()
    private let lock = NSLock()
    private var source: Source?
    private var stopped = false
    private var failure: Error?
    // Only touched by whoever calls `next`.
    private var last: CMTime?
    private var given = 0
    private var fruitless = 0
    private(set) var restarts = 0
    private var trouble: [Int:Trouble]

    /// Why the frames ended early, if they did.
    var error: Error? { lock.withLock { failure } }

    init(built: BuiltTimeline, hdr: Bool, simulated: [Int:Trouble] = [:]) throws {
        self.trouble = simulated
        self.built = built
        self.hdr = hdr
        for case let instruction as TimelineInstruction in built.videoComposition.instructions { instruction.drawing = drawing }
        source = try make(from: nil)
    }

    private func make(from start: CMTime?) throws -> Source {
        let reader = try AVAssetReader(asset: built.composition)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: built.composition.tracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String:
                                hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA])
        output.videoComposition = built.videoComposition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw NSError(domain: "Editroom", code: 2, userInfo: [NSLocalizedDescriptionKey: "Couldn't set up video rendering."]) }
        reader.add(output)
        if let start { reader.timeRange = CMTimeRange(start: start, end: .positiveInfinity) }
        return Source(reader: reader, output: output)
    }

    func start() throws {
        guard let source = lock.withLock({ source }) else { return }
        try run(source)
    }

    private func run(_ source: Source) throws {
        guard source.reader.startReading() else {
            throw source.reader.error ?? NSError(domain: "Editroom", code: 5, userInfo: [NSLocalizedDescriptionKey: "读取视频帧失败。"])
        }
        let thread = Thread {
            let c = source.condition
            while true {
                c.lock()
                // A couple ahead of the encoder, no more: a 4K frame is 33 MB.
                while source.ready.count >= 2, !source.abandoned { c.wait() }
                let over = source.abandoned
                c.unlock()
                if over { break }
                let more = autoreleasepool { () -> Bool in
                    let sample = source.output.copyNextSampleBuffer()
                    c.lock()
                    defer { c.broadcast(); c.unlock() }
                    guard !source.abandoned else { return false }
                    if let sample {
                        source.ready.append(sample)
                    } else {
                        source.error = source.reader.status == .failed
                            ? source.reader.error ?? NSError(domain: "Editroom", code: 5, userInfo: [NSLocalizedDescriptionKey: "读取视频帧失败。"]) : nil
                        source.ended = true
                    }
                    return sample != nil
                }
                if !more { break }
            }
            if source.reader.status == .reading { source.reader.cancelReading() }
        }
        thread.name = "editroom.export.frames"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// No more frames are wanted.
    func stop() {
        let old = lock.withLock { () -> Source? in
            stopped = true
            defer { source = nil }
            return source
        }
        old?.abandon()
    }

    private enum Outcome { case frame(CMSampleBuffer), end, failed(Error), stuck, cancelled }

    /// The next frame, or nil at the end (or if `error` is set, or it was cancelled). `restarted` is called each time a
    /// new reader takes over.
    func next(cancelled: () -> Bool, restarted: () -> Void) -> CMSampleBuffer? {
        while let source = lock.withLock({ source }) {
            var outcome = Outcome.stuck
            if let t = trouble[given] {
                if t != .dead { trouble[given] = nil }
                if t == .failed { outcome = .failed(NSError(domain: "Editroom", code: 5)) }
            } else {
                outcome = take(from: source, patience: Self.patience[min(fruitless, Self.patience.count - 1)], cancelled: cancelled)
            }
            let why: Error
            switch outcome {
            case .frame(let sample):
                let at = CMSampleBufferGetPresentationTimeStamp(sample)
                // A new reader could start on a frame that has gone out already.
                if let last, at <= last { continue }
                last = at
                given += 1
                fruitless = 0
                return sample
            case .end, .cancelled:
                return nil
            case .failed(let error):
                why = error
            case .stuck:
                why = NSError(domain: "Editroom", code: 6, userInfo: [
                    NSLocalizedDescriptionKey: "视频读帧多次超时，请尝试降低分辨率或缩短导出范围。"
                ])
            }
            source.abandon()
            fruitless += 1
            restarts += 1
            guard fruitless < Self.patience.count, restarts <= Self.mostRestarts else { return fail(why) }
            let start = last.map { $0 + built.videoComposition.frameDuration }
            // The last frame was out already: a failure after it changes nothing.
            if let start, start >= built.endTime { return nil }
            Self.log.notice("Restarting video reader at \(self.last?.seconds ?? 0, privacy: .public)s")
            do {
                let fresh = try make(from: start)
                try run(fresh)
                let wanted = lock.withLock { () -> Bool in
                    if !stopped { self.source = fresh }
                    return !stopped
                }
                guard wanted else { fresh.abandon(); return nil }
            } catch {
                return fail(error)
            }
            restarted()
        }
        return nil
    }

    private func fail(_ error: Error) -> CMSampleBuffer? {
        lock.withLock { failure = error }
        return nil
    }

    private func take(from source: Source, patience: Double, cancelled: () -> Bool) -> Outcome {
        let c = source.condition
        var waited = 0.0
        let deadline = ProcessInfo.processInfo.systemUptime + max(180, patience * 2)
        c.lock()
        defer { c.unlock() }
        while true {
            if !source.ready.isEmpty {
                let sample = source.ready.removeFirst()
                c.broadcast()
                return .frame(sample)
            }
            if source.abandoned || cancelled() { return .cancelled }
            if source.ended { return source.error.map { .failed($0) } ?? .end }
            let t0 = ProcessInfo.processInfo.systemUptime
            c.wait(until: Date().addingTimeInterval(0.25))
            // A frame still being drawn is only slow. Counted in small steps, so a Mac that slept doesn't look stalled.
            if drawing.isBusy { waited = 0 } else { waited += min(0.5, ProcessInfo.processInfo.systemUptime - t0) }
            if waited >= patience || ProcessInfo.processInfo.systemUptime >= deadline, source.ready.isEmpty, !source.ended { return .stuck }
        }
    }
}
