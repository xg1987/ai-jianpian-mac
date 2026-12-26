import Foundation
import NaturalLanguage

/// The caption track: one per sequence, above the video tracks. Its captions aren't stored; they're read
/// from what's said in each captioned clip (its file's transcript), so they follow every trim, cut and
/// move of the clip they come from.
struct ManualCue: Codable, Hashable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
}

struct SavedCaptionTrack: Codable, Hashable, Identifiable {
    var id = UUID()
    var track: CaptionTrack
    var fixes: [UUID: [CaptionFix]]?
}

struct CaptionTrack: Codable, Hashable {
    var recognition: [UUID: Transcript]?
    var translations: [UUID: [String: String]]?
    var manual: [ManualCue]?
    // Keys are local to this recognition pass. Fractions follow the cue through moves and retiming.
    var divisions: [String: Double]?
    var dividedText: [String: String]?
    /// User-set display start offset and display length in timeline seconds, independent of spoken word timing.
    var displayStarts: [String: Double]?
    var displayLengths: [String: Double]?
    var refineChinese: Bool?
    var hidden = false
    var style = CaptionStyle()
}

/// How every caption looks. One style for the whole track.
struct CaptionStyle: Codable, Hashable {
    var fontName: String?
    /// Point size relative to a 1080px frame's shorter side.
    var size: Double = 64
    /// Where the captions sit, as a fraction down the frame (their middle).
    var y: Double = 0.78
    /// The word being said lights up.
    var highlight = true
    var textColor = RGBA.white
    var highlightColor = RGBA(r: 1, g: 0.84, b: 0.25, a: 1)
    /// A dark edge around the letters, so they read over anything.
    var outline = true
    var outlineColor = RGBA.black

    static let classroomDefault: CaptionStyle = {
        var style = CaptionStyle()
        style.size = 79
        style.y = 0.854
        style.textColor = .black
        style.outlineColor = .white
        style.highlightColor = RGBA(r: 0.477, g: 0.505, b: 1, a: 1)
        return style
    }()

    static let sizeRange = 28.0...140.0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptionStyle()
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName)
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? d.y
        highlight = try c.decodeIfPresent(Bool.self, forKey: .highlight) ?? d.highlight
        textColor = try c.decodeIfPresent(RGBA.self, forKey: .textColor) ?? d.textColor
        highlightColor = try c.decodeIfPresent(RGBA.self, forKey: .highlightColor) ?? d.highlightColor
        outline = try c.decodeIfPresent(Bool.self, forKey: .outline) ?? d.outline
        outlineColor = try c.decodeIfPresent(RGBA.self, forKey: .outlineColor) ?? d.outlineColor
    }
}

/// A change to one word of a file's transcript, made on a caption: new text, or "" to leave it out.
/// Kept by file, so a fix shows wherever that file is used.
struct CaptionFix: Codable, Hashable {
    /// The word's start in the file, which identifies it.
    var start: Double
    var text: String
    /// Joined to the word before: its time goes to that word, whose text says them both.
    var merged: Bool?
}

/// One caption: a few words shown together.
struct CaptionBlock: Hashable, Identifiable {
    struct Word: Hashable {
        /// Timeline times.
        var start: Double
        var end: Double
        var text: String
        /// The word's start in its file, for fixes.
        var source: Double
        /// The words in the file it stands for (more than one when a retyped caption has new words).
        var covers: [Double]
        /// Original timeline ranges for a merged correction with one timed token per Han character.
        var hanTimes: [Range<Double>]?
    }

    /// The clip it comes from and its first word's time in the file: steady through trims and moves.
    var passID: UUID?
    var row = 0
    var pieceKey: String?
    var localKey: String { pieceKey ?? "\(clipID.uuidString)@\(Int((words.first?.source ?? 0) * 1000))" }
    var id: String { (passID?.uuidString ?? "") + localKey }
    var clipID: UUID
    var assetID: UUID
    var start: Double
    var end: Double
    var words: [Word]
    var translation: String?
    /// An edit on a partially used phrase must not replace its complete source correction.
    var clippedMerge = false
    var occurrenceKey: String {
        let tail = words.last?.covers.last ?? words.last?.source ?? 0
        return localKey + "#" + String(Int((tail * 1000).rounded()))
    }

    var text: String {
        var text = ""
        for w in words {
            if ChineseCaptions.needsSpace(text, w.text) { text += " " }
            text += w.text
        }
        return text
    }

    /// The words in the file the caption stands for, in order.
    var covered: [Double] {
        var out: [Double] = []
        for w in words { for c in w.covers where out.last != c && !out.contains(c) { out.append(c) } }
        return out
    }
}

