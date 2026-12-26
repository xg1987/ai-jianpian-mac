import SwiftUI
import AppKit
import Foundation

@MainActor
enum ContinuityTests {
    static func check(_ ok: Bool, _ msg: String) throws {
        if !ok { throw ProjectFileIssue(msg) }
    }

    static func verifyStory(_ script:Transcript, original:CourseExcerpt, expanded:CourseExcerpt, fps:Double) throws {
        func plan(_ s:Transcript) -> CourseStoryPlan? {
            CourseStoryPlan.propose(expanded,transcript:s,fps:fps)
        }
        try check(CourseStoryPlan.propose(original,transcript:script,fps:fps) == nil,"unexpected out-of-scope reply")
        guard let good = plan(script) else { throw ProjectFileIssue("missing question and response") }
        try check(good.parts.count == 3 && good.reply == "弹吉他" && good.title == "高考还是专业特长？\n懂比爱更重要","wrong evidence")
        try check(good.parts.first!.text.contains("因为") && good.parts.last!.text.contains("高考") &&
                  good.parts.last!.text.hasSuffix("懂比爱更重要"),"cause, callback or ending lost")
        try check(good.bridge?.text.contains("尊重孩子") == true,"missing lead context")
        print("LEAD candidate",good.bridge!.start,good.bridge!.end,good.bridge!.text)
        try check(good.omittedText(before:2).contains("尊重孩子") && !good.omittedText(before:2).contains("点头了"),"skip transcript boundaries")
        let edit = CourseStoryPlan.Repair(prefix:"嗯",delay:0.9)
        guard let fixed = good.repaired(edit,in:script) else { throw ProjectFileIssue("rejected verified timing") }
        try check(fixed.words.count == script.words.count+1 &&
                  fixed.words.contains { $0.text == "嗯。" && abs($0.start-4932.78)<0.01 } &&
                  fixed.words.contains { $0.text == "弹" && abs($0.start-4933.50)<0.01 } &&
                  fixed.words.filter { $0.start >= 4934.04 } == script.words.filter { $0.start >= 4934.04 },"correction changed adjacent words")
        try check(good.repaired(.init(),in:script) == nil && good.valid(.init()),"unexpected auto correction")
        for bad in [CourseStoryPlan.Repair(prefix:"嗯",delay:0), .init(prefix:"X",delay:0.8),
                    .init(prefix:"不清楚",delay:0.8),.init(prefix:"嗯",delay:1.5),.init(prefix:"嗯",delay:-0.8),
                    .init(prefix:"是",delay:.nan),.init(prefix:"？",delay:0.85),.init(prefix:"",delay:.infinity)] {
            try check(good.repaired(bad,in:script) == nil,"unsafe correction accepted")
        }
        var changed = script
        let index = changed.words.firstIndex { $0.start > good.parts[1].end+1 }!
        changed.words[index].text += "啊"
        try check(plan(changed) != good,"changed gap reuses confirmation")
        changed = script
        changed.words.removeAll { $0 == good.answerWord }
        try check(good.repaired(edit,in:changed) == nil,"stale answer modified")
        print("PASS opt-in subtitle, eight invalid corrections, stale answer and changed gap")
        for marker in ["反例","刚才说错","孩子不想学","换一位同学","另一个孩子","拒绝了","没有点头","她不同意","改口","别的孩子"] {
            var copy = script
            let time = marker == "改口" ? good.parts[2].end+1 : good.parts[1].end+1
            let i = copy.words.firstIndex { $0.start >= time }!
            copy.words[i].text += marker
            try check(plan(copy) == nil,"unsafe proposal after "+marker)
        }
        for change in ["愿","吉","因","孩","音","懂"] {
            var copy = script
            for i in copy.words.indices where copy.words[i].text == change {
                copy.words[i].text = "某"
            }
            try check(plan(copy) == nil,"unsafe missing evidence "+change)
        }
        var removed = script
        removed.words.removeAll { $0.text == "懂" }
        try check(plan(removed) == nil,"incomplete conclusion")
        var delayed = script
        for i in delayed.words.indices where delayed.words[i].start >= good.parts[0].start + 2 {
            delayed.words[i].start += 4
            delayed.words[i].end += 4
        }
        try check(plan(delayed) == nil,"options after ten seconds")
        var mismatched = script
        for i in mismatched.words.indices where mismatched.words[i].text == "音" { mismatched.words[i].text = "画" }
        try check(plan(mismatched) == nil,"different interest")
        var second = script
        let substitutions = ["高":"中","吉":"钢","他":"琴","弹":"弹"]
        for i in second.words.indices {
            let word = second.words[i]
            if word.text == "高" || good.parts[1].start...good.parts[1].end ~= word.start {
                second.words[i].text = substitutions[word.text] ?? word.text
            }
        }
        try check(plan(second)?.reply == "弹钢琴" && plan(second)?.title.hasPrefix("中考") == true,"second synthetic example")
        print("PASS opt-in plan, 10 changed-context rejections, 6 missing-evidence rejections, deleted subject, delayed choice, topic drift and synthetic second question")
    }

