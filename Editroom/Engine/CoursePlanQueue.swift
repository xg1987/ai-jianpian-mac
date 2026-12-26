import Foundation

/// Counts cover this discovery pass. Saved recommendations may also include
/// previous passes. A technical failure never becomes an editorial rejection.
struct CourseQueueStatus: Equatable {
    var total = 0, passed = 0, rejected = 0, active = 0, retrying = 0, waiting = 0, failed = 0
    var completed:Int { passed + rejected }
    var message:String?
    var paused = false, canRetry = false
}

extension CourseWorkPlanner {
    struct Job:Codable {
        enum State:String,Codable { case waiting, approved, rejected, retry, failed }
        var state:State = .waiting
        // Save the actual proposal before the review starts, including repairs.
        var pending:Attempt?
        var errors = 0
        var after:Date?
        var reason:String?
    }

    struct QueuePolicy {
        var parallelism = 3
        var delays:[TimeInterval] = [3,12]
        var cooldown:TimeInterval = 30
    }

    struct Pause:LocalizedError {
        let reason:String
        var errorDescription:String? { reason }
    }
}

extension CourseWorkPlanner.Checkpoint {
    typealias Job = CourseWorkPlanner.Job
    /// v1.4.59 stored a contiguous prefix and at most one interrupted proposal.
    /// New checkpoints keep the original idea indices even on out-of-order completion.
    func restoredJobs() throws -> [Job] {
        guard (0...ideas.count).contains(completed) else { throw CourseTopics.TopicError.badResponse }
        if let jobs {
            guard jobs.count == ideas.count,
                  jobs.enumerated().allSatisfy({ i,j in
                      j.errors >= 0 && (j.pending == nil || (j.pending?.index == i && (1...3).contains(j.pending?.round ?? 0)))
                  }), jobs.filter({ $0.state == .approved || $0.state == .rejected }).count == completed
            else { throw CourseTopics.TopicError.badResponse }
            return jobs
        }
        let history = attempts ?? []
        var items = Array(repeating:Job(),count:ideas.count)
        for i in 0..<completed {
            let last = history.last { $0.index == i }
            items[i].state = last?.failure == nil ? .approved : .rejected
            items[i].reason = last?.failure
        }
        if let interrupted {
            guard interrupted.index == completed, items.indices.contains(completed),
                  (1...3).contains(interrupted.round) else { throw CourseTopics.TopicError.badResponse }
            items[completed].pending = interrupted
        }
        return items
    }

    func counts(active:Set<Int> = [], finished:Bool = false) -> CourseQueueStatus? {
        guard let items = try? restoredJobs() else { return nil }
        var status = CourseQueueStatus(total:items.count)
        for (index,item) in items.enumerated() {
            if active.contains(index) { status.active += 1; continue }
            switch item.state {
            case .approved: status.passed += 1
            case .rejected: status.rejected += 1
            case .waiting: status.waiting += 1
            case .retry: status.retrying += 1
            case .failed: status.failed += 1
            }
        }
        status.canRetry = finished && status.failed > 0
        if status.failed > 0 || status.retrying > 0 {
            status.message = items.first(where:{ $0.state == .retry || $0.state == .failed })?.reason
        }
        return status
    }
}

/// Only this coordinator mutates the snapshot. Each child owns one idea until
/// it yields an outcome. Model I/O suspends without blocking other children.
@MainActor
final class CoursePlanQueue {
    typealias Planner = CourseWorkPlanner
    typealias Checkpoint = Planner.Checkpoint
    typealias Attempt = Planner.Attempt
    typealias Job = Planner.Job
    let planner:Planner
    let topics:CourseTopics
    private let policy:Planner.QueuePolicy
    private let persist:(Checkpoint) throws -> Void
    private let progress:(CourseAnalysisProgress,[CourseRecommendation]) throws -> Void
    private let status:(CourseQueueStatus) -> Void
    private var ideas:[Planner.Idea]
    private var jobs:[Job]
    private var ready:[CourseRecommendation]
    private var attempts:[Attempt]
    private var failures:[String]
    private var scan:Planner.Scan?
    private var supplemented:Bool
    private var active = Set<Int>()
    private var width:Int
    private var consecutiveErrors = 0
    private var blockedUntil:Date?
    private var stop:Planner.Pause?
    private let retryOnly:Bool

