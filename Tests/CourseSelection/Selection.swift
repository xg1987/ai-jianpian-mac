// Compile alongside Editroom/Engine/CourseRecommendations.swift. No API calls.
import Foundation
struct CourseAnalysisProgress {
    init(_ title:String,_ count:Int,of:Int,unit:String) {}
}
final class CourseTopics {
    enum Provider { case fixture }
    enum TopicError: Error { case badResponse }
    var requests = 0
    func reply(instruction:String,prompt:String,schema:[String:Any],with provider:Provider,temperature:Double,outputTokens:Int=450) async throws -> Data {
        let fields = schema["required"] as! [String]
        if fields.contains("ids") { throw TopicError.badResponse }
        if fields.contains("quote") { return try JSONEncoder().encode(["quote":"这里有一个完整的课堂实例"]) }
        if fields.contains("verdict") { requests += 1 }
        let title = requests == 1 ? "如何分清经营方式" : "孩子的选择谁负责"
        let dict:[String:Any] = ["title":title,"reason":"选取完整的课堂实例来说明判断方法","first":1,"last":1,"evidence":1,"verdict":"推荐","ending":"完整","quote":"这里有一个完整的课堂实例"]
        return try JSONSerialization.data(withJSONObject:dict)
    }
}
@main struct Check {
    static func main() async throws {
        let engine = CourseTopics()
        let sentences = (0..<24).map { i in
            CourseReviewSentence(paragraph:i,start:Double(i)*300,end:Double(i)*300+28,text:"这里有一个完整的课堂实例，通过具体做法说明这个问题。")
        }
        let saved = (0..<19).map { i in
            CourseRecommendation(paragraph:i,first:i,last:i,title:"记录\(i)",reason:"原有选段",sourceOnly:i==18)
        }
        let result = try await engine.shortlist(titles:saved.map(\.title)+Array(repeating:"主题",count:5),sentences:sentences,with:.fixture,retained:saved) { _,_ in }
        precondition(result.filter { !$0.isSourceAlternative }.count == 20 && engine.requests == 2)
        precondition(saved.allSatisfy { old in result.contains { $0.id == old.id && $0.time(in:sentences) == old.time(in:sentences) } })
        print("18 retained + 2 new, 1 separate alternative, all original ranges intact")
    }
}
