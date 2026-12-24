import AppKit
import Foundation

@main @MainActor
enum DirectorTests {
    typealias Director = ClassroomDirector
    static func require(_ ok: Bool, _ message: String) throws {
        guard ok else { throw MCPToolError(message) }
    }

    static func main() {
        Task { await execute() }
        RunLoop.main.run()
    }

    static func execute() async {
        setbuf(stdout,nil)
        do { try await test() } catch {
            print("FAIL:",error.localizedDescription)
            exit(1)
        }
        exit(0)
    }

    // Opt in explicitly. Reads a supplied transcript and checks only isolated trial projects.
    static func courseRun() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["QA_COURSE"], let cli = env["QA_COURSE_CLI"],
              let model = env["QA_COURSE_MODEL"], let effort = env["QA_COURSE_EFFORT"] else {
            throw MCPToolError("missing course test parameters")
        }
        let archive = try JSONDecoder().decode(CourseReadingArchive.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
        let script = archive.transcript, doc = CourseReadingDocument(script)
        let rows = doc.reviewSentences
        try require(doc.paragraphs.count == archive.topics.count && !rows.isEmpty,"incomplete headings")
        let source = MediaAsset(path:env["QA_VIDEO"] ?? "fixture.mov",name:"Course",kind:.video,
                                duration:rows.last!.end+0.1,width:1920,height:1080,fps:30,hasAudio:true)
        let provider = CourseTopics.Provider.headlineCLI(.init(kind:.chatgpt,executable:URL(fileURLWithPath:cli),model:model,effort:effort))
        var fraction = 0.0, visible = Set<Int>()
        print("START",doc.headings.count,rows.count,model,effort)
        let picks = try await CourseTopics.shared.shortlist(titles:archive.topics,sentences:rows,with:provider,verify:{ item in
            let tested = Director.simulate([item],in:rows,source:source,script:script,fps:30)[0]
            if !tested.isReady(in:rows) { print("REJECT trial",item.first,tested.trialFailure ?? "invalid") }
            return tested
        }) { phase, items in
            let current = phase.fraction ?? 0
            try require(current >= fraction && current <= 1, "course progress regressed")
            fraction = current
            try require(items.allSatisfy { $0.isReady(in:rows) },"incomplete item exposed")
            for item in items where visible.insert(item.first).inserted {
                print("READY",item.first,item.last,item.audienceReview?.score ?? -1,item.evidence ?? -1,item.evidenceEnd ?? -1)
            }
            print(Date(),phase.description)
        }
        try require(fraction == 1 && !picks.isEmpty && visible == Set(picks.map(\.first)), "missing verified results")
        let annotated = CourseReadingDocument(script,topics:archive.topics,recommendations:picks)
        for pick in picks {
            let excerpt = annotated.excerpt(for:pick,asset:source.id)
            try require(excerpt?.time == pick.time(in:rows) && excerpt?.reviewIssue == nil,"selection changed")
        }
        print("PASS complete lecture, cumulative progress and verified reader selections",picks.count)
    }

    static func test() async throws {
        if CommandLine.arguments.contains("--course-run") { try await courseRun(); return }
        if CommandLine.arguments.contains("--sounds") { try await sounds(); return }
        try await selectionTests()
        if let i = CommandLine.arguments.firstIndex(of:"--cli"), i+1 < CommandLine.arguments.count {
            let path = URL(fileURLWithPath:CommandLine.arguments[i+1])
            let route = HeadlineRoute.command(.init(kind:.chatgpt,executable:path,model:"test",effort:""))
            let source = "去到茶园\n干嘛呀？采新茶。\n采新茶来制茶\n茶园的鲜叶要先摊放。\n再杀青揉捻。"
            let focus = HeadlinePlan.Focus(subject:"茶园",opening:"去到茶园干嘛呀",lead:source)
            var rounds = 0
            let plan = try await HeadlinePlan.generate(source,seed:nil,route:route,focus:focus) {
                if $0.contains("创作") { rounds += 1 }
            }
            let repeated = CommandLine.arguments.contains("--single")
            try require(plan.picks.count == (repeated ? 1 : 5) && rounds == (repeated ? 3 : 2),"wrong retry or deduplication")
            try require(Set(plan.picks.compactMap(\.angle)).count == plan.picks.count &&
                        plan.picks.allSatisfy { focus.supports($0.title,evidence:$0.quote) &&
                            HeadlinePlan.valid($0,source:source) },"title evidence")
            print("PASS \(rounds) rounds, \(plan.picks.count) distinct verified titles")
        }
    }

