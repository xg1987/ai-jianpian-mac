import Combine
import AVFoundation
import AppKit
import VideoToolbox

struct ExportSettings: Equatable {
    enum Format: String, CaseIterable { case mp4 = "Video", wav = "Audio", fcpxml = "FCPXML" }
    enum Quality: String, CaseIterable { case high = "High", web = "Web" }
    enum Codec: String, CaseIterable { case h264 = "H.264", hevc = "HEVC" }

    var format = Format.mp4
    /// Output height; nil keeps the sequence size.
    var height: Int?
    var codec = Codec.h264
    var quality = Quality.high
    var includeAudio = true
    /// Target integrated loudness in LUFS; nil leaves levels as they are.
    var loudness: Double?
    /// The output's shape. Anything but the sequence's own crops the picture to fit.
    var shape = Shape.original
    /// Which part of the picture to keep when cropping, as the crop's centre (0...1 across and down).
    var reframe = CGPoint(x: 0.5, y: 0.5)
    /// Export just the in/out range, when the timeline has one.
    var rangeOnly = false
    /// Enabled for finished classroom movies, never for model input or playback.
    var includeClassroomKeywords = true

    func supportsClassroomKeywords(_ project: Project) -> Bool {
        let paper = project.firstFrameCover.map { $0.classroomPlate != nil } ?? (project.classroomBackground == true)
        return format == .mp4 && paper && !crops(project) && ClassroomEndKeywords.fits(renderSize(for: project))
    }

    /// What gets exported: the whole timeline, or just its in/out range moved to start at zero.
    func output(_ project: Project) -> Project {
        guard rangeOnly, let r = project.playRange else { return project }
        return project.cropped(to: r)
    }

    enum Shape: String, CaseIterable {
        case original, vertical, square, portrait

        var label: String {
            switch self {
            case .original: return "Sequence shape"
            case .vertical: return "Vertical 9:16"
            case .square: return "Square 1:1"
            case .portrait: return "Portrait 4:5"
            }
        }

        /// Height over width, or nil for the sequence's own shape.
        var tallness: Double? {
            switch self {
            case .original: return nil
            case .vertical: return 16.0 / 9.0
            case .square: return 1
            case .portrait: return 5.0 / 4.0
            }
        }
    }

    func renderSize(for project: Project) -> CGSize {
        func even(_ v: Double) -> CGFloat { max(2, CGFloat((v / 2).rounded() * 2)) }
        if let tall = shape.tallness {
            // The resolution names the short side; crops are never taller-than-wide in the other direction.
            let short = Double(height ?? min(project.width, project.height))
            return CGSize(width: even(short), height: even(short * tall))
        }
        let h = Double(height ?? project.height)
        let w = h * Double(project.width) / Double(max(1, project.height))
        return CGSize(width: even(w), height: even(h))
    }

    /// Whether the output crops the sequence's picture.
    func crops(_ project: Project) -> Bool {
        let s = renderSize(for: project)
        return abs(Double(s.width / s.height) - Double(project.aspect)) > 0.01
    }

    func videoBitrate(size: CGSize, fps: Double) -> Int {
        var bpp = quality == .high ? 0.2 : 0.085
        if codec == .hevc { bpp *= 0.62 }
        return Int(Double(size.width * size.height) * min(fps, 60) * bpp)
    }

    var fileExtension: String {
        switch format {
        case .mp4: "mp4"
        case .wav: "wav"
        case .fcpxml: "fcpxml"
        }
    }
}

@MainActor
final class Exporter: ObservableObject {
    enum State: Equatable {
        case idle
        case running
        case done(URL)
        case failed(String)
    }

    // Share playback's indexing gate across all tabs, including overlapping exports.
    private final class IndexingPause {
        init() { PlaybackGate.beginPlayback() }
        deinit { PlaybackGate.endPlayback() }
    }
    private var indexingPause: IndexingPause?
    @Published private(set) var state = State.idle {
        didSet {
            if state == .running {
                if indexingPause == nil { indexingPause = IndexingPause() }
            } else {
                indexingPause = nil
            }
        }
    }
    @Published private(set) var progress = 0.0
    /// The finished file's loudness, when the export had a loudness target.
    private(set) var reached: LoudnessMeter.Result?
    private var job: ExportJob?

    func reset() {
        if state != .running { state = .idle }
    }

