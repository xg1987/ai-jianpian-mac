import Foundation

/// Exercises the real coordinator and checkpoint codec. Only the model replies are simulated.
@MainActor
enum QueueRecoveryTests {
    typealias Planner = CourseWorkPlanner
    private enum Fault { case timeout, cancelled, unauthorized, outage, none }

    static func run() async throws {
        let text = "春茶应该怎么采？山坡的茶树先发芽。茶园分成几个区。每片叶子长得不同。" +
                   "先看叶子，不能只看日子。采摘还要看天气。晴天先采一芽一叶。雨天先等叶面干了再采。"
        let script = Transcript(words:text.enumerated().map { i,ch in
            let start = Double(i)*0.4
            return .init(start:start,end:start+0.4,text:String(ch))
        },language:"zh_CN")
        let doc = CourseReadingDocument(script)
        let media = MediaAsset(path:"offline-queue.mov",name:"sample",kind:.video,duration:300,width:1920,height:1080,fps:30,hasAudio:true)
        let route = HeadlineRoute.command(.init(kind:.chatgpt,executable:nil,model:"offline",effort:"medium"))
        let ideas = (0..<9).map { Planner.Idea(value:"模拟方向\($0)",paragraphs:[0],anchors:[0,5,7]) }
        let proposal = Planner.Proposal(parts:[.init(first:0,last:7)],body:5,closing:7,
            proposals:[.init(top:"春茶应该怎么采？",bottom:"采摘还要看天气",angle:"价值获得型")])
        let rejected = Planner.Proposal(parts:[],body:0,closing:0,proposals:[],rationale:"缺少证据")
        let legacy = Planner.Checkpoint(ideas:ideas,completed:1,ready:[],failures:["无结尾"],attempts:[
            .init(index:0,round:1,proposal:rejected,events:[],failure:"无结尾"),
            .init(index:1,round:1,proposal:nil,events:[],failure:"缺少前提")],supplemented:true,
            interrupted:.init(index:1,round:2,proposal:proposal,events:[],failure:nil))
        var fault = Fault.timeout
        var plans = [Int](), reviews = 0, calls = 0, active = 0, peak = 0
        var statuses = [CourseQueueStatus]()
        var saved = Data()
        let planner = Planner(rows:doc.reviewSentences,labels:doc.paragraphs,media:media,script:script,fps:30,
                              route:route,stamp:CourseTopics.sourceStamp(media.url),key:try CourseWorkPlan.key(script)) { _,prompt,shape,_ in
            calls += 1
            active += 1
            peak = max(peak,active)
            defer { active -= 1 }
            // Keep the first calls in flight until the third starts, even on a busy host.
            // The bounded wait also makes a mistakenly serial runner fail rather than hang.
            for _ in 0..<100 {
                if calls >= 3 { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            await Task.yield()
            if fault == .outage { throw URLError(.timedOut) }
            let fields = shape["properties"] as? [String:Any]
            if fields?["parts"] != nil, let i = ideas.firstIndex(where:{ prompt.contains("方向："+$0.value+"\n") }) {
                plans.append(i)
                return try JSONEncoder().encode(i == 1 ? proposal : rejected)
            }
            guard fields?["audience"] != nil else { throw MCPToolError("unexpected queue request") }
            reviews += 1
            switch fault {
            case .timeout: throw URLError(.timedOut)
            case .cancelled: throw CancellationError()
            case .unauthorized: throw MCPToolError("401 unauthorized")
            case .none: return try approval(prompt)
            case .outage: throw URLError(.timedOut)
            }
        }
        func resume(_ checkpoint:Planner.Checkpoint, width:Int = 3, retry:Bool = false) async throws -> [CourseRecommendation] {
            try await planner.run(topics:CourseTopics.shared,retained:[],resume:checkpoint,retryFailed:retry,
                policy:.init(parallelism:width,delays:[0,0],cooldown:0),queueStatus:{ statuses.append($0) },
                save:{ saved = try JSONEncoder().encode($0) },progress:{ _,_ in })
        }
        func restore() throws -> Planner.Checkpoint { try JSONDecoder().decode(Planner.Checkpoint.self,from:saved) }
        func check(_ ok:Bool,_ message:String) throws { try WorkTests.check(ok,"queue: "+message) }

        let initial = try await resume(legacy,width:8)
        let stalled = try restore()
        let jobs = try stalled.restoredJobs()
        try check(initial.isEmpty && reviews == 3 && plans.sorted() == Array(2..<ideas.count) && peak == 3 && active == 0,
                  "timeout stalled unrelated work, repeated a plan, or violated concurrency")
        try check(jobs[1].state == .failed && jobs[1].errors == 3 && jobs[1].pending?.proposal?.parts == proposal.parts &&
                  jobs[1].pending?.round == 2 && stalled.completed == ideas.count-1 && statuses.last?.canRetry == true && statuses.last?.message?.contains("超时") == true,
                  "lost interrupted repair or counted technical failure as editorial")
        try check(statuses.contains { $0.retrying > 0 } && statuses.allSatisfy {
            $0.total == ideas.count && $0.active <= 3 && $0.active+$0.waiting+$0.retrying+$0.completed+$0.failed == $0.total
        },"inconsistent progress")
        fault = .none
        let beforeRetry = calls
        let accepted = try await resume(stalled,retry:true)
        let done = try restore()
        let repeated = try await resume(done)
        try check(accepted.count == 1 && repeated == accepted && calls == beforeRetry+1 && reviews == 4 &&
                  done.completed == ideas.count && done.counts()?.passed == 1 && done.counts()?.rejected == ideas.count-1,
                  "retry lost work or repeated completed tasks")
        print("PASS legacy in-flight plan, three-call ceiling, isolated timeout retries and serialized retry-only recovery")

        // Cancel at the very first review. A fresh proposal must already be durable.
        plans.removeAll()
        reviews = 0
        let single = Planner.Checkpoint(ideas:[ideas[1]],completed:0,ready:[],failures:[],supplemented:true)
        fault = .cancelled
        do {
            _ = try await resume(single)
            throw MCPToolError("queue swallowed cancellation")
        } catch is CancellationError {}
        let cancelled = try restore()
        try check(cancelled.completed == 0 && cancelled.jobs?.first?.pending?.proposal?.parts == proposal.parts &&
                  cancelled.jobs?.first?.errors == 0 && plans == [1] && reviews == 1,"cancellation lost saved proposal")
        fault = .unauthorized
        do {
            _ = try await resume(cancelled)
            throw MCPToolError("queue ignored authentication failure")
        } catch let error as Planner.Pause { try check(error.reason.contains("登录"),"wrong pause reason") }
        let paused = try restore()
        try check(reviews == 2 && paused.completed == 0 && paused.jobs?.first?.errors == 0,"authentication consumed retries")
        fault = .none
        let resumed = try await resume(paused)
        try check(plans == [1] && reviews == 3 && resumed.count == 1,"cancel or auth pause repeated planning")
        print("PASS cancel during review, immediate permission pause and recovery without re-planning")

        fault = .outage
        let beforeOutage = calls
        plans.removeAll()
        do {
            _ = try await resume(legacy,width:1)
            throw MCPToolError("queue kept draining during outage")
        } catch let error as Planner.Pause { try check(error.reason.contains("连接"),"wrong outage reason") }
        let offline = try restore()
        try check(calls-beforeOutage == 4 && offline.completed == 1 && offline.counts()?.rejected == 1 &&
                  offline.jobs?.count == ideas.count,"unbounded outage requests or dropped jobs")
        fault = .none
        _ = try await resume(offline)
        let continued = try restore()
        if (continued.counts()?.failed ?? 0) > 0 { _ = try await resume(continued,retry:true) }
        let final = try restore()
        try check(final.completed == ideas.count && final.ready.count == 1 && final.counts()?.failed == 0 &&
                  plans.sorted() == Array(2..<ideas.count),"outage recovery duplicated or dropped jobs")
        print("PASS consecutive timeouts pause early, checkpoint resumes all outstanding jobs")
    }

    private static func approval(_ prompt:String) throws -> Data {
        let lines = prompt.components(separatedBy:"完整剪后时间线").last!.split(separator:"\n").filter { $0.hasPrefix("[") }
        let last = lines.count-1
        let audience = CourseAudienceReview(theme:"采茶方法",audience:"采茶人",motive:"如何采茶",opening:"春茶怎么采",
            risk:"叶子细节",takeaway:"雨天要等叶面干了再采",line:last,riskLine:1,hook:16,empathy:14,insight:16,value:17,
            coherence:18,completeness:"完整")
        let body = lines.firstIndex { $0.contains("采摘") } ?? 0
        let rating:[String:Any] = ["id":0,"natural":true,"faithful":true,"reward":true,"coherent":true,"answered":true,
            "titleHook":true,"clearSetup":true,"completeArc":true,
            "opening":["first":0,"last":lines.firstIndex { $0.contains("采？") } ?? 0],
            "development":["first":body,"last":lines.firstIndex { $0.contains("天气") } ?? body],
            "payoff":["first":lines.firstIndex { $0.contains("雨天") } ?? last,"last":last],
            "scores":[13,12,8,6,15,9],"purpose":"知识讲解","openingTerm":"春茶","joins":[],
            "audience":try JSONSerialization.jsonObject(with:JSONEncoder().encode(audience)),"mood":"沉静",
            "effect":"留白","line":0,"reason":"按天气说明采法"]
        return try JSONSerialization.data(withJSONObject:rating)
    }
}
