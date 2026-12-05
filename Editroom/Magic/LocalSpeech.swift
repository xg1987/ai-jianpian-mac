import Foundation
import AVFoundation

/// Local's cut for people talking: the pauses (and the "um"s, which the transcript leaves out, so they're
/// pauses too) taken out of every shot where someone talks, each shot's own sound with it. Shots with no
/// talking are left alone.
@MainActor
enum LocalSpeech {
    /// An explicit opening-word edit can use the saved recognition without starting an agent.
    static func openingPhrase(_ request: String) -> String? {
        let text = request.filter { !$0.isWhitespace }.trimmingCharacters(in: CharacterSet(charactersIn: "。！.!"))
        let intro = #"(?:请你|请|你)?(?:现在)?(?:帮我)?(?:把|将)?(?:这个|这段)?(?:素材|视频|片子|成片|片子里)?(?:里面|里)?的?(?:开头|片头)的?"#
        let word = #"[“「『"]?([\p{Han}]{1,12}?)[”」』"]?(?:这两个字|两个字|二字|这几个字|这个词)?"#
        let action = #"(?:删掉|删除|剪掉|去掉)"#
        let audio = #"(?:[，,]?(?:以及|及|和|连同|还有)(?:其|相)?对应的?(?:音频|原声|声音)(?:也?(?:删掉|删除|剪掉|去掉))?)?"#
        for pattern in ["^" + intro + word + action + audio + "$",
                        "^(?:请你|请|你)?(?:现在)?(?:帮我)?" + action + intro + word + audio + "$"] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            return String(text[range])
        }
        return nil
    }

    static func cutOpening(_ request: String, model: EditorModel) -> Bool {
        guard let phrase = openingPhrase(request) else { return false }
        func report(_ text: String, changed: Bool = false) {
            model.magicNote = MagicAgent.Note(agent: nil, text: text, changed: changed, detail: "本机片头快剪")
        }
        let p = model.project
        guard let track = p.videoTracks.first,
              let head = p.clips.first(where: { $0.trackID == track.id && $0.kind == .video && $0.start == 0 }),
              let id = head.assetID, let link = head.linkID,
              let voice = p.clips.first(where: { $0.linkID == link && $0.kind == .audio && $0.assetID == id }),
              voice.start == 0, voice.sourceStart == head.sourceStart, voice.speed == head.speed,
              !voice.isRamped, !head.isRamped, head.reversed != true, voice.reversed != true,
              let transcript = p.captions?.recognition?[id] ?? model.media.transcript(id) else {
            report("当前片头没有可直接匹配的画面、原声和逐字时间。"); return true
        }
        var spoken = ""
        var boundary: Double?
        for word in transcript.words where word.end > voice.sourceStart {
            guard word.start < voice.sourceTime(at: voice.end) else { break }
            let chars = word.text.filter { $0.isLetter || $0.isNumber }
            if chars.isEmpty { continue }
            guard word.start >= voice.sourceStart - 0.001 else { break }
            spoken += chars
            if spoken == phrase { boundary = word.end; break }
            if !phrase.hasPrefix(spoken) { break }
        }
        guard let boundary else {
            report("片头逐字时间与“\(phrase)”不匹配，工程保持原样。"); return true
        }
        let end = p.snapFrame(voice.timelineSpan(from: voice.sourceStart, to: boundary))
        guard end > 0, end < min(voice.duration, head.duration),
              !p.clips.contains(where: { p.isLocked($0.trackID) }),
              p.captions?.manual?.isEmpty != false,
              !(p.savedCaptionTracks ?? []).contains(where: { $0.track.manual?.isEmpty == false }),
              !p.clips.contains(where: { $0.start < end && $0.id != head.id && $0.id != voice.id &&
                  !($0.kind == .audio && $0.start == 0 && $0.end >= p.duration - 0.5 / p.fps) }) else {
            report("片头有锁定轨道、独立字幕或重叠片段，无法安全联剪。"); return true
        }
        model.pause()
        model.mutate { next in
            for i in next.clips.indices {
                let c = next.clips[i]
                if c.id == head.id || c.id == voice.id {
                    next.clips[i].trimHead(to: end)
                    next.clips[i].start = 0
                } else if c.start >= end {
                    next.clips[i].start -= end
                } else {
                    // Keep the music intro and fit its ending to the shortened picture.
                    next.clips[i].trimTail(to: c.end - end)
                }
            }
            if var markers = next.markers {
                for i in markers.indices { markers[i].time = max(0, markers[i].time - end) }
                next.markers = markers
            }
            next.inPoint = next.inPoint.map { max(0, $0 - end) }
            next.outPoint = next.outPoint.map { max(0, $0 - end) }
        }
        model.seek(to: 0)
        report("已剪掉片头“\(phrase)”及对应原声，后面的画面和字幕已同步前移。", changed: true)
        return true
    }

    /// "Cut the pauses", "remove the dead space", "tighten the talking", "take out the ums".
    static func asks(_ request: String) -> Bool {
        let t = request.lowercased()
        return asksForFillers(t) || ["去停顿", "删除停顿", "剪掉停顿", "去水词", "去除静音", "dead space", "dead air", "pause", "silence", "silent", " um", "ums", "uhs", "filler", "jump cut", "jumpcut",
                "tighten the talk", "tighten the speech", "tighten what"].contains { t.contains($0) }
    }

    static func asksForFillers(_ request: String) -> Bool {
        ["去水词", "去除水词", "口头禅", "filler", " ums", " uhs"].contains { request.lowercased().contains($0) }
    }

    /// Only remove a timed hesitation between spoken words. An isolated reply or an
    /// untimed syllable inside a longer recognition result has no safe cut boundary.
    static func fillerRanges(_ words: [Transcript.Word], from lo: Double, to hi: Double) -> [Range<Double>] {
        let visible = words.filter { $0.end > lo && $0.start < hi }
        func filler(_ word: Transcript.Word) -> Bool {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && text.allSatisfy { $0 == "嗯" || $0 == "呃" }
        }
        var result: [Range<Double>] = []
        var i = 1
        while i + 1 < visible.count {
            guard filler(visible[i]) else { i += 1; continue }
            let first = i
            i += 1
            while i < visible.count && filler(visible[i]) && visible[i].start - visible[i-1].end < 0.2 { i += 1 }
            guard i < visible.count else { break }
            let left = visible[first-1], right = visible[i]
            guard let l = left.text.last, let r = right.text.first,
                  l.isLetter || l.isNumber, r.isLetter || r.isNumber,
                  !right.text.hasPrefix("哼"), !right.text.hasPrefix("逆"),
                  visible[first].start - left.end < 0.55, right.start - visible[i-1].end < 0.55 else { continue }
            let start = max(lo, left.end, visible[first].start), end = min(hi, right.start, visible[i-1].end)
            if end - start >= 0.08 && end - start <= 1.2 { result.append(start..<end) }
        }
        return result
    }

    /// Talking closer than this runs together; a gap must be at least this long to be cut.
    static let join = 0.75, keepBefore = 0.16, keepAfter = 0.24, shortest = 0.45

    /// Sample just the source range in the edit; transcript segments often include trailing silence.
    nonisolated static func quietRanges(url: URL, from start: Double, duration: Double) async -> [Range<Double>]? {
        let asset = AVURLAsset(url: url)
        guard let audio = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48000),
                                duration: CMTime(seconds: duration, preferredTimescale: 48000))
        guard let wave = await WaveformReader.read(url: url, trackID: audio.trackID, peaksPerSecond: 50, timeRange: range),
              !wave.peaks.isEmpty else { return nil }
        var quiet = [Range<Double>]()
        var first: Int?
        for i in 0...wave.peaks.count {
            if i < wave.peaks.count && wave.peaks[i] < 0.018 {
                if first == nil { first = i }
            } else if let begin = first {
                let lo = Double(begin) / wave.peaksPerSecond, hi = min(duration, Double(i) / wave.peaksPerSecond)
                if hi - lo >= 0.75 {
                    let a = start + lo + 0.14, b = start + hi - 0.18
                    if b > a { quiet.append(a..<b) }
                }
                first = nil
            }
        }
        return quiet
    }

    /// The cut, for these shots (nil: every shot on the main picture track).
    static func plan(project p: Project, only: Set<UUID>?, removeFillers: Bool = false, removePauses: Bool = true, measured: [UUID: [Range<Double>]] = [:], transcript: (UUID) -> Transcript?) -> LocalPointed.Outcome {
        guard let track = p.videoTracks.first(where: { t in p.clips.contains { $0.trackID == t.id && $0.kind == .video } }) else {
            return LocalPointed.Outcome(said: "There are no video shots on the timeline.")
        }
        guard !p.isLocked(track.id) else { return LocalPointed.Outcome(said: "The main video track is locked, so nothing was changed.") }
        let shots = p.clips.filter { $0.trackID == track.id && $0.kind == .video && (only?.contains($0.id) ?? true) }
            .sorted { $0.start < $1.start }
        // Timeline stretches to take out, latest first so earlier ones keep their place.
        var cuts: [(start: Double, end: Double)] = []
        var talking = 0, unheard = 0, fillerCount = 0
        for c in shots {
            guard let id = c.assetID else { continue }
            guard let t = transcript(id) else { unheard += 1; continue }
            guard abs(c.speed - 1) < 1e-3, !c.isReversed, !c.isRamped else { continue }
            let s0 = c.sourceStart, s1 = c.sourceStart + c.duration
            let talk = t.speech(gap: join).filter { $0.end > s0 && $0.start < s1 }
            guard !talk.isEmpty else { continue }
            talking += 1
            if removeFillers {
                let ranges = fillerRanges(t.words, from: s0, to: s1)
                fillerCount += ranges.count
                cuts += ranges.map { (c.start + ($0.lowerBound - s0), c.start + ($0.upperBound - s0)) }
            }
            guard removePauses else { continue }
            if let quiet = measured[c.id] {
                cuts += quiet.map { (c.start + ($0.lowerBound - s0), c.start + ($0.upperBound - s0)) }
                continue
            }
            // Keep each stretch of talking with a little air around it; everything else in the shot goes.
            var keep: [(Double, Double)] = []
            for s in talk {
                let a = max(s0, s.start - keepBefore), b = min(s1, s.end + keepAfter)
                if let last = keep.last, a <= last.1 { keep[keep.count - 1].1 = max(last.1, b) } else { keep.append((a, b)) }
            }
            var at = s0
            for (a, b) in keep {
                if a - at >= shortest { cuts.append((c.start + (at - s0), c.start + (a - s0))) }
                at = b
            }
            if s1 - at >= shortest { cuts.append((c.start + (at - s0), c.start + (s1 - s0))) }
        }
        guard talking > 0 else {
            return LocalPointed.Outcome(said: unheard > 0
                ? "Editroom is still listening to your clips. Try again in a moment."
                : "Nobody talks in \(only == nil ? "the edit" : "those clips"), so there were no pauses to cut.")
        }
        guard !cuts.isEmpty else { return LocalPointed.Outcome(said: removeFillers ? "未找到可以安全剪掉的水词或长停顿。" : "没有需要剪掉的长停顿。") }
        let rawCount = cuts.count
        var disjoint: [(start: Double, end: Double)] = []
        for cut in cuts.sorted(by: { $0.start < $1.start }) {
            if let last = disjoint.last, cut.start <= last.end {
                disjoint[disjoint.count - 1].end = max(last.end, cut.end)
            } else { disjoint.append(cut) }
        }
        cuts = disjoint
        let total = cuts.reduce(0) { $0 + ($1.end - $1.start) }
        let ordered = cuts.sorted { $0.start > $1.start }
        // The main picture track and the tracks its shots' own sound is on: cut together, moved together,
        // so picture and sound stay in sync. (Music and titles on other tracks stay where they are.)
        let trackID = track.id
        let soundLinks = Set(p.clips.filter { $0.trackID == trackID }.compactMap(\.linkID))
        let tracks = Set([trackID] + p.clips.filter { $0.trackID != trackID && $0.linkID.map(soundLinks.contains) == true }.map(\.trackID))
        guard tracks.allSatisfy({ !p.isLocked($0) }) else { return LocalPointed.Outcome(said: "请先解锁视频及其关联原声轨。") }
        let edit = MagicEdit.change(shots.first!.id, removeFillers ? "智能去水词" : "自动剪停顿") { q in
            for cut in ordered { q.rippleRemove(from: cut.start, to: cut.end, tracks: tracks) }
        }
        let detail = String(format: "合计 %.1f 秒。", total)
        let message = removeFillers ? "剪去 \(fillerCount) 处水词、\(rawCount - fillerCount) 处停顿，" : "剪去 \(cuts.count) 处停顿，"
        return LocalPointed.Outcome(plan: MCPDraft.plan(base: p, edits: [edit]), said: message + detail)
    }
}