    func cancel() {
        job?.cancelled = true
        measuringCancelled = true
    }

    private var measuringCancelled = false

    func start(project whole: Project, media: MediaStore, settings: ExportSettings, url: URL, queuedTarget: ExportTarget? = nil) {
        guard state != .running else { return }
        let project = settings.output(whole)
        progress = 0
        reached = nil
        measuringCancelled = false
        let target = queuedTarget ?? ExportTarget(url)
        if queuedTarget == nil, let issue = ExportSafety.destinationIssue(url, project:whole) {
            state = .failed(issue)
            return
        }
        if settings.format == .fcpxml {
            state = .running
            do {
                let title = url.deletingPathExtension().lastPathComponent
                let staged = target.stagingURL
                defer { try? FileManager.default.removeItem(at:staged) }
                try FCPXMLExporter.export(project: project, title: title, to: staged)
                try target.publish(staged)
                progress = 1
                state = .done(url)
            } catch {
                state = .failed(error.localizedDescription)
            }
            return
        }
        if let issue = ExportSafety.mediaIssue(project, media:media, settings:settings) {
            state = .failed(issue.detail)
            return
        }
        let wantsAudio = settings.format == .wav || settings.includeAudio
        if wantsAudio {
            var audible = project
            audible.clips = project.clips.filter { $0.kind == .audio && ExportSafety.active($0, in:project, settings:settings) }
            if media.needsReversedAudio(audible) || media.needsEnhancedAudio(audible) {
                state = .running
                Task {
                    await media.prepareReversedAudio(for:audible)
                    guard !measuringCancelled else { state = .idle; return }
                    await media.prepareEnhancedAudio(for:audible)
                    guard !measuringCancelled else { state = .idle; return }
                    guard !media.needsReversedAudio(audible), !media.needsEnhancedAudio(audible) else {
                        state = .failed("倒放或人声分离处理失败，请检查源文件及可用空间，或关闭相应效果后重试。")
                        return
                    }
                    render(project:project, media:media, settings:settings, destination:target)
                }
                return
            }
        }
        render(project:project, media:media, settings:settings, destination:target)
    }

    private func render(project:Project, media:MediaStore, settings:ExportSettings, destination:ExportTarget) {
        let wantsAudio = settings.format == .wav || settings.includeAudio
        if let target = settings.loudness, wantsAudio,
           let mix = CompositionBuilder.build(project: project, media: media, renderSize: CGSize(width: 16, height: 16),
                                              includeVideo: false, includeAudio: true), mix.hasAudio {
            // As Premiere does: every track turned by the same amount to reach the target, and where that takes
            // peaks over the ceiling, a true-peak limiter on the way out keeps them under it (issue #24). The mix is
            // measured again through the limiter, which takes off a little loudness, and that's made up.
            state = .running
            measuringCancelled = false
            let ceiling = Self.ceiling(settings)
            Task.detached(priority: .userInitiated) {
                var gain = 0.0
                var limit: Double?
                if let first = LoudnessMeter.measure(mix) {
                    gain = min(target - first.lufs, 40)
                    if first.truePeakDB + gain > ceiling {
                        limit = ceiling
                        // Where the loud moments carry much of the loudness, limiting them takes some off, and making that
                        // up gives the limiter more to do: a few rounds settle it (one, for most mixes).
                        for _ in 0..<4 {
                            guard let limited = LoudnessMeter.measure(mix, gainDB: gain, limitDB: ceiling) else { break }
                            let short = target - limited.lufs
                            gain = min(gain + short, 40)
                            if abs(short) < 0.1 { break }
                        }
                    }
                }
                let (g, l) = (gain, limit)
                await MainActor.run {
                    guard !self.measuringCancelled else {
                        self.state = .idle
                        return
                    }
                    // The gain goes on the samples as they're written, not on the tracks' volume, which the mix
                    // can't take past full.
                    self.begin(project: project, media: media, settings: settings, destination: destination, gain: g, limit: l, measure: true)
                }
            }
            return
        }
        begin(project: project, media: media, settings: settings, destination: destination)
    }

    /// The highest true peak a loudness-targeted export may have: −1 dBTP, as streaming services ask, with room in a
    /// compressed file for the encoder's own overshoot.
    static func ceiling(_ settings: ExportSettings) -> Double { settings.format == .wav ? -1.1 : -1.5 }