    // Artificial fixtures only. Keep these lines out of real recommendations and exports.
    static func dialogueTests() throws {
        let question = "这位学生应该选中考还是选专业特长？因为学生有音乐基础。你最喜欢做什么？"
        let result = "后来学生准备中考时选择了音乐，所以要尊重学生，理解比安排更重要。"
        func candidate(_ prompt:String, _ answer:String, _ middle:String, _ end:String, gap:Double = 2, following:String = "") -> CourseStoryPlan? {
            var words = [Transcript.Word]()
            var t = 0.1
            for (line,delay) in [("前一段。",0.0),(prompt,1.0),(answer,gap),(middle,1.0),(end,0.4)] {
                t += delay
                for c in line {
                    words.append(.init(start:t,end:t+0.25,text:String(c)))
                    t += 0.25
                }
            }
            if !following.isEmpty {
                words.append(.init(start:t+0.2,end:t+1.2,text:following))
            }
            let script = Transcript(words:words,language:"zh_CN")
            let selected = CourseExcerpt(assetID:UUID(),time:0...(t+0.1),text:script.text,topic:nil)
            return CourseStoryPlan.propose(selected,transcript:script,fps:30)
        }
        let answer = "我最喜欢弹钢琴。"
        let middle = "老师在听。"
        guard let direct = candidate(question,answer,middle,result) else { throw ProjectFileIssue("missing direct answer") }
        try check(direct.reply == "弹钢琴" && direct.parts[1].text == "我最喜欢弹钢琴" &&
                  direct.title == "中考还是专业特长？\n理解比安排更重要" && direct.bridge == nil,"direct answer evidence")
        for next in ["但是她又改口了","啊，是吧？可是","其实我说错了","刚才说反了","这只是反例"] {
            try check(candidate(question,answer,middle,result,following:next) == nil,"out-of-range reversal "+next)
        }
        try check(candidate(question,answer,middle,result,following:"休息一下。")?.parts == direct.parts,"unrelated follow-up")
        print("PASS five post-selection reversals and a neutral continuation")
        let echo = "你喜欢什么？弹钢琴。弹钢琴啊，音乐嘛。"
        try check(candidate(question,echo,middle,result)?.reply == "弹钢琴","choice plus echo")
        try check(candidate(question,answer,middle,result,gap:15) == nil,"stale response")
        for line in ["另一个学生回答。","换人。","轮到第三组。","家长代答。","学生不同意。","我想学画画。","听不清。","这我不确定。","学生没有选择。","她改口了。"] {
            try check(candidate(question,answer,line,result) == nil,"speaker or uncertainty: "+line)
        }
        for line in ["我最喜欢弹钢琴。你呢？","我最喜欢弹钢琴。可是其实不是。","我喜欢画画。","我想学不确定。","我最喜欢弹钢琴","我喜欢弹钢琴吗？"] {
            try check(candidate(question,line,middle,result) == nil,"unsafe reply: "+line)
        }
        for tail in ["但是后来他拒绝了。","可是结果变了。","其实不是。","才怪。"] {
            try check(candidate(question,answer,middle,result+tail) == nil,"reversal after conclusion: "+tail)
        }
        for line in [result.replacingOccurrences(of:"中考",with:"考试"),result.replacingOccurrences(of:"音乐",with:"体育"),
                     result.replacingOccurrences(of:"学生",with:"孩子"),String(result.dropLast()),result+result] {
            try check(candidate(question,answer,middle,line) == nil,"bad ending: "+line)
        }
        try check(candidate(question+question,answer,middle,result) == nil,"multiple questions")
        try check(candidate(question.replacingOccurrences(of:"因为",with:"接着"),answer,middle,result) == nil,"no cause")
        try check(candidate(question.replacingOccurrences(of:"你最喜欢做什么",with:"你想学什么"),answer,middle,result) != nil,"short question")
        for phrase in ["换个孩子","下一个学生","大家一起回答","第二个同学","替他回答","异口同声"] {
            try check(candidate(question,answer,phrase+"。",result) == nil,"alternate speaker "+phrase)
        }
        print("PASS brief question and six additional group or speaker conflicts")
        print("PASS direct and echoed choice questions; 28 unsafe variants rejected including changes of speaker, alternative answer, uncertainty, cut endings and contradiction")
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
        let soft = Transcript(words:[.init(start:0,end:1,text:"有没有"),.init(start:1,end:2.4,text:"弹")],language:"zh_CN")
        let plain = Transcript(words:[.init(start:0,end:1,text:"我们学"),.init(start:1,end:2.4,text:"弹")],language:"zh_CN")
        let crowd = Transcript(words:[.init(start:0,end:1,text:"大家有没有完成"),.init(start:1,end:2,text:"真"),.init(start:2,end:2.5,text:"有吗")],language:"zh_CN")
        let unedited = project
        for (example,expected) in [(soft,true),(plain,false),(crowd,true)] {
            let found = C.inspect(project,lines:[],transcript:{ _ in example }).contains { $0.issue == .response }
            try check(found == expected && project == unedited,"response review changed edit or false positive")
        }
        print("PASS long first word, crowd response and normal speech control")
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
        try dialogueTests()
        if args[0] == "unit" { return }
        let file = URL(fileURLWithPath:args[0])
        let p = try PortableProject.read(file)
        guard let asset = p.assets.first(where:{$0.kind == .video}) else { throw ProjectFileIssue("No classroom video") }
        let archive = CourseReadingArchive.read(file,assetID:asset.id)
        let supplied = args.count > 1 && args[1].hasSuffix(".json") ? try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:URL(fileURLWithPath:args[1]))) : nil
        guard let transcript = p.captions?.recognition?[asset.id] ?? archive?.transcript ?? supplied else {
            throw ProjectFileIssue("Missing reference transcript")
        }
        if args.contains("ui") {
            try await ContinuityWindow.run(p,file,transcript,URL(fileURLWithPath:args.last!))
            return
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
        if args.contains("response-risk") {
            try check(issues.contains { $0.issue == .response },"missed quiet or collective response")
        }
        if args.contains("corrected") {
            try check(!issues.contains { $0.issue == .response } && lines.contains { $0.text == "嗯。" },"repair missing after reopen")
        }
        if args.contains("jump") { try check(issues.contains { $0.issue == .transition },"jump not flagged") }
        guard let excerpt = p.courseSelection else { print("Review only, no source selection"); return }
        let doc = CourseReadingDocument(transcript)
        let extended = doc.includingPriorContext(excerpt)
        if args.contains("stable") || args.contains("reply") {
            try check(CourseStoryPlan.propose(extended ?? excerpt,transcript:transcript,fps:p.fps) == nil,"unrelated dialogue matched")
            print("PASS no unrelated trial")
        }
        if let extended { print("Optional prior",extended.timeLabel) }
        // Replay the recorded source EDL as an incoming draft, without a cover or mix.
        var draft = p
        draft.clips = draft.clips.filter { $0.assetID == asset.id }
        draft.firstFrameCover = nil
        draft.captions = nil
        let baseline = draft
        let changes = C.refine(&draft,excerpt:excerpt,script:transcript,request:"剪成短片")
        print("Proposal",baseline.duration,"->",draft.duration,changes)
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
            try verifyStory(transcript,original:excerpt,expanded:extended!,fps:p.fps)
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
            let result = try await ClassroomCut.finish(baseline,base:blank,request:"严格按选段剪成短片。\n不要封面，只保留原声",model:model,excerpt:excerpt,headlineRoute:.local) { _ in }
            print("ClassroomCut.finish",result.summary)
            for video in result.project.clips.filter({ $0.kind == .video }).sorted(by:{ $0.start < $1.start }) {
                print("EDL",video.start,video.sourceStart,video.duration)
            }
            if args.contains("case") { try check(result.summary.contains("上文"),"missing context warning") }
            try check(abs(result.project.duration-baseline.duration)<0.04 && excerpt.containsSpeech(in:result.project),"finish silently changed draft")
            if !changes.isEmpty { try check(result.summary.contains("首尾已保留"),"missing boundary reminder") }
            for before in baseline.clips {
                let after = result.project.clip(before.id)
                try check(after?.duration == before.duration && after?.sourceStart == before.sourceStart && after?.start == before.start,"unapproved cut")
            }
            print("PASS default keeps all recorded boundaries")
            try check(!CaptionLayout.allRows(result.project) { script($0.id) }.isEmpty,"missing captions")
        }
    }
}

