import AVFoundation
import os

/// Observable delivery cues, not a diagnosis of a speaker's emotional state.
struct CourseExpression {
    let tone: String
    let detail: String
    let pitch: Double?
    let volume: Double?
    let emphasisWeight: Int
    var relative: Int? = nil

    var description: String {
        guard volume != nil else { return tone + " · 语音证据不足" }
        guard let relative else { return tone + " · 暂无同课对照" }
        let level = relative > 0 ? "起伏较强" : relative < 0 ? "起伏较小" : "起伏适中"
        return tone + " · 同课" + level
    }
    var bonus: Int { relative == 1 ? emphasisWeight : 0 }

    // Compare to this recording, so microphone gain and a speaker's usual pitch range
    // cannot turn the entire list into highlights. Flat recordings need no forced winners.
    static func calibrated(_ values:[String:Self]) -> [String:Self] {
        func baseline(_ samples:[Double]) -> Double? {
            guard samples.count >= 5 else { return nil }
            let sorted = samples.sorted()
            return (sorted[(samples.count-1)/2]+sorted[samples.count/2])/2
        }
        let medianPitch = baseline(values.values.compactMap { $0.pitch })
        let medianVolume = baseline(values.values.compactMap { $0.volume })
        return values.mapValues { value in
            var result = value
            result.relative = nil
            guard let volume = value.volume, let center = medianVolume else { return result }
            // A pitch octave error or a single loud noise alone should not dominate.
            var difference = (volume-center)/4
            if let pitch = value.pitch, let mid = medianPitch {
                difference = 0.6*max(-2,min(2,difference)) + 0.4*max(-2,min(2,(pitch-mid)/3))
            }
            result.relative = difference > 0.65 ? 1 : difference < -0.65 ? -1 : 0
            return result
        }
    }

    // Spread distinct windows over the opening, middle and closing. Short clips never
    // count the same audio twice, and long recommendations get up to nine windows.
    static func windows(_ time:ClosedRange<Double>) -> [ClosedRange<Double>] {
        let duration = time.upperBound - time.lowerBound
        guard duration.isFinite, duration >= 0.24 else { return [] }
        let count = min(9,max(3,Int(ceil(min(duration,90)/10))))
        let width = min(1.8,duration/Double(count))
        return (0..<count).map { index in
            let start = time.lowerBound + (duration-width)*Double(index)/Double(count-1)
            return start...min(time.upperBound,start+width)
        }
    }

    static func analyze(_ url: URL, time: ClosedRange<Double>, text: String, pauses: Int) async -> Self {
        let audio = await sample(url, time)
        let visual = Task.isCancelled ? "" : await CourseVisualSample.summary(url,time:time)
        let pace = Double(text.filter(\.isLetter).count) / max(0.1,time.upperBound-time.lowerBound)
        let affect = emotionalWords(text)
        let question = ["？","?","为什么","是不是","怎么办"].contains(where:text.contains)
        let contrast = ["但是","其实","没想到","反而","千万"].contains(where:text.contains)
        let tone = question ? "提问" : contrast ? "转折强调" : text.contains("！") ? "感叹" : "讲述"
        var evidence = [String(format:"%.1f 字/秒，%d 处长停顿",pace,pauses)]
        evidence.append(String(format:"有效原声 %d/%d 段，抽取 %.1f 秒",audio.valid,windows(time).count,audio.seconds))
        if let affect { evidence.append("原话含「" + affect.word + "」，仅作表达线索") }
        if let pitch = audio.pitch { evidence.append(String(format:"音高跨度 %.1f 半音",pitch)) }
        if let volume = audio.volume { evidence.append(String(format:"音量跨度 %.1f dB",volume)) }
        if !visual.isEmpty { evidence.append(visual) }
        return Self(tone:(affect.map { $0.label + "用词 · " } ?? "") + tone,
                    detail:evidence.joined(separator:" · "), pitch:audio.pitch, volume:audio.volume,
                    emphasisWeight:pace < 7 ? (question || contrast || affect != nil ? 3 : 1) : 0)
    }

    static func emotionalWords(_ text:String) -> (label:String,word:String)? {
        let groups = [
            ("担忧",["担心","害怕","焦虑","紧张","压力很大"]),
            ("惊讶",["没想到","居然","竟然","出乎意料"]),
            ("喜悦",["开心","高兴","欣喜","太好了"]),
            ("遗憾",["后悔","可惜","遗憾","难过"]),
            ("愤怒",["生气","愤怒","气死","气愤"]),
            ("鼓励",["加油","你可以的","别怕","不要放弃","放心"])
        ]
        for (label,words) in groups {
            for word in words {
                guard let range = text.range(of:word) else { continue }
                let prefix = text[..<range.lowerBound].suffix(3)
                if ["不","没","别","不用","不要","没有","并非","不再","一点也不"].contains(where:prefix.hasSuffix) { continue }
                return (label,word)
            }
        }
        return nil
    }

