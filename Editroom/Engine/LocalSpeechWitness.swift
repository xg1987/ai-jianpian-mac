import AVFoundation
import Foundation

/// Offline Whisper engine. No runtime downloads or network calls.
struct LocalSpeechWitness {
    let binary: URL
    let model: URL

    var turbo:Bool { model.lastPathComponent == "ggml-large-v3-turbo.bin" }
    var label:String { turbo ? "Whisper Large V3 Turbo" : "Whisper Large V3" }
    var alignment:String { turbo ? "large.v3.turbo" : "large.v3" }

    static func find(turbo:Bool) -> Self? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        #if EDITROOM_QA
        // Only the test binary may read the installed weights from outside its isolated home.
        let root = ProcessInfo.processInfo.environment["QA_WHISPER_ROOT"].map { URL(fileURLWithPath:$0) }
            ?? home.appendingPathComponent("Library/Application Support/AIJianpianMac")
        #else
        let root = home.appendingPathComponent("Library/Application Support/AIJianpianMac")
        #endif
        let binaries = [root.appendingPathComponent("Whisper/1.9.6/whisper-cli"),
                        URL(fileURLWithPath:"/opt/homebrew/bin/whisper-cli"),URL(fileURLWithPath:"/usr/local/bin/whisper-cli")]
        let name = turbo ? "ggml-large-v3-turbo.bin" : "ggml-large-v3.bin"
        let paths = [root.appendingPathComponent("Models/"+name), home.appendingPathComponent(".cache/hyperframes/whisper/models/"+name)]
        guard let binary = binaries.first(where:{ fm.isExecutableFile(atPath:$0.path) }),
              let model = paths.first(where:{ fm.isReadableFile(atPath:$0.path) }) else { return nil }
        return Self(binary:binary,model:model)
    }

    static var installed: Self? { find(turbo:true) ?? find(turbo:false) }
    static func witness(for script:Transcript) -> Self? {
        find(turbo:script.recognizer == "Whisper Large V3") ?? installed
    }

    private struct Reply: Decodable {
        struct Line: Decodable { let text:String }
        let transcription:[Line]
    }

    func extract(_ source:URL, from:Double, to:Double, into url:URL) async throws {
        guard source.isFileURL, from >= 0, to > from, to-from <= 160 else { throw MCPToolError("无效的复听范围。") }
        let asset = AVURLAsset(url:source)
        guard let track = try await asset.loadTracks(withMediaType:.audio).first else { throw MCPToolError("无法读取本机原声。") }
        let reader = try AVAssetReader(asset:asset)
        reader.timeRange = CMTimeRange(start:CMTime(seconds:from,preferredTimescale:48000),
                                       end:CMTime(seconds:to,preferredTimescale:48000))
        let settings:[String:Any] = [AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:16000,
            AVNumberOfChannelsKey:1, AVLinearPCMBitDepthKey:16, AVLinearPCMIsFloatKey:false,
            AVLinearPCMIsBigEndianKey:false, AVLinearPCMIsNonInterleaved:false]
        let output = AVAssetReaderTrackOutput(track:track,outputSettings:settings)
        guard reader.canAdd(output) else { throw MCPToolError("原声格式无法读取。") }
        reader.add(output)
        guard reader.startReading() else { throw MCPToolError("无法截取复听片段。") }
        defer { reader.cancelReading() }
        let file = try AVAudioFile(forWriting:url,settings:settings,commonFormat:.pcmFormatInt16,interleaved:true)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0 else { continue }
            guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(count)),
                  let bytes = buffer.int16ChannelData?[0], let block = CMSampleBufferGetDataBuffer(sample),
                  CMBlockBufferGetDataLength(block) == 2*count,
                  CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:2*count,destination:bytes) == noErr
            else { throw MCPToolError("复听片段不完整。") }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from:buffer)
        }
        guard reader.status == .completed, file.length > 0 else { throw MCPToolError("原声片段不可用。") }
    }

    func hear(_ source:URL, from:Double, to:Double) async throws -> String {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        let file = dir.appendingPathComponent("sample.wav")
        try await extract(source,from:from,to:to,into:file)
        let data = try await run(in:dir,options:["-oj"],limit:45)
        let text = try JSONDecoder().decode(Reply.self,from:data).transcription.map(\.text).joined()
        guard !text.isEmpty else { throw MCPToolError("没有听到可辨识的语音。") }
        return text
    }

    func run(in dir:URL,options:[String],limit seconds:Int) async throws -> Data {
        let file = dir.appendingPathComponent("sample.wav")
        let child = Process()
        child.executableURL = binary
        child.currentDirectoryURL = dir
        child.arguments = ["-t","3","-m",model.path,"-l","zh","-f",file.path,"-of",dir.appendingPathComponent("heard").path] + options
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.qualityOfService = .utility
        child.environment = ["PATH":"/usr/bin:/bin","HOME":dir.path,"TMPDIR":dir.path]
        try Task.checkCancellation()
        try child.run()
        let limit = ContinuousClock.now.advanced(by:.seconds(seconds))
        do {
            while child.isRunning {
                if ContinuousClock.now >= limit { throw MCPToolError("Whisper 单段识别超时，保留原文。") }
                try await Task.sleep(for:.milliseconds(120))
            }
        } catch {
            if child.isRunning { child.terminate() }
            throw error
        }
        try Task.checkCancellation()
        guard child.terminationStatus == 0 else { throw MCPToolError("Whisper 识别失败，保留原文。") }
        return try Data(contentsOf:dir.appendingPathComponent("heard.json"))
    }

    func verify(_ source:URL, items:[CourseSpeechReview.Item], window:CourseSpeechReview.Window) async throws -> [CourseSpeechReview.Item] {
        let text = try await hear(source,from:window.start,to:window.end)
        var result = items
        for i in window.indices {
            result[i].second = text
            result[i].soundOnly = CourseSpeechReview.sameSound(items[i],in:text)
            result[i].supported = CourseSpeechReview.anchored(items[i],in:text)
        }
        return result
    }
}