    private func begin(project: Project, media: MediaStore, settings: ExportSettings, destination: ExportTarget, gain: Double = 0, limit: Double? = nil, measure: Bool = false) {
        progress = 0
        let wav = settings.format == .wav
        let size = settings.renderSize(for: project)
        guard let built = CompositionBuilder.build(project: project, media: media, renderSize: size,
                                                   includeVideo: !wav, includeAudio: wav || settings.includeAudio,
                                                   reframe: settings.crops(project) ? settings.reframe : nil,
                                                   // Video drawn bigger than its pixels (a 1080p sequence at 4K) is upscaled, not stretched.
                                                   upscale: true,
                                                   includeClassroomKeywords: settings.includeClassroomKeywords && settings.supportsClassroomKeywords(project)) else {
            state = .failed("The timeline is empty.")
            return
        }
        if let missing = built.omittedClip, let clip = project.clip(missing) {
            state = .failed(String(format:"%.2f 秒的%@未能加入成片，请核对素材和剪辑范围。", clip.start,clip.kind == .audio ? "音频" : "画面"))
            return
        }
        if wav && !built.hasAudio {
            state = .failed("There's no audio on the timeline.")
            return
        }
        let url = destination.stagingURL
        do {
            let job = try ExportJob(built: built, settings: settings, size: size, fps: project.fps, url: url, gainDB: gain, limitDB: limit)
            self.job = job
            state = .running
            job.run(progress: { [weak self] p in
                Task { @MainActor in
                    guard let self, self.state == .running else { return }
                    self.progress = max(self.progress, p)
                }
            }, completion: { [weak self] error in
                Task { @MainActor in
                    defer { try? FileManager.default.removeItem(at:url) }
                    guard let self else { return }
                    self.job = nil
                    // The upscaler's frames (a few hundred MB at 4K) aren't kept between exports.
                    Upscaler.shared.purge()
                    if self.measuringCancelled { self.state = .idle; return }
                    if let error {
                        self.state = .failed(error.localizedDescription)
                        return
                    }
                    do {
                        try await ExportSafety.validate(url,project:project,settings:settings,hasAudio:built.hasAudio)
                        if measure {
                            self.reached = await Task.detached(priority:.userInitiated) { LoudnessMeter.measure(file:url) }.value
                        }
                        guard !self.measuringCancelled else { self.state = .idle; return }
                        if let issue = ExportSafety.mediaIssue(project, media:media, settings:settings) {
                            throw ProjectFileIssue(issue.detail)
                        }
                        if let issue = ExportSafety.destinationIssue(destination.url, project:project, checkQueue:false) {
                            throw ProjectFileIssue(issue)
                        }
                        try destination.publish(url)
                        self.progress = 1
                        self.state = .done(destination.url)
                    } catch {
                        self.state = self.measuringCancelled ? .idle : .failed(error.localizedDescription)
                    }
                }
            })
        } catch {
            try? FileManager.default.removeItem(at:url)
            state = .failed(error.localizedDescription)
        }
    }
}

/// Exports run one after another in the background while editing carries on. Each one renders the
/// timeline as it was when it was added.
@MainActor
final class ExportQueue: ObservableObject {
    enum Status: Equatable { case waiting, running, done, failed(String), cancelled }

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        let target: ExportTarget
        let project: Project
        let settings: ExportSettings
        var status = Status.waiting
        /// The finished file's loudness, when it had a target.
        var reached: LoudnessMeter.Result?
        var name: String { url.lastPathComponent }

        /// "−14.0 LUFS", and the target when it was missed by more than a little (on near-silent sound, say).
        var loudnessNote: String? {
            guard let target = settings.loudness, let reached else { return nil }
            let got = String(format: "%.1f LUFS", reached.lufs).replacingOccurrences(of: "-", with: "−")
            return abs(reached.lufs - target) > 1 ? got + " (target \(Int(target.rounded())))".replacingOccurrences(of: "-", with: "−") : got
        }
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var progress = 0.0
    private var startedAt = Date()
    private let exporter = Exporter()
    private weak var media: MediaStore?
    private var bag: [Any] = []
    private var clearTimer: Timer?

    private static let queues = NSHashTable<ExportQueue>.weakObjects()
    static func reserved(_ url:URL) -> Bool {
        queues.allObjects.contains { queue in
            queue.items.contains { ($0.status == .running || $0.status == .waiting) && ExportSafety.sameFile($0.url, url) }
        }
    }

