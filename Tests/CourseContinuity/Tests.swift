import AppKit
import Foundation

@MainActor
enum ContinuityTests {
    static func check(_ ok: Bool, _ msg: String) throws {
        if !ok { throw ProjectFileIssue(msg) }
    }

    static func spliceTests() throws {
        typealias C = CourseContinuity
        var project = Project()
        let asset = MediaAsset(path:"",name:"课堂",kind:.video,duration:60,width:1920,height:1080,fps:30,hasAudio:true)
        project.assets = [asset]
        func pair(_ t:Double, _ s:Double, _ length:Double) -> [Clip] {
            let link = UUID()
            return [Clip(trackID:project.videoTracks[0].id,kind:.video,assetID:asset.id,start:t,duration:length,sourceStart:s,linkID:link),
                    Clip(trackID:project.audioTracks[0].id,kind:.audio,assetID:asset.id,start:t,duration:length,sourceStart:s,linkID:link)]
        }
        let script = Transcript(words:[
            .init(start:0,end:3,text:"这次的选择"),
            .init(start:3,end:5,text:"先看两个条件"),
            .init(start:20,end:22,text:"所以说我们以它为例"),
            .init(start:22,end:24,text:"原因是。")
        ],language:"zh_CN")
        project.clips = pair(0,0,3) + pair(3,20,4)
        let issues = C.inspect(project,lines:[],transcript:{ _ in script })
        for code in [C.Issue.transition,.reference,.contrast] {
            try check(issues.contains { $0.issue == code }, "missed splice \(code)")
        }
        project.clips = pair(0,0,3) + pair(3,3,2)
        try check(C.inspect(project,lines:[],transcript:{ _ in script }).isEmpty,"continuous split")
        let response = Transcript(words:[.init(start:1,end:14,text:"可以自己做"),
            .init(start:15,end:17,text:"但是留不住"),.init(start:17,end:17.2,text:"。")],language:"zh_CN")
        project.clips = pair(0,0,15)
        let base = project
        let excerpt = CourseExcerpt(assetID:asset.id,time:0...17.2,text:response.text,topic:"为何留不住")
        for request in ["严格按选段剪成短片。\n保留原句","只加字幕","不动视频","固定时长15秒"] {
            try check(C.refine(&project,excerpt:excerpt,script:response,request:request).isEmpty && project == base,"locked edit")
        }
        let narrow = CourseExcerpt(assetID:asset.id,time:0...15,text:"可以自己做",topic:excerpt.topic)
        try check(C.refine(&project,excerpt:narrow,script:response,request:"").isEmpty && project == base,"range violation")
        try check(C.refine(&project,excerpt:excerpt,script:response,request:"").count == 1 && project.duration == 17,"selected answer")
        try check(C.refine(&project,excerpt:excerpt,script:response,request:"").isEmpty,"idempotence")
        print("PASS splice, subject, fragment, continuous control, title support, duration, opt-out, selected answer and idempotence")
    }

