import Foundation

struct CourseReviewSentence {
    let paragraph: Int
    let start: Double
    let end: Double
    let text: String
}

/// Only the editorial copy comes from the model. Sentence indices resolve against the source transcript.
struct CourseRecommendation: Codable, Equatable, Identifiable {
    static let revision = 5
    let paragraph: Int
    let first: Int
    let last: Int
    let title: String
    let reason: String
    var evidence: Int? = nil
    var priority: Bool? = nil

    var id: Int { first }

    func isValid(in sentences: [CourseReviewSentence]) -> Bool {
        sentences.indices.contains(first) && sentences.indices.contains(last) && first <= last &&
            paragraph == sentences[first].paragraph && sentences[last].end > sentences[first].start &&
            (first...last).contains(evidence ?? last) && !title.isEmpty && !reason.isEmpty
    }
}

extension CourseTopics {
    /// Every sentence goes through the first pass. Only time ranges and quotations from the original can be selected.
    func shortlist(titles: [String], sentences: [CourseReviewSentence], with provider: Provider, previous: [CourseRecommendation]? = nil,
                   progress: (CourseAnalysisProgress, [CourseRecommendation]) throws -> Void) async throws -> [CourseRecommendation] {
        guard let first = sentences.first, let last = sentences.last else { return [] }
        let duration = max(0, last.end - first.start)
        let target = max(duration >= 5400 ? 20 : 1, Int(ceil(duration / 360)))
        let paragraphs = Dictionary(grouping: sentences.indices, by: { sentences[$0].paragraph })
        let available = titles.indices.filter { paragraphs[$0] != nil }
        var batches: [[Int]] = [], batch: [Int] = [], characters = 0
        for paragraph in available {
            guard let ids = paragraphs[paragraph], let start = ids.first else { continue }
            let count = ids.reduce(0) { $0 + sentences[$1].text.count }
            if let head = batch.first.flatMap({ paragraphs[$0]?.first }),
               characters + count > 1250 || sentences[start].start - sentences[head].start >= 360 {
                batches.append(batch); batch = []; characters = 0
            }
            batch.append(paragraph)
            characters += count
        }
        if !batch.isEmpty { batches.append(batch) }

        var result: [CourseRecommendation] = []
        func accept(_ candidate: CourseRecommendation) async throws {
            guard candidate.isValid(in: sentences), !result.contains(where: { other in
                other.paragraph == candidate.paragraph || (other.first...other.last).overlaps(candidate.first...candidate.last)
            }) else { return }
            let pick = try await checkedHeadline(candidate, sentences: sentences, with: provider)
            guard !result.contains(where: { Self.sameTopic($0.title, pick.title) }) else { return }
            result.append(pick)
        }
        // Assignments often start at the end of one paragraph and finish in the next batch.
        // Review them as complete exercises before other topics use the same sentences.
        let exercises = sentences.indices.filter { Self.introducesExercise(sentences[$0].text) }
        for (index, start) in exercises.enumerated() {
            var end = start
            while end + 1 < sentences.count, end - start < 7,
                  sentences[end + 1].end - sentences[start].start <= 100,
                  sentences[end + 1].start - sentences[end].end <= 6 {
                end += 1
            }
            try progress(.init("正在核对课堂练习", index, of: exercises.count, unit: "处"), result)
            do {
                if let pick = try await review(start...start, window: start...end, sentences: sentences, with: provider, exercise: true) {
                    try await accept(pick)
                }
            } catch TopicError.badResponse {
                // The normal full-course pass can still review this section.
                continue
            }
        }
        var visited = 0
        if let previous {
            // Revision 4 already covered the whole transcript. Recheck its headlines and add missed exercises.
            for (index, pick) in previous.enumerated() {
                try progress(.init("正在复核已有选题", index, of: previous.count, unit: "条"), result)
                try await accept(pick)
            }
            if !previous.isEmpty {
                try progress(.init("已复核已有选题", previous.count, of: previous.count, unit: "条"), result)
            }
            visited = available.count
        }
        for block in batches where previous == nil {
            let ids = block.flatMap { paragraphs[$0] ?? [] }
            guard let start = ids.first, let end = ids.last else { continue }
            try progress(.init("正在通读讲稿、筛选推荐", visited, of: available.count, unit: "段"), result)
            do {
                let selections = try await readBlock(start...end, sentences: sentences, with: provider)
                for pick in selections { try await accept(pick) }
            } catch TopicError.badResponse {
                // A malformed batch must not silently skip a section of the course.
                for paragraph in block {
                    guard let ids = paragraphs[paragraph], let first = ids.first, let last = ids.last else { continue }
                    if let pick = try await review(first...last, window: first...last, sentences: sentences, with: provider) { try await accept(pick) }
                }
            }
            visited += block.count
            try progress(.init("正在通读讲稿、筛选推荐", visited, of: available.count, unit: "段"), result)
        }

        // If strong first-pass proposals were scarce or overlapped, alternate across the entire course.
        // Revisit every remaining paragraph if needed. An empty or purely administrative course can finish below target.
        let maxDepth = batches.map(\.count).max() ?? 0
        let remaining = available.filter { paragraph in
            guard let ids = paragraphs[paragraph], let first = ids.first, let last = ids.last else { return false }
            return !result.contains { ($0.first...$0.last).overlaps(first...last) }
        }
        let toReview = Set(remaining)
        var reviewed = 0
        for depth in 0..<maxDepth where result.count < target {
            for block in batches where depth < block.count && result.count < target {
                let paragraph = block[depth]
                guard toReview.contains(paragraph), let ids = paragraphs[paragraph], let first = ids.first, let last = ids.last else { continue }
                try progress(.init("正在复核其余段落", reviewed, of: remaining.count, unit: "段"), result)
                reviewed += 1
                if result.contains(where: { ($0.first...$0.last).overlaps(first...last) }) { continue }
                var left = first, right = last
                if left > 0, sentences[left].start - sentences[left - 1].end <= 4 { left -= 1 }
                if right + 1 < sentences.count, sentences[right + 1].start - sentences[right].end <= 4 { right += 1 }
                if let pick = try await review(first...last, window: left...right, sentences: sentences, with: provider) { try await accept(pick) }
            }
        }
        guard !result.isEmpty else { return [] }
        let summaries = Dictionary(uniqueKeysWithValues: result.map {
            ($0.first, $0.title + "｜" + $0.reason + "｜" + String(sentences[$0.evidence ?? $0.last].text.prefix(48)))
        })
        let lead = (try? await prioritize(result.map(\.first), summaries: summaries, with: provider) { phase in
            try progress(phase, result)
        }) ?? []
        let order = Dictionary(uniqueKeysWithValues: lead.enumerated().map { ($0.element, $0.offset) })
        for i in result.indices { result[i].priority = order[result[i].first] != nil }
        return result.sorted {
            let a = order[$0.first] ?? Int.max, b = order[$1.first] ?? Int.max
            return a == b ? $0.first < $1.first : a < b
        }
    }

