// Compile alongside Editroom/Engine/CourseRecommendations.swift. No API calls.
import Foundation
struct CourseAnalysisProgress {
    init(_ title:String,_ count:Int,of:Int,unit:String) {}
}
final class CourseTopics {
    enum Provider { case fixture }
    enum TopicError: Error { case badResponse }
    var requests = 0
    var selected: ClosedRange<Int>?
    var reviewed = [[Int]]()
    func reply(instruction:String,prompt:String,schema:[String:Any],with provider:Provider,temperature:Double,outputTokens:Int=450) async throws -> Data {
        let fields = schema["required"] as! [String]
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
    }
}
