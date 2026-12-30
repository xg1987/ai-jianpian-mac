import AVFoundation
import Foundation
#if canImport(Speech)
import Speech
#endif

/// What's said in a file: each word with its time in the file. Made once per file on this Mac
/// (local speech engines for Chinese), in the background after import, and kept on disk, so Magic and Media
/// search can use it at once and nothing is sent anywhere.
struct Transcript: Codable, Hashable {
    struct Word: Codable, Hashable {
        var start: Double
        var end: Double
        var text: String
        var confidence: Double? = nil
        // Keep provenance on the word itself so clipping/filtering cannot shift its index.
        var originalSpelling: String? = nil
        var segmentEnd: Bool? = nil
    }

    var words: [Word]
    var language: String
    var vocabularyTag: String?
    var recognizer: String?
    var courseProofread: Bool?
    var isWhisper: Bool { recognizer?.hasPrefix("Whisper ") == true }
    var isTinyASR: Bool { recognizer == "TinyASR 中文" }
    var isTimedChineseASR: Bool { language.hasPrefix("zh") && (isWhisper || isTinyASR) }
    var hasConfirmedTerms: Bool { words.contains { $0.originalSpelling != nil } }
    var uncorrected: Transcript {
        var raw = self
        raw.courseProofread = nil
        for i in words.indices {
            if let text = words[i].originalSpelling {
                raw.words[i].text = text
                raw.words[i].originalSpelling = nil
            }
        }
        return raw
    }

    var isEmpty: Bool { words.isEmpty }
    var text: String { words.map(\.text).joined(separator: " ") }

    /// Stretches of talking: words closer than `gap` seconds run together.
    func speech(gap: Double = 0.45) -> [(start: Double, end: Double)] {
        var out: [(Double, Double)] = []
        for w in words {
            if let last = out.last, w.start - last.1 < gap {
                out[out.count - 1].1 = max(last.1, w.end)
            } else {
                out.append((w.start, w.end))
            }
        }
        return out.map { (start: $0.0, end: $0.1) }
    }

    /// Sentences (or runs of talking, if there's no punctuation), with their times.
    func sentences(gap: Double = 0.8) -> [(start: Double, end: Double, text: String)] {
        var out: [(Double, Double, [String])] = []
        for w in words {
            let ends = out.last?.2.last.map { $0.hasSuffix(".") || $0.hasSuffix("?") || $0.hasSuffix("!") } ?? true
            if let last = out.last, !ends, w.start - last.1 < gap {
                out[out.count - 1].1 = w.end
                out[out.count - 1].2.append(w.text)
            } else {
                out.append((w.start, w.end, [w.text]))
            }
        }
        return out.map { (start: $0.0, end: $0.1, text: $0.2.joined(separator: " ")) }
    }

    /// Whether they say these words, in this order (case and punctuation aside). With `typing`, the last
    /// word can be the start of one ("gu" finds "guys"), for searching as it's typed.
    func says(_ phrase: String, typing: Bool = false) -> Bool {
        let want = Self.tokens(phrase)
        guard !want.isEmpty else { return false }
        let have = Self.tokens(text)
        guard have.count >= want.count else { return false }
        for i in 0...(have.count - want.count) {
            let run = have[i..<(i + want.count)]
            let whole = zip(run.dropLast(), want.dropLast()).allSatisfy { $0 == $1 }
            let last = typing ? run.last!.hasPrefix(want.last!) : run.last! == want.last!
            if whole && last { return true }
        }
        return false
    }

    /// A few words either side of where they say this, for showing why a clip matched:
    /// ("okay", "guys,", "we're on the way…").
    func snippet(_ phrase: String, typing: Bool = false) -> (before: String, match: String, after: String)? {
        let want = Self.tokens(phrase)
        guard !want.isEmpty, words.count >= want.count else { return nil }
        let have = words.map { Self.tokens($0.text).first ?? "" }
        for i in 0...(words.count - want.count) {
            let run = have[i..<(i + want.count)]
            let whole = zip(run.dropLast(), want.dropLast()).allSatisfy { $0 == $1 }
            let last = typing ? run.last!.hasPrefix(want.last!) : run.last! == want.last!
            guard whole && last else { continue }
            let from = max(0, i - 3), to = min(words.count, i + want.count + 4)
            let before = words[from..<i].map(\.text).joined(separator: " ")
            let match = words[i..<(i + want.count)].map(\.text).joined(separator: " ")
            let after = words[(i + want.count)..<to].map(\.text).joined(separator: " ")
            return ((from > 0 ? "…" : "") + before, match, after + (to < words.count ? "…" : ""))
        }
        return nil
    }

