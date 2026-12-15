import Foundation

/// One narrow classroom format. Use literal evidence, keep the proposed joins visible and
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
              words.allSatisfy({ $0.start <= $0.end && !$0.text.isEmpty }),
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
        let questions = matches(#"是不是((?:这个|这位)?(?:孩子|学生|同学|小朋友|家长|老板))不应该(?:去)?(?:走|选|做)([\p{Han}]{2,6})[，,]?应该(?:[\p{Han}]{0,6})(?:走|选|做)([\p{Han}]{2,7})[，,]?因为[^。？！]{2,22}[，,。]"#)
        guard questions.count == 1, let q = questions.first,
              let first = offsets[q.range.location], first > 0,
              words[first].start - words[first-1].end >= 0.42,
              let subject = offsets[NSMaxRange(q.range(at:1))],
              let second = offsets[NSMaxRange(q.range(at:3))],
              words[subject-1].end - words[first].start <= 2.75,
              words[second-1].end - words[first].start <= 9.75 else { return nil }
        let left = text.substring(with:q.range(at:2)), right = text.substring(with:q.range(at:3))
        guard left != right, (left+right).count <= 8,
              let ask = matches(#"^(?:宝贝|同学|孩子|你)[^。？！]{1,22}(?:兴趣|爱好|特长|喜欢什么)[？?]"#,from:NSMaxRange(q.range)).first,
              let resume = offsets[NSMaxRange(ask.range)], resume < words.count,
              (1.2...10).contains(words[resume].start - words[resume-1].end) else { return nil }
        // Repeated short answer plus teacher acknowledgement. ASR often combines speakers.
        let follow = matches(#"^[^。？！]{0,24}(?:有没有|喜欢什么|是什么|喜欢)[，,？]?([\p{Han}]{2,6})[。！？]\1(?:啊|呀|对)[，,][^，。？！]{1,8}(?:嘛|呀|啊)[，。]"#,from:NSMaxRange(ask.range))
        guard let echo = follow.first, let afterReply = offsets[NSMaxRange(echo.range)],
              afterReply < words.count, words[afterReply-1].text.allSatisfy(\.isPunctuation), words[afterReply].start - words[resume].start < 16 else { return nil }
        let reply = text.substring(with:echo.range(at:1))
        let outcomes = matches(#"(?:比如说|举个例子)[^。！？]{4,70}(?:愿不愿意|愿意吗)[^。！？]{0,42}(?:点头了|同意了|答应了)[，,](?:所以说|所以|因此)[^，。！？]{2,25}?[，,]?([\p{Han}]{1,4}比[\p{Han}]{1,4}更重要)(?=[，。！])"#,from:NSMaxRange(echo.range))
        guard outcomes.count == 1, let outcome = outcomes.first,
              let last = offsets[outcome.range.location], let end = offsets[NSMaxRange(outcome.range)],
              last > afterReply, words[last].start - words[afterReply].start < 150,
              words[last-1].text.last.map({ "。！？".contains($0) }) == true,
              text.substring(with:outcome.range).contains(left),
              text.substring(with:outcome.range).contains(String(text.substring(with:q.range(at:1)).suffix(2))),
              let summary = text.substring(with:outcome.range).range(of:#"[\p{Han}]比[\p{Han}]更重要$"#,options:.regularExpression) else { return nil }
        // Check the selection, including the sentences after the proposed takeaway.
        // A retraction, a change of speaker or unclear topic can invalidate an otherwise
        // perfectly aligned question and answer. Never substitute one person's reply.
        let context = raw.filter { $0.isLetter || $0.isNumber }
            .replacingOccurrences(of:"愿不愿意",with:"")
        let stopSignals = [
            "下一个孩子","下一位","换一个","另一个","别的孩子","下一个案例","换个例子",
            "不同的孩子","换一位","再来一位","第二位","另外一位","下一个同学",
            "刚才说错","更正","改口","纠正一下","说反了","并不是","不是这个意思","收回",
            "恰恰相反","反例","反面例子","举个相反","不愿意","拒绝","不想","不喜欢",
            "没有点头","没有同意","没答应","没有答应","没点头","不同意","不答应","摇头","没同意"
        ]
        guard !stopSignals.contains(where:context.contains) else { return nil }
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
        let conclusion = String(callback[summary])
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
        let boundary = NSMaxRange(outcome.range) - String(callback[summary]).utf16.count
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
        return Self(source:excerpt.assetID,parts:sections,title:title,reply:reply,spellingFix:fix,punctuation:punctuation)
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
