import Foundation

/// Supported classroom question formats. Use literal evidence, keep the proposed joins visible and
/// never use a recommendation title or a model response as if it were a recorded sentence.
struct CourseStoryPlan: Equatable {
    struct Part: Equatable {
        let start: Double
        let end: Double
        let text: String
    }
    let source: UUID
    let parts: [Part]
    let title: String
    let reply: String
    // Include omitted text in the identity so a new transcript invalidates approval.
    private let reviewedWords: [Transcript.Word]
    // Context beyond the selection can veto a cut but must never become new media.
    private let followingWords: [Transcript.Word]
    let answerWord: Transcript.Word
    let bridge: Part?
    var answerLabel: String { parts[1].text.hasPrefix("我") ? parts[1].text : reply }
    var closeUp: ClosedRange<Double> {
        max(parts[1].start,answerWord.start-0.8)...parts[1].end
    }

    func omittedText(before index: Int) -> String {
        guard index > 0, parts.indices.contains(index) else { return "" }
        let start = parts[index-1].end, end = parts[index].start
        return reviewedWords.filter { word in
            let mid = (word.start+word.end)/2
            return mid >= start && mid < end
        }.map(\.text).joined()
    }

    struct Repair: Equatable {
        var prefix = ""
        var delay = 0.0
        var empty: Bool { prefix.isEmpty && delay == 0 }
    }

    // Only divide an existing long recognition interval. Never stretch a clip, synthesize
    // speech or write this track-specific correction to the source transcript cache.
    func valid(_ edit:Repair) -> Bool {
        edit.empty || (edit.delay.isFinite && edit.delay >= 0.5 &&
            edit.delay <= min(3,answerWord.end-answerWord.start-0.10) &&
            edit.prefix.count <= 2 && edit.prefix.allSatisfy(ChineseCaptions.isHan))
    }

    func repaired(_ edit:Repair, in script:Transcript) -> Transcript? {
        guard valid(edit), !edit.empty,
              let i = script.words.firstIndex(of:answerWord), i > 0,
              script.words[i-1].end <= answerWord.start,
              i+1 < script.words.count, script.words[i+1].start >= answerWord.end else { return nil }
        var copy = script
        let onset = answerWord.start + edit.delay
        copy.words[i].start = onset
        if !edit.prefix.isEmpty {
            if copy.words[i-1].text.last?.isPunctuation == false { copy.words[i-1].text += "？" }
            copy.words.insert(.init(start:answerWord.start+0.18,end:onset-0.10,text:edit.prefix+"。"),at:i)
        }
        return copy
    }

    let spellingFix: CaptionFix?
    let punctuation: [CaptionFix]
    var duration: Double { parts.reduce(0) { $0 + $1.end - $1.start } }
    var warning: String {
        "回听两处跳剪和轻声回答，检查问答是否属于同一对象、删节是否改变结论"
    }