    /// Every place they say these words, with their times in the file and a few words around.
    func occurrences(_ phrase: String) -> [(start: Double, end: Double, context: String)] {
        let want = Self.tokens(phrase)
        guard !want.isEmpty, words.count >= want.count else { return [] }
        let have = words.map { Self.tokens($0.text).first ?? "" }
        var out: [(Double, Double, String)] = []
        for i in 0...(words.count - want.count) where Array(have[i..<(i + want.count)]) == want {
            let from = max(0, i - 4), to = min(words.count, i + want.count + 5)
            out.append((words[i].start, words[i + want.count - 1].end, words[from..<to].map(\.text).joined(separator: " ")))
        }
        return out.map { (start: $0.0, end: $0.1, context: $0.2) }
    }

    static func tokens(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }
}

enum TranscriptionStep: Sendable, Equatable {
    case waitingForPlayback, preparing, installingLanguage, recognizing(seconds: Double), organizing
}

/// Transcripts for the library: made in the background, one file at a time, and kept on disk by file.
@MainActor
final class Transcripts: ObservableObject {
    static let shared = Transcripts()

    enum State: Equatable {
        /// `unsupported`: the speech language (Settings › General, or the Mac's) can't be heard on this Mac.
        case waiting, working, ready, failed, unsupported
    }

    /// The speech language Settings › General picked ("" for Automatic: the Mac's own).
    nonisolated static let languageKey = "speechLanguage"
    nonisolated static var chosenLanguage: String { UserDefaults.standard.string(forKey: languageKey) ?? "" }

    /// The language transcripts are being made in (its identifier), once worked out; saved transcripts in another
    /// are made again.
    private(set) var currentLanguage: String?
    /// The language's name when it can't be heard on this Mac (Vietnamese, say), for saying so.
    @Published private(set) var unsupportedLanguage: String?

    private init() {
        Task { await self.resolveLanguage() }
    }

    private func resolveLanguage() async {
        let r = await Self.resolve()
        currentLanguage = r.locale?.identifier
        unsupportedLanguage = r.locale == nil ? r.name : nil
    }

    /// The speech language: the one picked in Settings, or the Mac's; nil when this Mac can't hear it.
    nonisolated static func resolve() async -> (locale: Locale?, name: String) {
        let chosen = chosenLanguage
        let target = chosen.isEmpty ? Locale.current : Locale(identifier: chosen)
        let name = Locale.current.localizedString(forLanguageCode: target.language.languageCode?.identifier ?? "") ?? target.identifier
        return (await supportedLocale(target), name)
    }

    /// The languages this Mac can hear, for Settings.
    nonisolated static func supportedLanguages() async -> [Locale] {
        #if canImport(Speech)
        let existing:[Locale]
        if #available(macOS 26, *) { existing = await SpeechTranscriber.supportedLocales }
        else { existing = Array(SFSpeechRecognizer.supportedLocales().filter { LegacyCourseSpeech.supported($0) != nil }) }
        return existing.contains(where:{ $0.language.languageCode?.identifier == "zh" }) ? existing : existing + [Locale(identifier:"zh_CN")]
        #else
        return []
        #endif
    }

    /// The speech language was changed in Settings: what was heard in another language is heard again.
    func languageChanged() {
        Task {
            await resolveLanguage()
            let known = Set(made.keys).union(states.keys.filter { states[$0] != .working })
            made.removeAll()
            for path in known { states[path] = nil }
            for path in known.sorted() { make(URL(fileURLWithPath: path)) }
        }
    }

    /// Ready transcripts by file (path), and what's waiting or being made.
    @Published private(set) var failureReasons: [String: String] = [:]
    @Published private(set) var states: [String: State] = [:]
    struct ProgressSnapshot {
        let step: TranscriptionStep
        let updated: Date
    }
    @Published private var activeProgress: ProgressSnapshot?
    func progress(for url: URL) -> ProgressSnapshot? {
        working == url && states[url.path] == .working ? activeProgress : nil
    }
    private var made: [String: Transcript] = [:]
    private var queue: [URL] = []
    private var working: URL?
    private var lastChineseAdvance: ContinuousClock.Instant?
    private var waiters: [String: [UUID:CheckedContinuation<Transcript?, Never>]] = [:]
    /// Being heard from a file that has since changed: thrown away when done, and heard again.
    private var stale = Set<String>()

