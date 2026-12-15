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
            let result = try await ClassroomCut.finish(baseline,base:blank,request:"严格按选段剪成短片。\n不要封面，只保留原声",model:model,excerpt:excerpt) { _ in }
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
              let archive = CourseReadingArchive.read(file,assetID:asset.id),
              let pick = archive.currentRecommendations?.first(where:{ doc.reviewSentences[$0.first].start == source.time.lowerBound })
        else { throw ProjectFileIssue("Need a selected project and cached recommendations") }
        let fm = FileManager.default
        guard !fm.fileExists(atPath:dest.path) else { throw ProjectFileIssue("Use a new empty output path") }
        let copy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("room")
        var copyArchive = archive
        copyArchive.recommendations = [pick]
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
        let view = NSHostingView(rootView:reader.environment(\.colorScheme,.dark))
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:580,height:1300),styleMask:[.borderless],backing:.buffered,defer:false)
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
        try press("只看推荐")
        try await wait(550)
        if MagicAnchors.rect("显示已剪") != nil {try press("显示已剪");try await wait()}
        try snapshot("02-list")
        try press(pick.title)
        try await wait()
        try snapshot("03-selected")
        try press("补入上文")
        try await wait()
        try snapshot("04-expanded")
        try press("还原选段")
        try await wait()
        try ContinuityTests.check(MagicAnchors.rect("补入上文") != nil && MagicAnchors.rect("还原选段") == nil,"failed to restore")
        try snapshot("05-restored")
        try press("补入上文")
        try await wait()
        try press("引流")
        try await wait()
        try snapshot("06-intent")
        try press("涨粉")
        try await wait()
        try press("本机试剪三段原声")
        try await wait()
        try ContinuityTests.check(model.project.clips.isEmpty,"unconfirmed edit")
        guard let expanded = doc.includingPriorContext(source),
              let trial = CourseStoryPlan.propose(expanded,transcript:script,fps:p.fps) else { throw ProjectFileIssue("missing trial") }
        for (i,label) in ["试听问题","试听回答","试听结果"].enumerated() {
            try press(label)
            try await wait(450)
            try ContinuityTests.check(model.engine.auditionEnd == trial.parts[i].end,"wrong audition")
            print("AUDITION",label,model.engine.auditionEnd as Any)
            model.pause()
        }
        try ContinuityTests.check(model.project.clips.isEmpty,"audition changed timeline")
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
        try ContinuityTests.check(CourseContinuity.key(lines.map(\.text).joined()) == originalWords,"caption changed speech")
        let url = dest.appendingPathComponent("本机问答试剪")
        var saved = result
        saved.captions?.recognition = [asset.id:script]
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
