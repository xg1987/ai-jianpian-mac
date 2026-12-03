import AVFoundation

/// Ends an asset read that stops giving samples, as one does when its file is renamed, moved or replaced
/// (by Dropbox, say) partway through: without it the read waits forever. Call `tick()` for each sample.
final class StallGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    private var timer: DispatchSourceTimer?

    init(_ reader: AVAssetReader, after seconds: Double = 15) {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self, weak reader] in
            guard let self else { return }
            self.lock.lock()
            let stalled = Date().timeIntervalSince(self.last) > seconds
            self.lock.unlock()
            if stalled {
                reader?.cancelReading()
                self.stop()
            }
        }
        timer = t
        t.resume()
    }

    func tick() {
        lock.lock()
        last = Date()
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let t = timer
        timer = nil
        lock.unlock()
        t?.cancel()
    }

    deinit { timer?.cancel() }
}