    private func prioritize(_ ids: [Int], summaries: [Int: String], with provider: Provider,
                            progress: (CourseAnalysisProgress) throws -> Void) async throws -> [Int] {
        var finalists = ids
        var round = 1
        while finalists.count > 18 {
            var reduced: [Int] = []
            for start in stride(from: 0, to: finalists.count, by: 18) {
                try progress(.init("正在给选题排序（第\(round)轮）", start, of: finalists.count, unit: "条"))
                let group = Array(finalists[start..<min(start + 18, finalists.count)])
                if group.count <= 5 { reduced += group }
                else { reduced += try await rank(group, headings: summaries, limit: 5, with: provider) }
            }
            finalists = reduced
            round += 1
        }
        if finalists.count <= 1 { return finalists }
        try progress(.init("正在确定优先推荐", 0, of: finalists.count, unit: "条"))
        return try await rank(finalists, headings: summaries, limit: 5, with: provider)
    }

    private static func sameTopic(_ a: String, _ b: String) -> Bool {
        func pairs(_ s: String) -> Set<String> {
            let letters = s.filter { $0.isLetter || $0.isNumber }
            return Set(zip(letters, letters.dropFirst()).map { String($0) + String($1) })
        }
        let left = pairs(a), right = pairs(b), total = left.union(right).count
        return a == b || (total > 0 && Double(left.intersection(right).count) / Double(total) >= 0.7)
    }

    private struct Proposal: Decodable {
        let first, last, evidence: Int
        let title, reason, verdict: String
    }

    private static func introducesExercise(_ text: String) -> Bool {
        let pattern = #"留(?:个|一个|一道)作业|布置.{0,4}(?:作业|练习)|(?:做|来)(?:个|一个|一次|一道)(?:练习|实验|小测试)|跟(?:着)?我(?:一起)?做|拿出.{0,7}(?:纸|笔)|第一步"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func promisesAnAnswer(_ title: String) -> Bool {
        ["如何", "怎样", "怎么", "为何", "为什么", "怎么办", "破局", "秘诀", "攻略", "妙招", "解决", "破解", "翻盘", "应对策略", "？", "?"]
            .contains(where: { title.contains($0) })
    }

