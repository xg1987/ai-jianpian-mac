import Foundation

/// Source times belong to the recording. Findings always use the edited timeline.
enum CourseContinuity {
    enum Issue: String { case context, reference, operation, fragment, contrast, payoff, transition, response }
    struct Finding {
        let issue: Issue
        let time: Double
        let message: String
    }

    static func key(_ s: String) -> String {
        s.filter { $0.isLetter || $0.isNumber }.lowercased()
    }

    // The candidate list and the final audio audit must agree on these starts.
    static let introductoryLinks = ["所以说","但是","可是","然而","因此","所以"]
    static func startsWithLink(_ text: String) -> Bool {
        let head = key(text)
        return (introductoryLinks + ["第二个","第三个"]).contains(where:head.hasPrefix)
    }

    static func unresolved(_ ending: String, following: String) -> Bool {
        let tail = String(key(ending).suffix(70))
        let next = String(key(following).prefix(20))
        if ["但是","可是","虽然","之所以","原因是","因为","比如说","也就是说","不仅","我们要","如果说"].contains(where:tail.hasSuffix) { return true }
        if next.range(of: #"^(?:是吧|对吧|对不对|啊|哎|那|嗯)*(?:但是|然而|可是|恰恰相反|其实并不是|并不是这样)"#,options:.regularExpression) != nil { return true }
        // A completed sentence can still be the counterexample, not the speaker's position.
        return tail.range(of: #"(?:希望|想要|不愿|不想).{1,22}(?:但是|可是|反过来|却).{0,17}(?:要求|逼|强迫|非要|必须).{1,16}$"#, options:.regularExpression) != nil
            && next.range(of: #"^(?:是吧|对吧|对不对|啊|哎|那|嗯)*(?:所以|因此|这就|我们应该)"#,options:.regularExpression) != nil
    }

    static func dependsOnSubject(_ line: String) -> Bool {
        key(line).range(of: #"^(?:那|所以说|然后|我们|就|先)*(?:在这里|这里|那里|这个时候|这个样子|这就是|以它|以他|它的|它是|他这样|她这样|这样一来|再看它|刚才说的)"#, options:.regularExpression) != nil
    }

    /// Only propose an earlier sentence if the question and explanation share specific language.
    static func prior(_ opening: String, before start: Double, in sentences: [CourseReviewSentence]) -> Int? {
        let head = String(key(opening).prefix(44))
        guard dependsOnSubject(head) || ["是不是","要不要","那这个","对不对","为什么","所以"].contains(where:head.hasPrefix),
              !head.contains("因为") else { return nil }
        let letters = Array(head)
        guard letters.count >= 4 else { return nil }
        let common = ["是不是","这个","对不对","为什么","我们","大家","然后","就是说","要不要"]
        let phrases = (0...(letters.count-4)).map { String(letters[$0..<$0+4]) }
            .filter { phrase in !common.contains(where:phrase.contains) }
        return sentences.indices.reversed().prefix(while:{ sentences[$0].start >= start - 100 }).first { i in
            let s = sentences[i]
            guard s.end <= start + 0.01, s.start >= start - 100 else { return false }
            let source = key(s.text)
            return ["因为","原因","所以","是指","指的是"].contains(where:source.contains) &&
                phrases.contains(where:source.contains)
        }
    }

    static func courseWords(_ script: Transcript, from start: Double, to end: Double) -> [Transcript.Word] {
        script.words.filter { word in
            let midpoint = (word.start + word.end) / 2
            return midpoint >= start && midpoint < end
        }
    }

    // New simple drafts only. Never expand the chosen range, move manual overlays, or edit an
    // existing project in place. Ambiguous cuts without a confirmed landing stay review-only.
    static func refine(_ p: inout Project, excerpt: CourseExcerpt, script: Transcript,
                       request: String) -> [String] {
        let prefix = "严格按选段剪成短片。\n"
        let instructions = request.hasPrefix(prefix) ? String(request.dropFirst(prefix.count)) : request
        guard !["保留全部","一字不删","完整保留","不删","不要删","不改","不要改","别动","严格","固定时长","时间码","原样","保留原文","保留原句","保留原剪","保留结尾","保留开头","不要动","不动","不变","保留片尾","不要裁","不要剪","逐字","逐句保留","只加","仅加"].contains(where:instructions.contains),
              instructions.range(of:#"\d+\s*(秒|分|:|：)"#,options:.regularExpression) == nil,
              p.firstFrameCover == nil, p.markerList.isEmpty, p.inPoint == nil, p.outPoint == nil,
              p.savedCaptionTracks?.isEmpty != false, p.captions?.manual?.isEmpty != false,
              p.captions?.displayLengths?.isEmpty != false, p.captions?.displayStarts?.isEmpty != false,
              p.captions?.divisions?.isEmpty != false, p.captions?.dividedText?.isEmpty != false,
              p.clips.allSatisfy({ ($0.kind == .audio || $0.kind == .video) && $0.assetID == excerpt.assetID &&
                  !$0.isRamped && !$0.isReversed && !$0.isFreeze && $0.speed == 1 &&
                  $0.transitionIn == nil && !p.isLocked($0.trackID) }),
              excerpt.containsSpeech(in:p) else { return [] }
        let clips = p.clips.filter { $0.kind == .video }.sorted { $0.start < $1.start }
        guard let first = clips.first, let last = clips.last, first.start < 0.001,
              p.clips.count == 2 * clips.count,
              Set(clips.compactMap(\.linkID)).count == clips.count,
              zip(clips,clips.dropFirst()).allSatisfy({ abs($0.end-$1.start) < 0.001 }),
              clips.allSatisfy({ video in p.clips.contains { a in
                  a.kind == .audio && a.linkID != nil && a.linkID == video.linkID &&
                  abs(a.start-video.start) < 0.001 && abs(a.duration-video.duration) < 0.001 &&
                  abs(a.sourceStart-video.sourceStart) < 0.001
              } }) else { return [] }
        let end = last.sourceStart + last.duration
        let tail = courseWords(script,from:max(0,end-45),to:end+9)
        let words = tail.filter { ($0.start+$0.end)/2 < end }
        let after = tail.dropFirst(words.count).map(\.text).joined()
        var draft = p
        var edits = [String]()
        let tracks = Set(p.clips.map(\.trackID))
        let heard = key(clips.filter { $0.end > p.duration - 30 }.flatMap {
            courseWords(script,from:max($0.sourceStart,$0.sourceStart + p.duration - 30 - $0.start),to:$0.sourceStart+$0.duration)
        }.map(\.text).joined())
        // An out-of-order montage can put a different argument after a matching sentence.
        let body = first.duration <= 7 && clips.count > 1 && clips[1].sourceStart < first.sourceStart
            ? clips.dropFirst() : clips[...]
        guard zip(body,body.dropFirst()).allSatisfy({ $0.sourceStart + $0.duration <= $1.sourceStart + 0.04 }) else { return [] }
        let endingRisk = unresolved(heard,following:after)
        let within = courseWords(script,from:end,to:min(end+6,excerpt.time.upperBound))
        let continuation = within.prefix { !["。","！","？","!","?"].contains($0.text) }
        let rest = key(continuation.map(\.text).joined())
        // A missing, explicitly selected response is safer than an inferred ending.
        let topic = key(excerpt.topic ?? "")
        let answer = String(rest.suffix(3))
        if answer.count == 3, topic.contains(answer), !heard.contains(answer), !unresolved(rest,following:""),
           rest.range(of:#"(?:但是|可是|但|却|所以|因此|才会|其实)"#,options:.regularExpression) != nil,
           let stop = continuation.last?.end, stop > end, stop <= excerpt.time.upperBound,
           within.dropFirst(continuation.count).first != nil || continuation.last?.text.last?.isPunctuation == true {
            let extra = floor((stop-end)*p.fps)/p.fps
            if extra > 0.1, let link = last.linkID {
                for i in draft.clips.indices where draft.clips[i].linkID == link {
                    draft.clips[i].duration += extra
                }
                edits.append("补回选段内回应标题的转折末句")
            }
        } else if endingRisk && heard.range(of:#"(?:希望|想要|不愿|不想).{1,22}(?:但是|可是|反过来|却).{0,17}(?:要求|逼|强迫|非要|必须)"#,options:.regularExpression) != nil {
            // Locate an explicit summary before the counterexample, aligned to a real word end.
            for i in words.indices.reversed() where words[i].text.last?.isPunctuation == true {
                let line = key(words[..<i].suffix(48).map(\.text).joined() + words[i].text)
                guard line.range(of:#"(?:所以|因此|这就是|说到底).{2,28}(?:更重要|最重要|最关键|才是关键|才是答案|才是重点)$"#,options:.regularExpression) != nil else { continue }
                let t = words[i].text.allSatisfy(\.isPunctuation) && i > 0 ? words[i-1].end : words[i].end
                guard t <= end, end-t <= 30, let c = clips.last(where:{ $0.sourceStart <= t && $0.sourceStart+$0.duration >= t }),
                      c.sourceStart + c.duration >= end - 30, heard.contains(String(line.suffix(7))),
                      c.start + t - c.sourceStart >= 12 else { continue }
                let stop = floor((c.start + t - c.sourceStart)*p.fps)/p.fps
                guard stop < p.duration - 0.5, p.duration - stop <= 30 else { continue }
                draft.rippleRemove(from:stop,to:p.duration,tracks:tracks)
                edits.append("末段转折未收束，收在选段内的总结句")
                break
            }
        }
        // An opening lift can end with the start of the next sentence, invisible in captions.
        if first.duration <= 7, clips.count > 1, clips[1].sourceStart < first.sourceStart,
           !["前置","金句开头","倒叙","钩子"].contains(where:instructions.contains) {
            let out = first.sourceStart + first.duration
            let lead = key(courseWords(script,from:first.sourceStart,to:out).map(\.text).joined())
            if (["我们的","他们的","这个","但是","因为","所以","然后"].contains(where:lead.hasSuffix) || (!edits.isEmpty && lead.count >= 6 && heard.contains(lead))),
               draft.clips.contains(where:{ $0.kind == .video && $0.start >= first.end &&
                   $0.sourceStart <= first.sourceStart && $0.sourceStart+$0.duration >= out-0.5 }) {
                draft.rippleRemove(from:0,to:first.end,tracks:tracks)
                edits.append("移除带出下句的重复开场，保留正文原话")
            }
        }
        guard !edits.isEmpty, draft.duration >= 10, excerpt.containsSpeech(in:draft) else { return [] }
        p = draft
        return edits
    }
}

extension CourseContinuity {
    // A preview can veto a title, never certify it. Rebuild from the final
    // audible timeline at inspection time, including reviewed Q&A evidence.
    struct TitleContext {
        let combined, tail, tailTranscript: String
        let end: Double
        var timelineWords:String?
        private let spokenText:String
        private let tailStart:Int
        var timelineLead:String?
        var proof:ReviewedQuestion?

        // Rebuild after timeline changes. Never infer a verified exchange from a title.
        @MainActor static func timeline(_ p:Project, lines:[CaptionBlock], script:Transcript?) throws -> Self {
            let row = lines.map(\.row).min()
            let spoken = lines.filter { $0.row == row }
            guard let last = CourseContinuity.voices(p).last, !spoken.isEmpty else {
                throw MCPToolError("缺少实际原声或字幕，无法核验标题。")
            }
            var context = Self(spoken:spoken,end:last.end)
            context.timelineWords = HeadlinePlan.transcript(lines)
            context.timelineLead = ClassroomDirector.speech(lines,until:8)
            if let scope = p.courseSelection, let proof = scope.reviewedQuestion {
                guard let script = p.captions?.recognition?[scope.assetID] ?? script,
                      proof.matches(p,lines:lines,script:script) else {
                    throw MCPToolError("问答原声或字幕发生变化，不能继承原题核验。")
                }
                context.proof = proof
            }
            return context
        }

        @MainActor func issue(_ title:String, audience:Bool, joint:HeadlinePlan.JointProof? = nil) -> String? {
            if let words = timelineWords, let lead = timelineLead,
               !ClassroomDirector.promise(title,source:words,lead:lead,retained:words) {
                return "实际开场未兑现标题"
            }
            if let line = unanswered(title,verified:proof,audience:audience,joint:joint).first {
                return "片尾回应不足「" + line + "」"
            }
            return nil
        }

        init(spoken:[CaptionBlock], end:Double) {
            self.end = end
            spokenText = HeadlinePlan.transcript(spoken)
            combined = key(spoken.map(\.text).joined())
            let closing = spoken.filter { $0.end >= end - min(30,max(10,end*0.3)) }
            tailStart = spoken.count - closing.count
            tailTranscript = HeadlinePlan.transcript(closing)
            tail = key(tailTranscript)
        }

        func unanswered(_ title:String, verified:ReviewedQuestion? = nil, audience:Bool = false, joint:HeadlinePlan.JointProof? = nil) -> [String] {
            guard !combined.isEmpty else { return [] }
            let reviewedPayoff = joint.map {
                audience && $0.payoff.first >= tailStart && $0.evidence(for:title,in:spokenText) != nil
            } ?? false
            var missing = [String]()
            for line in title.split(whereSeparator:\.isNewline) {
                let clause = key(String(line))
                // An interrogative stays a promise when a generator omits
                // punctuation or uses an ASCII question mark.
                let question = line.contains("？") || line.contains("?") ||
                    ["吗","是吧","对吧","对不对","行不行"].contains(where:clause.hasSuffix) ||
                    ["为何","为什么","怎么","如何","还是","能否","能不能","可不可以","要不要"].contains(where:clause.contains)
                guard question else { continue }
                var topic = clause
                for word in ["究竟","为什么","为何","怎么","如何","还是","到底","能否","是不是","我们","你们","什么","老师","真的"] {
                    topic = topic.replacingOccurrences(of:word,with:"")
                }
                let pairs = zip(topic,topic.dropFirst()).map { String([$0,$1]) }
                    .filter { !["一个","这个","就是","可以","没有","自己","应该","重要"].contains($0) }
                guard !pairs.isEmpty else { continue }
                let hits = pairs.filter { combined.contains($0) }
                let explicitReply = verified.map { proof in
                    audience && title == proof.title && clause == key(proof.question) && tail.contains(key(proof.answer))
                } ?? false
                if HeadlinePlan.unsupportedRelation(clause,evidence:combined) || hits.isEmpty ||
                    (end > 30 && !hits.contains(where:tail.contains) && !explicitReply && !reviewedPayoff) {
                    missing.append(String(line))
                }
            }
            return missing
        }
    }

    private static func voices(_ project:Project) -> [Clip] {
        let voice = project.defaultCaptionTargets
        return project.clips.filter { c in
            guard voice.contains(c.id), c.playsSource, !c.playsBackwards, let track = project.track(c.trackID)
            else { return false }
            return project.isAudible(track) && c.gainDB + track.gainDB > -60
        }.sorted { $0.start < $1.start }
    }

    /// Check every splice, including jumps hidden by a continuous caption layout.
    static func inspect(_ project: Project, lines: [CaptionBlock], transcript: (UUID) -> Transcript?) -> [Finding] {
        let clips = voices(project)
        guard let last = clips.last else { return [] }
        let row = lines.map(\.row).min()
        let spoken = lines.filter { $0.row == row }
        var findings = [Finding]()
        func add(_ issue: Issue, _ t: Double, _ message: String) {
            if !findings.contains(where:{ $0.issue == issue && abs($0.time-t) < 5 && (issue != .payoff || $0.message == message) }) {
                findings.append(Finding(issue:issue,time:t,message:message))
            }
        }
        let verified = project.courseSelection.flatMap { scope -> ReviewedQuestion? in
            guard let proof = scope.reviewedQuestion,
                  let script = project.captions?.recognition?[scope.assetID] ?? transcript(scope.assetID),
                  proof.matches(project,lines:lines,script:script) else { return nil }
            return proof
        }
        let reviewedWork = project.courseSelection.map { scope in
            guard let work = scope.work, work.parts.count > 1,
                  let script = project.captions?.recognition?[scope.assetID] ?? transcript(scope.assetID) else { return false }
            return work.matchesTimeline(project,lines:lines,script:script)
        } ?? false
        var previous: Clip?
        var scripts = [UUID: Transcript]()
        for c in clips {
            defer { previous = c }
            guard let id = c.assetID else { continue }
            if scripts[id] == nil { scripts[id] = project.captions?.recognition?[id] ?? transcript(id) }
            guard let script = scripts[id] else { continue }
            let start = c.sourceStart
            let end = start + c.sourceLength
            let gap = previous.map { start - ($0.sourceStart + $0.sourceLength) } ?? 0
            let jump = previous.map { $0.assetID != id || abs(gap) > 0.12 } ?? false
            let words = courseWords(script,from:start,to:end)
            // A long first character can mask a quiet response or a pause. This is
            // only a listening cue, never evidence for inserting a particular word.
            for i in words.indices where words[i].end-words[i].start >= 0.9 &&
                    words[i].text.count == 1 && words[i].text.contains(where:ChineseCaptions.isHan) {
                let before = key(words[..<i].suffix(26).map(\.text).joined())
                let time = c.start + c.timelineSpan(from:start,to:max(start,words[i].start))
                if ["有没有","愿意吗","喜欢什么","想学什么","第几组","同意吗","是不是"].contains(where:before.hasSuffix) {
                    add(.response,time,String(format:"提问后“%@”占 %.2f 秒。请复听轻声回答和首字起点，未自动补字。",words[i].text,words[i].end-words[i].start))
                } else if before.contains("大家有没有") || before.contains("同学们有没有") {
                    let next = key(words[i...].prefix(18).map(\.text).joined())
                    if ["真有吗","谁分享","请举手","第几组"].contains(where:next.contains) {
                        add(.response,time,"可能有多人应答或换人。请复听现场原声，集体回应不能当作个人回答。")
                    }
                }
            }
            let opening = String(words.prefix(50).map(\.text).joined().prefix(44))
            let ending = String(words.suffix(85).map(\.text).joined().suffix(75))
            if previous == nil, startsWithLink(opening) {
                add(.context,c.start,"开场从承接词开始。回听前一句，核对原因、对比对象或列举顺序。")
            }
            if previous == nil || jump {
                if dependsOnSubject(opening) {
                    add(.reference,c.start,"剪口从指代开始，回听上一句，核对人物或盘面对象是否还在片中。")
                }
                if ["是不是","那这个","要不要","为什么"].contains(where:key(opening).hasPrefix) {
                    let priorWords = courseWords(script,from:start-100,to:start)
                    let nearby = priorWords.map(\.text).joined().components(separatedBy:.init(charactersIn:"。！？\n")).map {
                        CourseReviewSentence(paragraph:0,start:start-100,end:start,text:$0)
                    }
                    if prior(opening,before:start,in:nearby) != nil {
                        add(.context,c.start,"上文有同一问题的原因或示例。请在讲稿中核对上文，再决定是否扩大选段。")
                    }
                }
                if key(opening).range(of:#"^(?:为什么|为何|怎么)(?:超|超过|过了|到了)[一二三四五六七八九十百两0-9]+(?:天|年|个月|周)"#,options:.regularExpression) != nil {
                    add(.context,c.start,"时间问题没有说明计时起点或事件，请核对前面提问的对象。")
                }
                if jump, abs(gap) > 2 || previous?.assetID != id {
                    if (abs(gap) > 30 && verified == nil && !reviewedWork) || previous?.assetID != id {
                        let skipped = previous?.assetID != id ? "更换了原片" :
                            String(format:gap > 0 ? "向前跳过 %.1f 秒" : "回到此前 %.1f 秒",abs(gap))
                        add(.transition,c.start,skipped+"，请核对是否仍是同一人、同一问题，有没有跳过否定或修正。")
                    }
                    let previousText = key(spoken.filter { $0.start < c.start && $0.end > c.start-6 }.map(\.text).joined())
                    let now = key(opening)
                    if ["所以","因此","但是","可是","第二","第三","比如说","那他","那她"].contains(where:now.hasPrefix)
                        || ["为什么","原因是","虽然","因为","第一","比如"].contains(where:previousText.hasSuffix) {
                        add(.transition,c.start,"跨段后出现承接词。核对前提、列举顺序、提问和回答有没有被剪掉。")
                    }
                }
            }
            let after = courseWords(script,from:end,to:end+9).map(\.text).joined()
            if c.id == last.id {
                let joined = spoken.filter { $0.start >= max(0,c.end-24) }.map(\.text).joined()
                if unresolved(joined.isEmpty ? ending : joined,following:after) || unresolved(ending,following:after) {
                    add(.contrast,max(0,c.end-3),"片尾可能停在反例或半句。回听后文「" + String(after.prefix(23)) + "」，只补同一话题的回应，或退回前一个完整结论。")
                }
            }
            if c.duration <= 7, c.id != last.id, c.start < 0.01, key(ending).count > 5,
               clips.contains(where:{ $0.start >= c.end && $0.assetID == id && $0.sourceStart <= start && $0.sourceStart + $0.sourceLength >= end - 0.15 }) {
                add(.fragment,max(0,c.end-0.45),"前置原声在后文重复。回听开场是否交代对象和问题，以及剪口有没有带出下句。")
            }
            if let word = words.last(where:{ $0.text.contains(where:\.isLetter) }),
               end < word.end - 0.07 || ["我们的","他们的","比如说","也就是","其实是","但是","因为","之所以"].contains(where:key(ending).hasSuffix) {
                let continuous = clips.contains { $0.id != c.id && $0.assetID == id && abs($0.start-c.end) < 0.04 && abs($0.sourceStart-end) < 0.04 }
                if !continuous { add(.fragment,max(c.start,c.end-0.5),"剪口可能带出半句「" + String(key(ending).suffix(8)) + "」，请按原声核对。") }
            }
        }
        if let i = spoken.indices.first(where:{ i in
            let t = key(spoken[i...].prefix(2).map(\.text).joined())
            return ["辛苦用","用蓝色","用红色","圈一下","圈出来","把它画","把这个画","擦掉","换个颜色"].contains(where:t.contains)
        }) {
            add(.operation,spoken[i].start,"课堂圈画指令可缩短。若后面有“这里、它”，保留指向的对象和具体说明。")
        }
        for i in spoken.indices where dependsOnSubject(spoken[i].text) {
            let context = key(spoken[..<i].suffix(3).map(\.text).joined())
            let current = key(spoken[i].text)
            if ["这里","那里","以它","以他","这个样子"].contains(where:current.contains),
               ["三方","对宫","太极点","圈","翻断","颜色"].contains(where:context.contains) {
                add(.reference,spoken[i].start,"这里依赖盘面指示。保留宫位名称和解释，核对画面能否看清所指位置。")
                break
            }
        }
        let title = project.firstFrameCover?.title ?? ""
        let context = TitleContext(spoken:spoken,end:last.end)
        let selected = project.firstFrameCover?.headlinePlan?.checked().picks.first {
            $0.title == title && $0.audienceVerified == true
        }
        let unsupported = context.unanswered(title,verified:verified,audience:selected != nil,joint:selected?.proof)
        for line in unsupported {
            add(.payoff,max(0,last.end-4),"回听片尾，核对「\(line)」有没有得到回应。若片内依据不足，收窄标题。")
        }
        return findings
    }
}
