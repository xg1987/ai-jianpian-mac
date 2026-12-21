import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// A seekable preview of each standard video. One entry per decoded picture, indexed by its
/// presentation time. In particular, a screen recording can hold a single frame for seconds.
/// Inventing a constant frame rate here would show the next picture before it actually starts.
@MainActor
final class ScrubCache {
    nonisolated static let maxSide = 1920.0

    struct Store {
        let data: Data
        let ranges: [Range<Int>]
        let times: [Double]

        /// Forward playback includes a sample at its start. Reverse playback needs the
        /// sample ending at the boundary, just like ReverseFrames.frame(before:limit:).
        func index(at time: Double, backwards: Bool = false) -> Int {
            var lo = 0, hi = times.count
            let t = time + (backwards ? -1e-6 : 1e-6)
            while lo < hi {
                let mid = (lo + hi) / 2
                if times[mid] <= t { lo = mid + 1 } else { hi = mid }
            }
            return max(0, lo - 1)
        }
    }

    /// Page by source time, not whole movies. A trim at minute 40 should be ready
    /// without decoding the first 39 minutes, or keeping the whole recording mapped.
    private nonisolated static let span = 4.0
    private struct Page: Hashable {
        let asset: UUID
        let number: Int
    }
    private struct Source: Equatable {
        let url: URL
        let duration: Double
        let generation = UUID()
    }
    private var sources: [UUID: Source] = [:]
    private var pages: [Page: Store] = [:]
    private var recent: [Page] = []
    private var queue: [Page] = []
    private var working: Page?
    private var failed = Set<Page>()
    private var lastImage: (page: Page, index: Int, image: CIImage)?

    func register(_ id: UUID, url: URL, duration: Double) {
        forget(id)
        guard duration.isFinite, duration > 0 else { return }
        sources[id] = Source(url: url, duration: duration)
    }

    func forget(_ id: UUID) {
        sources[id] = nil
        if lastImage?.page.asset == id { lastImage = nil }
        for page in recent where page.asset == id { pages[page] = nil }
        recent.removeAll { $0.asset == id }
        queue.removeAll { $0.asset == id }
        failed = failed.filter { $0.asset != id }
    }

    private func request(_ page: Page, urgent: Bool = false) {
        guard let source = sources[page.asset], page.number >= 0,
              Double(page.number) * Self.span < source.duration,
              pages[page] == nil, working != page, !failed.contains(page) else { return }
        if urgent {
            queue.removeAll { $0 == page }
            queue.insert(page, at: 0)
        } else if !queue.contains(page) {
            queue.append(page)
        }
        // A long drag can't leave minutes of obsolete work ahead of a new request.
        if queue.count > 16 { queue.removeLast() }
    }

    /// Warm the actual edit first, including source offsets, playback direction and speed.
    func prepare(_ instruction: TimelineInstruction, at time: Double) {
        queue.removeAll()
        for layer in instruction.layers where layer.end > time && layer.start < time + 30 {
            guard let s = layer.scrub, sources[s.asset] != nil else { continue }
            let a = s.time(at: max(time, layer.start) + RenderLayer.cutTolerance)
            let b = s.time(at: min(layer.end, time + 30) + RenderLayer.cutTolerance)
            let first = Int(max(0, a) / Self.span), last = Int(max(0, b) / Self.span)
            for n in stride(from: first, through: last, by: first <= last ? 1 : -1).prefix(9) {
                request(Page(asset: s.asset, number: n))
            }
        }
        next()
    }

    var isPreparing: Bool { working != nil || !queue.isEmpty }

    /// A jump outside the initial window should prepare both directions even if
    /// the user hasn't started dragging yet.
    func prioritize(_ instruction: TimelineInstruction, at time: Double) {
        let at = time + RenderLayer.cutTolerance
        for layer in instruction.layers where layer.start <= at && at < layer.end {
            guard let s = layer.scrub else { continue }
            _ = locate(s.asset, time: s.time(at: at), backwards: s.reversedLength != nil)
        }
    }

