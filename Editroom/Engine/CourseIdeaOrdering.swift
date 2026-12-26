import Foundation

/// Keep checkpoint indices stable. Only the order of dispatch changes.
enum CourseIdeaOrdering {
    typealias Idea = CourseWorkPlanner.Idea

    /// A single ASR row can cover several different claims. Preserve punctuation
    /// (including decimal points), qualifications, quote roles and new context.
    static func isDuplicate(_ item:Idea, in ideas:[Idea]) -> Bool {
        guard let ids = item.anchors, ids.count == 3 else { return false }
        let value = item.value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty else { return false }
        let paragraphs = Set(item.paragraphs)
        return ideas.contains { old in
            old.anchors == ids && old.value.trimmingCharacters(in:.whitespacesAndNewlines) == value &&
                paragraphs.isSubset(of:Set(old.paragraphs))
        }
    }

    /// Preserve GPT's chapter-local priority while alternating chapters. An
    /// opening or two source sentences shared with a prior idea only delay it.
    static func indices(_ ideas:[Idea], chapters:[Range<Int>]) -> [Int] {
        var primary = [[Int]](repeating:[],count:chapters.count)
        var related = primary
        var unknown = [Int]()
        var openings = Set<Int>()
        var evidence = Set<Set<Int>>()
        for (i,idea) in ideas.enumerated() {
            // Body identifies the subject even when the hook comes from afar.
            guard let ids = idea.anchors, ids.count == 3,
                  let chapter = chapters.firstIndex(where:{ $0.contains(ids[1]) }) else {
                unknown.append(i)
                continue
            }
            let pairs = [Set([ids[0],ids[1]]),Set([ids[0],ids[2]]),Set([ids[1],ids[2]])]
                .filter { $0.count == 2 }
            let overlap = !openings.insert(ids[0]).inserted || !evidence.isDisjoint(with:pairs)
            evidence.formUnion(pairs)
            if overlap { related[chapter].append(i) }
            else { primary[chapter].append(i) }
        }
        var order = [Int]()
        order.reserveCapacity(ideas.count)
        for groups in [primary,related] {
            var active = groups.indices.filter { !groups[$0].isEmpty }
            var round = 0
            while !active.isEmpty {
                for chapter in active { order.append(groups[chapter][round]) }
                round += 1
                active.removeAll { groups[$0].count <= round }
            }
        }
        return order + unknown
    }
}
