import Foundation

@MainActor
enum CourseOrderingTests {
    static func run() throws {
        typealias Order = CourseIdeaOrdering
        typealias Idea = CourseWorkPlanner.Idea
        let chapters = [0..<10,10..<20,20..<30]
        let base = Idea(value:"3.5天才可采茶",paragraphs:[0,1],anchors:[1,1,2])
        let duplicate = Idea(value:" 3.5天才可采茶\n",paragraphs:[1,0],anchors:[1,1,2])
        let distinct = [
            Idea(value:"35天才可采茶",paragraphs:[0,1],anchors:[1,1,2]),
            Idea(value:"3.5天仍不可采茶",paragraphs:[0,1],anchors:[1,1,2]),
            Idea(value:base.value,paragraphs:[0,1],anchors:[2,1,1]),
            Idea(value:base.value,paragraphs:[0,1,4],anchors:[1,1,2]),
            Idea(value:base.value,paragraphs:[0,1],anchors:nil)
        ]
        try WorkTests.check(Order.isDuplicate(duplicate,in:[base]) &&
            !distinct.contains(where:{ Order.isDuplicate($0,in:[base]) }),
            "changed meaning, source or additional context lost during discovery")

        let ideas = [
            base,
            distinct[1], // same evidence, different claim
            Idea(value:"第二个角度",paragraphs:[0],anchors:[7,8,9]),
            Idea(value:"远处的提问",paragraphs:[0,2],anchors:[4,15,16]),
            Idea(value:"另一种提问",paragraphs:[2],anchors:[17,16,15]),
            Idea(value:"新案例",paragraphs:[3],anchors:[23,23,23]),
            Idea(value:"相同首句",paragraphs:[0],anchors:[1,5,6]),
            distinct[4]
        ]
        let order = Order.indices(ideas,chapters:chapters)
        try WorkTests.check(order == [0,3,5,2,1,4,6,7] &&
            Order.indices([],chapters:chapters).isEmpty &&
            Order.indices(ideas,chapters:[]) == Array(ideas.indices),
            "chapter interleaving, shared roles or unanchored fallback")

        let long = (0..<250).map { Idea(value:"方向\($0)",paragraphs:[$0],anchors:[$0,$0,$0]) }
        let ranges = stride(from:0,to:250,by:25).map { $0..<$0+25 }
        let priority = Order.indices(long,chapters:ranges)
        let resumed = priority.filter { $0 >= 5 && $0 != 18 }
        try WorkTests.check(priority.prefix(10).elementsEqual(ranges.map(\.lowerBound)) &&
            priority.sorted() == Array(long.indices) && priority == Order.indices(long,chapters:ranges) &&
            resumed.sorted() == long.indices.filter { $0 >= 5 && $0 != 18 },
            "unstable, missing or renumbered tasks across resume")
        print("PASS conservative idea deduplication, chapter priority and complete stable indices")
    }
}