    private func locate(_ id: UUID, time: Double, backwards: Bool, prefetch: Bool = true) -> (Page, Double)? {
        guard let source = sources[id], time.isFinite else { return nil }
        let t = min(max(0, source.duration - 1e-6), max(0, time + (backwards ? -1e-6 : 1e-6)))
        let page = Page(asset: id, number: Int(t / Self.span))
        if prefetch && recent.last != page {
            request(Page(asset: id, number: page.number + 1), urgent: true)
            request(Page(asset: id, number: page.number - 1), urgent: true)
            request(page, urgent: true)
            next()
        }
        return (page, t)
    }

    private func lookup(_ id: UUID, time: Double, backwards: Bool, prefetch: Bool = true) -> (Page, Store, Int)? {
        guard let (page, t) = locate(id, time: time, backwards: backwards, prefetch: prefetch),
              let store = pages[page], let start = store.times.first, start <= t else { return nil }
        touch(page)
        return (page, store, store.index(at: time, backwards: backwards))
    }

    /// A timestamp, unique across pages, for deduplicating trim events.
    func frameTime(_ id: UUID, at time: Double, backwards: Bool = false) -> Double? {
        guard let (_, store, i) = lookup(id, time: time, backwards: backwards) else { return nil }
        return store.times[i]
    }

    func image(_ id: UUID, at time: Double, backwards: Bool = false, prefetch: Bool = true) -> CIImage? {
        guard let (page, store, i) = lookup(id, time: time, backwards: backwards, prefetch: prefetch) else { return nil }
        if let last = lastImage, last.page == page, last.index == i { return last.image }
        guard let img = CIImage(data: store.data.subdata(in: store.ranges[i]), options: [.colorSpace: NSNull()]) else { return nil }
        lastImage = (page, i, img)
        return img
    }

    private func touch(_ page: Page) {
        guard recent.last != page else { return }
        recent.removeAll { $0 == page }
        recent.append(page)
        if recent.count > 32 { pages[recent.removeFirst()] = nil }
    }

    // Tabs can request the same file and page concurrently. Decode and publish it once.
    private static var builds: [String: Task<Store?, Never>] = [:]
    private static func sharedBuild(_ source: Source, page: Int) async -> Store? {
        let key = ReverseAudio.cacheName(for: source.url) + "-\(source.duration)-\(page)"
        if let task = builds[key] { return await task.value }
        let task = Task.detached(priority: .utility) {
            await PlaybackGate.waitUntilIdle()
            return await Self.build(source.url, duration: source.duration, page: page)
        }
        builds[key] = task
        defer { builds[key] = nil }
        return await task.value
    }

    private func next() {
        guard working == nil, !queue.isEmpty else { return }
        let page = queue.removeFirst()
        guard let source = sources[page.asset] else { return }
        working = page
        Task { [weak self] in
            let made = await Self.sharedBuild(source, page: page.number)
            guard let self else { return }
            self.working = nil
            if self.sources[page.asset] == source {
                if let made {
                    self.pages[page] = made
                    self.touch(page)
                } else { self.failed.insert(page) }
            }
            self.next()
        }
    }

    // MARK: Making them