    init() {
        Self.queues.add(self)
        bag.append(exporter.$progress.sink { [weak self] p in self?.progress = p })
        bag.append(exporter.$state.sink { [weak self] state in
            // Published before the value changes; read it on the next turn.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exporterChanged(state) } }
        })
    }

    var current: Item? { items.first { $0.status == .running } }
    var waiting: Int { items.filter { $0.status == .waiting }.count }
    var isBusy: Bool { items.contains { $0.status == .running || $0.status == .waiting } }

    /// Seconds left on the current export, once there's enough progress to guess.
    var timeLeft: Double? {
        guard current != nil, progress > 0.03 else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        return elapsed / progress * (1 - progress)
    }

    func add(project: Project, media: MediaStore, settings: ExportSettings, url: URL, target: ExportTarget? = nil) {
        self.media = media
        clearTimer?.invalidate()
        var item = Item(url:url, target:target ?? ExportTarget(url), project:project, settings:settings)
        if let issue = ExportSafety.destinationIssue(url, project:project) { item.status = .failed(issue) }
        items.append(item)
        startNext()
    }

    func cancel(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if items[i].status == .running {
            exporter.cancel()
        } else if items[i].status == .waiting {
            items[i].status = .cancelled
        }
    }

    func clearFinished() {
        items.removeAll { $0.status != .running && $0.status != .waiting }
    }

    private func startNext() {
        guard current == nil, let media, let i = items.firstIndex(where: { $0.status == .waiting }) else {
            if !isBusy, !items.isEmpty { scheduleClear() }
            return
        }
        items[i].status = .running
        progress = 0
        startedAt = Date()
        let item = items[i]
        exporter.reset()
        exporter.start(project: item.project, media: media, settings: item.settings, url: item.url, queuedTarget:item.target)
    }

    private func exporterChanged(_ state: Exporter.State) {
        guard let i = items.firstIndex(where: { $0.status == .running }) else { return }
        switch exporter.state {
        case .running: return
        case .done:
            items[i].reached = exporter.reached
            items[i].status = .done
            let item = items[i]
            if item.settings.format == .mp4, !item.settings.rangeOnly {
                CourseTopics.shared.recordCut(item.project, export: item.url)
            }
        case .failed(let message): items[i].status = .failed(message)
        case .idle: items[i].status = .cancelled
        }
        startNext()
    }

    /// Finished exports stay in the toolbar a little while, then tidy themselves away.
    private func scheduleClear() {
        clearTimer?.invalidate()
        clearTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isBusy, !self.holdOpen else { return }
                self.clearFinished()
            }
        }
    }

    /// Set while the list is open, so finished items don't vanish from under the mouse.
    var holdOpen = false {
        didSet { if !holdOpen, !isBusy { scheduleClear() } }
    }
}

/// Reads the composition through the custom compositor and audio mix, and encodes it.
final class ExportJob {
    struct Cancelled: Error {}

    private var reader: AVAssetReader?
    private var frames: ExportFrames?
    private let writer: AVAssetWriter
    private var pairs: [(AVAssetReaderOutput?, AVAssetWriterInput)] = []
    private let endTime: CMTime
    private let url: URL
    /// An HDR project's export: frames are HLG in Rec.2020.
    private var hdr = false
    private let cancellationLock = NSLock()
    private var stopRequested = false
    private var rejectedSample = false
    private func append(_ sample:CMSampleBuffer, to input:AVAssetWriterInput) -> Bool {
        guard input.append(sample) else {
            cancellationLock.withLock { rejectedSample = true }
            return false
        }
        return true
    }
    var cancelled: Bool {
        get { cancellationLock.withLock { stopRequested } }
        set {
            cancellationLock.withLock { stopRequested = newValue }
            if newValue { frames?.stop() }
        }
    }

    /// Set: the sound goes through a true-peak limiter with this ceiling (dBTP) on its way to the file.
    private var limiter: PeakLimiter?
    /// Gain put on the sound on its way to the file (a loudness target's), before the limiter.
    private var gain: Float = 1
    /// The sound is read as floats and worked on (gain, limiter) before it's written.
    private var processing = false
    private var limitedFormat: CMAudioFormatDescription?

    /// Where the limited sound started, and how many frames of it have gone out.
    private var limitedStart: CMTime?
    private var limitedFrames = 0