    /// A file changed on disk: what was heard in it goes (its saved transcript is named for the old file).
    func forget(_ url: URL) {
        made[url.path] = nil
        states[url.path] = nil
        if working == url { stale.insert(url.path) }
    }

    static var available: Bool {
        #if canImport(Speech)
        return true
        #else
        return false
        #endif
    }

    // QA can exercise the older on-device recognizer through the normal reader on a newer Mac.
    private nonisolated static let testingLegacyReader = CommandLine.arguments.contains("--open")
        && CommandLine.arguments.contains("--test-legacy-speech")

    nonisolated static func supportedLocale(_ locale: Locale) async -> Locale? {
        if locale.language.languageCode?.identifier == "zh" { return locale }
        #if canImport(Speech)
        if #available(macOS 26, *), !testingLegacyReader, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) { return supported }
        return LegacyCourseSpeech.supported(locale)
        #else
        return nil
        #endif
    }

    nonisolated static let defaultChineseVocabulary: [String] = [
        "一宸", "代一宸", "一宸老师", "国学", "传统文化", "易经", "周易", "八卦", "五行", "阴阳",
        "太极", "八字", "命理", "紫微斗数", "紫微", "天同", "天机", "太阳", "武曲", "廉贞",
        "天府", "太阴", "贪狼", "巨门", "天相", "天梁", "七杀", "破军", "夫妻宫", "子女宫",
        "命宫", "财帛宫", "官禄宫", "身弱", "身强", "庚金", "甲木", "燥火", "地脉", "导引",
        "风水", "道德经", "心经", "论语", "因果", "福报", "业力", "磁场", "能量", "开悟",
        "修心", "内耗", "原生家庭", "情绪价值", "觉察", "第几组", "每堂课"
    ]

    // Expand detection without biasing every Apple decode or invalidating older caches.
    // Only explicitly saved personal terms are added to the recognizer's original list.
    nonisolated static let reviewChineseVocabulary: [String] = [
        "奇门遁甲", "阴盘奇门", "阴盘", "排盘", "手排盘", "地盘", "天盘", "九宫", "八门", "值符", "值使",
        "天干", "地支", "四柱", "流年", "大运", "节气", "田宅宫", "迁移宫", "疾厄宫", "福德宫",
        "紫微星", "天机星", "武曲星", "天府星", "天梁星", "天相星", "太阴星", "破军星", "贪狼星",
        "生克", "相克", "相生", "五行生克", "五行相生", "五行相克", "禄存", "命主", "身主", "兄弟宫", "交友宫", "父母宫", "化禄", "化权", "化科", "化忌", "飞星", "阳遁", "阴遁"
    ]

    nonisolated static func reviewVocabulary(locale:Locale) -> [String] {
        guard locale.language.languageCode?.identifier == "zh" else { return [] }
        return mergedVocabulary([],locale:locale) + reviewChineseVocabulary
    }

    nonisolated static func vocabularyDigest(_ custom: [String], locale: Locale) -> String {
        let joined = mergedVocabulary(custom, locale: locale).joined(separator: "\n")
        var hash: UInt64 = 14695981039346656037
        for byte in joined.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(hash, radix: 16)
    }

    nonisolated static func mergedVocabulary(_ custom: [String], locale: Locale) -> [String] {
        guard locale.language.languageCode?.identifier == "zh" else { return custom }
        var seen = Set<String>()
        return (custom + savedVocabulary + defaultChineseVocabulary).filter { seen.insert($0).inserted }
    }

    private nonisolated static var savedVocabulary: [String] {
        (UserDefaults.standard.string(forKey: "captionPanel.vocabulary") ?? "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    nonisolated static func read(_ url: URL, locale: Locale, vocabulary: [String] = [],
                                 report: (@Sendable (TranscriptionStep) -> Void)? = nil) async throws -> Transcript? {
        let tag = vocabularyDigest(vocabulary, locale: locale)
        if locale.language.languageCode?.identifier == "zh" {
            var result = try await ChineseASR.read(url,locale:locale,hints:vocabulary + savedVocabulary,report:report)
            result.vocabularyTag = tag
            return result
        }
        let words = mergedVocabulary(vocabulary, locale: locale)
        var transcript: Transcript?
        #if canImport(Speech)
        if #available(macOS 26, *), !testingLegacyReader, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            transcript = try await SpeechReader.read(url, locale: supported, vocabulary: words, report: report)
        } else {
            transcript = try await LegacyCourseSpeech.read(url, locale: locale, vocabulary: words, report: report)
        }
        #else
        transcript = nil
        #endif
        transcript?.vocabularyTag = tag
        return transcript
    }

