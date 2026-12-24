import Foundation

/// Pure decisions separated from importing assets and mutating the timeline.
enum ClassroomSound {
    struct Line {
        let start, end: Double
        let text: String
    }
    struct Cue: Equatable {
        let index: Int
        let effect: String
        let gain: Double
        var purpose: String = ""
    }

    // Tags for the bundled catalogue. Personal recordings without a tag still participate in rotation.
    private static let styles: [String:[String]] = [
        "温暖":["故乡的原风景","千年的祈祷","渔舟唱晚","巴赫 · C大调前奏曲","良宵引","潇湘子"],
        "沉静":["空山静","良宵引","渔舟唱晚","巴赫 · C大调前奏曲","故宫的记忆","潇湘子"],
        "坚定":["觉醒","英雄的黎明","万里长城","偷功","伽罗","遥远的旅途"],
        "紧张":["七剑战歌","偷功","觉醒","伽罗","英雄的黎明","万里长城"],
        "开阔":["万里长城","故宫的记忆","遥远的旅途","千年的祈祷","英雄的黎明","故乡的原风景"]
    ]
    static func mood(_ text:String) -> String {
        let cues = [("温暖",["家人","孩子","父母","陪伴","爱人","婚姻","理解","妈妈","委屈"]),
                    ("紧张",["负债","亏损","危机","争吵","冲突","被骗","风险"]),
                    ("坚定",["改变","选择","行动","事业","生意","创业","坚持","努力"]),
                    ("开阔",["格局","时代","历史","天地","趋势","人生","天时"])]
        var best = "沉静", maxHits = 0
        for (kind,words) in cues {
            let hits = words.filter(text.contains).count
            if hits > maxHits { best = kind; maxHits = hits }
        }
        return best
    }

