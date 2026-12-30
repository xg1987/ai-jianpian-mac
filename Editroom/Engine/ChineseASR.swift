import Foundation

/// Chinese primary recognition. A second transcript is still only evidence for
/// the existing GPT review; it cannot authorize edits or replace manual text.
enum ChineseASR {
    static let preferenceKey = "course.chineseASR"
    enum Mode: String { case auto, tinyasr, whisper }
    static var mode: Mode {
        Mode(rawValue:UserDefaults.standard.string(forKey:preferenceKey) ?? "") ?? .auto
    }
    static var tinyAvailable: Bool { TinyASR.installed != nil }
    static var preferredLabel: String {
        switch mode {
        case .tinyasr: return "TinyASR"
        case .auto where tinyAvailable: return "TinyASR"
        default: return LocalSpeechWitness.installed?.label ?? "Whisper（未找到本机模型）"
        }
    }

    static func read(_ url:URL, locale:Locale, hints:[String],
                     report:(@Sendable (TranscriptionStep)->Void)?) async throws -> Transcript {
        let selected = mode
        let stamp = CourseTopics.sourceStamp(url)
        guard url.isFileURL else { throw MCPToolError("语音识别只读取本机素材。") }
        func check() throws {
            try Task.checkCancellation()
            guard selected == mode, stamp == CourseTopics.sourceStamp(url) else {
                throw MCPToolError("识别设置或原片已变化，未保存本次转写。")
            }
        }
        try check()
        let whisper = LocalSpeechWitness.installed
        if selected != .whisper {
            if let engine = TinyASR.installed {
                do {
                    let result = try await engine.timed(url,locale:locale,hints:hints,report:report)
                    try check()
                    return result
                } catch {
                    try check()
                    guard selected == .auto, whisper != nil, !(error is CancellationError) else { throw error }
                    report?(.preparing)
                }
            } else if selected == .tinyasr {
                throw MCPToolError("未找到 TinyASR 中文模型或识别程序，请在设置中选择其他可用引擎。")
            }
        }
        guard let whisper else { throw MCPToolError("找不到可用的本机中文语音识别引擎。") }
        let result = try await whisper.timed(url,language:locale.identifier,report:report)
        try check()
        return result
    }
}

