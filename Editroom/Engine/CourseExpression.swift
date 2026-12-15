import AVFoundation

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

    static func analyze(_ url: URL, time: ClosedRange<Double>, text: String, pauses: Int) async -> Self {
        let audio = await sample(url, time)
        let visual = Task.isCancelled ? "" : await CourseVisualSample.summary(url,time:time)
        let pace = Double(text.filter(\.isLetter).count) / max(0.1,time.upperBound-time.lowerBound)
        let affect = emotionalWords(text)
        let question = ["？","?","为什么","是不是","怎么办"].contains(where:text.contains)
        let contrast = ["但是","其实","没想到","反而","千万"].contains(where:text.contains)
        let tone = question ? "提问" : contrast ? "转折强调" : text.contains("！") ? "感叹" : "讲述"
        var evidence = [String(format:"%.1f 字/秒，%d 处长停顿",pace,pauses)]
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

    private static func sample(_ url:URL,_ time:ClosedRange<Double>) async -> (pitch:Double?,volume:Double?) {
        var pitches = [Double](), volumes = [Double]()
        let asset = AVURLAsset(url:url)
        guard let track = try? await asset.loadTracks(withMediaType:.audio).first else { return (nil,nil) }
        for n in 0..<3 {
            if Task.isCancelled { return (nil,nil) }
            guard let reader = try? AVAssetReader(asset:asset) else { break }
            let t = time.lowerBound + (Double(n)+0.5)*(time.upperBound-time.lowerBound)/3
            let start = max(time.lowerBound,t-0.6)
            reader.timeRange = CMTimeRange(start:CMTime(seconds:start,preferredTimescale:8000),
                                           end:CMTime(seconds:min(t+0.6,time.upperBound),preferredTimescale:8000))
            let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
                AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:8000,AVNumberOfChannelsKey:1,
                AVLinearPCMIsFloatKey:true,AVLinearPCMBitDepthKey:32,AVLinearPCMIsNonInterleaved:false])
            guard reader.canAdd(output) else { break }
            reader.add(output)
            guard reader.startReading() else { break }
            defer { reader.cancelReading() }
            var data = [Float]()
            while !Task.isCancelled, data.count < 9600, let buffer = output.copyNextSampleBuffer(),
                  let block = CMSampleBufferGetDataBuffer(buffer) {
                let count = min(9600-data.count,CMBlockBufferGetDataLength(block)/4)
                guard count > 0 else { break }
                var samples = [Float](repeating:0,count:count)
                let status = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:count*4,destination:$0.baseAddress!) }
                if status == 0 { data += samples }
            }
            for i in stride(from:0,through:data.count-320,by:640) {
                if Task.isCancelled { return (nil,nil) }
                let x = Array(data[i..<i+320])
                let rms = sqrt(Double(x.reduce(Float(0)){ $0+$1*$1 })/320)
                guard rms.isFinite, rms > 0.004 else { continue }
                volumes.append(20*log10(rms))
                if let pitch = frequency(x) { pitches.append(12*log2(pitch)) }
            }
        }
        func spread(_ x:[Double]) -> Double? {
            guard x.count >= 6 else { return nil }
            let s = x.sorted()
            return s[s.count*9/10]-s[s.count/10]
        }
        return (spread(pitches),spread(volumes))
    }
}