    /// A buffer of sound through the limiter: as many frames as went in, from `latency` frames earlier.
    private func limited(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        if limitedStart == nil { limitedStart = CMSampleBufferGetPresentationTimeStamp(sample) }
        let length = CMBlockBufferGetDataLength(block)
        var data = [Float](repeating: 0, count: length / 4)
        data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        if gain != 1 { for k in data.indices { data[k] *= gain } }
        limiter?.process(&data)
        // The first `latency` frames out are the limiter filling up: silence from before the start, dropped.
        let skip = max(0, (limiter?.latency ?? 0) - limitedFrames) * 2
        limitedFrames += data.count / 2
        guard skip < data.count else { return nil }
        return floatBuffer(Array(data[skip...]))
    }

    private func limitedTail() -> CMSampleBuffer? {
        guard var l = limiter, limitedStart != nil else { return nil }
        let rest = l.flush()
        limiter = l
        // The flush gives the last `latency` frames read; as many come out as went in, so whatever hasn't gone out yet is
        // at the end of it (a sound shorter than the latency has silence before it there).
        let owed = min(rest.count, max(0, limitedFrames - emittedFrames) * 2)
        return owed > 0 ? floatBuffer(Array(rest.suffix(owed))) : nil
    }

    /// Frames handed to the writer so far.
    private var emittedFrames = 0