    static func label(_ name:String) -> String {
        name.replacingOccurrences(of:#"^\d{2}\s+"#,with:"",options:.regularExpression)
    }

    // A topic like “觉醒” in a quoted heading is not a request for the song with that name.
    static func audioRequest(_ request: String) -> String {
        request.replacingOccurrences(of: #"(?:标题|题目|选题|主题)(?:改成|换成|设置为|为|用|叫|是|[:：])?\s*[“「『《"][^”」』》"]*[”」』》"]"#, with:"", options:.regularExpression)
    }

    struct Intent {
        let words:String
        init(_ request:String) {
            words = ClassroomSound.audioRequest(request).filter { !$0.isWhitespace }.lowercased()
        }
        private static let negative = "(?:不想|不要|不用|不必|禁止|无需|别|不需要|不允许|不准|不再|不)"
        private func matches(_ pattern:String) -> Bool {
            words.range(of:pattern,options:.regularExpression) != nil
        }
        func excludes(_ name:String) -> Bool {
            let title = ClassroomSound.label(name).filter { !$0.isWhitespace }.lowercased()
            guard !title.isEmpty, words.contains(title) else { return false }
            let key = NSRegularExpression.escapedPattern(for:title)
            return matches(Self.negative + "(?:再|给我|帮我|使用|用|放|添加|加|选|播放|配|这首|那首|音乐|配乐|音效|[《“「『\"])*" + key)
                || matches(key + "[》”」』\"]?(?:不要|不用|别用|去掉|换掉)")
        }
        func names(_ name:String) -> Bool {
            let title = ClassroomSound.label(name).filter { !$0.isWhitespace }.lowercased()
            return !title.isEmpty && words.contains(title) && !excludes(name)
        }
        private func kind(_ music:Bool) -> String {
            music ? "(?:背景音乐|背景音|配乐|音乐|bgm)" : "(?:提示音|音效|特效音|特效声|声音特效)"
        }
        func allows(_ music:Bool) -> Bool {
            if matches("(?:只|仅)(?:要|保留|用|留下)?(?:老师的?)?原声|纯原声") { return false }
            let keys = music ? ["配乐","背景音乐","背景音","音乐","bgm"] : ["提示音","音效","特效音","特效声","声音特效"]
            let prefix = Self.negative + "(?:再|给我|帮我|自动|使用|用|加|添加|放|播放|铺|这首|这段|这个|任何|新的|额外的)*"
            let both = "(?:" + kind(!music) + "(?:和|与|及|、))?"
            return !ClassroomSound.omitted(keys,in:words) && !matches(prefix + both + kind(music))
                && !matches(kind(music) + "(?:和" + kind(!music) + ")?(?:都)?(?:不要了?$|不用了?$|别加|不加)")
        }
        func canGenerate(_ music:Bool) -> Bool {
            guard allows(music), !matches("(?:只|仅)(?:用|使用)(?:本地|现有|已有|素材库|云端)|" + Self.negative + "(?:调用|使用|用)?sound") else { return false }
            for clause in words.components(separatedBy:CharacterSet(charactersIn:"，,。；;！!\n")) {
                let veto = Self.negative + ".{0,10}(?:生成|创作|原创|制作|消耗|扣费|上传)"
                guard clause.range(of:veto,options:.regularExpression) != nil else { continue }
                if clause.range(of:kind(music),options:.regularExpression) != nil ||
                   clause.range(of:kind(!music),options:.regularExpression) == nil { return false }
            }
            return !matches(Self.negative + "(?:再)?(?:用|使用|放)?[《“「『\"]")
        }
    }

    /// Local clip time and attenuation. The two ramps around each phrase keep the source continuous.
    struct Level:Codable, Hashable { let time, db:Double }
    static func envelope(_ lines:[Line], duration:Double) -> [Level] {
        guard duration >= 10 else { return [] }
        var points = [Level(time:0,db:-18),Level(time:1.6,db:0)]
        for line in lines where line.start >= points.last!.time + 1.2 && line.end + 1 < duration - 3 {
            let emphasis = ["关键","记住","所以","最重要","真正","但是","反而","为什么","？"].contains(where:line.text.contains)
            let reduction = emphasis ? -6.0 : (mood(line.text) == "紧张" ? -3.0 : 0)
            guard reduction < 0, line.end > line.start else { continue }
            points += [.init(time:line.start-0.45,db:0),.init(time:line.start,db:reduction),
                       .init(time:line.end,db:reduction),.init(time:line.end+0.8,db:0)]
        }
        return points + [.init(time:duration-3,db:0),.init(time:duration,db:-18)]
    }
    static func attenuation(_ levels:[Level], at time:Double) -> Double {
        guard let first = levels.first else { return 0 }
        var left = first
        for right in levels.dropFirst() {
            if time <= right.time {
                let t = min(1,max(0,(time-left.time)/max(0.001,right.time-left.time)))
                return left.db + (right.db-left.db)*t
            }
            left = right
        }
        return left.db
    }

    static func omitted(_ names:[String], in request:String) -> Bool {
        let words = request.filter { !$0.isWhitespace }.lowercased()
        let negative = ["不要","不用","不加","不需要","去掉","关闭","取消","不添加","无","不要动","不改","保留原","不要加","不要添加","无需","别加","不铺","别动","不动","不换","不要改","不更换","不要更换"]
        return names.contains { name in
            let key = name.lowercased()
            return negative.contains { words.contains($0 + key) } ||
                ["不动","不变","保持原样","不用改","不要动","不需要","不要加","不加","关掉"].contains { words.contains(key + $0) }
        }
    }

    /// Oldest first in history. Explicit names bypass rotation. Fall back to least recently used.
    static func beds(_ names:[String], request:String, mood:String, seed:String, recent:[String], favorite:String?) -> [String] {
        let intent = Intent(request)
        guard intent.allows(true) else { return [] }
        let names = names.filter { !intent.excludes($0) }
        let requested = names.filter(intent.names)
        if let explicit = requested.max(by: { $0.count < $1.count }) { return [explicit] }
        let last = recent.suffix(30).map(label)
        let tagged = styles[mood] ?? []
        let start = seed.utf8.reduce(0) { ($0 * 31 + Int($1)) % 65521 } % max(1,names.count)
        let ordered = Array(names.dropFirst(start)) + Array(names.prefix(start))
        func cost(_ name:String) -> Int {
            let title = label(name)
            let repeatCost = last.lastIndex(of:title).map { 10 * ($0 + 1) } ?? 0
            let style = tagged.contains(title) ? 0 : (styles.values.contains { $0.contains(title) } ? 4 : 2)
            return repeatCost + style + (name == favorite ? 0 : 1)
        }
        return ordered.sorted { cost($0) < cost($1) }
    }

    static func cues(_ lines:[Line], duration:Double, hint:HeadlinePlan.Sound?, explicit:String?,
                     lastEffect:String?) -> [Cue] {
        guard duration.isFinite, duration > 0.2 else { return [] }
        if let explicit {
            let index = lines.indices.first { lines[$0].start >= 0.5 && lines[$0].start < duration-1 } ?? 0
            return [Cue(index:index,effect:explicit,gain:-15)]
        }
        guard hint?.effect != "留白", duration >= 4 else { return [] }
        let effects = ["提问":["click","bell"],"反转":["sweep","impact"],"方法":["click","bell"],"金句":["bell","click"]]
        var candidates = [(Int,Int,String)]()
        for (i,line) in lines.enumerated() where line.start.isFinite && line.start < duration-0.9 {
            let words = line.text
            guard !words.isEmpty else { continue }
            let kind: String
            var weight: Int
            if let hint, hint.line == i, effects[hint.effect] != nil {
                kind = hint.effect; weight = 10
            } else if ["但其实","没想到","反而","而是","结果却","恰恰相反","但是"].contains(where:words.contains) {
                kind = "反转"; weight = 5
            } else if ["记住","关键是","所以","最重要","真正的"].contains(where:words.contains) {
                kind = "金句"; weight = 4
            } else if ["第一步","第二步","先做","具体办法","举个例子"].contains(where:words.contains) {
                kind = "方法"; weight = 3
            } else if ["为什么","怎么做","如何","到底","？","?"].contains(where:words.contains) {
                kind = "提问"; weight = 2
            } else { continue }
            if i > 0, line.start - lines[i-1].end > 0.12 { weight += 2 }
            candidates.append((weight,i,kind))
        }
        let cap = duration < 30 ? 1 : (duration < 65 ? 2 : 3)
        var result = [Cue]()
        for (_,index,kind) in candidates.sorted(by:{ $0.0 > $1.0 }) {
            guard result.allSatisfy({ abs(lines[$0.index].start - lines[index].start) >= 9 }),
                  let pair = effects[kind] else { continue }
            let available = pair.filter { id in !result.contains { $0.effect == id } }
            guard let id = available.first(where:{ $0 != lastEffect }) ?? available.first else { continue }
            result.append(Cue(index:index,effect:id,gain:id == "impact" ? -23 : -18,purpose:kind))
            if result.count == cap { break }
        }
        return result.sorted { $0.index < $1.index }
    }

    static func bedGain(voice:Double, music:Double, peak:Double, ducked:Bool) -> Double {
        guard voice.isFinite, music.isFinite, peak.isFinite else { return -20 }
        let target = min(-30,max(-39,voice - 18)) + (ducked ? 5 : 0)
        return max(-48,min(3,target - music,-14 - peak))
    }
}