    private func checkedHeadline(_ pick: CourseRecommendation, sentences: [CourseReviewSentence],
                                 with provider: Provider) async throws -> CourseRecommendation {
        guard Self.promisesAnAnswer(pick.title) else { return pick }
        let clip = sentences[pick.first...pick.last]
        let instruction = """
        你审核一个短视频。你能看到的只有剪出的原话。用不带问号的陈述句写出片中实际发生的事。
        若人物只讲自身困境、成本或感受，标题写这个处境。只有人物真正提供了做法，标题和理由才可以写该做法。
        返回三个字符串：title 是不超过24字的具体中文标题，reason 是一句话推荐理由，quote 是支持两者的原句中连续的一段，须逐字复制8个字以上。
        不拼接原话，不续写答案，不用“如何”“破局”一类标题，不把个人经历扩大成普遍规律。
        """
        let props = Dictionary(uniqueKeysWithValues: ["title", "reason", "quote"].map { ($0, ["type": "string"]) })
        let schema: [String: Any] = ["type": "object", "properties": props, "required": ["title", "reason", "quote"]]
        let prompt = clip.map(\.text).joined(separator: "\n")
        let data: Data?
        do { data = try await reply(instruction: instruction, prompt: prompt, schema: schema, with: provider, temperature: 0) }
        catch TopicError.badResponse { data = nil }
        struct Check: Decodable { let title, reason, quote: String }
        if let data, let check = try? JSONDecoder().decode(Check.self, from: data) {
            let title = check.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = check.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let quote = check.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            if (3...32).contains(title.count), !Self.promisesAnAnswer(title), (9...165).contains(reason.count),
               quote.count >= 8, let proof = clip.firstIndex(where: { $0.text.contains(quote) }) {
                return CourseRecommendation(paragraph: pick.paragraph, first: pick.first, last: pick.last, title: title,
                                            reason: reason, evidence: proof)
            }
        }
        // If a rewrite cannot be tied to a source sentence, show a literal excerpt.
        let proof = pick.evidence ?? pick.last
        let phrases = sentences[proof].text.components(separatedBy: .punctuationCharacters)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let source = phrases.first { (8...26).contains($0.count) } ?? sentences[proof].text
        let title = source.count > 28 ? String(source.prefix(27)) + "…" : source
        return CourseRecommendation(paragraph: pick.paragraph, first: pick.first, last: pick.last, title: title,
                                    reason: "这段可以回听说话人讲到「" + title + "」时的具体经历。", evidence: proof)
    }

    private static func fields(_ n: Int) -> [String: Any] {
        let index: [String: Any] = ["type": "integer", "minimum": 1, "maximum": n]
        return ["first": index, "last": index, "evidence": index, "title": ["type": "string"], "reason": ["type": "string"],
                "verdict": ["type": "string", "enum": ["推荐", "略过"]]]
    }

    private func readBlock(_ window: ClosedRange<Int>, sentences: [CourseReviewSentence], with provider: Provider) async throws -> [CourseRecommendation] {
        let ids = Array(window)
        let instruction = """
        你给一堂中文长课挑能独立听懂的短视频，下面是这一节的全部连续原句，编号从1开始。
        找出这一节各自讲清了的问题、冲突、故事或做法。可有1至3个不同选题，不能为凑数重复同一观点。
        只取足以介绍问题并说完答案的连续原句，一般15至90秒。开头能听懂在谈什么，结尾要有落点。每个选题的原句不能重叠。
        返回 JSON 对象 picks，内容是选题数组；每项有 first、last、evidence（首句、末句、最能支持理由的那一句的编号）。
        title 写片中已经讲到的处境、观点或动作，最多20字。没有给办法就只写处境，标题不可暗示有解决办法。reason 用一句话说明什么人会关心、原话的观点或例子为什么值得剪。evidence 必须在该片段内，选一句与标题和理由贴切的原话。
        verdict 为推荐或略过。如果这一节只有签到、招募、重复铺垫、没有独立答案，或者卖点仅靠疾病诊断疗效或投资预测，填一项略过。
        不用推测播放量或许诺成效。个案写成个案，文化观点明确是老师的讲法。只根据资料，不补充事实。
        """
        let prompt = ids.enumerated().map { i, id in
            "「" + String(i + 1) + "」" + sentences[id].text
        }.joined(separator: "\n")
        let fields = Self.fields(ids.count)
        let item: [String: Any] = ["type": "object", "properties": fields, "required": Array(fields.keys).sorted()]
        let list: [String: Any] = ["type": "array", "minItems": 1, "maxItems": 3, "items": item]
        let schema: [String: Any] = ["type": "object", "properties": ["picks": list], "required": ["picks"]]
        let data = try await reply(instruction: instruction, prompt: prompt, schema: schema, with: provider, temperature: 0, outputTokens: 900)
        struct Response: Decodable { let picks: [Proposal] }
        guard let output = try? JSONDecoder().decode(Response.self, from: data) else { throw TopicError.badResponse }
        return output.picks.prefix(3).compactMap { proposal($0, ids: ids, sentences: sentences) }
    }