    init(_ planner:Planner, topics:CourseTopics, retained:[CourseRecommendation], resume:Checkpoint?,
         retryFailed:Bool, policy:Planner.QueuePolicy,
         save:@escaping (Checkpoint) throws -> Void, status:@escaping (CourseQueueStatus) -> Void,
         progress:@escaping (CourseAnalysisProgress,[CourseRecommendation]) throws -> Void) throws {
        self.planner = planner
        self.topics = topics
        self.policy = policy
        self.width = max(1,min(3,policy.parallelism))
        self.persist = save
        self.progress = progress
        self.status = status
        self.ideas = resume?.ideas ?? []
        self.jobs = try resume?.restoredJobs() ?? []
        self.ready = resume?.ready ?? retained
        self.attempts = resume?.attempts ?? []
        self.failures = resume?.failures ?? []
        self.supplemented = resume?.supplemented ?? false
        self.retryOnly = retryFailed
        self.scan = resume == nil ? Planner.Scan() : resume?.scan
        if retryFailed {
            supplemented = true
            guard resume != nil, jobs.contains(where:{ $0.state == .failed }) else {
                throw Planner.Pause(reason:"没有可恢复的失败任务。")
            }
            for i in jobs.indices where jobs[i].state == .failed {
                jobs[i].state = .waiting
                jobs[i].after = nil
                jobs[i].errors = 0
                jobs[i].reason = nil
            }
        }
    }

    private var snapshot:Checkpoint {
        .init(ideas:ideas,completed:jobs.filter { $0.state == .approved || $0.state == .rejected }.count,
              ready:ready,failures:failures,attempts:attempts,supplemented:supplemented,scan:scan,jobs:jobs)
    }

    private func update(_ stage:String, save:Bool = true, finished:Bool = false) throws {
        try Task.checkCancellation()
        let current = snapshot
        if save { try persist(current) }
        if var counts = current.counts(active:active,finished:finished) {
            if blockedUntil != nil && !finished && counts.waiting + counts.retrying > 0 {
                counts.message = "服务暂时不可用，稍后自动单条重试"
            }
            status(counts)
        }
        try progress(.init(stage,current.completed,of:ideas.count,unit:"条"),ready)
    }

