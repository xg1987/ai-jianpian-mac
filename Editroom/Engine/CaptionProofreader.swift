import Foundation

/// Caption review uses the same acoustic and semantic gates as the course reader.
/// Limit context to visible, unedited words. Preserve indices for a timing-safe merge.
struct CaptionProofreader {
    static func scoped(_ input:Transcript, visible:Set<Double>, locked:Set<Double>) -> Transcript {
        var copy = input
        for i in input.words.indices {
            let start = input.words[i].start
            if !visible.contains(start) || locked.contains(start) { copy.words[i].text = ""; copy.words[i].originalSpelling = nil }
        }
        return copy
    }

    static func merged(_ edited:Transcript, into source:Transcript) throws -> Transcript {
        guard edited.words.count == source.words.count else { throw MCPToolError("字幕已变化，未应用复核。") }
        var output = source
        for i in edited.words.indices {
            let word = edited.words[i], prior = source.words[i]
            guard word.text != prior.text, !word.text.isEmpty || word.originalSpelling != nil else { continue }
            guard word.start == prior.start, word.end == prior.end, (word.originalSpelling ?? word.text) == (prior.originalSpelling ?? prior.text),
                  !word.text.contains(where: \.isNewline) else {
                throw MCPToolError("字幕或时码已变化，未应用复核。")
            }
            output.words[i] = word
        }
        return output
    }
}