    // Punctuation is evidence for finding candidate boundaries, not a guarantee of silence.
    static func propose(_ excerpt: CourseExcerpt, transcript: Transcript, fps: Double) -> Self? {
        let span = excerpt.time
        guard fps.isFinite, (12...120).contains(fps), span.upperBound-span.lowerBound <= 300 else { return nil }
        let words = transcript.words.filter { $0.start >= span.lowerBound && $0.end <= span.upperBound }
        guard !words.isEmpty, words.count < 3000,
              words.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start <= $0.end && !$0.text.isEmpty }),
              zip(words,words.dropFirst()).allSatisfy({ $0.start <= $1.start }) else { return nil }
        var offsets = [Int:Int]()
        var raw = ""
        for (i,w) in words.enumerated() { offsets[raw.utf16.count] = i; raw += w.text }
        offsets[raw.utf16.count] = words.count
        let text = raw as NSString
        func matches(_ pattern:String, from start:Int = 0) -> [NSTextCheckingResult] {
            guard let re = try? NSRegularExpression(pattern:pattern) else { return [] }
            return re.matches(in:raw,options:[],range:NSRange(location:start,length:text.length-start))
        }
        // A concrete subject must occur in the first three seconds, both options in ten.
        let subjectPattern = #"((?:这个|这位)?(?:孩子|学生|同学|小朋友|家长|老板))"#
        let questions = matches("是不是"+subjectPattern+#"不应该(?:去)?(?:走|选|做)([\p{Han}]{2,6})[，,]?应该(?:[\p{Han}]{0,6})(?:走|选|做)([\p{Han}]{2,7})[，,]?因为[^。？！]{2,22}[，,。]"#)
            + matches(subjectPattern+#"(?:应该|要)?(?:走|选|做)([\p{Han}]{2,6}?)[，,]?还是(?:走|选|做)([\p{Han}]{2,7})[？?]因为[^。？！]{2,22}[，,。]"#)
        guard questions.count == 1, let q = questions.first,
              let first = offsets[q.range.location], first > 0,
              words[first].start - words[first-1].end >= 0.42,
              let subject = offsets[NSMaxRange(q.range(at:1))],
              let second = offsets[NSMaxRange(q.range(at:3))],
              words[subject-1].end - words[first].start <= 2.75,
              words[second-1].end - words[first].start <= 9.75 else { return nil }
        let left = text.substring(with:q.range(at:2)), right = text.substring(with:q.range(at:3))
        guard left != right, (left+right).count <= 8,
              let ask = matches(#"^(?:宝贝|同学|孩子|你)[^。？！]{0,22}(?:兴趣|爱好|特长|喜欢什么|想学什么|喜欢做什么)[？?]"#,from:NSMaxRange(q.range)).first,
              let resume = offsets[NSMaxRange(ask.range)], resume < words.count,
              (1.2...10).contains(words[resume].start - words[resume-1].end) else { return nil }
        // Repeated short answer plus teacher acknowledgement. ASR often combines speakers.
        let follow = matches(#"^[^。？！]{0,24}(?:有没有|喜欢什么|是什么|喜欢)[，,？]?([\p{Han}]{2,6})[。！？]\1(?:啊|呀|对)[，,][^，。？！]{1,8}(?:嘛|呀|啊)[，。]"#,from:NSMaxRange(ask.range))
        // A first-person reply without an echo is a separate format. Require its own
        // complete sentence, a recorded outcome and human verification of the speaker.
        let direct = matches(#"^我(?:最喜欢|喜欢|想学)([\p{Han}]{2,6})[。！]"#,from:NSMaxRange(ask.range))
        guard let echo = follow.first ?? direct.first,
              let answerIndex = offsets[follow.isEmpty ? echo.range.location : echo.range(at:1).location],
              let afterReply = offsets[NSMaxRange(echo.range)],
              afterReply < words.count, words[afterReply-1].text.allSatisfy(\.isPunctuation), words[afterReply].start - words[resume].start < 16 else { return nil }
        let reply = text.substring(with:echo.range(at:1))
        guard ["没有","不是","不能","没想好","或者","不知道","不确定"].allSatisfy({ !reply.contains($0) }) else { return nil }
        let outcomes = matches(#"(?:比如说|举个例子)[^。！？]{4,70}(?:愿不愿意|愿意吗)[^。！？]{0,42}(?:点头了|同意了|答应了)[，,](?:所以说|所以|因此)[^，。！？]{2,25}?[，,]?([\p{Han}]比[\p{Han}]更重要)(?=[，。！])"#,from:NSMaxRange(echo.range))
            + matches(#"(?:后来|最后)[^。！？]{1,35}(?:选择了|决定学|选了)[^。！？]{1,32}[，,。](?:所以说|所以|因此)[^。！？]{0,20}?[，,]([\p{Han}]{1,4}比[\p{Han}]{1,4}更重要)(?=[，。！])"#,from:NSMaxRange(echo.range))
        guard outcomes.count == 1, let outcome = outcomes.first,
              let last = offsets[outcome.range.location], let end = offsets[NSMaxRange(outcome.range)],
              last > afterReply, words[last].start - words[afterReply].start < 150,
              words[last-1].text.last.map({ "。！？".contains($0) }) == true,
              text.substring(with:outcome.range).contains(left),
              text.substring(with:outcome.range).contains(String(text.substring(with:q.range(at:1)).suffix(2))),
              outcome.range(at:1).length > 0 else { return nil }
        // Check the selection, including the sentences after the proposed takeaway.
        // A retraction, a change of speaker or unclear topic can invalidate an otherwise
        // perfectly aligned question and answer. Never substitute one person's reply.
        let context = raw.filter { $0.isLetter || $0.isNumber }
            .replacingOccurrences(of:"愿不愿意",with:"")
        let stopSignals = [
            "下一个孩子","下一位","换一个","另一个","别的孩子","下一个案例","换个例子",
            "不同的孩子","换一位","再来一位","第二位","另外一位","下一个同学",
            "换人","换个同学","其他同学","另外一个","轮到","代答","代他回答","代她回答","替她回答","替他回答",
            "换个孩子","换一名","第二个孩子","第二个同学","下一个学生","另一个人","刚才那位","旁边的同学","异口同声","大家一起回答",
            "听不清","不确定","说不准","没听清","可能不是","没有选择","没选","没有决定","并非","不是她","不是他",
            "刚才说错","更正","改口","纠正一下","说反了","并不是","不是这个意思","收回",
            "恰恰相反","反例","反面例子","举个相反","不愿意","拒绝","不想","不喜欢",
            "没有点头","没有同意","没答应","没有答应","没点头","不同意","不答应","摇头","没同意"
        ]
        let omitted = text.substring(with:NSRange(location:NSMaxRange(echo.range),length:outcome.range.location-NSMaxRange(echo.range)))
        guard !stopSignals.contains(where:context.contains),
              omitted.range(of:#"(?:我(?:最喜欢|喜欢|想学)|你呢|他呢|她呢|其实不是|说错了|另有其人|代答|代说|替他|替她|可能是|好像是|不一定是|刚才那位)"#,options:.regularExpression) == nil else { return nil }
        let callback = text.substring(with:outcome.range)
        let topics = [
            ["音乐","唱歌","声乐","吉他","钢琴","小提琴","古筝","乐器","架子鼓"],
            ["绘画","画画","美术","素描","油画","水彩"],
            ["体育","运动","足球","篮球","游泳","田径","排球"],
            ["编程","程序设计","写代码","计算机"]
        ]
        let echoed = topics.filter { $0.contains(where:reply.contains) }
        guard callback.contains(reply) ||
                (echoed.count == 1 && echoed[0].contains(where:callback.contains)) else { return nil }
        let following = Array(transcript.words.lazy.filter {
            $0.end > span.upperBound && $0.start < span.upperBound + 6
        }.prefix(30))
        let tail = text.substring(from:NSMaxRange(outcome.range)) + following.map(\.text).joined()
        let continuation = String(tail.filter { $0.isLetter || $0.isNumber }.prefix(22))
        guard continuation.range(of:#"^(?:啊|嗯|是吧|对吧|那个|其实|刚才)*(?:但是|可是|然而|不过|并非|我说错|说反了|说错了|我要更正|更正一下|开玩笑|这只是反例|她又改口|他又改口|不是这个意思)"#,options:.regularExpression) == nil else { return nil }
        guard tail.range(of:#"^[，,。！？]*(?:但是|而是|可是|不过|其实不是|才怪|不对|并非|吗|的|吧|呢)"#, options:.regularExpression) == nil else { return nil }
        let conclusion = text.substring(with:outcome.range(at:1))
        guard !["某","未知","听不清","无法辨认"].contains(where:conclusion.contains),
              ![left,right,reply].contains(where: { $0.contains("某") }) else { return nil }
        let title = left + "还是" + right + "？\n" + conclusion
        func part(_ lower:Int,_ upper:Int,lead:Double,tail:Double) -> Part {
            let start = ceil((words[lower].start - lead)*fps)/fps
            let stop = floor((words[upper-1].end + tail)*fps)/fps
            return Part(start:start,end:stop,text:words[lower..<upper].map(\.text).joined())
        }
        let sections = [part(first,resume,lead:0.2,tail:0),
                        part(resume,afterReply-1,lead:0.3,tail:0.15),
                        part(last,end,lead:0,tail:0)]
        guard sections.allSatisfy({ span.contains($0.start) && span.contains($0.end) && $0.end-$0.start >= 2 }),
              zip(sections,sections.dropFirst()).allSatisfy({ $0.end < $1.start }) else { return nil }
        var fix: CaptionFix?
        let typo = text.range(of:"剑走偏峰",options:[],range:q.range)
        if typo.location != NSNotFound, let i = offsets[typo.location+3], words[i].text == "峰" {
            fix = CaptionFix(start:words[i].start,text:"锋")
        }
        // Put the takeaway on its own subtitle without deleting a repeated spoken word.
        var punctuation = [CaptionFix]()
        let boundary = outcome.range(at:1).location
        guard let i = offsets[boundary], i > last,
              words[i-1].text == words[i].text || words[i-1].text.last?.isPunctuation == true else { return nil }
        if words[i-1].text == words[i].text {
            punctuation.append(CaptionFix(start:words[i-1].start,text:words[i-1].text+"。"))
        }
        if let i = offsets[NSMaxRange(q.range(at:2))], i > first, words[i].text == "应" {
            punctuation.append(CaptionFix(start:words[i-1].start,text:words[i-1].text+"，"))
        }
        let result = text.range(of:"学好学",options:[],range:outcome.range)
        if result.location != NSNotFound, let i = offsets[result.location+1], words[i].text == "好" {
            punctuation.append(CaptionFix(start:words[i].start,text:"好，"))
        }
        // A parent interaction can support a separate teaching outline. This optional
        // evidence is never included automatically in the short audience edit.
        let middle = NSRange(location:NSMaxRange(echo.range),length:outcome.range.location-NSMaxRange(echo.range))
        var bridge: Part?
        let options = matches(#"(?:好在|作为家长|家长可以|父母可以)[^。！？]{1,65}(?:尊重孩子|询问孩子|听听孩子)[^。！？]{0,15}[。！]"#,from:middle.location).filter { NSMaxRange($0.range) <= NSMaxRange(middle) }
        if options.count == 1, let m = options.first, let a = offsets[m.range.location], let b = offsets[NSMaxRange(m.range)] {
            let candidate = part(a,b,lead:0,tail:0)
            if candidate.start >= sections[1].end && candidate.end <= sections[2].start { bridge = candidate }
        }
        return Self(source:excerpt.assetID,parts:sections,title:title,reply:reply,reviewedWords:words,followingWords:following,
                    answerWord:words[answerIndex],bridge:bridge,spellingFix:fix,punctuation:punctuation)
    }
}

extension CourseStoryPlan {
    /// Rebuild from current source before applying. Never use a cached proposal after a change.
    func clips(_ pair:[Clip], for excerpt:CourseExcerpt, transcript:Transcript, fps:Double) -> [Clip]? {
        guard self == Self.propose(excerpt,transcript:transcript,fps:fps),
              pair.count == 2, pair.contains(where:{$0.kind == .video}), pair.contains(where:{$0.kind == .audio}),
              pair.allSatisfy({$0.assetID == source && $0.speed == 1 && !$0.isReversed && !$0.isRamped && !$0.isFreeze}) else { return nil }
        var clips = [Clip]()
        var t = 0.0
        for part in parts {
            let link = UUID()
            for var c in pair {
                c.id = UUID()
                c.linkID = link
                c.start = t
                c.sourceStart = part.start
                c.duration = part.end-part.start
                clips.append(c)
            }
            t += part.end-part.start
        }
        return clips
    }
}