    // Normalized autocorrelation on 40 ms of mono 8 kHz PCM. Reject unvoiced samples.
    static func frequency(_ pcm: [Float]) -> Double? {
        guard pcm.count == 320 else { return nil }
        let mean = pcm.reduce(0,+)/320
        let x = pcm.map { $0-mean }
        var best:Float = 0.62, lag = 0
        for d in 20...100 {
            var xy:Float = 0, xx:Float = 0, yy:Float = 0
            for i in d..<320 {
                let a = x[i], b = x[i-d]
                xy += a*b
                xx += a*a
                yy += b*b
            }
            let r = xy / max(0.000001,sqrt(xx*yy))
            if r > best + 0.01 { best = r; lag = d }
        }
        return lag == 0 ? nil : 8000/Double(lag)
    }

    private static func sample(_ url:URL,_ time:ClosedRange<Double>) async -> (pitch:Double?,volume:Double?,valid:Int,seconds:Double) {
        var valid = 0, seconds = 0.0
        var pitches = [Double](), volumes = [Double]()
        // Read PCM directly when available. Some offline machines cannot start an AVAssetReader
        // even for an uncompressed WAV. Use the video track reader for normal course recordings.
        let file = ["wav","aif","aiff","caf"].contains(url.pathExtension.lowercased())
            ? try? AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false) : nil
        let asset = AVURLAsset(url:url)
        let track = try? await asset.loadTracks(withMediaType:.audio).first
        func samples(_ window:ClosedRange<Double>, limit:Int) -> [Float] {
            if let file, (8000...192000).contains(file.processingFormat.sampleRate),
               (1...8).contains(file.processingFormat.channelCount) {
                let format = file.processingFormat, rate = format.sampleRate
                let start = max(0,window.lowerBound) * rate
                let count = AVAudioFrameCount(ceil(Double(limit) * rate / 8000))
                if start < Double(file.length),
                   let input = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:count) {
                    file.framePosition = AVAudioFramePosition(start)
                    if (try? file.read(into:input)) != nil, input.frameLength > 0 {
                        if rate == 8000, format.channelCount == 1, let channels = input.floatChannelData {
                            return Array(UnsafeBufferPointer(start:channels[0],count:Int(input.frameLength)))
                        }
                        if let mono = AVAudioFormat(standardFormatWithSampleRate:8000,channels:1),
                           let converter = AVAudioConverter(from:format,to:mono),
                           let output = AVAudioPCMBuffer(pcmFormat:mono,frameCapacity:AVAudioFrameCount(limit)) {
                            // The converter can ask several times. Transfer the buffer only once.
                            let pending = OSAllocatedUnfairLock(uncheckedState:Optional(input))
                            let status = converter.convert(to:output,error:nil) { _,state in
                                let chunk = pending.withLockUnchecked { value -> AVAudioPCMBuffer? in
                                    defer { value = nil }
                                    return value
                                }
                                state.pointee = chunk == nil ? .endOfStream : .haveData
                                return chunk
                            }
                            if status != .error, output.frameLength > 0, let channels = output.floatChannelData {
                                return Array(UnsafeBufferPointer(start:channels[0],count:Int(output.frameLength)))
                            }
                        }
                    }
                }
            }
            guard let track else { return [] }
            guard let reader = try? AVAssetReader(asset:asset) else { return [] }
            reader.timeRange = CMTimeRange(start:CMTime(seconds:window.lowerBound,preferredTimescale:8000),
                                           end:CMTime(seconds:window.upperBound,preferredTimescale:8000))
            let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
                AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:8000,AVNumberOfChannelsKey:1,
                AVLinearPCMIsFloatKey:true,AVLinearPCMBitDepthKey:32,AVLinearPCMIsNonInterleaved:false])
            guard reader.canAdd(output) else { return [] }
            reader.add(output)
            guard reader.startReading() else { return [] }
            defer { reader.cancelReading() }
            var data = [Float]()
            while !Task.isCancelled, data.count < limit, let buffer = output.copyNextSampleBuffer(),
                  let block = CMSampleBufferGetDataBuffer(buffer) {
                let count = min(limit-data.count,CMBlockBufferGetDataLength(block)/4)
                guard count > 0 else { break }
                var samples = [Float](repeating:0,count:count)
                let status = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:count*4,destination:$0.baseAddress!) }
                if status == 0 { data += samples }
            }
            return data
        }
        for window in windows(time) {
            if Task.isCancelled { return (nil,nil,0,0) }
            let limit = Int(((window.upperBound-window.lowerBound)*8000).rounded())
            guard limit > 0 else { continue }
            let data = samples(window,limit:limit)
            seconds += Double(data.count)/8000
            let previous = volumes.count
            for i in stride(from:0,through:data.count-320,by:640) {
                if Task.isCancelled { return (nil,nil,0,0) }
                let x = Array(data[i..<i+320])
                let rms = sqrt(Double(x.reduce(Float(0)){ $0+$1*$1 })/320)
                guard rms.isFinite, rms > 0.004 else { continue }
                volumes.append(20*log10(rms))
                if let pitch = frequency(x) { pitches.append(12*log2(pitch)) }
            }
            if volumes.count-previous >= 3 { valid += 1 }
        }
        func spread(_ x:[Double]) -> Double? {
            guard x.count >= 6 else { return nil }
            let s = x.sorted()
            return s[s.count*9/10]-s[s.count/10]
        }
        guard valid >= 2 else { return (nil,nil,valid,seconds) }
        return (spread(pitches),spread(volumes),valid,seconds)
    }
}
