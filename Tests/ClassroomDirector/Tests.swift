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

    static func test() async throws {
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
        let short = CourseExcerpt(assetID:asset.id,time:0...17.34,text:"短选题",selectionAngle:"提问")
        var fragmentOnly = p
        for i in fragmentOnly.clips.indices { fragmentOnly.clips[i].duration = 6.13 }
        try require(!short.isEditoriallyComplete(in:fragmentOnly),"a six second fragment was learned as a finished edit")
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
