import SwiftUI

enum CourseReaderMode {
    case fullText, pending, includingCompleted

    var showsRecommendations: Bool { self != .fullText }
}

struct CoursePickList {
    let pending: [CourseRecommendation]
    let visible: [CourseRecommendation]
    let completedCount: Int
    let finished: [CourseRecommendation]

    init(_ picks: [CourseRecommendation], sentences: [CourseReviewSentence],
         completed: Set<String>, mode: CourseReaderMode) {
        var done = [CourseRecommendation]()
        var remaining = [CourseRecommendation]()
        for pick in picks {
            guard let time = pick.time(in: sentences) else { continue }
            if CourseTopics.matchingRange(time,in:completed) != nil {
                done.append(pick)
            } else if pick.isReady(in:sentences) {
                remaining.append(pick)
            }
        }
        pending = remaining
        finished = done
        completedCount = done.count
        visible = mode == .includingCompleted ? done : remaining
    }

    var summary: String { "推荐选题 \(pending.count) · 已剪辑 \(completedCount)" }
}

struct CourseReaderFilters: View {
    let mode: CourseReaderMode
    let count: Int?
    let completedCount: Int
    let select: (CourseReaderMode) -> Void

    var body: some View {
        HStack(spacing: 6) {
            filterButton("全文", active: !mode.showsRecommendations, target: .fullText)
            filterButton("推荐选题", count: count, active: mode == .pending, target: .pending)
            filterButton("已剪辑", count: completedCount, active: mode == .includingCompleted, target: .includingCompleted)
        }
        .fixedSize()
    }

    private func filterButton(_ title: String, count: Int? = nil, active: Bool, target: CourseReaderMode) -> some View {
        Button {
            if target != mode { select(target) }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                if let count { Text("\(count)").monospacedDigit() }
            }
            .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 11).padding(.vertical, 5)
            .foregroundStyle(active ? Theme.onText : Theme.text)
            .background(active ? Theme.text : Theme.raised, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityLabel(title)
        #if CONTINUITY_TEST
        .trialTarget(title)
        #endif
        .accessibilityValue(count.map { String($0) } ?? "").accessibilityAddTraits(active ? .isSelected : [])
    }
}
