import SwiftUI

// Exercise the actual SwiftUI button actions in a private, offscreen window.
@main
struct Filters {
    @MainActor static func main() {
        _ = NSApplication.shared
        let sentences = (0..<25).map { i in
            CourseReviewSentence(paragraph: i, start: Double(i), end: Double(i + 1), text: "课堂原话。")
        }
        let picks = sentences.indices.map { i in
            CourseRecommendation(paragraph: i, first: i, last: i, title: "推荐\(i)", reason: "理由")
        }
        let keys = picks.map { CourseTopics.rangeKey($0.time(in: sentences)!) }
        var completed = Set(keys.prefix(17))
        var mode = CourseReaderMode.fullText
        var transitions = 0
        func list() -> CoursePickList {
            CoursePickList(picks, sentences: sentences, completed: completed, mode: mode)
        }
        func filters() -> CourseReaderFilters {
            CourseReaderFilters(mode: mode, count: list().visible.count, hasCompleted: list().completedCount > 0) {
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
            let x: CGFloat = title == "全文" ? 22 : title == "只看推荐" ? 95 : view.bounds.width - 32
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
        press("只看推荐", 8)
        for _ in 0..<10 {
            press("显示已剪", 25)
            precondition(list().visible == picks && list().summary == "待剪 8 · 原话备选 0 · 已剪 17")
            press("隐藏已剪", 8)
            precondition(list().visible == Array(picks.suffix(8)))
        }
        press("显示已剪", 25)
        let previous = transitions
        press("只看推荐", 25)
        precondition(transitions == previous)
        press("全文", 8)
        precondition(mode == .fullText)
        press("只看推荐", 8)
        completed = Set(keys)
        press("显示已剪", 25)
        press("隐藏已剪", 0)
        for ranges: Set<String> in [[], ["0-500"]] {
            completed = ranges
            precondition(list().visible == picks && list().completedCount == 0)
        }
        var other = picks[2]
        other.sourceOnly = true
        let mixed = CoursePickList([picks[0], picks[1], other], sentences: sentences,
                                   completed: [keys[0]], mode: .includingCompleted)
        precondition(mixed.ready.isEmpty && mixed.review.count == 2 && mixed.finished == [picks[0]])
        precondition(mixed.summary == "待剪 1 · 原话备选 1 · 已剪 1")
        print("PASS: 10 show/hide cycles, active tab, full text reset, all/none/overlap, alternative counts")
    }
}