    static func selectionTests() async throws {
        try require(CourseClaim.weakOpening("对看看有没有机会去看一下"),"empty question")
        try require(!CourseClaim.weakOpening("孩子为什么不愿沟通"),"named question")
        try require(!Director.automatic("严格按选段剪成短片。\n一字不删") && !Director.automatic("保留开头") &&
                    !Director.automatic("剪到 01:20") && !Director.automatic("不要动开头") &&
                    Director.automatic("优化前3秒") && Director.automatic("严格按选段剪成短片。\n"),"override")
        print("PASS independent opening and explicit edit constraints")
        var p = Project()
        let asset = MediaAsset(path:"lesson.mov",name:"Lesson",kind:.video,duration:36,width:1920,height:1080,fps:30,hasAudio:true)
        p.assets = [asset]
        let link = UUID()
        p.clips = [Clip(trackID:p.videoTracks[0].id,kind:.video,assetID:asset.id,start:0,duration:36,linkID:link),
                   Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:asset.id,start:0,duration:36,linkID:link)]
        var previous = p
        previous.firstFrameCover = FirstFrameCover(sourceTime:0,base:Data(),title:"原标题",template:.plain,
                                                  picture:Data(),thumbnail:Data(),classroomPlate:Data())
        var recut = previous
        ClassroomCut.alignOpening(&recut,with:previous)
        try require(recut == previous,"unchanged cover")
        recut.clips[0].sourceStart = 2
        ClassroomCut.alignOpening(&recut,with:previous)
        try require(recut.firstFrameCover?.usesLiveFirstFrame == true &&
                    recut.firstFrameCover?.title == "原标题","stale opening frame")
        recut.firstFrameCover = previous.firstFrameCover
        recut.firstFrameCover?.sourceTime = 4
        ClassroomCut.alignOpening(&recut,with:previous)
        try require(recut.firstFrameCover?.usesLiveFirstFrame != true,"explicit cover changed")
        print("PASS updated opening with retained title and protected custom cover")
        let videoEvent = #"{"type":"item.completed","item":{"type":"mcp_tool_call","server":"codex_apps","tool":"video_understanding.video_view","status":"completed","result":{"isError":false,"content":[{"type":"image"},{"type":"audio"}]}}}"#
        try require(MediaAssistant.confirmed(Data(videoEvent.utf8),generating:false) &&
                    !MediaAssistant.confirmed(Data(videoEvent.utf8),generating:true) &&
                    !MediaAssistant.confirmed(Data(videoEvent.replacingOccurrences(of:"image",with:"text").utf8),generating:false) &&
                    !MediaAssistant.confirmed(Data(videoEvent.replacingOccurrences(of:"false",with:"true").utf8),generating:false) &&
                    !MediaAssistant.confirmed(Data(#"{"seen":true,"heard":true}"#.utf8),generating:false),"plugin evidence")
        var sourceProject = p
        sourceProject.clips = []
        let firstPart = CourseExcerpt(assetID:asset.id,time:0...12,text:"茶园采茶要等露水干。",topic:"茶园采茶")
        let distant = Transcript(words:[.init(start:0,end:12,text:firstPart.text),
                                      .init(start:12,end:22,text:"下一节再讲。"),
                                      .init(start:22,end:34,text:"茶园采茶必须避开雨天。")],language:"zh")
        let suggestions = CourseAssembly.suggestions(for:firstPart,in:CourseReadingDocument(distant).reviewSentences)
        guard suggestions.count == 1, let combined = CourseAssembly.trial(base:sourceProject,anchor:firstPart,additions:suggestions,script:distant),
              var scope = combined.courseSelection else { throw MCPToolError("whole-course assembly") }
        try require(combined.clips.count == 4 && combined.duration == 24 && scope.containsSpeech(in:combined)
                    && !scope.isEditoriallyComplete(in:combined),"unverified trial or incorrect length")
        var leak = combined
        leak.clips[0].sourceStart = 12
        try require(!scope.containsMedia(in:leak),"unselected gap admitted")
        scope.markReview(.manual)
        try require(scope.isEditoriallyComplete(in:combined),"cannot manually confirm")
        var changed = distant
        changed.words[2].text = "茶园采茶无需避开雨天。"
        try require(CourseAssembly.trial(base:sourceProject,anchor:firstPart,additions:suggestions,script:changed) == nil,
                    "stale transcript accepted")
        print("PASS tool event verification, whole-course search, selected sections, changed transcript and manual review")
        let lines = ["看看有没有机会。","孩子为什么不说话？","因为他担心说错。","每次开口就被打断。","说得越多越怕出错。","可以换一种问法。","让孩子挑自己想说的。","先听他说完再给建议。","下次再讲。"]
        let script = Transcript(words:lines.enumerated().map { i,text in
            Transcript.Word(start:Double(i)*4,end:Double(i+1)*4,text:text)
        },language:"zh")
        func marks(_ parts:[String]) -> [CaptionFix] {
            let words = parts.enumerated().map { i,s in
                Transcript.Word(start:Double(i),end:Double(i+1),text:s)
            }
            let raw = Transcript(words:words,language:"zh")
            return Director.openingPunctuation(Director.lines(p,script:raw,source:asset.id),script:raw)
        }
        try require(marks(["上午几点","9点","开始上课。"]) == [CaptionFix(start:0,text:"上午几点？")] &&
                    marks(["复习几次","两次","就够了吗？"]).first?.text == "复习几次？" &&
                    marks(["每天几点？","9点。"]).isEmpty && marks(["每天几点9点"]).isEmpty &&
                    marks(["提前几天","3点出发"]).isEmpty,"word-aligned quantity question")
        try require(marks(["每天读书时间是几点","6点","到","8点","先读课文。"]).map(\.text) ==
                    ["每天读书时间是几点？","8点，"],"answer split before the end of its range")
        print("PASS spoken question and answer share a unit, no split inside a token")
        let excerpt = CourseExcerpt(assetID:asset.id,time:0...36,text:lines.joined(),topic:"孩子为什么不说话",selectionAngle:"提问")
        // A scene can precede the question. The recurring subject must connect
        // that scene to the advice, even when the label comes after 10 seconds.
        let story = ["但是","茶园里的日照很短。","山里经常有雾。","露水干得晚。",
                     "茶园采茶要等露水干。","湿叶容易受损。","手上留一点空隙。","不要用手捏紧。","鲜叶要及时摊开。"]
        let timed = Transcript(words:story.enumerated().map { i,text in
            Transcript.Word(start:i == 1 ? 0.3 : Double(i)*4,end:i == 0 ? 0.3 : Double(i+1)*4,text:text)
        },language:"zh")
        let lesson = CourseExcerpt(assetID:asset.id,time:0...36,text:story.joined(),topic:"采茶",selectionAngle:"场景")
        let rows = Director.clauses(Director.lines(p,script:timed,source:asset.id))
        let choices = Director.windows(rows,excerpt:lesson,fps:p.fps)
        try require(rows.map(\.text).joined() == story.joined() && !choices.contains { $0.first == 0 } &&
                    choices.contains { $0.first == 1 && $0.last == rows.count-1 },"connector boundaries")
        let fixed = try Director.candidate(.init(first:1,last:rows.count-1,subject:"茶园"),input:p,
                                           blocks:rows,excerpt:lesson,script:timed,attempt:1)
        try require(fixed.focus.opening.hasPrefix("茶园") && fixed.project.clips.allSatisfy {
            abs($0.sourceStart-0.3) < 0.001 && abs($0.duration-35.7) < 0.001
        } && !Director.topicBridge(fixed.lines,subject:"茶园",topic:["捏紧"]),"lost context or unrelated payoff")
        try require(CourseContinuity.startsWithLink("所以说先考虑这个") &&
                    CourseContinuity.startsWithLink("第二个例子") && !CourseContinuity.startsWithLink("茶树"),
                    "candidate list disagrees with audio audit")
        var oral = rows
        let landing = oral.count - 3
        oral[landing].words[0].text = "所以鲜叶要留点空隙，"
        try require(Director.windows(oral,excerpt:lesson,fps:p.fps).contains {
            $0.first == 1 && $0.last == landing
        },"missing spoken conclusion before another example")
        oral[landing+1].words[0].text = "但是不能只看这一点。"
        try require(!Director.windows(oral,excerpt:lesson,fps:p.fps).contains {
            $0.first == 1 && $0.last == landing
        },"contradiction was cut away")
        var merged = rows[1]
        merged.words[0].text = "但是茶园里没有阳光。"
        try require(Director.clauses([merged]).first?.text == merged.text,"trim guessed inside a corrected word")
        do {
            _ = try await Director.select(p,excerpt:lesson,script:timed,status:{ _ in }) { _,_,_ in
                throw CancellationError()
            }
            throw MCPToolError("cancelled edit was applied")
        } catch is CancellationError {}
        var original = p
        original.courseSelection = lesson
        var rejects = 0
        do {
            _ = try await Director.select(original,excerpt:lesson,script:timed,status:{ _ in }) { _,_,_ in
                rejects += 1
                return try JSONEncoder().encode(Director.RangeChoice(first:-1,last:-1,subject:""))
            }
            throw MCPToolError("editorial rejection marked as approved")
        } catch let refusal as Director.NeedsReview {
            guard let review = Director.reviewDraft(original,excerpt:lesson,reason:refusal.reason) else {
                throw MCPToolError("intact selected speech disappeared")
            }
            try require(rejects == 3 && review.clips == original.clips &&
                        review.courseSelection?.reviewPassed == false &&
                        review.courseSelection?.isEditoriallyComplete(in:review) == false &&
                        original.courseSelection?.reviewPassed == nil,"unverified draft counted as a finished edit")
        }
        for i in original.clips.indices { original.clips[i].duration = 22 }
        try require(Director.reviewDraft(original,excerpt:lesson,reason:"test") == nil,"partial draft replaced original")
        original = p
        original.courseSelection = lesson
        original.clips.removeLast()
        try require(Director.reviewDraft(original,excerpt:lesson,reason:"test") == nil,"missing audio accepted")
        print("PASS precise link trim, later theme, refusal, review-only draft, alignment and learning")
        var manual = excerpt
        manual.selectionAngle = nil
        try require(!Director.concreteSubject("之后") && !Director.concreteSubject("那么") &&
                    Director.concreteSubject("孩子"),"filler treated as subject")
        try require(Director.shouldDirect("",excerpt:excerpt,fresh:true) &&
                    !Director.shouldDirect("",excerpt:excerpt,fresh:false) &&
                    !Director.shouldDirect("",excerpt:manual,fresh:true) &&
                    !Director.shouldDirect("一字不删",excerpt:excerpt,fresh:true),
                    "new, replacement, follow-up or manual selection routing")
        var old = p
        old.addCaptions(p.defaultCaptionTargets)
        let spelling = CaptionFix(start:0,text:"实例")
        old.captionFixes = [asset.id:[spelling],UUID():[spelling]]
        let reader = Workspace.readingProject(for:asset,from:old)
        try require(reader.readingSource?.id == asset.id && reader.clips.isEmpty &&
                    reader.captions == nil && reader.captionFixes == [asset.id:[spelling]],"reading tab lost source corrections")
        var replaced = asset
        replaced.path = "another.mov"
        try require(Workspace.readingProject(for:replaced,from:old).captionFixes == nil,"replacement inherited corrections")
        excerpt.install(p.clips,in:&old)
        try require(old.captions == nil && old.captionFixes == [asset.id:[spelling]],"asset spelling was lost or another source leaked")
        old.removeCaptionTrack()
        try require(old.captionFixes == nil,"explicit caption deletion must still clear fixes")
        let hints = Director.topicHints("茶园采新茶制查",source:"去到茶园干嘛呀？采新茶。采新茶来制茶。")
        try require(hints.contains("茶园") && hints.contains("采新茶") && !hints.joined().contains("制查"),"stale topic leaked to review")
        let lead = "所以说去到茶园干嘛呀采新茶"
        let label = "春天去茶园看风景，其实是采新茶制查"
        try require(Director.openingSubject("茶园的鲜叶",opening:lead,label:label,
                                         body:lead+"茶园的鲜叶") == "茶园","missed shared subject")
        try require(Director.openingSubject("沙滩日落",opening:lead,label:label,
                                         body:lead+"沙滩日落") == "沙滩日落","converted an unrelated claim")
        let focus = HeadlinePlan.Focus(subject:"茶园",opening:lead,lead:lead)
        let evidence = lead + "采新茶来制茶，茶园的鲜叶要先摊放，再杀青揉捻。"
        try require(!focus.supports("以为茶园在南方\n茶园才是新茶家",evidence:evidence) &&
                    !focus.supports("茶园的鲜叶\n拿来治失眠",evidence:evidence) &&
                    focus.supports("去茶园就为采新茶？\n制茶才是目的",evidence:evidence),
                    "invented detail or lost the actual answer")
        try require(!focus.supports("去茶园干嘛采新茶\n茶园鲜叶要摊放",evidence:evidence),
                    "joined an entire question and answer")
        let variants = ["去茶园干嘛呀？\n采新茶来制茶","去茶园干嘛呀\n茶园鲜叶先摊放","鲜叶要怎么摊放？\n老师讲的茶园鲜叶"]
        let rated = variants.enumerated().map { i,title in
            HeadlinePlan.Pick(title:title,quote:evidence,reason:"测试",scores:[25-i,20,15,15,15,10],
                              angle:HeadlinePlan.angles[min(i,1)])
        }
        let unique = HeadlinePlan.winners(rated,source:evidence)
        try require(unique == [rated[0],rated[2]],"a repeated first line blocked a different angle")
        let blocks = Director.lines(p,script:script,source:asset.id)
        guard let a = blocks.firstIndex(where:{ $0.text.contains("孩子") }),
              let b = blocks.firstIndex(where:{ $0.text.contains("先听") }) else { throw MCPToolError("missing fixture") }
        let splice = Director.RangeChoice(first:a,last:b,subject:"孩子",omit:[.init(first:a+2,last:a+2)])
        let assembled = try Director.candidate(splice,input:p,blocks:blocks,excerpt:excerpt,script:script,attempt:1)
        try require(assembled.project.clips.count == 4 && assembled.project.duration == 24 &&
                    Set(assembled.project.clips.compactMap(\.linkID)).count == 2 &&
                    excerpt.containsSpeech(in:assembled.project) &&
                    !assembled.lines.map(\.text).joined().contains("每次开口"),"two linked sections")
        var unsafe = blocks
        unsafe[a+2].words[0].text = "但是前提是他没说错。"
        do {
            _ = try Director.candidate(splice,input:p,blocks:unsafe,excerpt:excerpt,script:script,attempt:1)
            throw MCPToolError("dangerous omission accepted")
        } catch let e as MCPToolError { try require(e.message.contains("前提"),"wrong omission rejection") }
        try require(LessonLength.maximum == 300,"five minute ceiling")
        print("PASS two linked sections, original order and protected qualification")
        let review = CourseAudienceReview(theme:"亲子教育",audience:"父母",motive:"沟通",opening:"问题",risk:"无误",takeaway:"倾听",
                                          line:4,riskLine:2,hook:18,empathy:18,insight:18,value:18,coherence:18,completeness:"完整")
        // The mock sentence above spans four seconds as one indivisible token.
        // Use two actual timestamps to make the opening audible within three seconds.
        var preciseWords = script.words
        preciseWords.replaceSubrange(1...1,with:[.init(start:4,end:6,text:"孩子为什么"),.init(start:6,end:8,text:"不说话？")])
        let precise = Transcript(words:preciseWords,language:"zh")
        let trialReader = CourseReadingDocument(precise)
        let pick = CourseRecommendation(paragraph:trialReader.reviewSentences[1].paragraph,first:1,last:7,title:"孩子为什么不说话",reason:"回听原声",audienceReview:review)
        let simulated = Director.simulate([pick],in:trialReader.reviewSentences,source:asset,script:precise,fps:p.fps)
        if let reason = simulated.first?.reviewIssue(in:trialReader.reviewSentences) {
            throw MCPToolError("reader preflight incorrectly rejected: " + reason)
        }
        try require(simulated.first?.isReady(in:trialReader.reviewSentences) == true &&
                    !pick.isReady(in:trialReader.reviewSentences),"unverified trial promoted")
        if let path = ProcessInfo.processInfo.environment["QA_COURSE"], !path.isEmpty {
            let archive = try JSONDecoder().decode(CourseReadingArchive.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
            let doc = CourseReadingDocument(archive.transcript)
            let rows = doc.reviewSentences
            guard let first = rows.firstIndex(where:{ abs($0.start-1026.06)<0.05 }),
                  let last = rows.firstIndex(where:{ abs($0.end-1052.10)<0.05 }) else {
                throw MCPToolError("missing regression range")
            }
            var sample = CourseRecommendation(paragraph:rows[first].paragraph,first:first,last:last,title:"真实选段",reason:"回归")
            var media = asset
            media.duration = (rows.last?.end ?? 0) + 1
            func check(_ pick:CourseRecommendation) -> CourseRecommendation {
                Director.simulate([pick],in:rows,source:media,script:archive.transcript,fps:30)[0]
            }
            try require(!check(sample).isReady(in:rows),"partial result leaked")
            sample.audienceReview = .init(theme:"其他",audience:"听众",motive:"动机",opening:"开场",risk:"风险",takeaway:"收获",
                                          line:0,riskLine:0,hook:8,empathy:8,insight:7,value:8,coherence:8,completeness:"缺少解释")
            try require(!check(sample).isReady(in:rows),"low score leaked")
            sample.audienceReview = .init(theme:"其他",audience:"听众",motive:"动机",opening:"开场",risk:"风险",takeaway:"收获",
                                          line:0,riskLine:0,hook:18,empathy:18,insight:18,value:18,coherence:18,completeness:"完整")
            let verified = check(sample)
            try require(verified.isReady(in:rows),"positive trial: " + (verified.reviewIssue(in:rows) ?? "unknown"))
            let marked = CourseReadingDocument(archive.transcript,topics:archive.topics,recommendations:[verified])
            let selected = marked.excerpt(for:verified,asset:media.id)
            try require(selected?.time == verified.time(in:rows) && selected?.reviewIssue == nil,"range changed")
            if let video = ProcessInfo.processInfo.environment["QA_VIDEO"], CommandLine.arguments.contains("--single") {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                defer { try? FileManager.default.removeItem(at:folder) }
                let url = folder.appendingPathComponent("test.mp4")
                try FileManager.default.createSymbolicLink(at:url,withDestinationURL:URL(fileURLWithPath:video))
                _ = NSApplication.shared
                let model = EditorModel(background:true)
                guard let live = await model.media.importFile(url), let sound = model.media.soundURL(live.id),
                      let excerpt = marked.excerpt(for:verified,asset:live.id) else { throw MCPToolError("media unavailable") }
                // Limit the test transcript to this one selection. No model calls or outside material.
                let words = archive.transcript.words.filter { $0.start >= excerpt.time.lowerBound && $0.end <= excerpt.time.upperBound }
                Transcripts.shared.cache(Transcript(words:words,language:"zh"),for:sound)
                var base = Project()
                base.fps = 30
                base.assets = [live]
                var draft = base
                let start = floor(excerpt.time.lowerBound * base.fps)/base.fps
                let length = ceil(excerpt.time.upperBound * base.fps)/base.fps - start
                excerpt.install([Clip(trackID:base.videoTracks[0].id,kind:.video,assetID:live.id,start:0,duration:length,sourceStart:start,linkID:link),
                                 Clip(trackID:base.audioTracks[0].id,kind:.audio,assetID:live.id,start:0,duration:length,sourceStart:start,linkID:link)],in:&draft)
                let outcome = try await ClassroomCut.finish(draft,base:base,request:"只保留原声",model:model,excerpt:excerpt,approvedPick:true) { _ in }
                let cut = outcome.project
                try require(cut.courseSelection?.reviewMode == .transcript && cut.courseSelection?.isEditoriallyComplete(in:cut) == true &&
                            cut.firstFrameCover?.title == excerpt.topic && cut.captions != nil &&
                            abs(cut.duration-length)<0.04 && base.clips.isEmpty,"one-click cut did not pass")
                print("PASS video one-click finish, linked sound, caption text, title cover, \(cut.duration)s, no source edits")
            }
            print("PASS lecture \(doc.headings.count) paragraphs, \(doc.words.count) words, 17:06–17:32, pending/39 hidden, synthetic 90 trial and reader selection")
        }
        var muted = asset
        muted.hasAudio = false
        let rejected = Director.simulate([pick],in:trialReader.reviewSentences,source:muted,script:precise,fps:p.fps)
        try require(rejected.first?.trialFailure != nil && rejected.first?.priority == false,"missing source passed preflight")
        var extended = p
        extended.assets[0].duration = 144
        for i in extended.clips.indices { extended.clips[i].duration = 144 }
        let longScript = Transcript(words:lines.enumerated().map { i,text in
            Transcript.Word(start:Double(i)*16,end:Double(i)*16+4,text:text)
        },language:"zh")
        let longExcerpt = CourseExcerpt(assetID:asset.id,time:0...144,text:lines.joined(),topic:"孩子为什么不说话",selectionAngle:"提问")
        let longLines = Director.lines(extended,script:longScript,source:asset.id)
        try require(Director.windows(longLines,excerpt:longExcerpt,fps:p.fps).contains {
            $0.first == a && $0.last == b && longLines[b].end-longLines[a].start > 90
        },"long lecture window truncated")
        print("PASS reader simulation, silent source withheld and >90 second window")
        let short = CourseExcerpt(assetID:asset.id,time:0...17.34,text:"短选题",selectionAngle:"提问")
        var fragmentOnly = p
        for i in fragmentOnly.clips.indices { fragmentOnly.clips[i].duration = 6.13 }
        try require(!short.isEditoriallyComplete(in:fragmentOnly),"a six second fragment was learned as a finished edit")
        let hand = CourseExcerpt(assetID:asset.id,time:0...6.13,text:"原段")
        fragmentOnly.courseSelection = hand
        let trial = Director.reviewDraft(fragmentOnly,excerpt:hand,reason:"手动",manual:true)
        try require(Director.reviewDraft(fragmentOnly,excerpt:hand,reason:"自动") == nil &&
                    trial?.clips == fragmentOnly.clips && trial?.courseSelection?.reviewPassed == false,
                    "short clip must require explicit manual action")
        do {
            try Director.checkWindow(short,duration:17.34)
            throw MCPToolError("short recommendation escaped preflight")
        } catch let e as MCPToolError { try require(e.message.contains("20 秒"),"unexpected preflight") }
        do {
            _ = try Director.candidate(.init(first:a,last:a+1,subject:"孩子"),input:p,blocks:blocks,excerpt:excerpt,script:script,attempt:1)
            throw MCPToolError("accepted a short hook without a lesson")
        } catch let e as MCPToolError { try require(e.message.contains("至少"),"unexpected short cut") }
        let vague = Director.Review(independentOpening:true,singleTopic:true,answered:true,reason:"",selfContained:true,useful:true,
                                    explanation:1,takeaway:2,viewerGain:"缺少原话证据")
        try require(!vague.accepts(blocks),"vague review")
        let viable = Director.windows(blocks,excerpt:excerpt,fps:p.fps)
        try require(viable.contains { $0.first == a && $0.last == b } &&
                    !viable.contains { $0.first == a && $0.last == a+1 },"invalid candidate options")
        var fragment = blocks
        fragment[a].words[0].text = "导致后面的事情。"
        try require(!Director.windows(fragment,excerpt:excerpt,fps:p.fps).contains { $0.first == a },
                    "clause with no preceding cause was an opening")
        let recovered = try await Director.select(p,excerpt:excerpt,script:script,status:{ _ in }) { _,_,schema in
            if (schema["required"] as? [String])?.contains("first") == true {
                return try JSONEncoder().encode(Director.RangeChoice(first:b-1,last:b,subject:"孩子"))
            }
            return try JSONEncoder().encode(Director.Review(independentOpening:true,singleTopic:true,answered:true,
                reason:"有完整建议",selfContained:true,useful:true,explanation:1,takeaway:b-a,
                viewerGain:"先听他说完再给建议",openingTerm:"孩子"))
        }
        try require(recovered.project.duration >= 20 && recovered.focus.subject == "孩子","failed to recover a complete answer")
        var attempts = 0
        let cut = try await Director.select(p,excerpt:excerpt,script:script,status:{ _ in }) { _,prompt,schema in
            if (schema["required"] as? [String])?.contains("first") == true {
                attempts += 1
                return try JSONEncoder().encode(Director.RangeChoice(first:attempts == 1 ? -1 : a,last:attempts == 2 ? b-1 : b,subject:"孩子"))
            }
            try require(!prompt.contains("下次再讲") && !prompt.contains("看看有没有"),"review received the old draft")
            return try JSONEncoder().encode(Director.Review(independentOpening:true,singleTopic:attempts == 3,answered:true,reason:"重新选",
                selfContained:true,useful:true,explanation:1,takeaway:b-a,viewerGain:"先听他说完再给建议"))
        }
        try require(cut.attempt == 3 && cut.project.clips.count == 2 &&
                    cut.project.clips.allSatisfy { abs($0.sourceStart - 4) < 0.001 && abs($0.duration - 28) < 0.001 },
                    "wrong retry, source boundary or audio")
        try require(cut.focus.matches("孩子为什么不说话") && !cut.focus.matches("客户为什么不说话"),"topic drift")
        try require(p.clips.allSatisfy { $0.duration == 36 },"edits leaked")
        print("PASS malformed range, independent rejection, retry, source and audio boundaries, subject and rollback")
    }
}