enum ChineseCaptions {
    static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) || (0x20000...0x323AF).contains($0.value) }
    }

    static func numericSeparator(_ before:Character?, _ after:Character?) -> Bool {
        guard let before, let after else { return false }
        return before.isNumber && after.isNumber && !isHan(before) && !isHan(after)
    }

    static func needsSpace(_ left: String, _ right: String) -> Bool {
        guard let l = left.last, let r = right.first else { return false }
        return !isHan(l) && !isHan(r) && !"，。！？、；：”）》".contains(r) && !"“（《".contains(l)
    }

    // Change a character only with its corroborating context (equal UTF-16 length); keep every original time.
    private static let rules: [(NSRegularExpression, String)] = [
        ("(?<=第几)[则祖](?=[一二三四五六七八九十0-9]+组)", "组"),
        ("美(?=堂课)", "每"),
        ("(?<=每堂)客", "课"),
        ("(?<=[一二三四五六七八九十])左(?=先举.{0,5}[一二三四五六七八九十]组)", "组"),
        ("(?<=代一)[尘晨辰成城]", "宸"),
        ("(?<=一)[尘晨辰成城](?=老师|讲|说)", "宸"),
        ("天童(?=星|化|坐|在|应该|宫|是)|(?<=子女是|夫妻是|命宫是|主星是)天童", "天同"),
        ("生弱(?=的|小|庚金|甲木|八字|命)", "身弱"),
        ("(?<=小)更金|(?<=身弱的)更金", "庚金"),
        ("地卖(?=导引)", "地脉"),
        ("(?<=奇门遁甲的甲木)朵根金", "躲庚金"),
        ("(?<=地脉)倒引", "导引"),
        ("(?<=不)在(?=说|做|去|来|看|想|问|提|怕|管|理|纠结|内耗|焦虑)", "再"),
        ("(?<=不要)在(?=纠结|内耗|焦虑|害怕|犹豫|怀疑|等|拖|看|想|说|问)", "再"),
        ("因该", "应该"),
        ("即然", "既然"),
        ("一值", "一直"),
        ("事候", "时候"),
        ("好象", "好像"),
        ("以经", "已经"),
        ("必竟", "毕竟"),
        ("因伟", "因为"),
        ("所已", "所以"),
        ("在次", "再次"),
        ("在见", "再见"),
        ("在来", "再来"),
        ("启有此理", "岂有此理"),
        ("莫明其妙", "莫名其妙"),
        ("迫不急待", "迫不及待"),
        ("世外桃园", "世外桃源"),
        ("再接再励", "再接再厉"),
        ("一如继往", "一如既往"),
        ("心平气合", "心平气和"),
        ("浅移默化", "潜移默化"),
        ("顺其自燃", "顺其自然"),
        ("无微不致", "无微不至"),
        ("实是求是", "实事求是")
    ].compactMap { pattern, replacement in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, replacement) }
    }

    static func correct(_ words: inout [CaptionBlock.Word], protected: Set<Double>) {
        let original = words.map(\.text).joined()
        let text = NSMutableString(string: original)
        let range = NSRange(location: 0, length: text.length)
        var locked = IndexSet()
        if !protected.isEmpty {
            var offset = 0
            for word in words {
                let end = offset + word.text.utf16.count
                if protected.contains(word.source) { locked.insert(integersIn:offset..<end) }
                offset = end
            }
        }
        var changed = false
        for (regex, replacement) in rules {
            for m in regex.matches(in: original, range: range) {
                guard replacement.utf16.count == m.range.length,
                      !locked.intersects(integersIn:m.range.location..<NSMaxRange(m.range)) else { continue }
                text.replaceCharacters(in: m.range, with: replacement)
                changed = true
            }
        }
        guard changed else { return }
        var offset = 0
        for i in words.indices {
            let length = words[i].text.utf16.count
            if !protected.contains(words[i].source) { words[i].text = text.substring(with: NSRange(location: offset, length: length)) }
            offset += length
        }
    }

    // A direct address after a classroom prompt can start a quotation even
    // when the recognizer assigns the entire pause to its first character.
    // Split only BETWEEN source words. Never invent punctuation or move audio.
    static func dialogueBreak(before index: Int, in words: [CaptionBlock.Word]) -> Bool {
        guard index > 0, words.indices.contains(index), words[index].source != words[index-1].source,
              let first = words[index].text.first, "儿女孩妈爸老同小就".contains(first) else { return false }
        let right = words[index...].prefix(10).map(\.text).joined()
        let left = words[..<index].suffix(16).map(\.text).joined()
        if right.hasPrefix("就这种") && ["爸妈","父母","我妈","我爸"].contains(where:left.hasSuffix) { return true }
        if right.hasPrefix("妈") || right.hasPrefix("爸") {
            if left.range(of:#"(?:儿子|女儿|孩子)[，,]?你(?:要)?好好(?:学|学习|读书)$"#,options:.regularExpression) != nil { return true }
        }
        guard right.range(of: #"^(?:儿子|女儿|孩子|妈妈|爸爸|老师|同学们|小朋友)[，,：:]?(?:你|您|咱们|我|别|请|要|好好)"#,options:.regularExpression) != nil else { return false }
        return left.range(of: #"(?:大家|同学们|我们|你们|各位)(?:来|先)?(?:判断|想|听|看)(?:一下|一想|一听|一看)$|(?:他|她|我|妈妈|爸爸|家长|老师)(?:就|会|跟.{1,4})?说[：:]?$"#, options:.regularExpression) != nil
    }

    static func boundaries(_ words: [CaptionBlock.Word]) -> Set<Int> {
        let text = words.map(\.text).joined()
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        tokenizer.setLanguage(.simplifiedChinese)
        var ends = Set<Int>()
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
            ends.insert(r.upperBound.utf16Offset(in: text))
            return true
        }
        // Keep spoken quantities and common multi-character compounds together so phrases don't split mid-word.
        let noSplit = NSMutableIndexSet()
        let keepPattern = #"(?:[0-9０-９一二两三四五六七八九十百千半]+(?:分钟|秒钟|小时|个|组|天|年|秒|次)|第几组|不是|没有|因为|所以|但是|不过|如果|虽然|而且|其实|就是|那么|可以|应该|已经|一直|一定|一个|一种|这样|那样|什么|怎么|为什么|怎么样|自己|我们|你们|他们|大家|真正|关键|千万|不要|不会|不能)"#
        if let quantity = try? NSRegularExpression(pattern: keepPattern) {
            for m in quantity.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) where m.range.length > 1 {
                noSplit.add(in: NSRange(location: m.range.location + 1, length: m.range.length - 1))
            }
        }
        // Keep productive complements and suffixes attached even when the
        // tokenizer treats them as independent words. Only within one run.
        let range = NSRange(location:0,length:text.utf16.count)
        func bind(_ span:NSRange) {
            if span.length > 1 { noSplit.add(in:NSRange(location:span.location+1,length:span.length-1)) }
        }
        for pattern in [#"[0-9０-９]+(?:[:：][0-9０-９]+)+"#,
                        #"\p{Han}不(?:了|到|动|起|完|懂|开|下|住|进|出)\p{Han}{1,3}?(?=的话)"#,
                        #"\p{Han}(?:不[了到动起完懂开下住进出]|得[到动起完懂下住进出])"#,
                        #"\p{Han}(?:类|型|式)的"#, #"不太(?:建议|适合|可能|愿意|清楚)"#] {
            if let re = try? NSRegularExpression(pattern:pattern) {
                for m in re.matches(in:text,range:range) { bind(m.range) }
            }
        }
        // A determiner belongs with the following noun in the same speech
        // run. Prevent a break immediately before or after its classifier.
        if let det = try? NSRegularExpression(pattern:#"[这那](?:种|些|个|位|件|类|份|段|条|本|次)(?=\p{Han})"#) {
            for m in det.matches(in:text,range:range) {
                noSplit.add(in:NSRange(location:m.range.location+1,length:m.range.length))
            }
        }
        // Discover adjacent parallel clauses with the same verb and noun.
        // A list can wrap between entries, never at the repeated 的 + noun.
        var joins = Set<Int>()
        if let re = try? NSRegularExpression(pattern:#"(?=(\p{Han})\p{Han}{1,3}?(的\p{Han}{1,3}?)\1\p{Han}{1,3}?\2)"#) {
            for m in re.matches(in:text,range:range) {
                guard (m.range.location == 0 || ends.contains(m.range.location)),
                      ends.contains(NSMaxRange(m.range(at:2))), !joins.contains(m.range.location) else { continue }
                let verb = NSRegularExpression.escapedPattern(for:(text as NSString).substring(with:m.range(at:1)))
                let noun = NSRegularExpression.escapedPattern(for:(text as NSString).substring(with:m.range(at:2)))
                guard let entry = try? NSRegularExpression(pattern:verb + #"\p{Han}{1,3}?"# + noun) else { continue }
                var at = m.range.location
                while at < range.length, let hit = entry.firstMatch(in:text,options:.anchored,range:NSRange(location:at,length:range.length-at)) {
                    guard ends.contains(NSMaxRange(hit.range)) else { break }
                    bind(hit.range)
                    at = NSMaxRange(hit.range)
                    joins.insert(at)
                }
            }
        }
        var offset = 0
        var allowed = Set<Int>()
        for i in words.indices.dropLast() {
            offset += words[i].text.utf16.count
            guard !noSplit.contains(offset), let next = words[i + 1].text.first, !next.isPunctuation else { continue }
            if ends.contains(offset) || joins.contains(offset) || words[i].text.last?.isPunctuation == true { allowed.insert(i) }
        }
        return allowed
    }
}

extension Project {
    /// Clips whose speech is captioned: sound clips (a video's sound is its linked audio clip).
    var captionedClips: [Clip] {
        guard captions != nil else { return [] }
        return clips.filter { $0.captioned == true && $0.kind == .audio && $0.playsSource && !$0.playsBackwards }
    }

    /// The sound clips that captioning these clips means: each one's own sound, or its linked sound.
    func captionTargets(_ ids: Set<UUID>) -> Set<UUID> {
        let group = linked(ids)
        return Set(clips.filter { group.contains($0.id) && $0.kind == .audio && $0.playsSource }.map(\.id))
    }

    /// With nothing picked: the sound of clips from video files (people on camera), and of any track
    /// something ducks under (a voiceover). Music on its own track is left alone.
    var defaultCaptionTargets: Set<UUID> {
        let voices = Set(audioTracks.compactMap(\.duckUnder))
        return Set(clips.filter { c in
            guard c.kind == .audio, c.playsSource, let a = asset(c.assetID) else { return false }
            return a.kind == .video || voices.contains(c.trackID)
        }.map(\.id))
    }

    var captionRowCount: Int { (captions == nil ? 0 : 1) + (savedCaptionTracks?.count ?? 0) }

    mutating func retainCaptionPass() {
        guard let current = captions else { return }
        let pass = SavedCaptionTrack(track: current, fixes: captionFixes)
        savedCaptionTracks = (savedCaptionTracks ?? []) + [pass]
        for i in clips.indices where clips[i].captioned == true {
            clips[i].savedCaptionPasses = (clips[i].savedCaptionPasses ?? []).union([pass.id])
            clips[i].captioned = nil
        }
        captions = nil
        captionFixes = nil
    }

    func captionProject(for pass: SavedCaptionTrack) -> Project {
        var copy = self
        copy.captions = pass.track
        copy.captionFixes = pass.fixes
        copy.savedCaptionTracks = nil
        for i in copy.clips.indices {
            copy.clips[i].captioned = copy.clips[i].savedCaptionPasses?.contains(pass.id) == true
        }
        return copy
    }

    /// Turns captions on for these sound clips, making the caption track if there isn't one.
    mutating func addCaptions(_ ids: Set<UUID>, initialStyle: CaptionStyle? = nil) {
        if captions == nil {
            var track = CaptionTrack()
            if let initialStyle { track.style = initialStyle }
            captions = track
        }
        for i in clips.indices where ids.contains(clips[i].id) { clips[i].captioned = true }
    }

    /// Recognition is explicit: deleted words in these source ranges may be shown again.
    /// Empty continuation records belong to a retyped phrase and must stay merged.
    mutating func restoreDeletedCaptionWords(for selected: Set<UUID>, transcripts: [UUID: Transcript]) {
        // A cleared occurrence is local to this clip, unlike a deleted source word.
        if let overrides = captions?.dividedText {
            let prefixes = selected.map { $0.uuidString + "@" }
            captions?.dividedText = overrides.filter { key, value in
                !value.isEmpty || !key.contains("#") || !prefixes.contains(where: key.hasPrefix)
            }
        }
        guard var fixes = captionFixes else { return }
        for (assetID, transcript) in transcripts {
            guard var entries = fixes[assetID] else { continue }
            let ranges = clips.filter { selected.contains($0.id) && $0.assetID == assetID }
                .map { $0.sourceStart..<($0.sourceStart + $0.sourceLength) }
            let starts = Set(transcript.words.lazy.filter { word in
                ranges.contains { $0.contains((word.start + word.end) / 2) }
            }.map(\.start))
            entries.removeAll { $0.text.isEmpty && $0.merged != true && starts.contains($0.start) }
            fixes[assetID] = entries.isEmpty ? nil : entries
        }
        captionFixes = fixes.isEmpty ? nil : fixes
    }

    /// Turns captions off for these clips; the track goes when nothing's captioned any more. Words fixed or
    /// left out in a file no captioned clip uses any more go too, so captioning it again starts afresh.
    mutating func removeCaptions(_ ids: Set<UUID>) {
        for i in clips.indices where ids.contains(clips[i].id) { clips[i].captioned = nil }
        if !clips.contains(where: { $0.captioned == true }) && captions?.manual?.isEmpty != false { return removeCaptionTrack() }
        let still = Set(clips.filter { $0.captioned == true }.compactMap(\.assetID))
        captionFixes = captionFixes?.filter { still.contains($0.key) }
        if captionFixes?.isEmpty == true { captionFixes = nil }
    }

    /// A new selection discards timeline layout, but spelling corrections belong to
    /// the source asset. Explicit deletion still clears the entire caption track.
    mutating func removeCaptionTrack(preservingCorrectionsFor source: UUID? = nil) {
        let kept = source.flatMap { id in captionFixes?[id].map { [id:$0] } }
        savedCaptionTracks = nil
        for i in clips.indices { clips[i].savedCaptionPasses = nil }
        captions = nil
        captionFixes = kept
        for i in clips.indices { clips[i].captioned = nil }
    }

    mutating func setCaptionLength(_ block: CaptionBlock, seconds: Double) {
        if let pass = block.passID {
            guard let i = savedCaptionTracks?.firstIndex(where: { $0.id == pass }) else { return }
            if savedCaptionTracks?[i].track.displayLengths == nil { savedCaptionTracks?[i].track.displayLengths = [:] }
            savedCaptionTracks?[i].track.displayLengths?[block.localKey] = seconds
        } else {
            if captions?.displayLengths == nil { captions?.displayLengths = [:] }
            captions?.displayLengths?[block.localKey] = seconds
        }
    }

    mutating func setCaptionRange(_ block: CaptionBlock, startOffset: Double, length: Double) {
        if let pass = block.passID {
            guard let i = savedCaptionTracks?.firstIndex(where: { $0.id == pass }) else { return }
            if savedCaptionTracks?[i].track.displayStarts == nil { savedCaptionTracks?[i].track.displayStarts = [:] }
            if savedCaptionTracks?[i].track.displayLengths == nil { savedCaptionTracks?[i].track.displayLengths = [:] }
            savedCaptionTracks?[i].track.displayStarts?[block.localKey] = startOffset
            savedCaptionTracks?[i].track.displayLengths?[block.localKey] = length
        } else {
            if captions?.displayStarts == nil { captions?.displayStarts = [:] }
            if captions?.displayLengths == nil { captions?.displayLengths = [:] }
            captions?.displayStarts?[block.localKey] = startOffset
            captions?.displayLengths?[block.localKey] = length
        }
    }

    mutating func divideCaption(_ block: CaptionBlock, at time: Double) {
        let fraction = (time - block.start) / (block.end - block.start)
        guard fraction > 0, fraction < 1 else { return }
        if let pass = block.passID {
            guard let i = savedCaptionTracks?.firstIndex(where: { $0.id == pass }) else { return }
            if savedCaptionTracks?[i].track.divisions == nil { savedCaptionTracks?[i].track.divisions = [:] }
            savedCaptionTracks?[i].track.divisions?[block.localKey] = fraction
        } else {
            if captions?.divisions == nil { captions?.divisions = [:] }
            captions?.divisions?[block.localKey] = fraction
        }
    }

    /// Sets what a caption says. As many words as were said replace them one for one; otherwise the first
    /// word takes the whole text and the rest join it, so the caption keeps its time and the new words share
    /// it out. Empty text leaves them all out.
    mutating func setCaptionText(_ block: CaptionBlock, to text: String) {
        if let passID = block.passID, let i = savedCaptionTracks?.firstIndex(where: { $0.id == passID }),
           let pass = savedCaptionTracks?[i] {
            var copy = captionProject(for: pass)
            var local = block
            local.passID = nil
            copy.setCaptionText(local, to: text)
            savedCaptionTracks?[i].fixes = copy.captionFixes
            if let updated = copy.captions { savedCaptionTracks?[i].track = updated }
            return
        }
        if let key = block.pieceKey {
            if captions?.dividedText == nil { captions?.dividedText = [:] }
            captions?.dividedText?[key] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return
        }
        if let idx = captions?.manual?.firstIndex(where: { $0.id == block.clipID }) {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { captions?.manual?.remove(at: idx) }
            else { captions?.manual?[idx].text = text }
            return
        }
        let said = block.covered
        // Source fixes are shared by every use of a recording. A repeated hook or a
        // fragment of a joined correction needs its own override, keyed by both ends.
        let repeated = captionedClips.contains { c in
            c.id != block.clipID && c.assetID == block.assetID &&
                said.contains { $0 >= c.sourceStart && $0 < c.sourceStart + c.sourceLength }
        }
        if block.clippedMerge || repeated || captions?.dividedText?[block.occurrenceKey] != nil {
            if captions?.dividedText == nil { captions?.dividedText = [:] }
            captions?.dividedText?[block.occurrenceKey] = text.trimmingCharacters(in:.whitespacesAndNewlines)
            return
        }
        var new = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if new.count == 1, text.contains(where: ChineseCaptions.isHan), block.words.count == said.count,
           text.count == block.words.reduce(0, { $0 + $1.text.count }) {
            var remaining = text[...]
            new = block.words.map { w in
                let part = remaining.prefix(w.text.count)
                remaining = remaining.dropFirst(part.count)
                return String(part)
            }
        }
        var fixes = captionFixes?[block.assetID] ?? []
        func set(_ source: Double, _ t: String, merged: Bool = false) {
            fixes.removeAll { abs($0.start - source) < 0.0005 }
            fixes.append(CaptionFix(start: source, text: t, merged: merged ? true : nil))
        }
        if new.isEmpty {
            for source in said { set(source, "") }
        } else if new.count == said.count {
            // Every word set, so words an earlier edit left out or joined come back.
            for (source, t) in zip(said, new) { set(source, t) }
        } else {
            for (i, source) in said.enumerated() { set(source, i == 0 ? new.joined(separator: " ") : "", merged: i > 0) }
        }
        if captionFixes == nil { captionFixes = [:] }
        captionFixes?[block.assetID] = fixes.sorted { $0.start < $1.start }
    }
}

/// Lays out the captions: each captioned clip's words, where they're said on the timeline, in short
/// phrases that read at a glance.
enum CaptionLayout {
    /// Longest phrase, in characters, and longest time on screen.
    static let maxChars = 26
    static let chineseMaxChars = 16
    static let maxSeconds = 2.6
    /// A pause this long starts a new caption.
    static let pause = 0.5
    static let chinesePause = 0.32

    static func allRows(_ project: Project, transcript: (MediaAsset) -> Transcript?) -> [CaptionBlock] {
        var out = blocks(project, transcript: transcript)
        for (index, pass) in (project.savedCaptionTracks ?? []).reversed().enumerated() {
            var row = blocks(project.captionProject(for: pass), transcript: transcript)
            for i in row.indices { row[i].passID = pass.id; row[i].row = index + 1 }
            out += row
        }
        return out
    }

    static func blocks(_ project: Project, transcript: (MediaAsset) -> Transcript?) -> [CaptionBlock] {
        var out: [CaptionBlock] = []
        for clip in continuousSources(project.captionedClips) {
            guard let asset = project.asset(clip.assetID), let script = project.captions?.recognition?[asset.id] ?? transcript(asset), !script.isEmpty else { continue }
            out += blocks(for: clip, asset: asset, words: script.words, refine: project.captions?.refineChinese != false, fixes: project.captionFixes?[asset.id] ?? [],
                          boundary:project.courseSelection?.captionBoundary(for:clip,fps:project.fps))
        }
        for cue in project.captions?.manual ?? [] where cue.start < project.duration {
            let end = min(cue.end,project.duration)
            guard end > cue.start else { continue }
            let word = CaptionBlock.Word(start: cue.start,end: end,text: cue.text,source: cue.start,covers: [])
            out.append(CaptionBlock(clipID: cue.id,assetID: cue.id,start: cue.start,end: end,words: [word]))
        }
        for i in out.indices {
            let block = out[i]
            out[i].translation = project.captions?.translations?[block.assetID]?[block.text]
        }
        out.sort { $0.start < $1.start }
        // Overlapping speech (two people at once): each caption gives way to the next.
        for i in out.indices.dropLast() where out[i].end > out[i + 1].start {
            out[i].end = max(out[i].start + 0.05, out[i + 1].start)
        }
        guard let track = project.captions,
              track.divisions?.isEmpty == false || track.dividedText?.isEmpty == false ||
              track.displayStarts?.isEmpty == false || track.displayLengths?.isEmpty == false else { return out }
        var visible = out.flatMap { divided($0, track: track, limit: project.duration) }
        // An erased split piece leaves real space before the next visible caption.
        for i in visible.indices.dropLast() where visible[i + 1].start > visible[i].start {
            visible[i].end = min(visible[i].end, visible[i + 1].start)
        }
        return visible
    }

    // A blade cut in an audio item keeps its caption phrasing while the two halves still
    // play contiguous source audio. An actual gap, move or change of speed ends the run.
    static func continuousSources(_ clips: [Clip]) -> [Clip] {
        guard clips.contains(where: { $0.captionGroup != nil }) else { return clips }
        let groups = Dictionary(grouping: clips, by: { $0.captionGroup ?? $0.id })
        return groups.values.flatMap { fragments -> [Clip] in
            var runs: [Clip] = []
            for clip in fragments.sorted(by: { $0.start < $1.start }) {
                if let previous = runs.last, previous.trackID == clip.trackID, previous.assetID == clip.assetID,
                   previous.speed == clip.speed, previous.ramp == clip.ramp,
                   abs(previous.end - clip.start) < 0.00001,
                   abs(previous.sourceTime(at: previous.end) - clip.sourceStart) < 0.00001 {
                    runs[runs.count - 1].duration = clip.end - previous.start
                } else { runs.append(clip) }
            }
            return runs
        }
    }

    private static func splitText(_ text: String, fraction: Double) -> (String, String) {
        let chars = Array(text)
        guard chars.count > 1 else { return (text, text) }
        let desired = max(1, min(chars.count - 1, Int((fraction * Double(chars.count)).rounded())))
        let spaces = (1..<chars.count).filter { chars[$0].isWhitespace && !chars[$0 - 1].isWhitespace }
        let index = spaces.min { abs($0 - desired) < abs($1 - desired) } ?? desired
        return (String(chars[..<index]).trimmingCharacters(in: .whitespaces),
                String(chars[index...]).trimmingCharacters(in: .whitespaces))
    }

    private static func divided(_ source: CaptionBlock, track: CaptionTrack, limit: Double) -> [CaptionBlock] {
        var block = source
        let key = block.localKey
        if let offset = track.displayStarts?[key], offset.isFinite {
            let maxStart = (track.displayLengths?[key].map { _ in limit } ?? block.end) - 0.05
            block.start = max(0, min(maxStart, block.start + offset))
        }
        if let length = track.displayLengths?[key], length.isFinite, length > 0, limit > block.start {
            block.end = min(limit, block.start + length)
        }
        if let text = track.dividedText?[block.occurrenceKey] ?? track.dividedText?[key] {
            guard !text.isEmpty, var word = block.words.first else { return [] }
            word.text = text
            word.covers = block.covered
            word.hanTimes = nil
            word.start = block.start
            word.end = block.end
            block.words = [word]
        }
        guard let fraction = track.divisions?[key], fraction > 0, fraction < 1,
              let first = block.words.first else { return [block] }
        let time = block.start + fraction * (block.end - block.start)
        var left = block, right = block
        left.pieceKey = key + "L"
        right.pieceKey = key + "R"
        left.end = time
        right.start = time
        if block.words.count == 1 {
            let (a, b) = splitText(first.text, fraction: fraction)
            left.words[0].text = a
            right.words[0].text = b
            // A manual split has its own timing. Neither half owns the full timing map.
            left.words[0].hanTimes = nil
            right.words[0].hanTimes = nil
        } else {
            // Preserve ASR word boundaries. A cut in a pause falls between the spoken words.
            let index = (1..<block.words.count).min { a, b in
                abs((block.words[a - 1].end + block.words[a].start) / 2 - time)
                    < abs((block.words[b - 1].end + block.words[b].start) / 2 - time)
            }!
            left.words = Array(block.words[..<index])
            right.words = Array(block.words[index...])
        }
        for i in left.words.indices {
            left.words[i].start = min(left.words[i].start, time)
            left.words[i].end = min(left.words[i].end, time)
        }
        for i in right.words.indices {
            right.words[i].start = max(right.words[i].start, time)
            right.words[i].end = max(right.words[i].end, time)
        }
        if let translation = block.translation {
            (left.translation, right.translation) = splitText(translation, fraction: fraction)
        }
        return divided(left, track: track, limit: limit) + divided(right, track: track, limit: limit)
    }

    /// A run of talking cut into even phrases: as many as keep each within `maxChars` and `maxSeconds`,
    /// each cut at the word nearest an even share (a little nearer after a comma).
    private static func phrases(_ run: [CaptionBlock.Word], chinese: Bool, recovered: Bool) -> [[CaptionBlock.Word]] {
        guard let first = run.first, let last = run.last else { return [] }
        // Characters up to the end of each word.
        var ends: [Int] = []
        var total = 0
        for (i, w) in run.enumerated() {
            total += w.text.count + (i > 0 && ChineseCaptions.needsSpace(run[i-1].text, w.text) ? 1 : 0)
            ends.append(total)
        }
        let charLimit = chinese ? chineseMaxChars : maxChars
        let byChars = Int((Double(total) / Double(charLimit)).rounded(.up))
        // In a recovered phrase, a separate trailing comma can span a long silence.
        // Hold the subtitle through it without splitting a short spoken phrase in two.
        let speechEnd = (recovered || chinese) ? run.last { word in
            word.text.contains { !$0.isPunctuation && !$0.isWhitespace }
        }?.end ?? last.end : last.end
        let byTime = Int(((speechEnd - first.start) / maxSeconds).rounded(.up))
        let n = min(run.count, max(1, byChars, byTime))
        guard n > 1 else { return [run] }
        let allowed = chinese ? ChineseCaptions.boundaries(run) : []
        var cuts: [Int] = []
        var from = 0
        for k in 1..<n {
            let target = Double(total) * Double(k) / Double(n)
            // Cut after word i (from ... run.count - (n - k) - 1, leaving a word for each phrase to come).
            // Never inside a retyped word's new words: they're one edit.
            let upper = run.count - (n - k) - 1
            guard from <= upper else { break }
            func scoreAt(_ i: Int) -> Double {
                var score = abs(Double(ends[i]) - target)
                if let c = run[i].text.last, ",，；：".contains(c) { score -= 8 }
                if chinese {
                    let upcoming = run[(i+1)..<min(i+5, run.count)].map(\.text).joined()
                    if ["因为", "所以", "但是", "不过", "如果", "虽然", "而且", "其实", "就是", "那么", "第几", "真有吗", "大家", "接下来", "也就是说"].contains(where: upcoming.hasPrefix) { score -= 4 }
                    // Prefer a balanced parallel phrase (e.g. 卖房卖地) on the same row.
                    let pairs = Array(upcoming)
                    if pairs.count == 4, pairs[0] == pairs[2], pairs[0] != pairs[1], pairs[1] != pairs[3] { score -= 3 }
                    if ["就这种","就这样","就因为"].contains(where:upcoming.hasPrefix) { score -= 2 }
                    if ["这种","那种","这些","那些"].contains(where:upcoming.hasPrefix) { score -= 3 }
                    score -= min(0.5, max(0, run[i+1].start - run[i].end)) * 8
                    if total - ends[i] <= 2 { score += 6 }
                }
                return score
            }
            var best: Int?, bestScore = Double.infinity
            for i in from...upper where run[i].source != run[i + 1].source {
                if chinese && !allowed.contains(i) { continue }
                let score = scoreAt(i)
                if score < bestScore { bestScore = score; best = i }
            }
            // A duration target is soft. Do not split a protected Chinese
            // unit just because there are fewer safe boundaries than screens.
            if best == nil && !chinese {
                for i in from...upper where run[i].source != run[i + 1].source {
                    if let next = run[i + 1].text.first, next.isPunctuation { continue }
                    let score = scoreAt(i)
                    if score < bestScore { bestScore = score; best = i }
                }
            }
            guard let best else { break }
            cuts.append(best)
            from = best + 1
            if from > run.count - 1 { break }
        }
        var out: [[CaptionBlock.Word]] = []
        var start = 0
        for c in cuts + [run.count - 1] {
            out.append(Array(run[start...c]))
            start = c + 1
        }
        return out
    }

    // A correction lives at the first source word. If a cut crosses it, showing the
    // whole correction would leak words from outside the cut; dropping its continuations
    // would erase the hook. Expand only the boundary group, never the complete occurrence.
    private static func clippedWords(_ words: [Transcript.Word], range: Range<Int>,
                                     fix: (Int) -> CaptionFix?) -> [Int:String] {
        guard !range.isEmpty else { return [:] }
        var pieces: [Int:String] = [:]
        for edge in [range.lowerBound, range.upperBound] where edge < words.count && fix(edge)?.merged == true {
            var head = edge, end = edge + 1
            while head > 0 && fix(head)?.merged == true { head -= 1 }
            while end < words.count && fix(end)?.merged == true { end += 1 }
            let leader = fix(head)
            // An explicit deletion is different from an empty continuation.
            if leader?.text.isEmpty == true && leader?.merged != true { continue }
            let visible = (head..<end).clamped(to:range)
            for i in visible { pieces[i] = words[i].text }
            // Keep one-for-one Chinese corrections (including added punctuation).
            // For a rewrite without a reliable mapping, use the original timed words.
            guard let text = leader?.text, text.contains(where:ChineseCaptions.isHan) else { continue }
            let corrected = text.filter { !$0.isPunctuation && !$0.isWhitespace }
            let original = words[head..<end].map { $0.text.filter { !$0.isPunctuation && !$0.isWhitespace } }
            guard original.reduce(0, { $0 + $1.count }) == corrected.count else { continue }
            var rest = corrected[...]
            for (offset, source) in original.enumerated() where !source.isEmpty {
                let index = head + offset
                if visible.contains(index) { pieces[index] = String(rest.prefix(source.count)) }
                rest = rest.dropFirst(source.count)
            }
        }
        return pieces
    }

    private static func blocks(for clip: Clip, asset: MediaAsset, words: [Transcript.Word], refine: Bool, fixes: [CaptionFix], boundary:Double?) -> [CaptionBlock] {
        let s0 = clip.sourceStart, s1 = s0 + clip.sourceLength
        let at = { (s: Double) in min(clip.end, max(clip.start, clip.start + clip.timelineSpan(from: s0, to: s))) }
        // The words heard in the clip (most of the word inside it), on the timeline, with any fixes. A word
        // joined to the one before lends it its time.
        var entries: [CaptionBlock.Word] = []
        var previous: Double?
        func included(_ w: Transcript.Word) -> Bool {
            let mid = (w.start + w.end) / 2
            guard mid >= s0 && mid < s1 else { return false }
            // Pre-roll can cross the midpoint of a *previous* timed stop.
            // Never remove speech, an edit or a mark belonging to this sentence.
            if let boundary, w.start < boundary, w.end <= boundary,
               w.originalSpelling == nil, w.text.allSatisfy({ $0.isPunctuation }),
               !fixes.contains(where:{ abs($0.start-w.start) < 0.0005 }) { return false }
            return true
        }
        guard let first = words.firstIndex(where:included), let last = words.lastIndex(where:included) else { return [] }
        let range = first..<(last+1)
        func correction(_ i:Int) -> CaptionFix? {
            fixes.first { abs($0.start - words[i].start) < 0.0005 }
        }
        let pieces = clippedWords(words, range:range, fix:correction)
        let partial = Set(pieces.keys.map { words[$0].start })
        var timedHan: [Double:Range<Double>] = [:]
        for i in range where included(words[i]) {
            let w = words[i]
            defer { previous = w.start }
            let fix = pieces[i] == nil ? correction(i) : nil
            let a = at(max(w.start, s0)), b = at(min(w.end, s1))
            if fix != nil, b > a, w.text.count == 1, w.text.contains(where:ChineseCaptions.isHan) {
                timedHan[w.start] = a..<b
            }
            if fix?.merged == true {
                if let p = previous, let last = entries.last, last.covers.last == p {
                    entries[entries.count - 1].end = max(last.end, b)
                    entries[entries.count - 1].covers.append(w.start)
                }
                continue
            }
            let text = pieces[i] ?? fix?.text ?? w.text
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty, b > a else { continue }
            entries.append(CaptionBlock.Word(start: a, end: b, text: text, source: w.start, covers: [w.start]))
        }
        // Keep a whole correction as one editable block. The renderer still needs the
        // real boundaries when punctuation splits it into successive on-screen lines.
        for i in entries.indices where entries[i].covers.count > 1 {
            let text = entries[i].text.filter { !$0.isPunctuation && !$0.isWhitespace }
            guard !text.isEmpty, text.allSatisfy(ChineseCaptions.isHan) else { continue }
            let timings = entries[i].covers.compactMap { timedHan[$0] }
            if timings.count == text.count { entries[i].hanTimes = timings }
        }
        // A retyped word with several words in it: they share its time, by length.
        var heard: [CaptionBlock.Word] = []
        for e in entries {
            let parts = e.text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count > 1 else { heard.append(e); continue }
            let weights = parts.map { Double($0.count + 1) }
            let total = weights.reduce(0, +)
            var t = e.start
            for (part, wt) in zip(parts, weights) {
                let d = (e.end - e.start) * wt / total
                heard.append(CaptionBlock.Word(start: t, end: t + d, text: part, source: e.source, covers: e.covers))
                t += d
            }
        }

        // Runs of talking: broken by a pause or the end of a sentence. Each run is then cut into as few
        // even phrases as keep each one short, so no word is left on its own.
        var runs: [[CaptionBlock.Word]] = []
        for (index,w) in heard.enumerated() {
            if let current = runs.last, let last = current.last {
                let isChinese = refine && (w.text.contains(where: ChineseCaptions.isHan) || current.contains { $0.text.contains(where: ChineseCaptions.isHan) })
                let currentChars = current.reduce(0) { $0 + $1.text.count }
                let pauseLimit = isChinese ? chinesePause : pause
                let sentenceBreak = last.text.last.map { ".?!。！？".contains($0) } == true
                // A full-width colon can be a separate timed ASR token.
                let clock = last.text.last == "：" &&
                    ChineseCaptions.numericSeparator(last.text.dropLast().last ?? current.dropLast().last?.text.last, w.text.first) &&
                    (last.text.count > 1 || last.start - (current.dropLast().last?.end ?? -.infinity) < pauseLimit)
                let clauseBreak = isChinese && currentChars >= 5 && last.text.last.map { "，,；：".contains($0) } == true && !clock
                // A delayed comma belongs to its preceding phrase, never a caption by itself.
                if isChinese, w.text.allSatisfy({ "，。！？：；、".contains($0) }), w.start-last.end <= 1 {
                    runs[runs.count-1].append(w)
                    continue
                }
                if w.start - last.end < pauseLimit && !sentenceBreak && !clauseBreak &&
                    !(isChinese && ChineseCaptions.dialogueBreak(before:index,in:heard)) {
                    runs[runs.count - 1].append(w)
                    continue
                }
            }
            runs.append([w])
        }
        let protected = Set(fixes.map(\.start)).union(words[range].compactMap { $0.originalSpelling == nil ? nil : $0.start })
        let groups = runs.flatMap { run -> [[CaptionBlock.Word]] in
            var run = run
            let chinese = refine && run.contains { $0.text.contains(where: ChineseCaptions.isHan) }
            if chinese { ChineseCaptions.correct(&run, protected: protected) }
            return phrases(run, chinese: chinese, recovered: run.contains { partial.contains($0.source) })
        }

        var out: [CaptionBlock] = []
        for (i, g) in groups.enumerated() {
            guard let first = g.first, let last = g.last else { continue }
            // Held a moment after the last word, never into the next caption or past the clip.
            let next = i + 1 < groups.count ? groups[i + 1][0].start : clip.end
            let end = min(next, clip.end, max(last.end + 0.25, first.start + 0.6))
            out.append(CaptionBlock(clipID: clip.id, assetID: asset.id, start: first.start, end: max(end, last.end), words: g,
                                    clippedMerge: g.contains { partial.contains($0.source) }))
        }
        return out
    }
}
