import Foundation

/// Isolated, deterministic reply fixtures. Never launch a model or use user preferences.
@main @MainActor
enum WorkTests {
    typealias Planner = CourseWorkPlanner
    static func check(_ ok:Bool,_ message:String) throws {
        if !ok { throw MCPToolError(message) }
    }
    static func main() {
        Task {
            do { try await run(); exit(0) }
            catch { print("FAIL",error.localizedDescription); exit(1) }
        }
        RunLoop.main.run()
    }

    static func run() async throws {
        try FrameGridTests.run()
        try CourseOrderingTests.run()
        try await QueueRecoveryTests.run()
        if let path = ProcessInfo.processInfo.environment["QA_ARCHIVE_COPY"] {
            let archive = try JSONDecoder().decode(CourseReadingArchive.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
            let reading = CourseReadingDocument(archive.transcript)
            let rows = reading.reviewSentences
            let asset = MediaAsset(path:"copy.mov",name:"copy",kind:.video,duration:rows.last!.end,width:1920,height:1080,fps:30,hasAudio:true)
            let tag = try CourseWorkPlan.key(archive.transcript)
            let audit = Planner(rows:rows,labels:archive.topics,media:asset,script:archive.transcript,fps:30,
                                route:.local,stamp:"copy",key:tag) { _,prompt,_,_ in
                let supplied = prompt.split(separator:"\n").filter { $0.first == "[" }
                try check(supplied.count == rows.count && zip(supplied,rows).allSatisfy { $0.hasSuffix($1.text) },
                          "whole course was truncated")
                print("PASS local prompt inspection only",archive.topics.count,"paragraphs",supplied.count,"sentences",prompt.utf8.count,"bytes")
                return Data(#"{"ideas":[]}"#.utf8)
            }
            _ = try await audit.discover(excluding:[])
            try check(archive.recommendationRevision != CourseRecommendation.revision && archive.currentRecommendations == nil,"legacy plan promoted")
            print("PASS rejected legacy range-only archive",archive.recommendations?.count ?? 0)
        }
        let sentences = ["春茶应该怎么采？","山坡的茶树先发芽。","茶园分成几个区。","每片叶子长得不同。",
                         "先看叶子，不能只看日子。","采摘还要看天气。","晴天先采一芽一叶。","雨天先等叶面干了再采。"]
        var words = [Transcript.Word]()
        for ch in sentences.joined() {
            let t = Double(words.count)*0.4
            words.append(.init(start:t,end:t+0.4,text:String(ch)))
        }
        let script = Transcript(words:words,language:"zh_CN")
        let doc = CourseReadingDocument(script)
        let rows = doc.reviewSentences
        let media = MediaAsset(path:"offline-work.mov",name:"sample",kind:.video,duration:300,width:1920,height:1080,fps:30,hasAudio:true)
        let route = HeadlineRoute.command(.init(kind:.chatgpt,executable:nil,model:"offline",effort:"medium"))
        let key = try CourseWorkPlan.key(script)
        let stamp = CourseTopics.sourceStamp(media.url)
        let proposal = HeadlinePlan.Proposal(top:sentences[0],bottom:"采摘还要看天气",angle:"价值获得型")
        let plan = Planner.Proposal(parts:[.init(first:0,last:7)],body:5,closing:7,proposals:[proposal])
        do {
            let directory = Array(repeating:"",count:250)
            try check(CourseTopics.headingsToGenerate(directory,route:route,hasTranscript:true).isEmpty &&
                      CourseTopics.headingsToGenerate(["春茶",""],route:route,hasTranscript:false) == [1] &&
                      CourseTopics.headingsToGenerate(["","已保存"],route:.local,hasTranscript:true) == [0],
                      "unrelated heading requests or changed standalone workflow")
            let unlabelled = Planner(rows:rows,labels:doc.paragraphs.map { _ in "" },media:media,script:script,
                                     fps:30,route:route,stamp:stamp,key:key) { _,prompt,_,_ in
                try check(sentences.allSatisfy(prompt.contains),"blank outline truncated the source")
                return try encode(Planner.Browse(ideas:[
                    .init(value:"同句解释收束",paragraphs:[0],anchors:[0,7,7]),
                    .init(value:"越界",paragraphs:[0],anchors:[0,900,900])]))
            }
            let ideas = try await unlabelled.discover(excluding:[])
            try check(ideas.count == 1 && ideas[0].anchors == [0,7,7],"shared roles or invalid anchors")
            print("PASS GPT reads untitled transcript directly, allows shared roles, out-of-range remains invalid")
        }
        var calls = 0, cold = 0, skipped = false, rejectTitle = false, sawDisagreement = false
        var failedCheck = ""
        func encode<T:Encodable>(_ value:T) throws -> Data { try JSONEncoder().encode(value) }
        func json(_ item:[String:Any]) throws -> Data { try JSONSerialization.data(withJSONObject:item) }
        let ask:Planner.Ask = { instruction,prompt,format,_ in
            calls += 1
            let fields = format["properties"] as! [String:Any]
            if fields["ideas"] != nil {
                try check(sentences.allSatisfy(prompt.contains),"missing original lecture rows")
                return try encode(Planner.Browse(ideas:[
                    .init(value:"越界",paragraphs:[0],anchors:[0,1,999]),
                    .init(value:"按天气判断如何采茶",paragraphs:[0],anchors:[0,5,7])]))
            }
            if fields["parts"] != nil {
                try check(instruction.contains(HeadlinePlan.hookBrief) && instruction.contains(HeadlinePlan.storyBrief),
                          "missing story and title instructions")
                try check(instruction.contains("前三秒") && instruction.contains("跨段精剪") &&
                    !instruction.contains("优先简洁、完整的单段") &&
                    (fields["parts"] as? [String:Any])?["maxItems"] == nil &&
                    (fields["proposals"] as? [String:Any])?["maxItems"] == nil &&
                    prompt.contains("三秒内已说完"), "single-take preference, clip cap or missing hook")
                try check(prompt.contains("全课初选") && prompt.contains("[0, 5, 7]"),"evidence lost")
                try check(!prompt.contains("可起剪") && !prompt.contains("起剪前移") &&
                          !instruction.contains("仅选标记") && sentences.allSatisfy(prompt.contains),"filtered before GPT")
                if cold == 0 {
                    return try encode(Planner.Proposal(parts:[.init(first:1,last:7)],body:5,closing:7,proposals:[
                        .init(top:"春茶应该怎么采",bottom:"什么日子采最好",angle:"价值获得型")]))
                }
                try check(prompt.contains("缺少前提") && prompt.contains("必须改选原声"),"missing setup never reached recut")
                return try encode(plan)
            }
            if fields["audience"] == nil && fields["joins"] != nil {
                if prompt.contains("本机复听") && prompt.contains("采债") { sawDisagreement = true }
                try check(prompt.contains("不能只看日子"),"missing discarded text")
                return try json(["joins":[["id":0,"necessary":true,"sameSubject":true,"independent":true,
                        "conditionsIntact":!skipped,"orderSafe":true,"left":"叶面干了再采","right":"春茶应该怎么采","reason":"检查限定条件"]]])
            }
            try check(fields["audience"] != nil && fields["faithful"] != nil && fields["joins"] != nil &&
                      prompt.contains("完整剪后时间线") && prompt.contains("标题编号") &&
                      !prompt.contains("策划方向") && !prompt.contains("价值获得型"),"unexpected review")
            try check(instruction.contains("实际前三秒") && prompt.contains("前十秒") &&
                      prompt.contains("按剪后词时间截至3.00秒"),"review without actual timed hook")
            try check(instruction.contains(HeadlinePlan.hookReview) && instruction.contains(HeadlinePlan.storyReview) &&
                      ["titleHook","clearSetup","completeArc"].allSatisfy { fields[$0] != nil },
                      "missing hook or story review")
            let ids = prompt.components(separatedBy:"完整剪后时间线").last!.components(separatedBy:"\n").filter { $0.hasPrefix("[") }
            let end = ids.count-1
            cold += 1
            let audience = CourseAudienceReview(theme:"采茶方法",audience:"采茶人",motive:"如何采茶",opening:"春茶怎么采",
                risk:"叶子细节",takeaway:"雨天要等叶面干了再采",line:end,riskLine:1,hook:16,empathy:14,insight:16,value:17,
                coherence:18,completeness:cold == 1 ? "依赖前文" : "完整")
            let second = ids.firstIndex { $0.contains("采摘") } ?? 0
            let firstEnd = ids.firstIndex(where: { $0.contains("采？") }) ?? 0
            let secondEnd = ids.firstIndex(where: { $0.contains("天气") }) ?? second
            let answer = ids.firstIndex(where: { $0.contains("雨天") }) ?? end
            var rating:[String:Any] = ["id":0,"natural":true,"faithful":true,"reward":true,"coherent":true,"answered":!rejectTitle,
                "titleHook":true,"clearSetup":cold != 1,"completeArc":true,
                "opening":["first":0,"last":firstEnd],"development":["first":second,"last":secondEnd],"payoff":["first":answer,"last":end],
                "scores":[13,12,8,6,15,9],"purpose":"知识讲解","openingTerm":"春茶","joins":[],
                "audience":try JSONSerialization.jsonObject(with:encode(audience)),"mood":"沉静","effect":"留白","line":0,
                "reason":cold == 1 ? "缺少前提" : rejectTitle ? String(repeating:"前文",count:61)+"保留末尾建议" : "按天气说明采法"]
            if failedCheck == "missing" { rating.removeValue(forKey:"titleHook") }
            else if !failedCheck.isEmpty { rating[failedCheck] = false; rating["scores"] = HeadlinePlan.limits }
            return try json(rating)
        }
        let planner = Planner(rows:rows,labels:doc.paragraphs,media:media,script:script,fps:30,route:route,stamp:stamp,key:key,ask:ask)
        var state:Planner.Checkpoint?
        let picks = try await planner.run(topics:CourseTopics.shared,retained:[],resume:nil,save:{ state = $0 }) { status,picks in
            if cold <= 1 { try check(picks.isEmpty,"candidate leaked before review") }
            print(status.title,status.emptyReason ?? "")
        }
        guard picks.count == 1, cold == 2, let work = picks.first?.work, let state else { throw MCPToolError("full plan missing") }
        try check(state.ideas.count == 1 && state.ideas[0].anchors == [0,5,7] && state.attempts?.count == 2 && state.attempts?.first?.failure?.contains("缺少前提") == true
                  && state.attempts?.last?.failure == nil,"first rejection overwritten")
        try check(calls == 5 && work.jointReview == true,"redundant calls or missing joint approval")
        let used = calls
        let saved = try JSONDecoder().decode(Planner.Checkpoint.self,from:encode(state))
        let again = try await planner.run(topics:CourseTopics.shared,retained:[],resume:saved,save:{ _ in },progress:{ _,_ in })
        var base = Project()
        base.assets = [media]
        base.fps = 30
        guard let selection = doc.excerpt(for:again[0],asset:media.id) else { throw MCPToolError("lost planning metadata") }
        let project = try work.replay(base,excerpt:selection,script:script,route:route)
        let actual = ClassroomDirector.lines(project,script:script,source:media.id)
        try check(work.firstThreeSeconds == ClassroomDirector.speech(actual,until:3) &&
                  work.firstThreeSeconds?.contains("天气") == false, "later payoff leaked into three seconds")
        try check(again == picks && work.matchesTimeline(project,lines:actual,script:script) && calls == used &&
                  selection.topic == proposal.title && base.clips.isEmpty,"replanned or changed original")
        print("PASS bounded repair, independent review, title decision, checkpoint and replay without model calls")
        let restored = try work.decision(route:route)
        guard let planFromGPT = restored.plan, let chosen = planFromGPT.checked().picks.first else {
            throw MCPToolError("lost explicit GPT approval")
        }
        try check(chosen.total == 63 && chosen.gptApproved == true,"local score overrode GPT")
        try ClassroomCut.checkStory(project,excerpt:selection,lines:actual,script:script,plan:planFromGPT,title:work.title)
        let changedSource = HeadlinePlan(source:planFromGPT.source+"改",picks:planFromGPT.picks,
                                     generatedBy:route.identity,focus:planFromGPT.focus)
        try check(changedSource.checked().picks.isEmpty,"approval survived a changed transcript")
        let other = HeadlinePlan(source:planFromGPT.source,picks:planFromGPT.picks,generatedBy:"local/qwen",focus:planFromGPT.focus)
        try check(other.checked().picks.isEmpty,"another provider inherited GPT approval")
        rejectTitle = true
        do {
            _ = try await planner.evaluate(plan,idea:.init(value:"采茶",paragraphs:[0]),topics:CourseTopics.shared,status:{ _ in })
            throw MCPToolError("GPT rejection overridden")
        } catch let e as HeadlinePlan.Rejected {
            try check(e.reason.contains("保留末尾建议"),"review feedback truncated at 100")
        }
        rejectTitle = false
        for key in ["titleHook","clearSetup","completeArc","missing"] {
            failedCheck = key
            do {
                _ = try await planner.evaluate(plan,idea:.init(value:"采茶",paragraphs:[0]),topics:CourseTopics.shared,status:{ _ in })
                throw MCPToolError("missing proof or rejected story passed")
            } catch let issue as HeadlinePlan.Rejected {
                try check(key == "titleHook" && issue.reason.contains("钩子"),"wrong title diagnosis")
            } catch let issue as Planner.IncompleteStory {
                try check((key == "clearSetup" && issue.reason.contains("起因")) ||
                          (key == "completeArc" && issue.reason.contains("经过")),"wrong story diagnosis")
            } catch is DecodingError {
                try check(key == "missing","unexpected malformed verdict")
            }
        }
        failedCheck = ""
        let gap = Planner.Attempt(index:0,round:1,proposal:plan,events:[],failure:"开头不清楚",needsStoryRepair:true)
        let decodedGap = try JSONDecoder().decode(Planner.Attempt.self,from:encode(gap))
        let relabeled = Planner.Proposal(parts:plan.parts,body:5,closing:7,proposals:[
            .init(top:"春茶何时不能采",bottom:"下雨就要多等一步",angle:"悬念好奇型")])
        try check((try? planner.newProposal(relabeled,after:decodedGap)) == nil,"relabeling hid a missing premise")
        print("PASS missing premise repaired by changing source, high scores cannot mask a flat title or missing story, malformed verdict blocked")
        let otherTitle = HeadlinePlan.Proposal(top:"采茶哪些情况要等",bottom:"看天气还要看叶面",angle:"价值获得型")
        let rejectedSet = Planner.Proposal(parts:plan.parts,body:5,closing:7,proposals:[otherTitle,proposal])
        let priorTitles = Planner.Attempt(index:0,round:1,proposal:rejectedSet,events:[],failure:"未通过")
        try check((try? planner.newProposal(plan,after:priorTitles)) == nil,"rejected subset resubmitted")
        let improved = HeadlinePlan.Proposal(top:"春茶先看天气",bottom:"雨天要等叶面干",angle:"价值获得型")
        let mixed = Planner.Proposal(parts:[.init(first:0,last:7,startAt:"春茶应该",endAt:"")],
                                      body:5,closing:7,proposals:[proposal,improved])
        let fresh = try planner.newProposal(mixed,after:priorTitles)
        try check(fresh.proposals == [improved],"same cut hidden behind equivalent anchors")
        print("PASS full refusal reaches repair, rejected subset and equivalent-anchor duplicates excluded")
        print("PASS GPT approval survives score 63 and replay, GPT veto and source or route drift still block")
        var changed = script
        changed.words[2].text = "改"
        try check(!work.matchesTimeline(project,lines:actual,script:changed),"stale script accepted")
        var moved = project
        moved.clips[0].sourceStart += 0.1
        try check(!work.matchesTimeline(moved,lines:actual,script:script),"moved source accepted")
        try check((try? work.decision(route:.local)) == nil,"wrong route accepted")
        print("PASS source, transcript and model drift")
        let duplicate = Planner.Proposal(parts:[.init(first:0,last:4),.init(first:4,last:7)],body:3,closing:7,proposals:[proposal])
        try check((try? planner.resolve(duplicate)) == nil,"overlap accepted")
        let reverse = Planner.Proposal(parts:[.init(first:5,last:7),.init(first:0,last:3)],body:6,closing:3,proposals:[proposal])
        let parts = try planner.resolve(reverse)
        let excerpts = parts.map { CourseExcerpt(assetID:media.id,time:$0.span,text:$0.text) }
        let trial = CourseAssembly.assemble(base:base,anchor:excerpts[0],parts:excerpts,script:script)
        let starts = trial?.clips.filter { $0.kind == .video }.sorted { $0.start < $1.start }.map(\.sourceStart) ?? []
        try check(starts.count == 2 && starts[0] > starts[1],"planned order lost")
        _ = try await planner.compare(parts)
        let mismatch = Transcript(words:[.init(start:0,end:1,text:"采债还要看天气晴天先采一芽一叶雨天先等叶面干了再采")],language:"zh_CN")
        guard let discrepancy = try CourseAssembly.observation(excerpts[0],heard:mismatch,route:route) else {
            throw MCPToolError("local mismatch lost")
        }
        let accepted = try await planner.compare(parts,observations:[discrepancy])
        try check(sawDisagreement && accepted.count == 1,"GPT did not receive local discrepancy")
        do {
            _ = try CourseAssembly.observation(excerpts[0],heard:mismatch,route:.local)
            throw MCPToolError("non GPT route bypassed local check")
        } catch is ClassroomDirector.NeedsReview {}
        let unavailable = try CourseAssembly.observation(excerpts[0],heard:nil,route:route)
        try check(unavailable?.contains("不可用") == true,"missing witness reported as exact")
        print("PASS GPT accepts divergent local recognition in joint review, offline route still rejects")
        skipped = true
        do { _ = try await planner.compare(parts,observations:[discrepancy]); throw MCPToolError("dropped condition passed") }
        catch let rejection as Planner.RejectedJoins {
            try check(rejection.issues.count == 1 && rejection.issues[0].problems.contains("条件不完整"),"lost failed condition")
        }
        // Padding is permitted only over a gap or punctuation, not a
        // preceding word. Check that it stays synchronized on both tracks.
        let single = CourseExcerpt(assetID:media.id,time:rows[1].start...rows[7].end,
                                   text:rows[1...7].map(\.text).joined())
        guard let safe = CourseAssembly.assemble(base:base,anchor:single,parts:[single],script:script,leads:[3])
        else { throw MCPToolError("quiet lead lost") }
        let expected = (floor(rows[1].start*30)-3)/30
        try check(safe.clips.count == 2 && safe.clips.allSatisfy { abs($0.sourceStart-expected) < 0.00001 }
                  && safe.courseSelection?.containsSpeech(in:safe) == true,"misaligned lead")
        guard let wider = CourseAssembly.assemble(base:base,anchor:single,parts:[single],script:script,leads:[7])
        else { throw MCPToolError("previous stop leaked from protected start") }
        let widerLines = ClassroomDirector.lines(wider,script:script,source:media.id)
        let narrowLines = ClassroomDirector.lines(safe,script:script,source:media.id)
        try check(widerLines.map(\.text) == narrowLines.map(\.text) &&
                  widerLines.flatMap(\.covered) == narrowLines.flatMap(\.covered),
                  "pre-roll imported a prior stop or changed coverage")
        var spoken = script
        spoken.words[sentences[0].count-1].text = "不"
        try check(CourseAssembly.assemble(base:base,anchor:single,parts:[single],script:spoken,leads:[3]) == nil,
                  "padded into scope-changing negation")
        for leads in [[8],[-1],[1,1]] {
            try check(CourseAssembly.assemble(base:base,anchor:single,parts:[single],script:script,leads:leads) == nil,
                      "invalid lead allowed")
        }
        guard let multi = CourseAssembly.assemble(base:base,anchor:excerpts[0],parts:excerpts,script:script,leads:[2,0])
        else { throw MCPToolError("padded jump failed") }
        let videos = multi.clips.filter { $0.kind == .video }.sorted { $0.start < $1.start }
        try check(multi.courseSelection?.containsSpeech(in:multi) == true && videos.count == 2 &&
                  abs(videos[0].end-videos[1].start)<0.00001,"gap after padding")
        print("PASS paired media, multi-part padding, prior-word veto and frame bounds")
        func opening(_ stop:Double, otherClip:Bool = false) -> String {
            let w = ["工","作","状","态","。"].enumerated().map { i,x in
                CaptionBlock.Word(start:[0,1,2.4,2.92,stop][i],end:[1,2.4,2.92,stop,stop+0.1][i],
                                  text:x,source:Double(i),covers:[Double(i)])
            }
            let a = CaptionBlock(clipID:UUID(),assetID:media.id,start:0,end:2.92,words:Array(w.prefix(3)))
            let b = CaptionBlock(clipID:otherClip ? UUID() : a.clipID,assetID:media.id,start:2.92,end:stop+0.1,
                                 words:Array(w.suffix(2)))
            return ClassroomDirector.plannedOpening([a,b])
        }
        try check(opening(3.24) == "工作状态" && opening(4.5) == "工作状" && opening(3.24,otherClip:true) == "工作状",
                  "opening borrowed another shot or long word")
        print("PASS word crossing 3s, no extension across long syllable or edit")
        var batches = 0, selections = 0
        let empty = Planner(rows:rows,labels:Array(repeating:"茶",count:14),media:media,script:script,
                            fps:30,route:.local,stamp:stamp,key:key) { _,prompt,format,_ in
            let fields = format["properties"] as! [String:Any]
            if fields["ideas"] != nil {
                batches += 1
                if batches == 2 { try check(prompt.contains("茶园甲"),"lost exclusion") }
                return try encode(Planner.Browse(ideas:[.init(value:batches == 1 ? "茶园甲" : "茶园乙",paragraphs:[batches-1])]))
            }
            if fields["paragraphs"] != nil { return try json(["paragraphs":[0]]) }
            selections += 1
            try check(prompt.contains("可起剪") && prompt.contains("0.000"),"no time or cut metadata")
            return try encode(Planner.Proposal(parts:[],body:0,closing:0,proposals:[]))
        }
        var history:Planner.Checkpoint?
        let none = try await empty.run(topics:CourseTopics.shared,retained:[],resume:nil,save:{ history = $0 },progress:{ _,_ in })
        try check(none.isEmpty && batches == 2 && selections == 3 && history?.attempts?.count == 4 &&
                  history?.failures.allSatisfy { $0.contains("未找到完整可剪") } == true,"supplement runaway or silent veto")
        print("PASS bounded additional discovery, empty plans, trace and exclusions")
        // A bad directory reference is a veto for that repair only. Do not
        // reinterpret a sentence as a paragraph, or lose the other ideas.
        var fixes = 0, planned = 0
        let invalid = Planner(rows:rows,labels:doc.paragraphs,media:media,script:script,
                              fps:30,route:.local,stamp:stamp,key:key) { _,prompt,format,_ in
            let fields = format["properties"] as! [String:Any]
            if let set = fields["paragraphs"] as? [String:Any] {
                let item = set["items"] as? [String:Any]
                try check(item?["maximum"] as? Int == doc.paragraphs.count-1 &&
                          item?["minimum"] as? Int == 0 && !prompt.contains("上轮选段") &&
                          prompt.contains("P0"),"missing directory bounds or mixed identifiers")
                fixes += 1
                switch fixes {
                case 1: return try json(["paragraphs":[0,999]])
                case 2: return try json(["paragraphs":Array(repeating:0,count:13)])
                default: return try json(["paragraphs":[]])
                }
            }
            try check(fields["parts"] != nil,"unexpected rediscovery")
            planned += 1
            return try encode(Planner.Proposal(parts:[],body:0,closing:0,proposals:[]))
        }
        let retry = Planner.Checkpoint(ideas:["甲","乙","丙"].map { .init(value:$0,paragraphs:[0]) },
            completed:0,ready:[],failures:[],attempts:[.init(index:0,round:1,proposal:plan,events:[],failure:"缺少前提")],
            supplemented:true,interrupted:.init(index:0,round:2,proposal:nil,events:[],failure:nil))
        let refused = try await invalid.run(topics:CourseTopics.shared,retained:[],resume:retry,
            save:{ history = $0 },progress:{ _,_ in })
        try check(refused.isEmpty && planned == 2 && fixes == 3 && history?.completed == 3 &&
                  history?.failures.count == 3 && history?.failures.first?.contains("P999") == true &&
                  history?.failures[1].contains("13段") == true && history?.interrupted == nil,"batch halted or invalid repair applied")
        print("PASS checkpoint resumes, foreign IDs and overlong supplements vetoed individually, empty lookup stays in scope")
        // Interrupt after planning, then resume the exact same candidate.
        var broken = true, repairs = 0, writes = 0, captures = 0
        var savedProgress:Planner.Checkpoint?
        let recovery = Planner(rows:rows,labels:doc.paragraphs,media:media,script:script,
                               fps:30,route:route,stamp:stamp,key:key) { instruction,prompt,format,tokens in
            let fields = format["properties"] as! [String:Any]
            if fields["parts"] != nil {
                captures += 1
                return try encode(plan)
            }
            if fields["audience"] != nil {
                if broken { throw URLError(.timedOut) }
                repairs += 1
            }
            return try await ask(instruction,prompt,format,tokens)
        }
        let interrupted = try await recovery.run(topics:CourseTopics.shared,retained:[],resume:nil,
            policy:.init(delays:[0,0],cooldown:0),save:{ savedProgress = $0; writes += 1 },progress:{ _,_ in })
        let failed = savedProgress?.jobs?.first
        try check(interrupted.isEmpty && writes >= 2 && savedProgress?.completed == 0 && savedProgress?.failures.isEmpty == true &&
                  failed?.state == .failed && failed?.errors == 3 && failed?.reason?.contains("超时") == true &&
                  failed?.pending?.proposal?.body == plan.body,"interruption consumed a candidate")
        broken = false
        let recovered = try await recovery.run(topics:CourseTopics.shared,retained:[],resume:savedProgress,retryFailed:true,
            save:{ savedProgress = $0 },progress:{ _,_ in })
        try check(captures == 1 && repairs == 1 && recovered.count == 1 && recovered.first?.title == proposal.title &&
                  savedProgress?.jobs?.first?.state == .approved && savedProgress?.jobs?.first?.pending == nil &&
                  savedProgress?.completed == 1,"did not resume reviewed plan")
        print("PASS service timeout recovery, retained proposal and independent joint review")
        // Simulate a second-round four-part edit. All three rejected
        // transitions must survive persistence, even after collapsing to one take.
        let old = Planner.Proposal(parts:[0,2,4,7].map { .init(first:$0,last:$0) },body:4,closing:7,proposals:[proposal])
        let oldParts = old.parts.map { b in
            CourseWorkPlan.Part(first:b.first,last:b.last,start:rows[b.first].start,end:rows[b.last].end,text:rows[b.first].text)
        }
        var resolutionMode = "partial", changedPlans = 0
        let repair = Planner(rows:rows,labels:doc.paragraphs,media:media,script:script,
                            fps:30,route:route,stamp:stamp,key:key) { instruction,prompt,format,tokens in
            let fields = format["properties"] as! [String:Any]
            if fields["resolutions"] != nil {
                try check(prompt.contains("山坡的茶树") && prompt.contains("原剪口问题"),"review lost old context")
                var replies = [[String:Any]]()
                for n in 0..<(resolutionMode == "partial" ? 2 : 3) {
                    replies.append(["id":n,"fixed":resolutionMode != "unresolved" || n != 2,"reason":"第\(n)处核对"])
                }
                let decision = try await ask(instruction,prompt,format,tokens)
                var report = try JSONSerialization.jsonObject(with:decision) as! [String:Any]
                report["resolutions"] = replies
                return try json(report)
            }
            if fields["joins"] != nil {
                var joins = [[String:Any]]()
                for n in 0...2 {
                    joins.append(["id":n,"left":oldParts[n].text,"right":oldParts[n+1].text,
                                  "necessary":true,"sameSubject":true,"independent":n == 2,
                                  "conditionsIntact":false,"orderSafe":true,"reason":"待补原因\(n)"])
                }
                return try json(["joins":joins.reversed().map { $0 }])
            }
            if fields["parts"] != nil {
                changedPlans += 1
                try check((0...2).allSatisfy { prompt.contains("待补原因\($0)") } &&
                    prompt.contains("山坡的茶树") && !prompt.contains("全课目录"),"repair missing omission or reasons")
                return try encode(resolutionMode == "unchanged" ? old : plan)
            }
            try check(fields["ideas"] == nil && fields["paragraphs"] == nil,"unrelated lookup during cut repair")
            return try await ask(instruction,prompt,format,tokens)
        }
        let rejected:Planner.Attempt
        do {
            _ = try await repair.compare(oldParts)
            throw MCPToolError("three broken joins passed")
        } catch let error as Planner.RejectedJoins {
            try check(error.issues.map(\.from) == [0,2,4] && error.issues.map(\.to) == [2,4,7],"lost other joins")
            rejected = .init(index:0,round:2,proposal:old,events:[],failure:error.localizedDescription,cutIssues:error.issues)
        }
        let prior = Planner.Checkpoint(ideas:state.ideas,completed:0,ready:[],failures:[],attempts:[rejected],supplemented:true)
        let resume = try JSONDecoder().decode(Planner.Checkpoint.self,from:encode(prior))
        var pending:Planner.Checkpoint?
        let partialReview = try await repair.run(topics:CourseTopics.shared,retained:[],resume:resume,
            policy:.init(delays:[]),save:{ pending = $0 },progress:{ _,_ in })
        let incomplete = pending?.jobs?.first
        try check(partialReview.isEmpty && incomplete?.state == .failed && incomplete?.reason?.contains("格式") == true &&
                  incomplete?.pending?.round == 3 && pending?.ready.isEmpty == true &&
                  incomplete?.pending?.proposal?.parts == plan.parts,"partial review lost repair")
        resolutionMode = "unresolved"
        let blocked = try await repair.run(topics:CourseTopics.shared,retained:[],resume:pending,retryFailed:true,
                                            save:{ history = $0 },progress:{ _,_ in })
        try check(blocked.isEmpty && history?.failures.last?.contains("原剪口3仍未解决") == true &&
                  history?.completed == 1 && changedPlans == 1,"negative review or retry bound ignored")
        resolutionMode = "complete"
        let repaired = try await repair.run(topics:CourseTopics.shared,retained:[],resume:pending,retryFailed:true,
                                            save:{ history = $0 },progress:{ _,_ in })
        try check(repaired.count == 1 && changedPlans == 1 && history?.attempts?.last?.round == 3 &&
                  repaired.first?.work?.parts.count == 1,"missed independent review after third-round repair")
        resolutionMode = "unchanged"
        let same = try await repair.run(topics:CourseTopics.shared,retained:[],resume:resume,
                                        save:{ history = $0 },progress:{ _,_ in })
        try check(same.isEmpty && changedPlans == 2 && history?.failures.last?.contains("重复") == true,"old joins reused")
        print("PASS three join failures persisted, incomplete and negative resolutions block, third pass bounded, unchanged plan denied")
        resolutionMode = "complete"
        var afterGap = Planner.Checkpoint(ideas:state.ideas,completed:0,ready:[],failures:[],
                                          attempts:[gap],supplemented:true)
        // Resume a second-round recut after a missing premise. Its newly introduced
        // joins must get one repair and an independent check of all three omissions.
        let secondPass = Planner.Attempt(index:0,round:2,proposal:old,events:[],failure:nil)
        afterGap.jobs = [.init(state:.waiting,pending:secondPass)]
        let final = try await repair.run(topics:CourseTopics.shared,retained:[],resume:afterGap,
                                         save:{ history = $0 },progress:{ _,_ in })
        try check(final.count == 1 && changedPlans == 3 && history?.attempts?.map(\.round) == [1,2,3] &&
                  history?.attempts?[1].cutIssues?.count == 3,"story repair suppressed new join review")
        print("PASS independent review of new joins after restoring context, three rounds maximum")
        // No pause evidence (missing local waveform in this fixture) cannot
        // change the source sentence. No invented title or synthetic success.
        let partial = Planner.Proposal(parts:[.init(first:1,last:7,startAt:"茶树先发芽",endAt:"叶面干了再采")],
                                       body:5,closing:7,proposals:[proposal])
        let cut = try planner.resolve(partial)[0]
        try check(cut.start == rows[1].start+0.4*3 || abs(cut.start-rows[1].start-1.2)<0.001,"word start lost")
        try check(cut.text.hasPrefix("茶树先发芽") && cut.text.hasSuffix("叶面干了再采") &&
                  cut.end < rows[7].end,"fused phrase trim")
        let bad = Planner.Proposal(parts:[.init(first:0,last:7,startAt:"课堂未提过的话")],body:5,closing:7,proposals:[proposal])
        try check((try? planner.resolve(bad)) == nil,"invented anchor accepted")
        let ambiguous = CourseReviewSentence(paragraph:0,start:0,end:3,text:"春茶选春茶")
        try check(CourseWorkPlan.Part.extract([ambiguous],first:0,last:0,startAt:"春茶",endAt:nil) == nil,"ambiguous anchor")
        let beforeCalls = calls
        let selected = try await planner.evaluate(partial,idea:.init(value:"采茶",paragraphs:[0]),topics:CourseTopics.shared,status:{ _ in })
        guard let sliced = selected.work, let item = doc.excerpt(for:selected,asset:media.id) else { throw MCPToolError("lost selection") }
        let replay = try sliced.replay(base,excerpt:item,script:script,route:route)
        try check(selected.time(in:rows) == item.time && selected.proofText(in:rows) == cut.text &&
                  CourseSelectionScore.opening(selected,in:rows).hasPrefix("茶树先发芽"),"untrimmed reader bookmark or proof")
        try check(calls == beforeCalls+1 && sliced.parts[0].onsetUncertain == true && sliced.parts[0].start == cut.start &&
                  replay.clips.allSatisfy({ abs($0.sourceStart-cut.mediaStart(30)) < 0.0001 }),"local uncertainty veto or drift")
        print("PASS GPT selects unfiltered source at exact word edges, uncertain onset retained, ambiguous and invented anchors denied")
        // A recognizer can put an aside, a correction and the actual answer
        // under the same sentence ID. Only the joint review decides relevance.
        do {
            var fused = sentences
            fused[4] = "先看叶子稍等检查一下麦克风不能只看日子。"
            let source = Transcript(words:fused.joined().enumerated().map { i,ch in
                .init(start:Double(i)*0.4,end:Double(i+1)*0.4,text:String(ch))
            },language:"zh_CN")
            let document = CourseReadingDocument(source)
            let textRows = document.reviewSentences
            let shared = Planner(rows:textRows,labels:document.paragraphs,media:media,script:source,fps:30,
                                 route:route,stamp:stamp,key:try CourseWorkPlan.key(source)) { instruction,prompt,format,tokens in
                let playback = prompt.components(separatedBy:"原顺序，含被删内容")[0]
                try check(!playback.contains("麦克风") && prompt.contains(fused[4]),"missing same-row omission")
                let intact = playback.contains("不能只看日子")
                let data = try await ask(instruction,prompt,format,tokens)
                var response = try JSONSerialization.jsonObject(with:data) as! [String:Any]
                response["joins"] = [["id":0,"necessary":true,"sameSubject":true,"independent":true,
                    "conditionsIntact":intact,"orderSafe":true,"left":"先看叶子","right":intact ? "不能只看日子":"只看日子",
                    "reason":intact ? "仅删调试话筒":"漏掉否定"]]
                return try json(response)
            }
            func gap(_ start:String) -> Planner.Proposal {
                .init(parts:[.init(first:0,last:4,endAt:"先看叶子"),.init(first:4,last:7,startAt:start)],
                      body:5,closing:7,proposals:[proposal])
            }
            let topic = Planner.Idea(value:"采茶",paragraphs:[0])
            let result = try await shared.evaluate(gap("不能只看日子"),idea:topic,topics:CourseTopics.shared,status:{ _ in })
            let cached = try JSONDecoder().decode(CourseRecommendation.self,from:encode(result))
            guard let take = cached.work, take.matches(textRows), let excerpt = document.excerpt(for:cached,asset:media.id)
            else { throw MCPToolError("lost same-row edit at cache boundary") }
            let timeline = try take.replay(base,excerpt:excerpt,script:source,route:route)
            try check(take.joins.count == 1 && timeline.clips.filter { $0.kind == .video }.count == 2 &&
                      !take.captions.joined().contains("麦克风"),"same-row replay changed the edit")
            try check((try? shared.resolve(gap("先看叶子"))) == nil,"overlap inside one sentence")
            let merged = try shared.resolve(gap("稍等检查一下"))
            try check(merged.count == 1 && merged.first?.text == fused.joined(),"contiguous words created a cut")
            do {
                _ = try await shared.evaluate(gap("只看日子"),idea:topic,topics:CourseTopics.shared,status:{ _ in })
                throw MCPToolError("omitted negative passed")
            } catch let issue as Planner.RejectedJoins {
                try check(issue.issues.first?.problems.contains("条件不完整") == true,"missing negation reason")
                let grouped = Planner.Proposal(parts:[.init(first:0,last:1),.init(first:2,last:4,endAt:"先看叶子"),
                    .init(first:4,last:7,startAt:"只看日子")],body:5,closing:7,proposals:[proposal])
                let attempt = Planner.Attempt(index:0,round:1,proposal:grouped,events:[],failure:issue.localizedDescription,
                                              cutIssues:issue.issues)
                let range = try shared.repairRange(attempt)
                try check(range == 0...7,"join repair used proposal indexes before coalescing")
            }
            print("PASS disjoint words in a single row, replay, adjacent merge, overlap and omitted negation (simulated review)")
        }
        var emptyRequests = 0
        let noRepeats = Planner(rows:rows,labels:doc.paragraphs,media:media,script:script,fps:30,
                                route:route,stamp:stamp,key:key) { _,_,format,_ in
            emptyRequests += 1
            let fields = format["properties"] as! [String:Any]
            try check(fields["parts"] != nil,"unexpected repeat lookup")
            return try encode(Planner.Proposal(parts:[],body:0,closing:0,proposals:[],rationale:"原文没有回答"))
        }
        let directions = Planner.Checkpoint(ideas:[.init(value:"甲",paragraphs:[0]),.init(value:"乙",paragraphs:[0])],
                                           completed:0,ready:[],failures:[])
        let noResult = try await noRepeats.run(topics:CourseTopics.shared,retained:[],resume:directions,
                                               save:{ history = $0 },progress:{ _,_ in })
        try check(noResult.isEmpty && emptyRequests == 2 && history?.failures.count == 2 &&
                  history?.failures.last?.contains("原文没有回答") == true,"empty proposal was duplicated or fabricated")
        print("PASS explicit empty reasons retained and next topic attempted once")
        var sweeps = 0, offered = 0
        let findAnother = Planner(rows:rows,labels:["第一节","第二节"],media:media,script:script,
                                  fps:30,route:route,stamp:stamp,key:key) { instruction,prompt,format,tokens in
            let fields = format["properties"] as! [String:Any]
            if fields["ideas"] != nil {
                sweeps += 1
                if sweeps == 1 { return try encode(Planner.Browse(ideas:[
                    .init(value:"未回答的问题",paragraphs:[0],anchors:[0,1,2])])) }
                try check(prompt.contains("未回答的问题") && sweeps == 2,"supplement missed previous idea or looped")
                return try encode(Planner.Browse(ideas:[.init(value:"未回答的问题",paragraphs:[0],anchors:[0,1,2]),
                    .init(value:"同一段中的另一个问题",paragraphs:[0],anchors:[0,1,2]),
                    .init(value:"茶叶和天气",paragraphs:[0],anchors:[0,5,7])]))
            }
            if fields["parts"] != nil {
                offered += 1
                if !prompt.contains("方向：茶叶和天气") {
                    return try encode(Planner.Proposal(parts:[],body:0,closing:0,proposals:[],rationale:"未回答"))
                }
                return try encode(plan)
            }
            return try await ask(instruction,prompt,format,tokens)
        }
        let found = try await findAnother.run(topics:CourseTopics.shared,retained:[],resume:nil,
                    save:{history = $0},progress:{_,_ in})
        try check(found.count == 1 && sweeps == 2 && offered == 3 && history?.completed == 3 &&
                  history?.ideas.map(\.value) == ["未回答的问题","同一段中的另一个问题","茶叶和天气"] &&
                  history?.failures.count == 2,"duplicate re-admitted or a distinct question lost")
        print("PASS GPT supplement after refusal, exact duplicate skipped, distinct topic on same evidence preserved")
        let repeated = String(repeating:"甲",count:395)
        let oversized = (0..<185).map { i in
            CourseReviewSentence(paragraph:i,start:Double(i),end:Double(i+1),text:"序号\(i)"+repeated,wordEnds:[])
        }
        var seenRows = [String](), scanned = 0, lookup = 0, timeouts = 0, lookupTimeout = false
        var control:Planner.Checkpoint?
        var extra = 0, allPlans = 0, sawRemote = false
        let long = Planner(rows:oversized,labels:oversized.map { String($0.paragraph) },media:media,script:script,
                           fps:30,route:route,stamp:stamp,key:key) { instruction,prompt,format,_ in
            let fields = format["properties"] as! [String:Any]
            let raw = prompt.components(separatedBy:"\n").filter { $0.hasPrefix("[") && $0.contains("序号") }
            if let array = fields["ideas"] as? [String:Any] {
                try check(array["maxItems"] == nil && instruction.contains("前三秒"),"fixed course cap or hook missing")
                if prompt.contains("另找没有尝试过") {
                    extra += 1
                    try check(prompt.contains("不同选题0"),"supplement lost prior attempts")
                    return try encode(Planner.Browse(ideas:[]))
                }
                if scanned == 2 && timeouts < 3 { timeouts += 1; throw URLError(.timedOut) }
                let start = seenRows.count
                scanned += 1
                seenRows += raw
                var results = [Planner.Idea]()
                for id in start..<min(start+raw.count, max(start,22)) {
                    results.append(.init(value:"不同选题\(id)",paragraphs:[id],anchors:[id,id,id]))
                }
                if let first = results.first { results.append(first) }
                return try encode(Planner.Browse(ideas:results))
            }
            if fields["references"] != nil {
                if !lookupTimeout { lookupTimeout = true; throw URLError(.networkConnectionLost) }
                lookup += 1
                let refs = (0..<22).map { id in
                    ["id":id,"paragraphs":raw.last?.contains("序号184") == true && id == 0 ? [184] : []] as [String:Any]
                }
                return try json(["references":refs])
            }
            try check(fields["parts"] != nil,"unexpected request")
            if prompt.contains("方向：不同选题0\n") { sawRemote = prompt.contains("[184]") }
            allPlans += 1
            return try encode(Planner.Proposal(parts:[],body:0,closing:0,proposals:[],rationale:"没有依据"))
        }
        let full = CourseWorkPlan.Part(first:0,last:184,start:0,end:185,text:"")
        let windows = long.witnessWindows(full)
        try check(windows == [0...89,90...179,180...184],"secondary recognition dropped or duplicated a sentence")
        print("PASS long playback windows cover all words without artificial video cuts")

        do {
            _ = try await long.run(topics:CourseTopics.shared,retained:[],resume:nil,policy:.init(delays:[0,0]),save:{control = $0},progress:{_,_ in})
            throw MCPToolError("lost chapter timeout")
        } catch let error as URLError where error.code == .timedOut {}
        try check(timeouts == 3 && control?.scan?.nextSection == 2 && (control?.ideas.count ?? 0) > 18,"checkpoint after 18 ideas")
        let resumeLong = try JSONDecoder().decode(Planner.Checkpoint.self,from:encode(control!))
        let nothing = try await long.run(topics:CourseTopics.shared,retained:[],resume:resumeLong,policy:.init(delays:[0,0]),
                                         save:{control = $0},progress:{_,_ in})
        try check(seenRows.count == oversized.count && zip(seenRows,oversized).allSatisfy { $0.hasSuffix($1.text) } &&
                  lookupTimeout && lookup == 2 && sawRemote && extra == 2 && control?.supplemented == true && control?.completed == 22 &&
                  allPlans == 22 && nothing.isEmpty, "truncated, duplicated or fabricated plan")
        print("PASS full coverage, 22 distinct ideas, resume, shared cross-chapter lookup and one supplement")
        let five = Planner.Proposal(parts:[0,2,4,6,8].map { .init(first:$0,last:$0) },body:4,closing:8,proposals:[proposal])
        try check(try long.resolve(five).count == 5,"short standalone or five edits blocked")
        let short = [CourseExcerpt(assetID:media.id,time:rows[0].start...rows[0].end,text:rows[0].text)]
        try check(CourseAssembly.assemble(base:base,anchor:short[0],parts:short,script:script,gpt:true) != nil &&
                  CourseAssembly.assemble(base:base,anchor:short[0],parts:short,script:script) == nil,
                  "short complete GPT trial or legacy restriction")
        print("PASS more than four source spans, short GPT trial, other routes unchanged")
        try await exerciseBatch(project,selection)
        print("PASS disjoint assembly in planned order, overlap veto, omitted condition veto (simulated reviews)")
    }

    static func exerciseBatch(_ p:Project,_ selection:CourseExcerpt) async throws {
        let directory = FileManager.default.temporaryDirectory
        var items = [CourseExcerpt]()
        for i in 1...6 {
            items.append(CourseExcerpt(assetID:selection.assetID,time:Double(i)...Double(i+1),
                                       text:selection.text,topic:selection.topic,work:selection.work))
        }
        var admitted = [Int](), saved = [Int](), queued = [Int]()
        let report = try await CourseBatch.process(items+[items[0]],export:true,validate:{},finish:{ item,i in
            admitted.append(i)
            if i == 1 { throw MCPToolError("未通过") }
            var result = p
            result.courseSelection = item
            result.courseSelection?.sections = [selection.time]
            result.courseSelection?.markReview(.transcript)
            return result
        },save:{ project in
            saved.append(Int(project.courseSelection!.time.lowerBound))
            return directory
        },enqueue:{ _,item in
            if item.time.lowerBound == 4 { throw MCPToolError("队列失败") }
            queued.append(Int(item.time.lowerBound))
            return directory
        })
        try check(admitted == Array(0..<6) && saved == [1,3,4,5,6] && queued == [1,3,5,6] &&
            report.failures.count == 3,"early batch stop, duplicate or lost failure")
        var active = true, count = 0
        do {
            _ = try await CourseBatch.process(items,export:false,validate:{
                if !active { throw URLError(.cancelled) }
            },finish:{ _,_ in active = false; return p },save:{ _ in count += 1; return directory },
              enqueue:{ _,_ in count += 1; return directory })
            throw MCPToolError("drift did not stop batch")
        } catch let error as URLError where error.code == .cancelled {}
        try check(count == 0,"changed session wrote a file")
        print("PASS batch beyond three, individual errors, duplicate suppression, state changes")
    }
}