    // The chapter and shared evidence reads have no independent downstream
    // work yet. Retry only their current request, never replay previous batches.
    private func readChapter(_ instruction:String, _ prompt:String, _ schema:[String:Any], _ limit:Int) async throws -> Data {
        var retries = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await planner.ask(instruction,prompt,schema,limit)
            } catch {
                try Task.checkCancellation()
                let detail = error.localizedDescription.lowercased()
                let network = (error as? URLError).map {
                    [.timedOut,.networkConnectionLost,.cannotConnectToHost,.cannotFindHost,.notConnectedToInternet].contains($0.code)
                } ?? false
                let congestion = detail.contains("429") || detail.contains("请求过于频繁")
                let transient = network || congestion || ["超时","timed out","http 502","http 503","http 504"].contains(where:detail.contains)
                guard !(error is Planner.Pause), transient, retries < policy.delays.count else { throw error }
                let delay = max(policy.delays[retries],congestion ? policy.cooldown : 0)
                retries += 1
                try progress(.init("正在重试当前批次（\(retries)/\(policy.delays.count)），已完成进度保留"),ready)
                try await Task.sleep(for:.seconds(delay))
            }
        }
    }

    private func discover(_ cursor:Planner.Scan, excluding:[String]) async throws {
        try persist(snapshot)
        let found = try await planner.scanGPT(excluding:excluding,initial:ideas,from:cursor,request:readChapter,checkpoint:{ fresh,next in
            self.ideas = fresh
            self.jobs += Array(repeating:Job(),count:fresh.count-self.jobs.count)
            self.scan = next
            try self.persist(self.snapshot)
        },report:{ stage,done,total in
            try self.progress(.init(stage,done,of:total,unit:"批"),self.ready)
        })
        guard found.count == jobs.count else { throw CourseTopics.TopicError.badResponse }
        ideas = found
        scan = nil
        try persist(snapshot)
    }

    func run(excluding:[String]) async throws -> [CourseRecommendation] {
        if let scan { try await discover(scan,excluding:excluding) }
        try await drain()
        if !retryOnly, !supplemented, planner.labels.count > 1,
           !jobs.contains(where:{ $0.state == .failed }),
           try planner.readingRanges(chapters:true).count > 1 || !jobs.contains(where:{ $0.state == .approved }) || !failures.isEmpty {
            supplemented = true
            let cursor = Planner.Scan(supplement:true,firstIdea:ideas.count)
            scan = cursor
            try await discover(cursor,excluding:excluding+ready.map(\.title))
            try await drain()
        }
        try update("本批选题处理结束",finished:true)
        if ready.isEmpty {
            var info = CourseAnalysisProgress("暂无通过审核的整课策划")
            info.emptyReason = snapshot.summary
            try progress(info,[])
        }
        return CourseRecommendation.editorialOrder(ready)
    }

    private func drain() async throws {
        let order = CourseIdeaOrdering.indices(ideas,chapters:try planner.readingRanges(chapters:true))
        let priority = order.filter { jobs[$0].pending != nil }
        let pending = Set(priority)
        let queue = priority + order.filter { !pending.contains($0) }
        try update("按章节和内容价值安排选题")
        try await withThrowingTaskGroup(of:Int.self) { group in
            while true {
                try Task.checkCancellation()
                if let stop { throw stop }
                let now = Date()
                if let end = blockedUntil, end <= now { blockedUntil = nil }
                let available = queue.filter { !active.contains($0) && (jobs[$0].state == .waiting || jobs[$0].state == .retry) }
                if blockedUntil == nil {
                    // Let unrelated work progress even while a retry is cooling down.
                    for i in available where active.count < width && (jobs[i].after ?? .distantPast) <= now {
                        active.insert(i)
                        group.addTask { @MainActor in
                            try await self.process(i)
                            return i
                        }
                    }
                }
                if !active.isEmpty {
                    if let i = try await group.next() { active.remove(i) }
                    try update("已处理选题",save:false)
                } else if available.isEmpty {
                    break
                } else {
                    let wake = blockedUntil ?? available.compactMap { jobs[$0].after }.min() ?? now
                    try update("等待重试，已通过的选题可先剪辑",save:false)
                    try await Task.sleep(for:.seconds(max(0.01,min(policy.cooldown,wake.timeIntervalSinceNow))))
                }
            }
        }
    }

    private func process(_ i:Int) async throws {
        try Task.checkCancellation()
        let idea = ideas[i]
        let prior = attempts.last { $0.index == i && $0.failure != nil }
        let round = (prior?.round ?? 0)+1
        let repairing = prior?.needsCutRepair == true ? prior : nil
        let label = "选题 \(i+1) · 第 \(round) 轮"
        var events = [String]()
        var proposal = jobs[i].pending?.proposal
        var issues:[Planner.CutIssue]?
        var storyRepair:Bool?
        var failure:String?
        var accepted:CourseRecommendation?
        func attempt(_ reason:String?) -> Attempt {
            .init(index:i,round:round,proposal:proposal,events:events,failure:reason,cutIssues:issues,needsStoryRepair:storyRepair)
        }
        try update(label+(proposal == nil ? " · 策划" : " · 恢复已保存方案"),save:false)
        if proposal == nil {
            do {
                proposal = try await planner.propose(idea,previous:prior)
            } catch let error as ClassroomDirector.NeedsReview {
                failure = error.reason
            } catch let error as HeadlinePlan.Rejected {
                failure = error.reason
            } catch {
                try transport(error,index:i,pending:attempt(nil))
                return
            }
            if proposal != nil {
                jobs[i].pending = attempt(nil)
                try update(label+" · 已保存方案")
            }
        } else {
            events.append("恢复同一策划，重新核对原声与内容")
        }
        if let candidate = proposal {
            do {
                let parts = try planner.resolve(candidate)
                if ready.contains(where:{ pick in pick.work?.parts.map(\.span) == parts.map(\.span) }) {
                    throw Planner.reject("与已通过方案使用完全相同的原声，跳过重复复审")
                }
                let pick = try await planner.evaluate(candidate,idea:idea,topics:topics,repairing:repairing) { message in
                    events.append(message)
                    if !Task.isCancelled { try? self.progress(.init(label+" · "+message,self.snapshot.completed,of:self.ideas.count,unit:"条"),self.ready) }
                }
                try Task.checkCancellation()
                guard !ready.contains(where:{ $0.first == pick.first || $0.title == pick.title }) else {
                    throw Planner.reject("重复开场或标题")
                }
                accepted = pick
            } catch let gap as Planner.IncompleteStory {
                storyRepair = true
                failure = gap.reason
            } catch let issue as Planner.RejectedJoins {
                issues = issue.issues
                failure = issue.localizedDescription
            } catch let error as ClassroomDirector.NeedsReview {
                failure = error.reason
            } catch let error as HeadlinePlan.Rejected {
                failure = error.reason
            } catch {
                try transport(error,index:i,pending:attempt(nil))
                return
            }
        }
        try Task.checkCancellation()
        consecutiveErrors = 0
        width = min(min(3,max(1,policy.parallelism)),width+1)
        let record = attempt(failure)
        attempts.append(record)
        if let pick = accepted {
            ready.append(pick)
            jobs[i] = Job(state:.approved)
        } else if let failure {
            // A new edit that restored a missing premise can introduce a new
            // join. Give that join the same bounded repair as any other cut.
            let repeatedStoryGap = prior?.needsStoryRepair == true && record.needsStoryRepair == true
            if repairing != nil || repeatedStoryGap || !record.mayRetry || proposal?.parts.isEmpty == true {
                failures.append(failure)
                jobs[i] = Job(state:.rejected,reason:failure)
            } else {
                jobs[i] = Job(errors:jobs[i].errors)
            }
        } else { throw CourseTopics.TopicError.badResponse }
        try update(label+(accepted == nil ? " · 已核对" : " · 已通过"))
    }

    private func transport(_ error:Error,index i:Int,pending:Attempt) throws {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
        if let pause = error as? Planner.Pause { stop = pause; throw pause }
        let detail = error.localizedDescription.lowercased()
        let phase = pending.proposal == nil ? "策划" : "联审"
        jobs[i].pending = pending
        if ["认证失败","检查登录","未登录","登录失效","unauthorized","forbidden","401 unauthorized","invalid api key",
            "insufficient_quota","exceeded your current quota","usage limit","额度已用完","未找到 chatgpt 客户端","模型已变更"].contains(where:detail.contains) {
            let reason = "请检查所选模型的登录、权限及可用额度，已保留队列。"
            let pause = Planner.Pause(reason:reason)
            stop = pause
            try update(reason)
            throw pause
        }
        let malformed = error is DecodingError || error is CourseTopics.TopicError || detail.contains("json")
        let timeout = (error as? URLError)?.code == .timedOut || detail.contains("超时") || detail.contains("timed out")
        let limited = detail.contains("429") || detail.contains("频繁") || detail.contains("rate limit")
        let reason = timeout ? "请求超时" : limited ? "请求受限" : malformed ? "返回格式不完整" : "请求未完成"
        let count = jobs[i].errors+1
        jobs[i].errors = count
        jobs[i].reason = "选题 \(i+1) · \(phase)\(reason)"
        if count <= policy.delays.count {
            jobs[i].state = .retry
            jobs[i].after = Date().addingTimeInterval(policy.delays[count-1])
        } else {
            jobs[i].state = .failed
            jobs[i].after = nil
        }
        if !malformed {
            width = max(1,width-1)
            consecutiveErrors += 1
            let remaining = jobs.indices.contains { $0 != i && (jobs[$0].state == .waiting || jobs[$0].state == .retry) }
            if consecutiveErrors >= 4 && remaining {
                stop = Planner.Pause(reason:"多次连接失败，已暂停并保留队列。请检查网络和模型服务。")
            } else if consecutiveErrors >= 3 || limited {
                width = 1
                blockedUntil = Date().addingTimeInterval(policy.cooldown)
            }
        }
        try update(jobs[i].reason ?? reason)
        if let stop { throw stop }
    }
}