@MainActor enum ContinuityWindow {
    static func run(_ p:Project, _ file:URL, _ script:Transcript, _ dest:URL) async throws {
        let doc = CourseReadingDocument(script)
        guard let source = p.courseSelection, let asset = p.asset(source.assetID),
              let archive = CourseReadingArchive.read(file,assetID:asset.id)
        else { throw ProjectFileIssue("Need a selected project and transcript") }
        let fm = FileManager.default
        guard !fm.fileExists(atPath:dest.path) else { throw ProjectFileIssue("Use a new empty output path") }
        let copy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("room")
        var copyArchive = archive
        copyArchive.recommendations = []
        try JSONEncoder().encode(copyArchive).write(to:CourseReadingArchive.companion(to:copy))
        defer { try? fm.removeItem(at:copy); try? fm.removeItem(at:CourseReadingArchive.companion(to:copy)) }
        var blank = Project()
        blank.assets = [asset]
        blank.courseSourceID = asset.id
        blank.fps = p.fps
        try JSONEncoder().encode(SavedDocument(project:blank)).write(to:copy)
        try fm.createDirectory(at:dest,withIntermediateDirectories:true)
        await BaseVideo.load()
        let model = EditorModel(slot:"trial-"+UUID().uuidString,background:true)
        model.load(blank,url:copy)
        for _ in 0..<100 where model.media.soundURL(asset.id) == nil { try await Task.sleep(for:.milliseconds(100)) }
        try ContinuityTests.check(model.media.transcript(asset.id) == script,"transcript cache mismatch")
        let reader = CourseTranscriptReader(model:model,close:{})
        let view = NSHostingView(rootView:AnyView(reader.environment(\.colorScheme,.dark)))
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:580,height:1650),styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x:-12000,y:-12000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func snapshot(_ name:String) throws {
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                view.cacheDisplay(in:view.bounds,to:rep)
                try rep.representation(using:.png,properties:[:])?.write(to:dest.appendingPathComponent(name+".png"))
            }
        }
        func press(_ label:String) throws {
            let goal = ["涨粉","引流"].contains(label)
            guard let r = MagicAnchors.rect(goal ? "方向" : label), !r.isEmpty else {
                throw ProjectFileIssue("missing button " + label)
            }
            let x = goal ? (label == "涨粉" ? 0.51 : 0.84) : (label == "已核对原声" ? 0.04 : 0.5)
            let point = NSPoint(x:r.minX + x*r.width,y:r.midY)
            print("PRESS",label,point)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!
                window.sendEvent(event)
            }
        }
        func wait(_ ms:Int=280) async throws { try await Task.sleep(for:.milliseconds(ms)) }
        try await wait(850)
        try snapshot("01-reader")
        try press("推荐选题")
        try await wait(550)
        try snapshot("02-list")
        try ContinuityTests.check(MagicAnchors.rect("复核问答") == nil &&
                                  MagicAnchors.rect("补入上文") == nil,"manual review leaked")
        try press("已剪辑")
        try await wait()
        try press("全文")
        try await wait()
        try ContinuityTests.check(model.project.clips.isEmpty,"tabs edited project")
        // Keep the legacy dialogue repair view under test independently of the reader.
        func showStory(_ selection:CourseExcerpt) {
            let plan = CourseStoryPlan.propose(selection,transcript:script,fps:p.fps)
            let story = CourseStoryPreview(model:model,asset:asset,original:source,expanded:selection,story:plan) {}
            view.rootView = AnyView(story.id(selection.time).environment(\.colorScheme,.dark))
        }
        showStory(source)
        try await wait()
        try ContinuityTests.check(MagicAnchors.rect("本机试剪三段原声") == nil,"out-of-range reply offered")
        guard let context = doc.includingPriorContext(source) else { throw ProjectFileIssue("missing context") }
        showStory(context)
        try await wait()
        try snapshot("04-expanded")
        try press("引流")
        try await wait()
        try snapshot("06-intent")
        try ContinuityTests.check(MagicAnchors.rect("本机试剪三段原声") == nil,"lead plan reused growth cut")
        try press("家长段")
        try await wait()
        try ContinuityTests.check(model.engine.auditionEnd != nil,"lead evidence unreachable")
        try press("涨粉")
        try await wait()
        try press("本机试剪三段原声")
        try await wait()
        try ContinuityTests.check(model.project.clips.isEmpty,"unconfirmed edit")
        guard let expanded = doc.includingPriorContext(source),
              let trial = CourseStoryPlan.propose(expanded,transcript:script,fps:p.fps) else { throw ProjectFileIssue("missing trial") }
        try press("轻声")
        try await wait(400)
        model.pause()
        try ContinuityTests.check(model.completedAudition == nil,"paused review counted")
        try press("已核对原声")
        try await wait()
        try press("本机试剪三段原声")
        try await wait()
        try ContinuityTests.check(!MagicState.shared.busy && model.project.clips.isEmpty,"paused review allowed")
        func playThrough(_ label:String, until end:Double) async throws {
            let before = model.completedAudition
            try press(label)
            try await wait(450)
            try ContinuityTests.check(model.engine.auditionEnd == end,"wrong audition "+label)
            for _ in 0..<1550 where model.completedAudition == before && model.isPlaying { try await wait(100) }
            print("AUDITION",label,end,"stopped",model.engine.currentTime)
            fflush(stdout)
            try ContinuityTests.check(model.completedAudition != before && abs(model.engine.currentTime-end)<0.25,"incomplete playback "+label)
            try await wait(200)
        }
        try playInput()
        func playInput() throws {
            try press("补字")
            guard let field = window.firstResponder as? NSTextView else { throw ProjectFileIssue("no caption input focus") }
            field.selectAll(nil)
            field.insertText("嗯",replacementRange:field.selectedRange())
            field.didChangeText()
        }
        try await wait()
        for _ in 0..<9 { try press("延后"); try await wait(130) }
        try snapshot("06-repair")
        try await playThrough("轻声",until:trial.closeUp.upperBound)
        for (i,label) in ["试听问题","试听回答","试听结果"].enumerated() {
            try await playThrough(label,until:trial.parts[i].end)
        }
        try await playThrough("跳剪1",until:trial.parts[1].start)
        try press("已核对原声")
        try await wait()
        try press("本机试剪三段原声")
        try await wait()
        try ContinuityTests.check(!MagicState.shared.busy && model.project.clips.isEmpty,"long gap bypass")
        try snapshot("06-before-gap")
        try await playThrough("跳剪2",until:trial.parts[2].start)
        try ContinuityTests.check(model.project.clips.isEmpty,"audition changed timeline")
        try press("已核对原声")
        try await wait()
        try press("延后")
        try await wait()
        try press("本机试剪三段原声")
        try await wait()
        try ContinuityTests.check(!MagicState.shared.busy && model.project.clips.isEmpty,"edit used stale approval")
        try press("重置")
        try await wait()
        try playInput()
        try await wait()
        for _ in 0..<9 { try press("延后"); try await wait(130) }
        try press("已核对原声")
        try await wait()
        try snapshot("07-confirm")
        try press("本机试剪三段原声")
        try await wait()
        for _ in 0..<600 where MagicState.shared.busy { try await wait(200) }
        model.cutReview.invalidate()
        let result = model.project
        print("NOTE",model.magicNote?.text ?? "none")
        try ContinuityTests.check(result.clips.filter{$0.kind == .video}.count == 3 && result.courseSelection == doc.includingPriorContext(source),"trial not applied")
        let lines = CaptionLayout.allRows(result) { _ in script }
        for line in lines {print("SUB",line.start,line.end,line.text)}
        for v in result.clips.filter({$0.kind == .video}).sorted(by:{$0.start<$1.start}) {
            print("EDL",v.start,v.sourceStart,v.duration)
        }
        try ContinuityTests.check(result.courseSelection!.containsSpeech(in:result),"trial audio")
        try ContinuityTests.check(result.firstFrameCover?.title == "高考还是专业特长？\n懂比爱更重要","wrong title")
        try ContinuityTests.check(lines.last?.text == "懂比爱更重要" && !lines.contains(where:{$0.text.contains("懂懂")}),"missing sentence break")
        let originalWords = CourseContinuity.key(trial.parts.map(\.text).joined()).replacingOccurrences(of:"剑走偏峰",with:"剑走偏锋")
        try ContinuityTests.check(CourseContinuity.key(lines.map(\.text).joined()) == originalWords.replacingOccurrences(of:"有没有弹吉他",with:"有没有嗯弹吉他"),"caption changed speech")
        let url = dest.appendingPathComponent("本机问答试剪")
        let saved = result
        try ContinuityTests.check(lines.contains { $0.text == "嗯。" && abs($0.start-19.6133)<0.04 } &&
            lines.contains { $0.text == "弹吉他。" && abs($0.start-20.3333)<0.04 },"caption timing")
        try ContinuityTests.check(model.media.transcript(asset.id) == script && saved.captions?.recognition?[asset.id] == trial.repaired(.init(prefix:"嗯",delay:0.9),in:script),"unexpected transcript mutation")
        print("PASS caption timing, source isolation, full playback, gap and stale confirmation")
        try JSONEncoder().encode(SavedDocument(project:saved)).write(to:url.appendingPathExtension("room"))
        let exporter = Exporter()
        var settings = ExportSettings()
        settings.height = 1280
        exporter.start(project:result,media:model.media,settings:settings,url:url.appendingPathExtension("mp4"))
        while exporter.state == .running {try await wait(150)}
        guard case .done = exporter.state else { throw ProjectFileIssue("export failed") }
        model.undo()
        try ContinuityTests.check(model.project.clips.isEmpty,"undo")
        print("PASS UI restore, approval, local cut, bounds, export, undo")
    }
}
