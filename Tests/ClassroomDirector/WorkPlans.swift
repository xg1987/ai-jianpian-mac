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
        var calls = 0, cold = 0, skipped = false
        func encode<T:Encodable>(_ value:T) throws -> Data { try JSONEncoder().encode(value) }
        func json(_ item:[String:Any]) throws -> Data { try JSONSerialization.data(withJSONObject:item) }
        let ask:Planner.Ask = { instruction,prompt,format,_ in
            calls += 1
            let fields = format["properties"] as! [String:Any]
            if fields["ideas"] != nil {
                try check(sentences.allSatisfy(prompt.contains),"missing original lecture rows")
                return try encode(Planner.Browse(ideas:[.init(value:"按天气判断如何采茶",paragraphs:[0])]))
            }
            if fields["parts"] != nil { return try encode(plan) }
            if fields["paragraphs"] != nil {
                try check(prompt.contains("缺少前提"),"review did not reach retrieval")
                return try json(["paragraphs":[0]])
            }
            if fields["joins"] != nil {
                try check(prompt.contains("不能只看日子"),"missing discarded text")
                return try json(["joins":[["id":0,"necessary":true,"sameSubject":true,"independent":true,
                        "conditionsIntact":!skipped,"orderSafe":true,"left":"叶面干了再采","right":"春茶应该怎么采","reason":"检查限定条件"]]])
            }
            let ids = prompt.components(separatedBy:"\n").filter { $0.hasPrefix("[") }
            let end = ids.count-1
            if fields["review"] != nil {
                cold += 1
                try check(!prompt.contains("策划方向") && !prompt.contains("价值获得型") && end >= 2,"not a blind review")
                let review = ClassroomDirector.Review(independentOpening:true,singleTopic:true,answered:true,reason:"补入前提",
                    selfContained:cold > 1,useful:true,explanation:end-1,takeaway:end,viewerGain:"雨天要等叶面干了再采",
                    openingTerm:"春茶",purpose:.lesson)
                let audience = CourseAudienceReview(theme:"采茶方法",audience:"采茶人",motive:"如何采茶",opening:"春茶怎么采",
                    risk:"叶子细节",takeaway:"雨天要等叶面干了再采",line:end,riskLine:1,hook:16,empathy:14,insight:16,value:17,
                    coherence:18,completeness:"完整")
                return try json(["review":JSONSerialization.jsonObject(with:encode(review)),
                                 "audience":JSONSerialization.jsonObject(with:encode(audience))])
            }
            try check(fields["ratings"] != nil,"unknown fixture")
            let second = ids.firstIndex { $0.contains("采摘") } ?? 0
            let firstEnd = ids.firstIndex(where: { $0.contains("采？") }) ?? 0
            let secondEnd = ids.firstIndex(where: { $0.contains("天气") }) ?? second
            let answer = ids.firstIndex(where: { $0.contains("雨天") }) ?? end
            let rating:[String:Any] = ["id":0,"natural":true,"faithful":true,"reward":true,"coherent":true,"answered":true,
                "opening":["first":0,"last":firstEnd],"development":["first":second,"last":secondEnd],"payoff":["first":answer,"last":end],
                "scores":Dictionary(uniqueKeysWithValues:zip(HeadlinePlan.Purpose.lesson.fields,[25,18,12,11,15,9])),
                "reason":"按天气说明采法"]
            return try json(["ratings":[rating],"mood":"沉静","effect":"留白","line":0])
        }
        let planner = Planner(rows:rows,labels:doc.paragraphs,media:media,script:script,fps:30,route:route,stamp:stamp,key:key,ask:ask)
        var state:Planner.Checkpoint?
        let picks = try await planner.run(topics:CourseTopics.shared,retained:[],resume:nil,save:{ state = $0 }) { status,picks in
            if cold <= 1 { try check(picks.isEmpty,"candidate leaked before review") }
            print(status.title,status.emptyReason ?? "")
        }
        guard picks.count == 1, cold == 2, let work = picks.first?.work, let state else { throw MCPToolError("full plan missing") }
        let used = calls
        let saved = try JSONDecoder().decode(Planner.Checkpoint.self,from:encode(state))
        let again = try await planner.run(topics:CourseTopics.shared,retained:[],resume:saved,save:{ _ in },progress:{ _,_ in })
        var base = Project()
        base.assets = [media]
        base.fps = 30
        guard let selection = doc.excerpt(for:again[0],asset:media.id) else { throw MCPToolError("lost planning metadata") }
        let project = try work.replay(base,excerpt:selection,script:script,route:route)
        let actual = ClassroomDirector.lines(project,script:script,source:media.id)
        try check(again == picks && work.matchesTimeline(project,lines:actual,script:script) && calls == used &&
                  selection.topic == proposal.title && base.clips.isEmpty,"replanned or changed original")
        print("PASS bounded repair, independent review, title decision, checkpoint and replay without model calls")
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
        skipped = true
        do { _ = try await planner.compare(parts); throw MCPToolError("dropped condition passed") }
        catch is ClassroomDirector.NeedsReview {}
        print("PASS disjoint assembly in planned order, overlap veto, omitted condition veto (simulated reviews)")
    }
}
