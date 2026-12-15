import Foundation

@main
enum AudienceTests {
    static func main() throws {
        typealias Review = AudienceReview
        let empty = Review(title:"测试",lines:[])
        precondition(empty.responses.isEmpty && empty.checks.isEmpty)
        let lines: [Review.Line] = [
            .init(time:0,text:"杀破狼型的人要放在外围"),
            .init(time:2.4,text:"去开疆拓土"),
            .init(time:8,text:"为孩子留一点时间"),
            .init(time:20.5,text:"在座的老板请举手"),
            .init(time:35,text:"你卖产品还是卖情绪价值"),
            .init(time:48,text:"那杀破狼型的人要放在外围"),
            .init(time:51,text:"去开疆拓土"),
            .init(time:62,text:"你能做得好能做得来")]
        var r = Review(title:"单干能出结果\n为何还是留不住？", lines:lines,following:"自己做结果有，但留不住。")
        precondition(r.responses.count == 4 && r.aiCount == 0)
        precondition(r.responses[.parent]?.staying?.line == lines[2])
        precondition(r.responses[.beginner]?.leaving?.line == lines[0])
        precondition(r.checks.contains { $0.reason.contains("重复") && $0.line == lines[5] })
        precondition(r.checks.contains { $0.reason.contains("课堂互动") && $0.line == lines[3] })
        precondition(r.checks.first?.line == lines.last && r.checks.first!.reason.contains("留不住"))
        precondition(!Review(title:r.title,lines:lines).checks.contains { $0.reason.contains("留不住") })
        let contrast = Review(title:"卖产品还是卖情绪？\n实体老板为何缺战略",lines:lines)
        precondition(contrast.checks.contains { $0.reason.contains("情绪") && $0.line == lines[4] })
        let start = Review(title:"七年",lines:[.init(time:0,text:"为什么超七年呢？")])
        precondition(start.checks.first?.reason.contains("依赖上文") == true)
        let smalltalk = Review(title:"",lines:[.init(time:0,text:"没关系哈")])
        precondition(smalltalk.responses[.woman]?.staying == nil)
        func answer(_ i:Int) -> [String:Any] {
            ["leave":["line":i,"why":"课堂点名中断思路，保留回答即可"] as [String:Any],
             "stay":["line":4,"why":"我也在想顾客要的是什么"] as [String:Any],
             "share":["line":4,"why":"我想把这个问题发给合伙人","decision":"愿意"] as [String:Any]]
        }
        let good = try JSONSerialization.data(withJSONObject:["企业老板":answer(3),"家长":false] as [String:Any])
        r.apply(good)
        precondition(r.aiCount == 1 && r.responses[.owner]?.leaving?.line == lines[3])
        precondition(r.responses[.owner]?.wouldShare == true && r.responses[.owner]?.sharing?.line == lines[4])
        precondition(r.responses[.parent]?.usedAI == false)
        var filler = Review(title:"", lines:[.init(time:0,text:"大家知道吗？"), .init(time:2,text:"请举手")])
        filler.apply(try JSONSerialization.data(withJSONObject:["家长":answer(0)]))
        precondition(filler.aiCount == 0)
        let split = Review(title:"卖产品还是卖情绪？",lines:[
            .init(time:0,text:"有没有市场战略"), .init(time:35,text:"你卖产品还是卖产品的功能"),
            .init(time:38,text:"还是卖产品背后的"), .init(time:41,text:"情绪价值")])
        precondition(split.checks.contains { $0.line.time == 35 && $0.reason.contains("情绪") })
        let separateOptions = Review(title:"卖产品还是卖情绪？",lines:[
            .init(time:1,text:"我就是卖产品"), .init(time:35.45,text:"你是卖产品还是"),
            .init(time:36.89,text:"卖产品的功能"), .init(time:39.35,text:"还是卖产品背后的"), .init(time:41.17,text:"情绪价值")])
        precondition(separateOptions.checks.first?.line.time == 35.45)
        let established = Review(title:"高考还是专业特长？\n懂比爱更重要",lines:[
            .init(time:0,text:"是不是这个孩子"), .init(time:1.2,text:"不应该去走高考"),
            .init(time:7,text:"走专业特长"), .init(time:90,text:"懂比爱更重要")])
        precondition(!established.checks.contains { $0.reason.contains("更重要") })
        let reused = Review(title:"", lines:lines, repeatedSource:5)
        precondition(reused.checks.filter { $0.line == lines[5] }.count == 1)
        precondition(reused.checks.contains { $0.reason.contains("开场的原声") && $0.line == lines[5] })
        let delayed = Review(title:"测试",lines:[.init(time:3.4,text:"先看这个例子")])
        precondition(delayed.checks.first?.reason.contains("前 3 秒") == true)
        var long = Review(title:"样例",lines:(0..<1000).map { .init(time:Double($0),text:"第\($0)句") })
        precondition(long.samples.count == 40 && Set(long.samples).count == 40)
        precondition(long.samples.first == 0 && long.samples.last == 999)
        let skipped = (0..<1000).first { !long.samples.contains($0) }!
        let bad: [String:Any] = ["leave":["line":skipped,"why":"不能引用抽样之外的句子"] as [String:Any],
                                 "stay":["line":9999,"why":"不能使用越界行号"] as [String:Any],
                                 "share":["line":3,"why":"转发概率是95%","decision":"愿意"] as [String:Any]]
        long.apply(try JSONSerialization.data(withJSONObject:["国学初学者":bad]))
        long.apply(Data("broken response".utf8))
        precondition(long.aiCount == 0 && long.responses.count == 4)
        precondition(JSONSerialization.isValidJSONObject(long.schema))
        print("PASS audience perspectives, missing source, delayed prompt, repeat, skipped lines, invalid model and ungrounded metrics")
    }
}