    nonisolated private static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIJianpianMac/Scrub", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Shares the unmanaged Metal-backed CIContext from `TimelineCompositor` to avoid duplicate GPU caches.
    nonisolated private static var context: CIContext { TimelineCompositor.context }
    /// What the frames are tagged as, so shown on their own (trimming) they look as playback does.
    nonisolated private static let rec709 = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    /// The index follows the compressed frames because the sample count isn't known up front.
    /// Each record holds the presentation time and the end offset, followed by a final count.
    nonisolated static func build(_ url: URL, duration: Double, page: Int = 0) async -> Store? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let alpha = (try? await track.load(.mediaCharacteristics))?.contains(.containsAlphaChannel) ?? false
        // Never read the old fixed-rate table as a timestamp index.
        let file = folder.appendingPathComponent(ReverseAudio.cacheName(for: url) + "-p\(page)" + (alpha ? ".scrubPTSalpha" : ".scrubPTS"))
        if let saved = load(file) { return saved }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: alpha ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        let start = Double(page) * span
        reader.timeRange = CMTimeRange(start: CompositionBuilder.time(start),
                                       end: CompositionBuilder.time(min(start + span, duration)))
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }
        let partial = file.appendingPathExtension(UUID().uuidString + ".part")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: partial) else { return nil }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: partial)
        }
        var index = Data()
        var offset: UInt64 = 0
        var lastTime = -Double.infinity
        do {
            while let sample = output.copyNextSampleBuffer() {
                // AVAssetReader may emit empty boundary markers (including invalid timestamps).
                // They are not pictures and must not invalidate an otherwise complete page.
                guard sample.numSamples > 0 else { continue }
                if PlaybackGate.isPlaying { await PlaybackGate.waitUntilIdle() }
                let t = sample.presentationTimeStamp.seconds
                guard t.isFinite, t >= lastTime, let buffer = sample.imageBuffer,
                      let frame = autoreleasepool(invoking: { encode(buffer, alpha: alpha) }) else { return nil }
                offset += UInt64(frame.count)
                guard offset <= 512_000_000 else { return nil }
                try handle.write(contentsOf: frame)
                var bits = t.bitPattern
                index.append(Data(bytes: &bits, count: 8))
                index.append(Data(bytes: &offset, count: 8))
                lastTime = t
            }
            guard reader.status == .completed, !index.isEmpty else { return nil }
            var count = UInt64(index.count / 16)
            index.append(Data(bytes: &count, count: 8))
            try handle.write(contentsOf: index)
            try handle.close()
            if FileManager.default.fileExists(atPath: file.path) {
                _ = try FileManager.default.replaceItemAt(file, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: file)
            }
        } catch { return nil }
        let saved = load(file)
        trim()
        return saved
    }

    /// Keeps the folder under 6 GB: the files used longest ago go first (they're made again if needed).
    nonisolated private static func trim() {
        let keys: [URLResourceKey] = [.contentAccessDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        // (Older kinds of scrub file are just removed.)
        for old in files where ["scrubhd", "scrub10"].contains(old.pathExtension) { try? FileManager.default.removeItem(at: old) }
        let scrub = files.filter { ["scrub709", "scrub709alpha", "scrubPTS", "scrubPTSalpha"].contains($0.pathExtension) }.compactMap { url -> (URL, Date, Int)? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, v.contentAccessDate ?? .distantPast, v.fileSize ?? 0)
        }.sorted { $0.1 < $1.1 }
        var total = scrub.reduce(0) { $0 + $1.2 }
        for (url, _, size) in scrub where total > 6_000_000_000 {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }

    /// A saved file, mapped rather than read, with its frames' places.
    nonisolated private static func load(_ file: URL) -> Store? {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped), data.count > 8 else { return nil }
        return data.withUnsafeBytes { bytes -> Store? in
            func word(_ at: Int) -> UInt64 { bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self) }
            let count = word(data.count - 8)
            guard count > 0, count <= UInt64((data.count - 8) / 16) else { return nil }
            let table = data.count - 8 - Int(count) * 16
            var times: [Double] = [], ranges: [Range<Int>] = []
            var start = 0
            for at in stride(from: table, to: data.count - 8, by: 16) {
                let time = Double(bitPattern: word(at))
                let end = word(at + 8)
                guard time.isFinite, time >= (times.last ?? -.infinity),
                      end > UInt64(start), end <= UInt64(table) else { return nil }
                times.append(time)
                ranges.append(start..<Int(end))
                start = Int(end)
            }
            guard start == table else { return nil }
            return Store(data: data, ranges: ranges, times: times)
        }
    }

    nonisolated private static func encode(_ buffer: CVPixelBuffer, alpha: Bool) -> Data? {
        let img = CIImage(cvPixelBuffer: buffer)
        let e = img.extent
        guard e.width > 0 else { return nil }
        // Match the even-pixel player canvas and its centring. Rounding the scaled
        // extent outwards can shift fine lines by a pixel when the player takes over.
        let scale = min(1, maxSide / max(e.width, e.height))
        let w = max(2, (e.width * scale / 2).rounded() * 2)
        let h = max(2, (e.height * scale / 2).rounded() * 2)
        let s = min(w / e.width, h / e.height)
        let sized = img.transformed(by: CGAffineTransform(a: s, b: 0, c: 0, d: s,
            tx: (w - e.width * s) / 2, ty: (h - e.height * s) / 2))
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        // Per-frame HEIC encoding takes minutes on multi-minute screen recordings.
        if !alpha {
            return context.jpegRepresentation(of: sized, colorSpace: rec709, options: [
                CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.8
            ])
        }
        guard let cg = context.createCGImage(sized, from: sized.extent, format: .RGBA8, colorSpace: rec709) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