    private func floatBuffer(_ data: [Float]) -> CMSampleBuffer? {
        guard let format = limitedFormat, let start = limitedStart, !data.isEmpty else { return nil }
        let frames = data.count / 2
        let bytes = frames * 8
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        guard data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }) == noErr
        else { return nil }
        let pts = start + CMTime(value: CMTimeValue(emittedFrames), timescale: 48000)
        emittedFrames += frames
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                                   sampleCount: frames, presentationTimeStamp: pts,
                                                                   packetDescriptions: nil, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    init(built: BuiltTimeline, settings: ExportSettings, size: CGSize, fps: Double, url: URL, gainDB: Double = 0, limitDB: Double? = nil) throws {
        self.url = url
        endTime = built.endTime
        let wav = settings.format == .wav
        writer = try AVAssetWriter(outputURL: url, fileType: wav ? .wav : .mp4)
        writer.shouldOptimizeForNetworkUse = true

        if !wav {
            // An HDR project: 10-bit HEVC in HLG, Rec.2020 (H.264 can't carry HDR), as an iPhone records it.
            hdr = built.videoComposition.colorTransferFunction == AVVideoTransferFunction_ITU_R_2100_HLG
            frames = try ExportFrames(built:built,hdr:hdr)

            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: settings.videoBitrate(size: size, fps: fps),
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                AVVideoMaxKeyFrameIntervalKey: Int((fps * 2).rounded()),
            ]
            if hdr {
                compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            } else if settings.codec == .h264 {
                compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: settings.codec == .h264 && !hdr ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: compression,
                AVVideoColorPropertiesKey: hdr ? [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
                ] : [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ])
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw NSError(domain: "Editroom", code: 3, userInfo: [NSLocalizedDescriptionKey: "This resolution isn't supported by the encoder."]) }
            writer.add(input)
            pairs.append((nil, input))
        }

        if built.hasAudio {
            let reader = try AVAssetReader(asset:built.composition)
            self.reader = reader
            // Limited sound is read as floats (nothing clipped before the limiter has its say), and handed on as floats.
            let float = limitDB != nil || gainDB != 0
            processing = float
            gain = Float(pow(10, gainDB / 20))
            limiter = limitDB.map { PeakLimiter(ceilingDB: $0) }
            if float {
                var asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
                                                       mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                       mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                                                       mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
                CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                               magicCookie: nil, extensions: nil, formatDescriptionOut: &limitedFormat)
            }
            let pcm: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: float ? 32 : wav ? 24 : 16,
                AVLinearPCMIsFloatKey: float,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let output = AVAssetReaderAudioMixOutput(audioTracks: built.composition.tracks(withMediaType: .audio), audioSettings: pcm)
            output.audioMix = built.audioMix
            output.audioTimePitchAlgorithm = .spectral
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                var stereo = AudioChannelLayout()
                stereo.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
                let layout = Data(bytes: &stereo, count: MemoryLayout<AudioChannelLayout>.size)
                var wavOut = pcm
                wavOut[AVLinearPCMBitDepthKey] = 24
                wavOut[AVLinearPCMIsFloatKey] = false
                var settingsOut: [String: Any] = wav ? wavOut : [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: settings.quality == .high ? 256_000 : 160_000,
                ]
                settingsOut[AVChannelLayoutKey] = layout
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settingsOut)
                input.expectsMediaDataInRealTime = false
                if writer.canAdd(input) {
                    writer.add(input)
                    pairs.append((output, input))
                }
            }
        }
        guard pairs.count == (wav ? 0 : 1) + (built.hasAudio ? 1 : 0) else {
            throw ProjectFileIssue("编码器未能接入所需的声音或视频轨道，已停止导出。")
        }
        guard !pairs.isEmpty else { throw NSError(domain: "Editroom", code: 4, userInfo: [NSLocalizedDescriptionKey: "Nothing to export."]) }
    }

    func run(progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        guard writer.startWriting() else { return completion(writer.error ?? Cancelled()) }
        do {
            try frames?.start()
            if let reader, !reader.startReading() { throw reader.error ?? Cancelled() }
        } catch {
            frames?.stop()
            writer.cancelWriting()
            return completion(error)
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        let total = max(endTime.seconds, 0.001)
        for (index, pair) in pairs.enumerated() {
            let (output, input) = pair
            let queue = DispatchQueue(label: "editroom.export.\(index)")
            var lastReported = -1.0
            let limiting = processing && output is AVAssetReaderAudioMixOutput
            // The limiter's last moments, once the sound has all been read, still to go in.
            var tail: CMSampleBuffer?
            var tailDone = false
            // All callbacks for this input run on the same serial queue.
            var finished = false
            func finishInput() {
                guard !finished else { return }
                finished = true
                input.markAsFinished()
                group.leave()
            }
            group.enter()
            input.requestMediaDataWhenReady(on: queue) { [weak self] in
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    guard let self, !self.cancelled, self.frames?.error == nil,
                          !self.cancellationLock.withLock({ self.rejectedSample }) else {
                        finishInput()
                        return
                    }
                    if let t = tail {
                        tail = nil
                        tailDone = true
                        if !self.append(t, to:input) { finishInput(); return }
                        continue
                    }
                    let next: CMSampleBuffer?
                    if let output {
                        next = output.copyNextSampleBuffer()
                    } else {
                        next = self.frames?.next(cancelled:{ self.cancelled },restarted:{})
                    }
                    guard var sample = next, output != nil || sample.presentationTimeStamp < self.endTime else {
                        if limiting, !tailDone, let t = self.limitedTail() {
                            tail = t
                            continue
                        }
                        finishInput()
                        return
                    }
                    if limiting {
                        guard let limited = self.limited(sample) else { continue }
                        sample = limited
                    }
                    if index == 0 {
                        let p = CMSampleBufferGetPresentationTimeStamp(sample).seconds / total
                        if p - lastReported >= 0.005 {
                            lastReported = p
                            progress(min(1, p))
                        }
                    }
                    // Frames are Rec.709 once composited (HLG in an HDR project), whatever the sources were. Without
                    // this the encoder sees a source's tags (or ICC profile) and converts the colours a second time.
                    if let frame = CMSampleBufferGetImageBuffer(sample) {
                        TimelineCompositor.tag(frame, hdr: self.hdr)
                    }
                    if !self.append(sample, to:input) {
                        finishInput()
                        return
                    }
                }
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) { [self] in
            frames?.stop()
            if cancelled {
                reader?.cancelReading()
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                completion(Cancelled())
            } else if cancellationLock.withLock({ rejectedSample }) {
                reader?.cancelReading()
                if writer.status == .writing { writer.cancelWriting() }
                completion(writer.error ?? ProjectFileIssue("编码器拒绝写入音频或视频帧，原文件已保留。"))
            } else if let error = frames?.error {
                reader?.cancelReading()
                writer.cancelWriting()
                completion(error)
            } else if let reader, reader.status == .failed {
                writer.cancelWriting()
                completion(reader.error ?? Cancelled())
            } else if writer.status == .failed {
                completion(writer.error ?? Cancelled())
            } else {
                writer.finishWriting { [self] in
                    completion(writer.status == .completed ? nil : (writer.error ?? Cancelled()))
                }
            }
        }
    }
}