struct TinyASR {
    let executable: URL
    static var installed: Self? {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("TinyASR") else { return nil }
        let binary = root.appendingPathComponent("tinyasr-cli")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath:binary.path),
              ["zh.tzf","silero_vad.onnx"].allSatisfy({ fm.isReadableFile(atPath:root.appendingPathComponent($0).path) })
        else { return nil }
        return Self(executable:binary)
    }

    // Explicit phrases, not display keywords. A user's own spellings take
    // precedence. No forced substitutions, no prompts containing transcript text.
    static let courseTerms = """
    代一宸 一宸老师 紫微斗数 紫微 天同 天机 太阳 武曲 廉贞 天府 太阴 贪狼 巨门 天相 天梁 七杀 破军
    紫微星 天机星 武曲星 天梁星 天相星 太阴星 破军星 命宫 夫妻宫 兄弟宫 子女宫 财帛宫 官禄宫 田宅宫
    迁移宫 疾厄宫 福德宫 交友宫 父母宫 化禄 化权 化科 化忌 禄存 流年 大运 身弱 身强 天干 地支 四柱
    八字 庚金 甲木 奇门遁甲 阴盘奇门 阴盘 地盘 天盘 九宫 八门 值符 值使 五行 易经 风水 传统文化
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init)

    static func phrases(_ custom:[String], traditional:Bool) -> [String] {
        var result = [String](), seen = Set<String>()
        for value in custom + courseTerms {
            let text = value.trimmingCharacters(in:.whitespacesAndNewlines)
            guard (2...12).contains(text.count),text.allSatisfy(ChineseCaptions.isHan) else { continue }
            let word = traditional ? text.applyingTransform(StringTransform("Traditional-Simplified"), reverse:true) ?? text : text
            if seen.insert(word).inserted { result.append(word) }
            if result.count == 64 { break }
        }
        return result
    }

    private struct Job:Encodable { let source, language:String; let terms:[String] }
    private struct Completion:Decodable { let origin, duration:Double }
    private struct Unit:Decodable { let text:String; let start, end:Double }

    static func decode(_ data:Data, origin:Double, duration:Double, language:String) throws -> Transcript {
        let invalid = MCPToolError("TinyASR 的字词时间不完整，未采用本次转写。")
        guard origin.isFinite, duration.isFinite, duration > 0, origin+duration > 0 else { throw invalid }
        var words = [Transcript.Word]()
        let decoder = JSONDecoder()
        for line in data.split(separator:10) {
            try Task.checkCancellation()
            let units = try decoder.decode([Unit].self,from:Data(line))
            for unit in units {
                let start = max(0,origin + unit.start)
                let end = origin + min(duration,unit.end)
                guard unit.start >= 0, unit.end <= duration + 0.25, end > start,
                      start >= (words.last?.end ?? 0), !unit.text.isEmpty else { throw invalid }
                // Native Chinese items can carry trailing punctuation. Keep it
                // separate for term matching, with no extra time beyond the word.
                let pieces = unit.text.contains(where:ChineseCaptions.isHan)
                    ? unit.text.map { String($0) } : [unit.text]
                // A trailing quote and comma have no independent voice.
                // Keep distinct edit keys without taking most of a syllable
                // away from its last spoken character.
                let marks = pieces.filter { $0.allSatisfy(\.isPunctuation) }.count
                let markStep = min(0.002, (end-start)/Double(pieces.count))
                let step = (end-start-markStep*Double(marks))/Double(max(1,pieces.count-marks))
                var a = start
                for (k,piece) in pieces.enumerated() {
                    let width = piece.allSatisfy(\.isPunctuation) ? markStep : step
                    let b = k+1 == pieces.count ? end : a+width
                    guard b > a else { throw invalid }
                    words.append(.init(start:a,end:b,text:piece))
                    a = b
                }
            }
            if !units.isEmpty { words[words.count-1].segmentEnd = true }
        }
        guard words.contains(where: { $0.text.contains { $0.isLetter || $0.isNumber } }) else {
            throw MCPToolError("TinyASR 未识别到可用语音，原稿已保留。")
        }
        return Transcript(words:words,language:language,recognizer:"TinyASR 中文")
    }

    func timed(_ source:URL, locale:Locale, hints:[String],
               report:(@Sendable (TranscriptionStep)->Void)?) async throws -> Transcript {
        try Task.checkCancellation()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        let traditional = locale.language.script?.identifier == "Hant"
        let job = Job(source:source.path,language:traditional ? "zh-Hant" : "zh-Hans",
                      terms:Self.phrases(hints,traditional:traditional))
        try JSONEncoder().encode(job).write(to:dir.appendingPathComponent("job.json"))
        let raw = dir.appendingPathComponent("words.jsonl")
        try Data().write(to:raw)
        let output = try FileHandle(forWritingTo:raw)
        defer { try? output.close() }
        let child = Process()
        child.executableURL = executable
        child.currentDirectoryURL = dir
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        child.qualityOfService = .utility
        child.environment = ["PATH":"/usr/bin:/bin","TMPDIR":dir.path,"HOME":dir.path]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let progress = dir.appendingPathComponent("progress")
        var seconds = 0.0, last = ContinuousClock.now
        while child.isRunning {
            try Task.checkCancellation()
            if let value = try? String(contentsOf:progress,encoding:.utf8),
               let now = Double(value), now.isFinite, now > seconds {
                seconds = now
                last = .now
                report?(.recognizing(seconds:now))
            }
            if ContinuousClock.now - last > .seconds(90) {
                throw MCPToolError("TinyASR 长时间没有进度，原稿已保留。")
            }
            try await Task.sleep(for:.milliseconds(120))
        }
        try Task.checkCancellation()
        guard child.terminationReason == .exit, child.terminationStatus == 0,
              let data = try? Data(contentsOf:dir.appendingPathComponent("complete.json")) else {
            throw MCPToolError("TinyASR 未能完整读取本机音轨，原稿已保留。")
        }
        let result = try JSONDecoder().decode(Completion.self,from:data)
        report?(.organizing)
        return try Self.decode(Data(contentsOf:raw),origin:result.origin,duration:result.duration,language:locale.identifier)
    }
}