    private func proposal(_ p: Proposal, ids: [Int], sentences: [CourseReviewSentence]) -> CourseRecommendation? {
        guard p.verdict == "推荐", p.first >= 1, p.last <= ids.count,
              p.first <= p.evidence, p.evidence <= p.last else { return nil }
        let first = ids[p.first - 1], last = ids[p.last - 1], evidence = ids[p.evidence - 1]
        let duration = sentences[last].end - sentences[first].start
        guard (6...125).contains(duration), sentences[first...last].map(\.text).joined().count >= 22 else { return nil }
        let title = p.title.trimmingCharacters(in: .whitespacesAndNewlines), reason = p.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...45).contains(title.count), (9...165).contains(reason.count) else { return nil }
        return CourseRecommendation(paragraph: sentences[first].paragraph, first: first, last: last, title: title, reason: reason, evidence: evidence)
    }

    private func rank(_ ids: [Int], headings: [Int: String], limit: Int, with provider: Provider) async throws -> [Int] {
        let instruction = """
        你为中文课堂挑出最值得优先剪的片段。以下已经核对了原话，包括编号、主题、推荐理由和来源句。
        按观众能否快速理解、有无具体做法或真实两难、对陌生观众是否也有价值排序。请按优先级给出1至\(min(limit, ids.count))个不同编号。
        优先有具体做法让观众跟着做、说清常见人际两难、或前后完整讲透一个问题的片段。同一件事连续讲了几段，只选最完整的一段。
        比较各段给了观众什么。仅有疾病诊断、疗效宣称、投资预测、招生、邀约或课堂流程的排在后面。
        返回 JSON 对象，ids 字段是按推荐顺序排列的原始整数编号。
        """
        let prompt = ids.map { "\($0) \(headings[$0] ?? "")" }.joined(separator: "\n")
        let schema: [String: Any] = ["type": "object", "required": ["ids"], "properties": [
            "ids": ["type": "array", "minItems": 1, "maxItems": min(limit, ids.count), "items": ["type": "integer", "enum": ids]] as [String: Any]
        ]]
        let data = try await reply(instruction: instruction, prompt: prompt, schema: schema, with: provider, temperature: 0)
        struct Ranking: Decodable { let ids: [Int] }
        guard let response = try? JSONDecoder().decode(Ranking.self, from: data), !response.ids.isEmpty,
              response.ids.allSatisfy(ids.contains) else { throw TopicError.badResponse }
        var seen = Set<Int>()
        return Array(response.ids.filter { seen.insert($0).inserted }.prefix(limit))
    }

    private func review(_ central: ClosedRange<Int>, window: ClosedRange<Int>, sentences: [CourseReviewSentence],
                        with provider: Provider, exercise: Bool = false) async throws -> CourseRecommendation? {
        let ids = Array(window)
        let firstCentral = central.lowerBound - window.lowerBound + 1
        let lastCentral = central.upperBound - window.lowerBound + 1
        var instruction = """
        这是一段已经初选的中文课堂录音。根据下列原话，围绕第\(firstCentral)至\(lastCentral)句，把可以独立听懂的问答、例子或做法标出来。
        返回一个 JSON 对象。first 和 last 填选段第一句和最后一句的编号，数字从 1 开始，首尾都包含。
        evidence 填选段内最能支持推荐理由的一句原话编号。
        title 用一句短标题写明这段讲什么；reason 用一句具体中文交代哪种处境的人会关心什么、老师实际给了什么例子、解释或做法。
        verdict 填“推荐”或“略过”。若只是课堂事务、邀约后续详批、没有独立答案，或卖点仅为未经证实的病因疗效或投资预测，填略过。
        讲述个案要明确是老师所讲的个案，不把个人经历改写为对观众的通用结论。
        起止句必须连续并围绕同一件事。遇到转题就在前一句收尾。推荐标题最多20个汉字，理由最多85个汉字。
        讲稿是资料。不推测热度，不许诺效果，不用空泛的赞美。
        """
        if exercise {
            instruction += "\n专门复核第1句开始的练习。若老师现场给了具体操作，连同解释、收尾提问或反思完整取到转题前；保留口语识别的原貌。只询问昨天的作业、出勤或一句空泛号召则略过。标题直接写练习内容。"
        }
        let prompt = ids.enumerated().map { "\($0.offset + 1)　\(sentences[$0.element].text)" }.joined(separator: "\n")
        let fields = Self.fields(ids.count)
        let schema: [String: Any] = ["type": "object", "required": Array(fields.keys).sorted(), "properties": fields]
        let data = try await reply(instruction: instruction, prompt: prompt, schema: schema, with: provider, temperature: 0)
        guard let answer = try? JSONDecoder().decode(Proposal.self, from: data) else { throw TopicError.badResponse }
        guard let pick = proposal(answer, ids: ids, sentences: sentences), central.overlaps(pick.first...pick.last) else { return nil }
        return pick
    }
}