    func transcript(for url: URL) -> Transcript? { made[url.path] ?? load(url) }

    func state(for url: URL) -> State? { made[url.path] != nil ? .ready : states[url.path] }

    /// Queues a file. `soon` puts it first (Magic is asking for it now).
    func make(_ url: URL, soon: Bool = false) {
        guard Self.available, made[url.path] == nil else { return }
        if working == url, stale.contains(url.path) { states[url.path] = .waiting; return }
        if let t = load(url) {
            made[url.path] = t
            states[url.path] = .ready
            return
        }
        guard working != url else { return }
        if let i = queue.firstIndex(of: url) {
            guard soon else { return }
            queue.remove(at: i)
        }
        if soon { queue.insert(url, at: 0) } else { queue.append(url) }
        states[url.path] = .waiting
        next()
    }

    private func stopWaiting(_ path: String, id: UUID) {
        let waiter = waiters[path]?.removeValue(forKey: id)
        if waiters[path]?.isEmpty == true { waiters[path] = nil }
        waiter?.resume(returning: nil)
    }

    /// For a Chinese lecture, `limit` measures idle time while its audio is being read.
    /// Queued files, playback waits, and other languages keep the original deadline.
    func ready(_ url: URL, limit: Double = 90) async -> Transcript? {
        if let t = transcript(for: url) { return t }
        guard Self.available, !Task.isCancelled, limit.isFinite, limit > 0,
              states[url.path] != .failed else { return nil }
        make(url, soon: true)
        let id = UUID(), started = ContinuousClock.now
        let timer = Task { @MainActor in
            var since = started
            while true {
                do { try await Task.sleep(until: since.advanced(by: .seconds(limit)), clock: .continuous) }
                catch { return }
                guard self.waiters[url.path]?[id] != nil else { return }
                guard self.working == url, self.states[url.path] == .working,
                      let advanced = self.lastChineseAdvance, advanced > since else { break }
                since = advanced
            }
            self.stopWaiting(url.path, id: id)
        }
        defer { timer.cancel() }
        let result: Transcript? = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                guard !Task.isCancelled else { cont.resume(returning: nil); return }
                waiters[url.path, default: [:]][id] = cont
            }
        } onCancel: {
            // Other callers may still be waiting for this same background job.
            Task { @MainActor in self.stopWaiting(url.path, id: id) }
        }
        return Task.isCancelled ? nil : result
    }

    private func next() {
        guard working == nil, !queue.isEmpty else { return }
        let url = queue.removeFirst()
        working = url
        states[url.path] = .working
        activeProgress = ProgressSnapshot(step: .preparing, updated: Date())
        let urgent = !(waiters[url.path]?.isEmpty ?? true)
        let (events, reporter) = AsyncStream<(TranscriptionStep, Bool)>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = Task { @MainActor in
            for await (step, chinese) in events {
                guard self.states[url.path] == .working, self.activeProgress?.step != step else { continue }
                if case .recognizing(let current) = step {
                    guard current.isFinite else { continue }
                    if case .recognizing(let last) = self.activeProgress?.step, current <= last { continue }
                    if chinese && current > 0 { self.lastChineseAdvance = .now }
                }
                self.activeProgress = ProgressSnapshot(step: step, updated: Date())
            }
        }
        Task.detached(priority: urgent ? .utility : .background) {
            if !urgent && PlaybackGate.isPlaying {
                reporter.yield((.waitingForPlayback, false))
                await PlaybackGate.waitUntilIdle()
            }
            reporter.yield((.preparing, false))
            let language = await Self.resolve()
            let chinese = language.locale?.language.languageCode?.identifier == "zh"
            let heard = await Self.transcribe(url, language: language) { reporter.yield(($0, chinese)) }
            reporter.finish()
            await observer.value
            await MainActor.run {
                let t = Transcripts.shared
                t.working = nil
                t.activeProgress = nil
                t.lastChineseAdvance = nil
                var result: Transcript?
                switch heard {
                case .heard(let transcript): result = transcript
                case .unsupported(let name):
                    // Not a transcript in the wrong language: none, and said why.
                    t.unsupportedLanguage = name
                    t.states[url.path] = .unsupported
                    for c in (t.waiters[url.path] ?? [:]).values { c.resume(returning: nil) }
                    t.waiters[url.path] = nil
                    t.next()
                    return
                case .failed(let why): t.failureReasons[url.path] = why; result = nil
                }
                if t.stale.remove(url.path) != nil {
                    // Heard from the old file; the new one goes to the back of the line.
                    if t.states[url.path] == .waiting {
                        t.queue.append(url)
                        t.next()
                        return
                    }
                    t.states[url.path] = nil
                } else if let result {
                    t.made[url.path] = result
                    t.states[url.path] = .ready
                    t.save(result, for: url)
                } else {
                    t.states[url.path] = .failed
                }
                for c in (t.waiters[url.path] ?? [:]).values { c.resume(returning: result) }
                t.waiters[url.path] = nil
                t.next()
            }
        }
    }

    // MARK: On disk

    nonisolated static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIJianpianMac/Transcripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func file(for url: URL) -> URL { Self.folder.appendingPathComponent(ReverseAudio.cacheName(for: url) + ".json") }

    private func load(_ url: URL) -> Transcript? {
        guard let data = try? Data(contentsOf: file(for: url)), let t = try? JSONDecoder().decode(Transcript.self, from: data) else { return nil }
        // Heard in another language than the one now set (or the Mac's): heard again.
        if !t.language.isEmpty, let now = currentLanguage, t.language != now { return nil }
        made[url.path] = t
        return t
    }

    func promoteWhisper(_ fresh:Transcript, replacing prior:Transcript, for url:URL) throws {
        let current = transcript(for:url)
        guard (current == nil || current == prior), !fresh.isEmpty, fresh.isTimedChineseASR, working != url,
              !queue.contains(url), prior.language.hasPrefix("zh"), fresh.language.hasPrefix("zh") else {
            throw MCPToolError("讲稿已变更或正在使用，未替换。")
        }
        let destination = file(for:url)
        let backup = Self.folder.appendingPathComponent("before-whisper-\(UUID().uuidString).json")
        try JSONEncoder().encode(prior).write(to:backup,options:.withoutOverwriting)
        try JSONEncoder().encode(fresh).write(to:destination,options:.atomic)
        made[url.path] = fresh
        states[url.path] = .ready
    }

    // Write first. A failed write must not look like a successful correction in the UI.
    func saveReviewed(_ reviewed: Transcript, replacing baseline: Transcript, for url: URL) throws {
        guard transcript(for:url) == baseline, working != url, !queue.contains(url),
              reviewed.uncorrected == baseline.uncorrected else {
            throw MCPToolError("讲稿已经变更或正在识别，请重新复核。")
        }
        try JSONEncoder().encode(reviewed).write(to:file(for:url),options:.atomic)
        made[url.path] = reviewed
        states[url.path] = .ready
    }

    func cache(_ transcript: Transcript, for url: URL) {
        made[url.path] = transcript
        states[url.path] = .ready
        save(transcript, for: url)
    }

    private func save(_ t: Transcript, for url: URL) {
        if let data = try? JSONEncoder().encode(t) { try? data.write(to: file(for: url), options: .atomic) }
    }

    // MARK: Listening

    enum Heard { case heard(Transcript), unsupported(String), failed(String) }

    /// Every word in the file's sound, with its time, in the speech language. Empty if nothing's said.
    nonisolated static func transcribe(_ url: URL, report: (@Sendable (TranscriptionStep) -> Void)? = nil) async -> Heard {
        await transcribe(url, language: resolve(), report: report)
    }

    private nonisolated static func transcribe(_ url: URL, language: (locale: Locale?, name: String),
                                              report: (@Sendable (TranscriptionStep) -> Void)?) async -> Heard {
        guard let locale = language.locale else { return .unsupported(language.name) }
        do {
            guard let transcript = try await read(url, locale: locale, report: report) else {
                return .failed("无法读取原片音频，请检查文件后重试。")
            }
            return .heard(transcript)
        } catch { return .failed(error.localizedDescription) }
    }
}

