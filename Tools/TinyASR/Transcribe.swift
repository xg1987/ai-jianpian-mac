// Out-of-process file decoder. Only the parent knows the private work directory.
// PCM stays in a sliding window, even for a multi-hour lecture.
import AVFoundation
import Foundation

@main
enum Transcribe {
    struct Input: Decodable {
        let source: String
        let language: String
        let terms: [String]
    }
    // The converter pulls input synchronously, possibly several times in
    // one convert call. An instance is confined to one invocation of feed.
    private final class InputBuffer: @unchecked Sendable {
        var pending: AVAudioPCMBuffer?
    }
    enum Failure: Error { case invalidInput, model, audio, timeline, incomplete }
    static func main() async {
        do { try await transcribe() }
        catch { exit(1) } // The parent never consumes partial results.
    }

    static func transcribe() async throws {
        let job = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath:"job.json")))
        guard job.source.hasPrefix("/"), ["zh-Hans","zh-Hant"].contains(job.language),
              job.terms.count <= 64 else { throw Failure.invalidInput }
        let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        var error = [CChar](repeating:0, count:512)
        guard let model = tinyasr_load_file(root.appendingPathComponent("zh.tzf").path,
                                           root.appendingPathComponent("silero_vad.onnx").path, &error, 512)
        else { throw Failure.model }
        defer { tinyasr_free(model) }
        tinyasr_set_threads(model, 4)
        guard let file = tinyasr_file_new(model,job.language,4,&error,512) else { throw Failure.model }
        defer { tinyasr_file_free(file) }
        if !job.terms.isEmpty {
            editroom_phrases(file,job.terms.joined(separator:"\n"),0.75)
        }
        let asset = AVURLAsset(url:URL(fileURLWithPath:job.source))
        guard let track = try await asset.loadTracks(withMediaType:.audio).first else { throw Failure.audio }
        let range = try await track.load(.timeRange)
        guard range.start.seconds.isFinite, range.end.seconds.isFinite, range.end.seconds > 0 else { throw Failure.timeline }
        // AVAssetReader resampling can accumulate hundreds of milliseconds of
        // drift over several hours. Keep the original sample clock and use one
        // continuous converter across all buffers, including timeline gaps.
        guard let description = try await track.load(.formatDescriptions).first,
              let rate = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee.mSampleRate,
              rate.isFinite, (8000...384000).contains(rate),
              let input = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1),
              let mono = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)
        else { throw Failure.audio }
        let converter = rate == 16000 ? nil : AVAudioConverter(from:input,to:mono)
        guard rate == 16000 || converter != nil else { throw Failure.audio }
        let reader = try AVAssetReader(asset:asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:rate, AVNumberOfChannelsKey:1,
            AVLinearPCMBitDepthKey:32, AVLinearPCMIsFloatKey:true, AVLinearPCMIsBigEndianKey:false,
            AVLinearPCMIsNonInterleaved:false
        ])
        guard reader.canAdd(output) else { throw Failure.audio }
        reader.add(output)
        guard reader.startReading() else { throw Failure.audio }
        defer { reader.cancelReading() }
        let stream = FileHandle.standardOutput
        func drain() throws {
            while let line = tinyasr_file_next(file) {
                try stream.write(contentsOf: Data(bytes:line,count:strlen(line)))
                try stream.write(contentsOf: Data([10]))
            }
        }
        var convertedSamples = 0
        func feed(_ pcm: [Float]?, _ count: Int) throws {
            guard let converter else {
                if let pcm {
                    tinyasr_file_push(file,pcm,count)
                    convertedSamples += count
                    try drain()
                }
                return
            }
            let chunk = InputBuffer()
            if let pcm {
                guard let buffer = AVAudioPCMBuffer(pcmFormat:input,frameCapacity:AVAudioFrameCount(count)),
                      let dst = buffer.floatChannelData?[0] else { throw Failure.audio }
                buffer.frameLength = AVAudioFrameCount(count)
                pcm.withUnsafeBufferPointer { dst.update(from:$0.baseAddress!,count:count) }
                chunk.pending = buffer
            }
            guard let converted = AVAudioPCMBuffer(pcmFormat:mono,frameCapacity:8192) else { throw Failure.audio }
            while true {
                var problem: NSError?
                converted.frameLength = 0
                let status = converter.convert(to:converted,error:&problem) { _,state in
                    if let next = chunk.pending {
                        chunk.pending = nil
                        state.pointee = .haveData
                        return next
                    }
                    state.pointee = pcm == nil ? .endOfStream : .noDataNow
                    return nil
                }
                guard status != .error, let floats = converted.floatChannelData?[0] else { throw Failure.audio }
                if converted.frameLength > 0 {
                    let n = Int(converted.frameLength)
                    tinyasr_file_push(file,floats,n)
                    convertedSamples += n
                    try drain()
                }
                if status == .endOfStream || status == .inputRanDry {
                    guard chunk.pending == nil else { throw Failure.audio }
                    return
                }
                guard converted.frameLength > 0 else { throw Failure.audio }
            }
        }
        // Preserve non-zero track origins and real discontinuities instead of
        // collapsing holes in a recording into the text's clock.
        var origin: Double?
        var samples = 0
        var nextReport = 0
        let zero = [Float](repeating:0,count:16000)
        while let sample = output.copyNextSampleBuffer() {
            try autoreleasepool {
                let n = CMSampleBufferGetNumSamples(sample)
                guard n > 0 else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard pts.isFinite, pts >= -10, pts <= range.end.seconds+1,
                      let block = CMSampleBufferGetDataBuffer(sample),
                      CMBlockBufferGetDataLength(block) == n*4 else { throw Failure.audio }
                let first = origin ?? pts
                origin = first
                let delta = Int(((pts-first)*rate).rounded()) - samples
                if delta > 16 {
                    var missing = delta
                    while missing > 0 {
                        let count = min(missing,zero.count)
                        try feed(zero,count)
                        samples += count
                        missing -= count
                    }
                }
                let skip = delta < -16 ? min(-delta,n) : 0
                guard skip < n else { return }
                var pcm = [Float](repeating:0, count:n-skip)
                guard CMBlockBufferCopyDataBytes(block,atOffset:skip*4,dataLength:(n-skip)*4,destination:&pcm) == noErr
                else { throw Failure.audio }
                try feed(pcm,pcm.count)
                samples += pcm.count
                if samples >= nextReport {
                    try Data(String(Double(samples)/rate).utf8).write(to:URL(fileURLWithPath:"progress"),options:.atomic)
                    nextReport = samples + Int(rate*10)
                }
            }
        }
        try feed(nil,0)
        guard reader.status == .completed, let origin, samples > 0,
              abs(origin+Double(samples)/rate - range.end.seconds) < 0.1,
              abs(Double(samples)/rate - Double(convertedSamples)/16000) < 0.01 else { throw Failure.incomplete }
        tinyasr_file_finish(file)
        try drain()
        let result = ["origin":origin,"duration":min(Double(samples)/rate,range.end.seconds-origin)]
        try JSONEncoder().encode(result).write(to:URL(fileURLWithPath:"complete.json"),options:.atomic)
    }
}
