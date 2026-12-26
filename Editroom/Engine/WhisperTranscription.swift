import AVFoundation
import Foundation

/// Whisper.cpp full JSON includes centisecond DTW anchors. The offsets on a
/// whole sentence can include seconds of silence and must not be used as word starts.
extension LocalSpeechWitness {
    private struct Output: Decodable {
        struct Token: Decodable {
            let text:String
            let id:Int
            let p:Double
            let t_dtw:Double
        }
        struct Segment: Decodable {
            let text:String
            let tokens:[Token]
        }
        let transcription:[Segment]
    }

    static func timedWords(_ data:Data, start:Double, duration:Double, simplified:Bool) throws -> [Transcript.Word] {
        let reply = try JSONDecoder().decode(Output.self,from:data)
        let invalid = MCPToolError("Whisper 字词或时间对齐不完整，未采用本次转写。")
        guard duration > 0, duration.isFinite, start.isFinite, start >= 0 else { throw invalid }
        var segmentEnds = Set<Int>()
        var units = [(text:String, time:Double, probability:Double)]()
        for segment in reply.transcription {
            let tokens = segment.tokens.filter { $0.id >= 0 && $0.id < 50257 }
            guard tokens.map(\.text).joined() == segment.text else { throw invalid }
            for token in tokens {
                let text = token.text.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let time = token.t_dtw / 100
                guard time >= 0, time <= duration+0.25, token.p.isFinite else { throw invalid }
                let previous = units.last?.time ?? 0
                guard time >= previous - 0.25 else { throw invalid }
                units.append((text,max(time,previous),min(1,max(0,token.p))))
            }
            segmentEnds.insert(units.count)
        }
        var words = [Transcript.Word]()
        var i = 0
        while i < units.count {
            // Decode equal-time tokens together, then divide only the short spoken
            // interval. A long gap before the next token remains an actual gap.
            let anchor = units[i].time
            var j = i+1
            while j < units.count && units[j].time == anchor { j += 1 }
            var pieces = [(String,Double)]()
            for t in units[i..<j] {
                let text = simplified ? (t.text.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? t.text) : t.text
                if text.contains(where:ChineseCaptions.isHan) {
                    pieces += text.map { (String($0),t.probability) }
                } else { pieces.append((text,t.probability)) }
            }
            let next = j < units.count ? units[j].time : duration
            let begin = min(anchor,max(0,duration-0.01))
            let end = min(duration,next,begin+0.32*Double(pieces.count)+0.06)
            guard end > begin, !pieces.isEmpty else { throw invalid }
            let step = (end-begin)/Double(pieces.count)
            for (k,piece) in pieces.enumerated() {
                let a = start + (begin + Double(k)*step)
                let b = start + (k+1 == pieces.count ? end : begin+Double(k+1)*step)
                guard a < b, a >= (words.last?.end ?? start) else { throw invalid }
                words.append(.init(start:a,end:b,text:piece.0,confidence:step < 0.035 ? 0 : piece.1))
            }
            if segmentEnds.contains(j) { words[words.count-1].segmentEnd = true }
            i = j
        }
        return words
    }

    // Context overlaps, ownership does not. A decoder can invent the final
    // phrase at a hard cutoff. Keep the interior of each decode by source time.
    static func interior(_ decoded:[Transcript.Word], from:Double, to:Double) -> [Transcript.Word] {
        decoded.compactMap { word in
            guard word.start >= from, word.start < to else { return nil }
            var kept = word
            kept.end = min(kept.end,to)
            return kept
        }
    }

    /// Select a quiet time in the last 15 seconds of the owned region.
    static func cutMilliseconds(_ file:URL, length:Double, final:Bool) throws -> Int {
        let total = Int((length*1000).rounded())
        guard !final, total >= 30000 else { return total }
        let audio = try AVAudioFile(forReading:file,commonFormat:.pcmFormatInt16,interleaved:true)
        let size = 320 // 20 ms at 16 kHz
        guard audio.processingFormat.sampleRate == 16000,
              let buffer = AVAudioPCMBuffer(pcmFormat:audio.processingFormat,frameCapacity:AVAudioFrameCount(size)),
              let samples = buffer.int16ChannelData?[0] else { throw MCPToolError("无法测量原声停顿。") }
        let first = (total-15000)/20
        audio.framePosition = AVAudioFramePosition(first*size)
        var power = [Double]()
        for _ in first..<(total/20) {
            try audio.read(into:buffer,frameCount:AVAudioFrameCount(size))
            if buffer.frameLength < size { break }
            var sum = 0.0
            for k in 0..<size { let x = Double(samples[k]); sum += x*x }
            power.append(sum)
        }
        guard power.count >= 15 else { throw MCPToolError("复核音频不完整。") }
        var best = Double.infinity, index = 0
        for i in 6..<(power.count-6) {
            let energy = power[(i-6)...(i+6)].reduce(0,+)
            if energy <= best { best = energy; index = i }
        }
        return (first+index)*20
    }

    func timed(_ source:URL, language:String, span:ClosedRange<Double>? = nil,
               report:(@Sendable (TranscriptionStep)->Void)? = nil) async throws -> Transcript {
        guard source.isFileURL else { throw MCPToolError("Whisper 只读取本机素材。") }
        let stamp = CourseTopics.sourceStamp(source)
        let asset = AVURLAsset(url:source)
        guard let track = try await asset.loadTracks(withMediaType:.audio).first else {
            throw MCPToolError("素材没有可读取的音轨。")
        }
        let range = try await track.load(.timeRange)
        let lower = max(0,span?.lowerBound ?? 0,range.start.seconds)
        let upper = min(span?.upperBound ?? range.end.seconds,range.end.seconds)
        guard lower.isFinite,upper.isFinite,upper > lower else { throw MCPToolError("原声范围无效。") }
        let simplified = Locale(identifier:language).language.script?.identifier != "Hant"
        let fm = FileManager.default
        var cursor = lower
        var words = [Transcript.Word]()
        while cursor < upper-0.0005 {
            try Task.checkCancellation()
            guard CourseTopics.sourceStamp(source) == stamp else { throw MCPToolError("原片已变化，请重新转写。") }
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer { try? fm.removeItem(at:dir) }
            let file = dir.appendingPathComponent("sample.wav")
            let contextStart = max(lower,cursor-6)
            let bound = min(upper,cursor+152)
            try await extract(source,from:contextStart,to:bound,into:file)
            let final = bound == upper
            let ms = try Self.cutMilliseconds(file,length:bound-contextStart-(final ? 0 : 8),final:final)
            let end = final ? upper : contextStart + Double(ms)/1000
            let options = ["-ojf","-nfa","-dtw",alignment,"-mc","0"]
            let data = try await run(in:dir,options:options,limit:max(65,Int(end-cursor)*3))
            try Task.checkCancellation()
            let chunk = try Self.timedWords(data,start:contextStart,duration:bound-contextStart,simplified:simplified)
            words.append(contentsOf:Self.interior(chunk,from:cursor,to:end))
            cursor = end
            report?(.recognizing(seconds:cursor))
        }
        guard CourseTopics.sourceStamp(source) == stamp else { throw MCPToolError("原片已变化，未保存转写。") }
        report?(.organizing)
        return Transcript(words:words,language:language,recognizer:label)
    }

    static func checkTiming(_ url:URL,in span:ClosedRange<Double>,language:String) async throws -> Transcript? {
        guard language.hasPrefix("zh"),span.upperBound-span.lowerBound <= 90,
              let engine = installed else { return nil }
        let copy = try await engine.timed(url,language:language,span:span)
        return copy.isEmpty ? nil : copy
    }
}
