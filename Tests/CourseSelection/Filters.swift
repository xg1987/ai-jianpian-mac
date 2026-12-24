import SwiftUI

// Exercise the actual SwiftUI button actions in a private, offscreen window.
@main
struct Filters {
    @MainActor static func main() {
        _ = NSApplication.shared
        let sentences = (0..<25).map { i in
            CourseReviewSentence(paragraph: i, start: Double(i*30), end: Double(i*30+28), text: "孩子的选择谁负责？如何分清经营方式？这里有一个完整的课堂实例，通过具体做法说明这个问题。")
        }
        let review = CourseAudienceReview(theme:"其他",audience:"家长",motive:"动机",opening:"开场",risk:"风险",takeaway:"收获",
                                          line:0,riskLine:0,hook:18,empathy:18,insight:18,value:18,coherence:18,completeness:"完整")
        let picks = sentences.indices.map { i in
            CourseRecommendation(paragraph: i, first: i, last: i, title: "推荐\(i)", reason: "理由",audienceReview:review,trialPassed:true)
        }
        let keys = picks.map { CourseTopics.rangeKey($0.time(in: sentences)!) }
        var completed = Set(keys.prefix(17))
        var mode = CourseReaderMode.fullText
        var transitions = 0
        func list() -> CoursePickList {
            CoursePickList(picks, sentences: sentences, completed: completed, mode: mode)
        }
        func filters() -> CourseReaderFilters {
            CourseReaderFilters(mode: mode, count: list().pending.count, completedCount: list().completedCount) {
                mode = $0
                transitions += 1
            }
        }
        let view = NSHostingView(rootView: filters())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 52),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        NSApp.finishLaunching()
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func render() {
            view.rootView = filters()
            view.layoutSubtreeIfNeeded()
            window.setContentSize(view.fittingSize)
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        func press(_ title: String, _ expected: Int) {
            render()
            // Click inside each capsule, using its edge relative to the intrinsic width.
            let x: CGFloat = title == "全文" ? 22 : title == "推荐选题" ? 95 : view.bounds.width - 32
            let point = NSPoint(x: x, y: view.bounds.midY)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            guard list().visible.count == expected else {
                print(title, view.bounds, mode, list().visible.count, expected)
                exit(1)
            }
        }
        press("推荐选题", 8)
        for _ in 0..<10 {
            press("已剪辑", 17)
            precondition(list().visible == Array(picks.prefix(17)) && list().summary == "推荐选题 8 · 已剪辑 17")
            press("推荐选题", 8)
            precondition(list().visible == Array(picks.suffix(8)))
        }
        press("已剪辑", 17)
        let previous = transitions
        press("已剪辑", 17)
        precondition(transitions == previous)
        press("全文", 8)
        precondition(mode == .fullText)
        press("推荐选题", 8)
        completed = Set(keys)
        press("已剪辑", 25)
        press("推荐选题", 0)
        for ranges: Set<String> in [[], ["0-500"]] {
            completed = ranges
            precondition(list().visible == picks && list().completedCount == 0)
        }
        var other = picks[2]
        other.sourceOnly = true
        var missing = picks[3], failed = picks[4], stale = picks[5], weak = picks[6]
        missing.audienceReview = nil
        failed.trialFailure = "无法试剪"
        stale.trialPassed = nil
        weak.audienceReview = .init(theme:"其他",audience:"家长",motive:"动机",opening:"开场",risk:"风险",takeaway:"收获",
                                     line:0,riskLine:0,hook:15,empathy:16,insight:16,value:16,coherence:16,completeness:"完整")
        var incomplete = picks[7]
        incomplete.audienceReview = .init(theme:"其他",audience:"家长",motive:"动机",opening:"开场",risk:"风险",takeaway:"收获",
                                          line:0,riskLine:0,hook:20,empathy:20,insight:20,value:20,coherence:10,completeness:"问题未回答")
        let mixed = CoursePickList([picks[0], picks[1], other, missing, failed, stale, weak, incomplete], sentences: sentences,
                                   completed: [keys[0]], mode: .includingCompleted)
        precondition(mixed.pending == [picks[1],weak] && mixed.visible == [picks[0]])
        precondition(mixed.summary == "推荐选题 2 · 已剪辑 1")
        print("PASS: 10 tab cycles, full text, completed, alternatives, missing, failed, stale and incomplete 90 hidden, complete 79 visible")
    }
}