    static func run(_ args: [String]) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        typealias C = CourseContinuity
        try check(C.dependsOnSubject("我们以它为太极点"),"reference")
        try check(!C.dependsOnSubject("这个孩子想学什么"),"named subject")
        try check(C.unresolved("我希望被理解，但是却要求对方听我的话。",following:"是吧，所以应该问他"),"reverse example")
        try check(!C.unresolved("虽然起步晚，但是我们坚持做完了。",following:"接下来讲另一个话题"),"resolved contrast")
        try check(C.unresolved("原因是。",following:"第一点"),"punctuated fragment")
        let samples = [CourseReviewSentence(paragraph:0,start:0,end:8,text:"因为产品功能不同，所以价格有差异。")]
        try check(C.prior("是不是产品功能不同？",before:9,in:samples) == 0,"prior explanation")
        try check(C.prior("是不是产品功能不同？",before:120,in:samples) == nil,"stale evidence")
        try check(C.prior("是不是市场定位不同？",before:9,in:samples) == nil,"unrelated evidence")
        print("PASS reference, contrast, punctuation, causal context, unrelated and stale context")
        try check(HeadlinePlan.unsupportedRelation("为何某种特长难走高考",evidence:"走专业特长不一定高考"), "unsupported premise")
        try check(!HeadlinePlan.unsupportedRelation("为何跨区难以申请",evidence:"跨区难以申请"), "supported premise")
        try spliceTests()
        if args[0] == "unit" { return }
        let file = URL(fileURLWithPath:args[0])
        let p = try PortableProject.read(file)
        guard let asset = p.assets.first(where:{$0.kind == .video}) else { throw ProjectFileIssue("No classroom video") }
        let archive = CourseReadingArchive.read(file,assetID:asset.id)
        let supplied = args.count > 1 && args[1].hasSuffix(".json") ? try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:URL(fileURLWithPath:args[1]))) : nil
        guard let transcript = p.captions?.recognition?[asset.id] ?? archive?.transcript ?? supplied else {
            throw ProjectFileIssue("Missing reference transcript")
        }
        func script(_ id:UUID) -> Transcript? { id == asset.id ? transcript : nil }
        let lines = CaptionLayout.allRows(p) { script($0.id) }
        let issues = C.inspect(p,lines:lines,transcript:script)
        let review = CutReview()
        review.inspect(p,lines,transcript:script)
        try check(issues.allSatisfy { issue in review.notes.contains { $0.message == issue.message } },"review binding")
        print("Project",p.firstFrameCover?.title.replacingOccurrences(of:"\n",with:" / ") ?? file.lastPathComponent,p.duration,"captions",lines.count)
        for item in issues { print(item.issue.rawValue,String(format:"%.2f",item.time),item.message) }
        for item in review.audience?.checks ?? [] { print("audience",item.line.time,item.reason) }
        if args.contains("lines") { for line in lines { print(String(format:"%.2f–%.2f",line.start,line.end),line.text) } }
        if args.contains("jump") { try check(issues.contains { $0.issue == .transition },"jump not flagged") }
        guard let excerpt = p.courseSelection else { print("Review only, no source selection"); return }
        let doc = CourseReadingDocument(transcript)
        let extended = doc.includingPriorContext(excerpt)
        if let extended { print("Optional prior",extended.timeLabel) }
        // Replay the recorded source EDL as an incoming draft, without a cover or mix.
        var draft = p
        draft.clips = draft.clips.filter { $0.assetID == asset.id }
        draft.firstFrameCover = nil
        draft.captions = nil
        let baseline = draft
        let changes = C.refine(&draft,excerpt:excerpt,script:transcript,request:"剪成短片")
        print("Replay",baseline.duration,"->",draft.duration,changes)
        try check(changes.isEmpty ? draft == baseline : excerpt.containsSpeech(in:draft),"range or audio")
        var fixed = baseline
        _ = C.refine(&fixed,excerpt:excerpt,script:transcript,request:"严格按时间码，不要改切点")
        try check(fixed == baseline,"fixed request")
        var edited = p
        _ = C.refine(&edited,excerpt:excerpt,script:transcript,request:"剪成短片")
        if p.firstFrameCover != nil || p.clips.count != baseline.clips.count { try check(edited == p,"existing cover or mix") }
        if args.contains("case") {
            try check(extended != nil && extended!.time.lowerBound < excerpt.time.lowerBound && extended!.time.upperBound == excerpt.time.upperBound,"opt-in context")
            try check(extended!.text.contains("弹吉他") && !excerpt.text.contains("弹吉他"),"real example")
            for kind in [C.Issue.reference,.operation,.context,.contrast,.payoff] {
                try check(issues.contains { $0.issue == kind },"missing \(kind)")
            }
            var full = baseline
            full.clips = Array(full.clips.sorted { $0.start < $1.start }.prefix(2))
            for i in full.clips.indices {
                full.clips[i].sourceStart = floor(excerpt.time.lowerBound*full.fps)/full.fps
                full.clips[i].duration = ceil(excerpt.time.upperBound*full.fps)/full.fps - full.clips[i].sourceStart
            }
            try check(C.refine(&full,excerpt:excerpt,script:transcript,request:"").count == 1 && excerpt.containsSpeech(in:full),"single-span local selection")
            print("Local single span",full.duration)
            try check(changes.count == 2 && draft.duration < 100,"teaser and ending")
            let final = draft.clips.filter { $0.kind == .video }.max { $0.end < $1.end }!
            let stop = final.sourceStart + final.duration
            let ending = C.courseWords(transcript,from:stop-5,to:stop).map(\.text).joined()
            try check(C.key(ending).hasSuffix("懂比爱更重要"),"wrong ending " + ending)
            print("PASS exact in-range ending",stop,ending)
            if let cover = p.firstFrameCover, let plan = cover.headlinePlan {
                try check(!plan.picks.filter({ $0.title == cover.title }).isEmpty && !plan.picks.contains { $0.title == cover.title && HeadlinePlan.valid($0,source:plan.source) },"unsupported negative relation")
            }
        }
        if args.contains("reply") {
            try check(changes.count == 1 && draft.duration > baseline.duration,"promised answer")
            let final = draft.clips.filter { $0.kind == .video }.max { $0.end < $1.end }!
            let end = final.sourceStart + final.duration
            let answer = C.courseWords(transcript,from:end-4,to:end).map(\.text).joined()
            try check(C.key(answer).hasSuffix("但留不住"), "answer clipped")
            print("PASS selected answer", end, answer)
        }
        if args.contains("stable") { try check(changes.isEmpty,"unexpected change") }
        if args.contains("finish") {
            await BaseVideo.load()
            let model = EditorModel(slot:"continuity-"+UUID().uuidString,background:true)
            _ = await model.media.restore(p.assets)
            var blank = baseline
            blank.clips = []
            blank.courseSelection = nil
            let result = try await ClassroomCut.finish(baseline,base:blank,request:"严格按选段剪成短片。\n不要封面，只保留原声",model:model,excerpt:excerpt) { _ in }
            print("ClassroomCut.finish",result.summary)
            for video in result.project.clips.filter({ $0.kind == .video }).sorted(by:{ $0.start < $1.start }) {
                print("EDL",video.start,video.sourceStart,video.duration)
            }
            if args.contains("case") { try check(result.summary.contains("上文"),"missing context warning") }
            try check(abs(result.project.duration-draft.duration)<0.04 && excerpt.containsSpeech(in:result.project),"finish on draft")
            try check(!CaptionLayout.allRows(result.project) { script($0.id) }.isEmpty,"missing captions")
        }
    }
}