#if canImport(Speech)
@available(macOS 26, *)
enum SpeechReader {
    // Keep the older caller interface for isolated diagnostics.
    static func checkTiming(_ url:URL, in span:ClosedRange<Double>, language:String) async throws -> Transcript? {
        try await LocalSpeechWitness.checkTiming(url,in:span,language:language)
    }

    static func read(_ url: URL, locale: Locale, vocabulary: [String] = [],
                     range:CMTimeRange? = nil, report: (@Sendable (TranscriptionStep) -> Void)? = nil) async throws -> Transcript? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            return Transcript(words: [], language: "")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange,.transcriptionConfidence])
        // The language's model, once per Mac.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            guard range == nil else { return nil }
            report?(.installingLanguage)
            try await request.downloadAndInstall()
            report?(.preparing)
        }
        guard let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let format = AVAudioFormat(commonFormat: best.commonFormat, sampleRate: best.sampleRate,
                                         channels: best.channelCount, interleaved: true) else { return nil }

        // The file's sound, decoded to what the recogniser wants.
        let reader = try AVAssetReader(asset: asset)
        if let range { reader.timeRange = range }
        let isFloat = format.commonFormat == .pcmFormatFloat32
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: isFloat ? 32 : 16,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if let report {
            // Only the start of the volatile range marks finalized audio, including silent stretches.
            await analyzer.setVolatileRangeChangedHandler { range, changedStart, _ in
                let seconds = range.start.seconds
                if changedStart, seconds.isFinite, seconds >= 0 {
                    report(.recognizing(seconds: seconds.rounded(.down)))
                }
            }
        }
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try await analyzer.setContext(context)
        }
        let collect = Task { () -> [Transcript.Word] in
            var words: [Transcript.Word] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    words.append(Transcript.Word(start: range.start.seconds, end: range.end.seconds, text: text, confidence:run.transcriptionConfidence))
                }
                let end = result.range.end.seconds
                if result.isFinal, end.isFinite, end >= 0 { report?(.recognizing(seconds: end.rounded(.down))) }
            }
            return words
        }
        report?(.recognizing(seconds: 0))
        try await analyzer.start(inputSequence: inputs)
        let stall = StallGuard(reader)
        defer { stall.stop() }
        while let sample = output.copyNextSampleBuffer() {
            stall.tick()
            if let buffer = pcm(sample, format: format) { feed.yield(AnalyzerInput(buffer: buffer)) }
        }
        feed.finish()
        guard reader.status == .completed else {
            await analyzer.cancelAndFinishNow()
            throw reader.error ?? CocoaError(.fileReadUnknown)
        }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        if report != nil { await analyzer.setVolatileRangeChangedHandler(nil) }
        let collected = try await collect.value
        report?(.organizing)
        let words = collected.sorted { $0.start < $1.start }
        return Transcript(words: words, language: locale.identifier)
    }

    /// A decoded chunk of sound as the buffer the recogniser reads.
    private static func pcm(_ sample: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
#endif

// Compare independent, local decodes using unambiguous five-character phrases.
// A second transcript is timing evidence only. It must never replace spoken words.
extension Transcript {
    func measuredOffset(from second: Transcript, in range: ClosedRange<Double>) -> Double? {
        func anchors(_ input: [Word]) -> [String:Double] {
            let tokens = input.filter { $0.start >= range.lowerBound && $0.start < range.upperBound &&
                $0.text.count == 1 && $0.text.first?.isLetter == true }
            var unique = [String:Double](), seen = Set<String>()
            for i in tokens.indices where i + 4 < tokens.count {
                let phrase = tokens[i...i+4].map(\.text).joined()
                if seen.insert(phrase).inserted { unique[phrase] = tokens[i].start }
                else { unique.removeValue(forKey:phrase) }
            }
            return unique
        }
        let a = anchors(words), b = anchors(second.words)
        let matches = a.compactMap { key,time in b[key].map { (time,$0-time) } }
        guard matches.count >= 16 else { return nil }
        let offset = matches.map { $0.1 }.sorted()[matches.count/2]
        let agreeing = matches.filter { abs($0.1-offset) <= 0.15 }
        guard abs(offset) >= 0.18, abs(offset) <= 0.85,
              agreeing.count * 4 >= matches.count * 3,
              agreeing.contains(where: { $0.0 < range.lowerBound+4 }),
              agreeing.contains(where: { $0.0 > range.upperBound-5 }) else { return nil }
        return offset
    }
}
