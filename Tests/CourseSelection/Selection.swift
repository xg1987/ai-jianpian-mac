// Compile alongside Editroom/Engine/CourseRecommendations.swift. No API calls.
import Foundation
struct CourseAnalysisProgress {
    init(_ title:String,_ count:Int,of:Int,unit:String) {}
}
final class CourseTopics {
    enum Provider { case fixture }
    enum TopicError: Error { case badResponse }
    var requests = 0
    var audienceAnswers = [[String:Any]]()
    var audiencePrompts = [String]()
    var selected: ClosedRange<Int>?
    var reviewed = [[Int]]()
    func reply(instruction:String,prompt:String,schema:[String:Any],with provider:Provider,temperature:Double,outputTokens:Int=450) async throws -> Data {
        let fields = schema["required"] as! [String]
        if fields.contains("riskLine") {
            audiencePrompts.append(prompt)
            guard !audienceAnswers.isEmpty else { throw TopicError.badResponse }
            return try JSONSerialization.data(withJSONObject:audienceAnswers.removeFirst())
        }
        if fields.contains("ids") { throw TopicError.badResponse }
        if fields.contains("quote") { return try JSONEncoder().encode(["quote":"这里有一个完整的课堂实例"]) }
        if fields.contains("verdict") { requests += 1 }
        let title = requests == 1 ? "如何分清经营方式" : "孩子的选择谁负责"
        // The review pass uses the absolute sentence IDs in its enum. The
        // proposal pass counts the lines in its private window from one.
        let fieldsByName = schema["properties"] as? [String:Any]
        let bounds = fieldsByName?["first"] as? [String:Any]
        let allowed = bounds?["enum"] as? [Int]
        if let allowed { reviewed.append(allowed) }
        let id = selected?.lowerBound ?? allowed?.first ?? 1
        let dict:[String:Any] = ["title":title,"reason":"选取完整的课堂实例来说明判断方法","first":id,"last":selected?.upperBound ?? id,"evidence":1,"verdict":"推荐","ending":"完整","quote":"这里有一个完整的课堂实例"]
        return try JSONSerialization.data(withJSONObject:dict)
    }
}
@main struct Check {
    static func main() async throws {
        let engine = CourseTopics()
        let sentences = (0..<24).map { i in
            CourseReviewSentence(paragraph:i,start:Double(i)*300,end:Double(i)*300+28,text:"孩子的选择谁负责？如何分清经营方式？这里有一个完整的课堂实例，通过具体做法说明这个问题。")
        }
        let saved = (0..<19).map { i in
            CourseRecommendation(paragraph:i,first:i,last:i,title:"记录\(i)",reason:"原有选段",sourceOnly:i==18)
        }
        let result = try await engine.shortlist(titles:saved.map(\.title)+Array(repeating:"主题",count:5),sentences:sentences,with:.fixture,retained:saved) { _,_ in }
        precondition(result.filter { !$0.isSourceAlternative }.count == 20 && engine.requests == 2)
        precondition(saved.allSatisfy { old in result.contains { $0.id == old.id && $0.time(in:sentences) == old.time(in:sentences) } })
        print("18 retained + 2 new, 1 separate alternative, all original ranges intact")
        let revision = CourseTopics()
        let old = CourseRecommendation(paragraph:0,first:0,last:2,title:"旧选题",reason:"旧记录",evidence:2)
        let mixed = [
            CourseReviewSentence(paragraph:0,start:0,end:3,text:"对，看看有没有机会。"),
            CourseReviewSentence(paragraph:1,start:3,end:12,text:"孩子的选择谁负责？这里有一个完整的课堂实例。"),
            CourseReviewSentence(paragraph:2,start:12,end:21,text:"接下来我们讨论别的话题。")
        ]
        precondition(CourseSelectionScore.evaluate(old,in:mixed)?.hook == 0)
        revision.selected = 1...1
        let new = try await revision.checkedRecommendation(old,sentences:mixed,through:2,with:.fixture)
        precondition(new?.time(in:mixed) == 3...12 && new?.evidence == 1 && new?.paragraph == 1)
        precondition(revision.reviewed == [[0,1,2],[1]])
        for bad in [0...2, 1...3] {
            revision.selected = bad
            let rejected = try await revision.checkedRecommendation(old,sentences:mixed,through:2,with:.fixture)
            precondition(rejected == nil)
        }
        print("PASS narrowed recommendation rechecked, new evidence, weak and out-of-range choices rejected")

        let homework = "孩子越催越不动，到底在等什么？孩子担心一动笔就被挑错。把选择还给孩子。"
        precondition(!CourseClaim.supportedPitch(title:"辅导作业互相指责？把选择还给孩子",reason:"陪孩子写作业",source:homework))
        precondition(!CourseClaim.supportedPitch(title:"孩子越催越不动",reason:"家长和孩子互相指责",source:homework))
        precondition(!CourseClaim.supportedPitch(title:"夫妻开始闹别扭？把选择还给孩子",reason:"为什么",source:homework))
        precondition(CourseClaim.supportedPitch(title:"孩子越催越不动，原来是怕被挑错",reason:"家长担心孩子",source:homework))
        let audience = CourseTopics()
        let answer: [String:Any] = ["theme":"亲子教育","audience":"陪写作业的家长","motive":"怕孩子落下",
            "opening":"直接提出困境","risk":"中间解释过长","takeaway":"先听孩子怎么选",
            "line":0,"riskLine":0,"hook":18,"empathy":17,"insight":16,"value":19,"coherence":20]
        let variations: [[String:Any]] = [[:],["riskLine":1],["line":-1],["theme":"未知"],
                                         ["hook":21],["takeaway":"  "],["coherence":8],["hook":5],["value":6]]
        audience.audienceAnswers = variations.map { answer.merging($0) { _,new in new } }
        let sample = Array(saved.prefix(variations.count)) + [saved.last!]
        let ranked = await audience.rankedRecommendations(sample,sentences:sentences,with:.fixture) { _ in }
        precondition(audience.audiencePrompts.count == variations.count)
        precondition(audience.audiencePrompts.allSatisfy { $0.contains("实际前三秒") && $0.contains("具体做法说明") && !$0.contains("记录") })
        let valid = ranked.first!
        precondition(valid.audienceReview?.score == 90 && valid.priority == true && valid.reviewTier == 0)
        precondition(ranked.dropFirst().allSatisfy { $0.priority != true })
        precondition(ranked.filter { $0.reviewTier == 1 }.count == 5)
        precondition(ranked.filter { $0.reviewTier == 2 }.count == 3 && ranked.last?.reviewTier == 3)
        let restored = try JSONDecoder().decode([CourseRecommendation].self,from:JSONEncoder().encode(ranked))
        precondition(restored == ranked)
        let prefix = "先让孩子试一试。"
        let trimmed = CourseReviewSentence(paragraph:0,start:0,end:8,text:prefix+"接下来换个话题。",
            wordEnds:[.init(offset:(prefix as NSString).length,time:4)])
        var limited = saved[0]
        limited.lastPrefix = prefix
        audience.audienceAnswers = [answer]
        _ = try await audience.audienceReview(limited,sentences:[trimmed],with:.fixture)
        precondition(audience.audiencePrompts.last!.contains(prefix) && !audience.audiencePrompts.last!.contains("换个话题"))
        print("PASS exact retained words, score bounds, evidence IDs, attention tiers, persistence, no alternative promotion")
    }
}
