import SwiftUI

/// Full text always returns to the pending list. Showing completed cuts is local to the list.
enum CourseReaderMode {
    case fullText, pending, includingCompleted

    var showsRecommendations: Bool { self != .fullText }
    var toggled: Self { self == .includingCompleted ? .pending : .includingCompleted }
}

struct CoursePickList {
    let pending: [CourseRecommendation]
    let visible: [CourseRecommendation]
    let completedCount: Int
    let alternativeCount: Int
    let ready: [CourseRecommendation]
    let review: [CourseRecommendation]
    let finished: [CourseRecommendation]

    init(_ picks: [CourseRecommendation], sentences: [CourseReviewSentence],
         completed: Set<String>, mode: CourseReaderMode) {
        var all = [CourseRecommendation]()
        var remaining = [CourseRecommendation]()
        for pick in picks {
            guard let time = pick.time(in: sentences) else { continue }
            all.append(pick)
            if CourseTopics.matchingRange(time,in:completed) == nil { remaining.append(pick) }
        }
        pending = remaining
        ready = remaining.filter { $0.reviewIssue(in:sentences) == nil }
        review = remaining.filter { $0.reviewIssue(in:sentences) != nil }
        let ids = Set(remaining.map(\.id))
        finished = all.filter { !ids.contains($0.id) }
        completedCount = all.count - remaining.count
        alternativeCount = remaining.filter(\.isSourceAlternative).count
        visible = mode == .includingCompleted ? all : remaining
    }

    var summary: String {
        let base = "待剪 \(pending.count - alternativeCount) · 原话备选 \(alternativeCount)"
        return visible.count > pending.count ? base + " · 已剪 \(completedCount)" : base
    }
}

struct CourseReaderFilters: View {
    let mode: CourseReaderMode
    let count: Int?
    let hasCompleted: Bool
    let select: (CourseReaderMode) -> Void

    var body: some View {
        HStack(spacing: 6) {
            filterButton("全文", active: !mode.showsRecommendations, target: .fullText)
            filterButton("只看推荐", count: count, active: mode.showsRecommendations,
                         target: mode.showsRecommendations ? mode : .pending)
            if mode.showsRecommendations && hasCompleted {
                let showing = mode == .includingCompleted
                filterButton(showing ? "隐藏已剪" : "显示已剪", active: showing, target: mode.toggled)
            }
        }
        .fixedSize()
    }

    private func filterButton(_ title: String, count: Int? = nil, active: Bool, target: CourseReaderMode) -> some View {
        Button {
            // A highlighted toggle still has a different destination.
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
