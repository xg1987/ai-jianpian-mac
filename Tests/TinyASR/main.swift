import Foundation

// Isolate only the external tools, tiny fixture source stamp and app errors.
// The production reader, process boundary, decoding, vocabulary and cache rules run unmodified.
struct MCPToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

enum CourseTopics {
    static func sourceStamp(_ url: URL) -> String {
        guard url.isFileURL else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}

struct LocalSpeechWitness {
    static var installed: Self? = Self()
    static var attempts = 0
    let label = "Whisper fixture"
    func timed(_ source: URL, language: String, report: (@Sendable (TranscriptionStep) -> Void)?) async throws -> Transcript {
        Self.attempts += 1
        return Transcript(words: [.init(start: 0, end: 1, text: "复听")], language: language, recognizer: label)
    }
}

@main enum Contracts {
    static let locale = Locale(identifier: "zh_CN")
    static let valid = #"[{"text":"七杀，","start":0.10,"end":0.46}]"#
    static let tail = #"[{"text":"ABC","start":0.80,"end":1.04}]"#
    static func decode(_ lines: String, _ origin: Double = 5, _ duration: Double = 1) throws -> Transcript {
        try TinyASR.decode(Data(lines.utf8), origin: origin, duration: duration, language: locale.identifier)
    }

    static func unitChecks() throws {
        let t = try decode(valid + "\n" + tail)
        precondition(t.isTinyASR && t.isTimedChineseASR && !t.isWhisper)
        precondition(t.words.map(\.text) == ["七","杀","，","ABC"])
        precondition(t.words[0].start == 5.1 && t.words[2].end == 5.46 && t.words[3].start == 5.8 && t.words[3].end == 6)
        precondition(t.words[2].segmentEnd == true && t.words[3].segmentEnd == true)
        precondition(zip(t.words,t.words.dropFirst()).allSatisfy { $0.end <= $1.start })
        for bad in ["","[]","invalid",valid + "\n[",valid + "\n" + valid,
                    #"[{"text":"。","start":0,"end":0.2}]"#,
                    #"[{"text":"字","start":-1,"end":1}]"#,
                    #"[{"text":"字","start":0.5,"end":0.5}]"#,
                    #"[{"text":"字","start":0.5,"end":2}]"#] {
            precondition((try? decode(bad)) == nil, bad)
        }
        precondition((try? decode(valid,.nan)) == nil && (try? decode(valid,0,0)) == nil)
        print("PASS offset, punctuation, pauses, bounds, overlap, partial JSON, empty audio")
        let hints = TinyASR.phrases([" 甲乙 ", "甲乙","武曲","星","x1","甲乙丙丁戊己庚辛壬癸甲乙丙"], traditional:false)
        precondition(Array(hints.prefix(2)) == ["甲乙","武曲"] && Set(hints).count == hints.count)
        precondition(hints.contains("七杀") && hints.allSatisfy { (2...12).contains($0.count) && $0.allSatisfy(ChineseCaptions.isHan) })
        precondition(TinyASR.phrases(["传统文化"], traditional:true).first == "傳統文化")
        print("PASS user hints, duplicates, short domain terms and traditional Chinese")
        var cached = t
        cached.vocabularyTag = "v1"
        func accepts(_ mode: String, tag: String = "v1") -> Bool {
            CaptionCache.canReuse(cached,locale:locale,tag:tag,engine:mode)
        }
        precondition(accepts("auto") && accepts("tinyasr") && !accepts("whisper") && !accepts("auto",tag:"v2"))
        cached.recognizer = "Whisper fixture"
        precondition(accepts("auto") && accepts("whisper") && !accepts("tinyasr"))
        cached.words[0].originalSpelling = "其"
        precondition(accepts("tinyasr",tag:"v2"))
        print("PASS cache compatibility, stale hints and manual correction protection")
    }

    // The helper runs inside the same temporary job folder as the real decoder.
    static func fixture() throws {
        struct Job: Decodable { let source, language: String; let terms: [String] }
        let job = try JSONDecoder().decode(Job.self,from:Data(contentsOf:URL(fileURLWithPath:"job.json")))
        guard job.language == "zh-Hans", job.terms.first == "专有词" else { exit(4) }
        let input = URL(fileURLWithPath:job.source)
        let mode = try String(contentsOf:input,encoding:.utf8)
        if mode == "changed" { try "replacement".write(to:input,atomically:true,encoding:.utf8) }
        if mode == "fail" { exit(3) }
        if mode != "incomplete" {
            try #"{"origin":0,"duration":1}"#.write(toFile:"complete.json",atomically:true,encoding:.utf8)
        }
        print(mode == "corrupt" ? "[{" : valid)
    }

    static func main() async throws {
        if CommandLine.arguments[0].hasSuffix("tinyasr-cli") { try fixture(); return }
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath,isDirectory:true)
        precondition(Bundle.main.resourceURL!.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path)
        precondition(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == root.appendingPathComponent("home").resolvingSymlinksInPath().path)
        try unitChecks()
        let source = root.appendingPathComponent("sample")
        let defaults = UserDefaults.standard
        func choose(_ mode: String) { defaults.set(mode,forKey:ChineseASR.preferenceKey) }
        func read(_ mode: String) async throws -> Transcript {
            try mode.write(to:source,atomically:true,encoding:.utf8)
            return try await ChineseASR.read(source,locale:locale,hints:["专有词"],report:nil)
        }
        func reject(_ mode: String) async {
            do { _ = try await read(mode); fatalError("accepted \(mode)") } catch {}
        }

        choose("unknown")
        precondition(ChineseASR.mode == .auto && !ChineseASR.tinyAvailable)
        let missing = try await read("good")
        precondition(missing.isWhisper && LocalSpeechWitness.attempts == 1)
        choose("tinyasr")
        await reject("good")
        let dir = root.appendingPathComponent("TinyASR",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        for name in ["zh.tzf","silero_vad.onnx"] { try Data().write(to:dir.appendingPathComponent(name)) }
        try FileManager.default.copyItem(at:Bundle.main.executableURL!,to:dir.appendingPathComponent("tinyasr-cli"))
        precondition(ChineseASR.tinyAvailable)
        let tiny = try await read("good")
        precondition(tiny.isTinyASR)
        for mode in ["fail","corrupt","incomplete"] { await reject(mode) }
        precondition(LocalSpeechWitness.attempts == 1)
        choose("whisper")
        let whisper = try await read("good")
        precondition(whisper.isWhisper && LocalSpeechWitness.attempts == 2)
        LocalSpeechWitness.installed = nil
        await reject("good")
        choose("auto")
        await reject("corrupt")
        LocalSpeechWitness.installed = LocalSpeechWitness()
        let first = try await read("good")
        precondition(first.isTinyASR)
        for mode in ["fail","corrupt","incomplete"] {
            let fallback = try await read(mode)
            precondition(fallback.isWhisper)
        }
        precondition(LocalSpeechWitness.attempts == 5)
        print("PASS explicit engine isolation, automatic fallback, missing model and helper failures")
        await reject("changed")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ChineseASR.read(source,locale:locale,hints:[],report:nil)
        }
        do { _ = try await cancelled.value; fatalError("ignored cancellation") } catch is CancellationError {}
        precondition(LocalSpeechWitness.attempts == 5)
        print("PASS cancellation and changed source do not start Whisper fallback")
    }
}
