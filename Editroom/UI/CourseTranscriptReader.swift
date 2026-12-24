import AppKit
import Vision
import UniformTypeIdentifiers
import SwiftUI

/// A reading copy of a source transcript. Text ranges and times both refer to the original recording.
final class CourseReadingDocument {
    struct Passage {
        let range: NSRange
        let start: Double
        let end: Double
    }

    let text: String
    let headings: [NSRange]
    let topics: [String]
    lazy var topicIndex = CourseTopicIndex(topics)
    let words: [Passage]
    let sentences: [Passage]
    let reviewSentences: [CourseReviewSentence]
    struct Note {
        let pick: CourseRecommendation
        let badge, reason: NSRange
    }
    let notes: [Note]

    init(_ transcript: Transcript, topics: [String] = [], recommendations: [CourseRecommendation] = []) {
        let result = NSMutableString()
        var headings: [NSRange] = [], words: [Passage] = [], sentences: [Passage] = []
        var reviewSentences: [CourseReviewSentence] = [], notes: [Note] = []
        let byParagraph = Dictionary(grouping: recommendations, by: \.paragraph)
        var paragraphCharacters = 0
        var sentenceStart = 0
        var previousCharacter: Character?
        let tokens = transcript.words.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for (index, token) in tokens.enumerated() {
            if paragraphCharacters == 0 {
                if result.length > 0 { result.append("\n\n") }
                let start = result.length
                result.append(Self.clock(token.start))
                if headings.count < topics.count, !topics[headings.count].isEmpty {
                    result.append("    " + topics[headings.count])
                }
                if let pick = byParagraph[headings.count]?.first {
                    result.append("    ")
                    let badge = result.length
                    result.append(pick.badge)
                    let badgeRange = NSRange(location: badge, length: result.length - badge)
                    result.append("\n")
                    let reason = result.length
                    result.append((pick.isSourceAlternative ? "原话依据　" : "推荐理由　") + pick.reason)
                    notes.append(Note(pick: pick, badge: badgeRange, reason: NSRange(location: reason, length: result.length - reason)))
                }
                headings.append(NSRange(location: start, length: result.length - start))
                result.append("\n")
                previousCharacter = nil
            }
            let value = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = previousCharacter, let first = value.first,
               last.isASCII, first.isASCII, (last.isLetter || last.isNumber || ".,!?".contains(last)),
               (first.isLetter || first.isNumber) { result.append(" ") }
            let start = result.length
            result.append(value)
            words.append(Passage(range: NSRange(location: start, length: result.length - start),
                                 start: token.start, end: token.end))
            previousCharacter = value.last
            paragraphCharacters += value.count
            let last = index + 1 == tokens.count
            let stop = value.last.map { "。！？.!?".contains($0) } ?? false
            let gap = last ? 0 : tokens[index + 1].start - token.end
            let softBreak = value.last.map { "，；,;".contains($0) } ?? false
            let endParagraph = last || (stop && (paragraphCharacters >= 140 || (paragraphCharacters >= 85 && gap >= 1.1)))
                || (paragraphCharacters >= 265 && softBreak) || (paragraphCharacters >= 300 && gap >= 0.8)
                || paragraphCharacters >= 400
            if stop || endParagraph {
                let firstWord = words[sentenceStart]
                let range = NSRange(location: firstWord.range.location, length: result.length - firstWord.range.location)
                sentences.append(Passage(range: range, start: firstWord.start, end: token.end))
                let wordEnds = words[sentenceStart...].map {
                    CourseReviewSentence.WordEnd(offset: NSMaxRange($0.range) - range.location, time: $0.end)
                }
                reviewSentences.append(CourseReviewSentence(paragraph: headings.count - 1, start: firstWord.start,
                                                           end: token.end, text: result.substring(with: range), wordEnds: wordEnds))
                sentenceStart = words.count
            }
            if endParagraph { paragraphCharacters = 0 }
        }
        text = result as String
        self.topics = topics
        self.headings = headings
        self.words = words
        self.sentences = sentences
        self.reviewSentences = reviewSentences
        self.notes = notes
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded(.down))
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    var paragraphs: [String] {
        let source = text as NSString
        return headings.indices.map { i in
            let start = NSMaxRange(headings[i])
            let end = i + 1 < headings.count ? headings[i + 1].location : source.length
            return source.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Preserve the same selected words as topic labels are added above them.
    func character(_ offset: Int, from old: CourseReadingDocument) -> Int {
        guard words.count == old.words.count, let i = old.words.firstIndex(where: { NSMaxRange($0.range) >= offset }) else {
            return (text as NSString).length
        }
        if offset < old.words[i].range.location { return max(0, words[i].range.location - (old.words[i].range.location - offset)) }
        return words[i].range.location + min(offset - old.words[i].range.location, words[i].range.length)
    }

    // A time label belongs to the sentence just below it.
    func sentence(atCharacter index: Int) -> Passage? {
        sentences.first { NSMaxRange($0.range) > index }
    }

    func range(for pick: CourseRecommendation) -> NSRange? {
        guard pick.isValid(in: reviewSentences) else { return nil }
        var end = sentences[pick.last].range
        if let prefix = pick.lastPrefix { end.length = (prefix as NSString).length }
        let start = sentences[pick.first].range.location
        return NSRange(location: start, length: NSMaxRange(end) - start)
    }

    func excerpt(for pick: CourseRecommendation, asset: UUID) -> CourseExcerpt? {
        guard let range = range(for: pick), let (time, quote, _) = selection(range) else { return nil }
        return CourseExcerpt(assetID: asset, time: time, text: quote, topic: pick.title, selectionTheme: pick.audienceReview?.theme, selectionAngle: CourseSelectionScore.evaluate(pick,in:reviewSentences)?.angle,
                             reviewIssue:pick.reviewIssue(in:reviewSentences))
    }

    // Context is only a proposal. Never widen a hand selection or send extra
    // words to an assistant until the reader explicitly selects the new range.
    func contextProposal(_ selected: CourseExcerpt) -> CourseExcerpt? {
        guard selected.selectionAngle != nil || selected.reviewIssue != nil,
              selected.originalWindow == nil,
              let first = sentences.firstIndex(where:{ abs($0.start-selected.time.lowerBound) < 0.01 }),
              let last = sentences.firstIndex(where:{ $0.end >= selected.time.upperBound - 0.001 }), last >= first,
              abs(sentences[last].end - selected.time.upperBound) < 0.01 else { return nil }
        let keys = CourseClaim.terms(selected.text).subtracting(["然后","的话","我们","大家","对吧","很多","一下","有的","你们","一个","没有","因为","但是","时候","对不","这样","不是","是的","什么","这个"])
        let subject = CourseClaim.terms(selected.topic ?? "").intersection(keys)
        var lo = first, hi = last
        let minimum = min(LessonLength.maximum,max(LessonLength.preferred, selected.time.upperBound - selected.time.lowerBound + 4))
        func related(_ index: Int) -> Bool {
            let line = reviewSentences[index].text
            let s = String(CourseClaim.normalized(line).prefix(18))
            guard !["下一个问题","再问大家","再问到大家","换个话题","接下来讲","休息一下","下课","下一节"].contains(where:s.contains) else { return false }
            let overlap = CourseClaim.terms(line).intersection(keys)
            return !overlap.isDisjoint(with:subject) || overlap.count >= 2 ||
                overlap.contains(where: { word in
                    let meaningful = word.allSatisfy { !"我的了你他这那们不说有也么个在是啊吗呢来要".contains($0) }
                    return meaningful && !word.allSatisfy(\.isNumber)
                })
        }
        // Stop as soon as the nearest relevant explanation is available.
        for _ in 0..<3 {
            if lo > 0, sentences[lo].start - sentences[lo-1].end <= 3,
               sentences[hi].end - sentences[lo-1].start <= LessonLength.maximum, related(lo-1) {
                lo -= 1
            }
            if sentences[hi].end - sentences[lo].start >= minimum { break }
            if hi+1 < sentences.count, sentences[hi+1].start - sentences[hi].end <= 3,
               sentences[hi+1].end - sentences[lo].start <= LessonLength.maximum, related(hi+1) {
                hi += 1
            }
            if sentences[hi].end - sentences[lo].start >= minimum { break }
        }
        guard lo != first || hi != last, sentences[hi].end - sentences[lo].start >= LessonLength.minimum,
              let (time,quote,_) = selection(NSUnionRange(sentences[lo].range,sentences[hi].range)) else { return nil }
        return CourseExcerpt(assetID:selected.assetID,time:time,text:quote,topic:selected.topic,
                             selectionTheme:selected.selectionTheme,selectionAngle:selected.selectionAngle,
                             reviewIssue:selected.reviewIssue,originalWindow:selected.time)
    }

    func includingPriorContext(_ selected: CourseExcerpt) -> CourseExcerpt? {
        guard let i = CourseContinuity.prior(selected.text, before: selected.time.lowerBound, in: reviewSentences),
              let last = words.last(where: { $0.end <= selected.time.upperBound + 0.001 }),
              abs(last.end - selected.time.upperBound) < 0.001 else { return nil }
        var start = i
        if ["但是","可是","然而"].contains(where:reviewSentences[i].text.hasPrefix), i > 0,
           reviewSentences[i].start - reviewSentences[i-1].end < 3 { start -= 1 }
        if start > 0, reviewSentences[start].text.hasPrefix("啊"),
           reviewSentences[start].start - reviewSentences[start-1].end < 2,
           selected.time.lowerBound - reviewSentences[start-1].start < 110 { start -= 1 }
        let lower = sentences[start].range.location
        let upper = NSMaxRange(last.range)
        guard lower < upper, let (time,quote,_) = selection(NSRange(location:lower,length:upper-lower)) else { return nil }
        return CourseExcerpt(assetID:selected.assetID,time:time,text:quote,topic:selected.topic,selectionTheme:selected.selectionTheme,selectionAngle:selected.selectionAngle,
                             reviewIssue:selected.reviewIssue,originalWindow:selected.time)
    }

    func selection(_ range: NSRange) -> (ClosedRange<Double>, String, String?)? {
        guard range.length > 0,
              let first = words.first(where: { NSMaxRange($0.range) > range.location }),
              let last = words.last(where: { $0.range.location < NSMaxRange(range) }),
              last.range.location >= first.range.location else { return nil }
        let span = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let excerpt = NSMutableString(string: (text as NSString).substring(with: span))
        for heading in headings.reversed() where NSLocationInRange(heading.location, span) {
            excerpt.deleteCharacters(in: NSRange(location: heading.location - span.location, length: heading.length))
        }
        let quote = (excerpt as String).components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: "\n")
        var topic: String?
        var greatestOverlap = 0
        for i in headings.indices where i < topics.count && !topics[i].isEmpty {
            let start = NSMaxRange(headings[i])
            let end = i + 1 < headings.count ? headings[i + 1].location : (text as NSString).length
            let overlap = NSIntersectionRange(span, NSRange(location: start, length: end - start)).length
            if overlap > greatestOverlap { greatestOverlap = overlap; topic = topics[i] }
        }
        return (first.start...max(first.start, last.end), quote, topic)
    }
}

struct CourseReaderButton: View {
    @ObservedObject var model: EditorModel

    private var sources: [MediaAsset] {
        let videos = model.project.assets.filter { $0.kind == .video && $0.hasAudio }
        return videos.isEmpty ? model.project.assets.filter { $0.kind == .audio } : videos
    }

    private func open(_ source: MediaAsset) { Workspace.shared.openCourseReader(source) }
    private func primary() {
        if model.showsCourseTranscript { model.showsCourseTranscript = false; return }
        let selected = model.project.clips.first { $0.kind == .video && model.selection.contains($0.id) }?.assetID
        if let source = model.project.readingSource ?? sources.first(where: { $0.id == selected })
            ?? sources.first(where: { model.mediaSelection.contains($0.id) }) ?? sources.first { open(source) }
    }

    private var label: some View {
        Label("讲稿", systemImage: "text.alignleft")
            .font(EditorTypeface.ui(size: 13, weight: .medium))
            .foregroundStyle(model.showsCourseTranscript ? Theme.accent : Theme.text)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Theme.raised, in: Capsule()).overlay(Capsule().stroke(Theme.stroke))
    }

    var body: some View {
        Group {
            if sources.count > 1 {
                Menu { ForEach(sources) { source in Button(source.name) { open(source) } } }
                    label: { label } primaryAction: { primary() }
                    .menuStyle(.borderlessButton).fixedSize()
            } else {
                Button(action: primary) { label }.buttonStyle(.plain)
            }
        }
        .accessibilityLabel("讲稿").disabled(sources.isEmpty)
        .help("在独立工程阅读整课讲稿，首次打开会在本机识别")
    }
}

struct CourseTranscriptReader: View {
    @ObservedObject var model: EditorModel
    let close: () -> Void
    @State private var picked: UUID?

    private var sources: [MediaAsset] {
        let assets = model.project.assets
        let videos = assets.filter { $0.kind == .video && $0.hasAudio }
        return videos.isEmpty ? assets.filter { $0.kind == .audio } : videos
    }

    var body: some View {
        let items = sources
        let preferredSource = model.project.clips.first { $0.kind == .video && model.selection.contains($0.id) }?.assetID
            ?? items.first { model.mediaSelection.contains($0.id) }?.id
        if let asset = items.first(where: { $0.id == (picked ?? preferredSource) }) ?? items.first {
            CourseSourceReader(model: model, asset: asset, sources: items, pick: { picked = $0 }, close: close)
                .id(asset.id)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "text.alignleft").font(.title2)
                Text("导入有声音的课程素材后，即可阅读整课讲稿。")
                Button("返回剪辑", action: close)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct CourseSourceReader: View {
    @ObservedObject var model: EditorModel
    let asset: MediaAsset
    let sources: [MediaAsset]
    let pick: (UUID) -> Void
    let close: () -> Void
    @ObservedObject private var transcripts = Transcripts.shared
    @ObservedObject private var topics = CourseTopics.shared
    @State private var document: CourseReadingDocument?
    @State private var courseReading: CourseReadingArchive?
    @State private var showReview = false
    @State private var selected: CourseExcerpt?
    @State private var priorSelection: CourseExcerpt?
    @State private var assembly = false
    @State private var trial: CourseStoryPlan?
    @State private var mode = CourseReaderMode.fullText
    @AppStorage("course.order.v2") private var scoreOrder = 1
    @AppStorage(CourseTopicRoute.key) private var route = CourseTopicRoute.selected.rawValue
    @AppStorage(CourseAudience.key) private var audience = CourseAudience.core.rawValue
    @State private var expressions = [String:CourseExpression]()
    @State private var expressionStatus = ""
    @AppStorage(ClassroomDefaults.enabledKey) private var learning = false
    @AppStorage(ChannelReports.priorAnglesKey) private var priorAngles = Data()
    @AppStorage(ClassroomDefaults.samplesKey) private var learnedData = Data()
    @State private var reportsOpen = false
    @State private var viewerScores = [String:ViewerReport]()
    @AppStorage("courseSelectionFeedbackV1") private var feedback = Data()
    private var history:[String:SelectionFeedback] {
        (try? JSONDecoder().decode([String:SelectionFeedback].self,from:feedback)) ?? [:]
    }
    private struct ExpressionRequest: Equatable {
        let source:String
        let picks:[CourseRecommendation]?
        let offline:Bool
    }

    private func analyzeExpressions(_ doc:CourseReadingDocument) async {
        expressionStatus = ""
        guard !offline, !sourceKey.isEmpty,let list = topics.recommendations[asset.url],!list.isEmpty else { return }
        let sentences = doc.reviewSentences
        let url = asset.url
        let source = sourceKey
        let candidates = list.filter { !$0.isSourceAlternative }
        var results = [String:CourseExpression]()
        for (i,pick) in candidates.enumerated() {
            guard !Task.isCancelled else { return }
            guard let t = pick.time(in:sentences) else { continue }
            let key = source + ":" + topics.selectionKey(t,source:source)
            if let cached = expressions[key] { results[key] = cached; continue }
            expressionStatus = "表达取样 " + String(i+1) + "/" + String(candidates.count)
            let text = (pick.first...pick.last).map { pick.originalText(at:$0,in:sentences) }.joined()
            let pauses = (pick.first..<pick.last).filter { sentences[$0+1].start-sentences[$0].end > 0.8 }.count
            results[key] = await CourseExpression.analyze(url,time:t,text:text,pauses:pauses)
        }
        guard !Task.isCancelled, source == sourceKey, url == asset.url else { return }
        expressions = CourseExpression.calibrated(results)
        expressionStatus = results.isEmpty ? "" : "已分析 " + String(results.count) + " 条 · 悬停看依据"
    }
    private func preferenceScores(_ choices:[CourseRecommendation], doc:CourseReadingDocument,
                                  saved:[String:SelectionFeedback]) -> [Int:CoursePreferenceScore] {
        guard scoreOrder == 1 || scoreOrder == 2 else { return [:] }
        let personalized = scoreOrder == 2
        let profile = personalized && learning ? ClassroomDefaults.current : nil
        let recent = personalized && learning ? ((try? JSONDecoder().decode([ClassroomDefaults.Sample].self,from:learnedData)) ?? []) : []
        let angles = recent.suffix(20).compactMap { $0.selection }
        let performance = learning ? SelectionFeedback.performance(saved) : [:]
        let themes = learning ? SelectionFeedback.themePerformance(saved) : [:]
        let prior = personalized && learning && recent.count < 20
            ? ((try? JSONDecoder().decode([String:String].self,from:priorAngles)) ?? [:]) : [:]
        let priorCounts = CoursePreferenceScore.earlierCounts(prior,excluding:Set(recent.map(\.token)))
        let priorTotal = priorCounts.values.reduce(0,+)
        var scores = [Int:CoursePreferenceScore]()
        for pick in choices {
            guard let score = CourseSelectionScore.evaluate(pick,in:doc.reviewSentences),
                  let time = pick.time(in:doc.reviewSentences) else { continue }
            let token = sourceKey + ":" + topics.selectionKey(time,source:sourceKey)
            let measured = SelectionFeedback.measured(angle:score.angle,theme:pick.audienceReview?.theme,
                                                       angles:performance,themes:themes)
            let adjustment = personalized
                ? SelectionFeedback.adjustment(score.angle,history:saved,excluding:token,performance:[score.angle:measured]) : measured
            scores[pick.id] = CoursePreferenceScore(rule:score.total,review:viewerScores[token]?.score ?? pick.audienceReview?.score,
                vote:personalized ? (saved[token]?.vote ?? 0) : 0,delivery:expressions[token]?.bonus ?? 0,
                feedback:adjustment,
                length:time.upperBound-time.lowerBound,median:profile?.seconds,
                similar:angles.filter { $0 == score.angle }.count, sampleCount:recent.count,
                earlier:priorTotal, earlierSimilar:priorCounts[score.angle] ?? 0, measured:measured, personalized:personalized)
        }
        return scores
    }

    private func ordered(_ choices:[CourseRecommendation], doc:CourseReadingDocument,
                         scores:[Int:CoursePreferenceScore]) -> [CourseRecommendation] {
        if scoreOrder == 0 { return choices }
        if scoreOrder == 3 { return CourseSelectionScore.sorted(choices,in:doc.reviewSentences) }
        return choices.sorted {
            if $0.reviewTier != $1.reviewTier { return $0.reviewTier < $1.reviewTier }
            return (scores[$0.id]?.total ?? -100) > (scores[$1.id]?.total ?? -100)
        }
    }

    @AppStorage("magicEnabled") private var magicEnabled = true
    @State private var exportFailure: String?
    @State private var offline = false

    @State private var sourceKey = ""
    private var allPicks: [CourseRecommendation]? { topics.recommendations[asset.url] ?? topics.provisional[asset.url] }
    private var pickList: CoursePickList {
        CoursePickList(allPicks ?? [], sentences: document?.reviewSentences ?? [],
                       completed: topics.completed[sourceKey] ?? [], mode: mode)
    }

    var body: some View {
        let list = pickList
        let recommendedOnly = mode.showsRecommendations
        let displayed = (showReview ? list.review : list.ready) + (mode == .includingCompleted ? list.finished : [])
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("整课讲稿").font(.system(size: 19, weight: .semibold))
                Spacer()
                if let document, !document.words.isEmpty {
                    Button { export(document) } label: { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("导出讲稿").help("导出带原片时间的文本")
                }
                Button(action: close) { Image(systemName: "xmark") }
                    .accessibilityLabel("收起讲稿").help("返回剪辑预览")
            }
            .buttonStyle(.plain).padding(.top, 18).padding(.horizontal, 20)
            HStack(spacing: 8) {
                if sources.count > 1 {
                    Menu(asset.name) {
                        ForEach(sources) { source in Button(source.name) { pick(source.id) } }
                    }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(asset.name).lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(CourseReadingDocument.clock(asset.duration.rounded())).monospacedDigit()
            }
            .foregroundStyle(Theme.textDim).font(.system(size: 12))
            .padding(.horizontal, 20).padding(.top, 7).padding(.bottom, 14)
            if let state = topics.status[asset.url],
               !(recommendedOnly && displayed.isEmpty && topics.isGenerating(asset.url)) {
                HStack {
                    analysisProgress(state)
                    if !topics.isGenerating(asset.url), let document {
                        Button("继续生成") {
                            topics.generate(document.paragraphs, sentences: document.reviewSentences, source: asset.url, media:asset, fps:model.project.fps,
                                            file: model.fileURL, reading: courseReading)
                        }
                            .font(.system(size: 11))
                    }
                }.padding(.horizontal, 20).padding(.bottom, 8)
            }
            Hairline()
            if let document, !document.words.isEmpty {
                HStack(spacing: 6) {
                    CourseReaderFilters(mode: mode, count: allPicks == nil ? nil : displayed.count,
                                        hasCompleted: list.completedCount > 0) { next in
                        if mode.showsRecommendations != next.showsRecommendations { showReview = false }
                        mode = next
                        priorSelection = nil
                        trial = nil
                        selected = nil
                    }
                    Spacer(minLength: 2)
                    if topics.recommendations[asset.url] != nil {
                        Text(topics.isGenerating(asset.url) ? "已通读 \(document.headings.count) 段" : "已通读 \(document.headings.count) 段 · 100%")
                            .font(.system(size: 11)).foregroundStyle(Theme.textDim).lineLimit(1)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 9)
                Hairline()
                if recommendedOnly {
                    HStack {
                        CourseModelMenu()
                        CourseAudienceMenu()
                        Spacer(minLength:0)
                    }.font(.caption).padding(.horizontal,16).padding(.vertical,6)
                    HStack {
                        Picker("排序", selection: $scoreOrder) {
                            Text("智能").tag(1)
                            Text("偏好").tag(2)
                            Text("原序").tag(0)
                            Text("规则").tag(3)
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:215)
                        Spacer()
                        if topics.recommendations[asset.url] != nil, !topics.isGenerating(asset.url),
                           let start = document.reviewSentences.first?.start, let end = document.reviewSentences.last?.end,
                           list.ready.count < CourseSelectionScore.target(seconds:end-start) {
                            Button("再找选题") {
                                topics.generate(document.paragraphs, sentences:document.reviewSentences, source:asset.url, media:asset, fps:model.project.fps,
                                                file:model.fileURL, reading:courseReading, supplement:true)
                            }.font(.caption).help("保留已有选段，用当前模型从其余段落找有完整讲解的选题。")
                        }
                    }
                    .padding(.horizontal,16)
                    HStack {
                        Text(topics.modelLabels[asset.url] ?? "正在准备模型").font(.caption).lineLimit(1)
                            .foregroundStyle(Theme.textDim).help(CourseAudience.selected.focus)
                        Spacer()
                        Button(showReview ? "回到精选 \(list.ready.count)" : "待复核 \(list.review.count)") {
                            showReview.toggle()
                            selected = nil
                            priorSelection = nil
                            trial = nil
                        }.font(.caption).disabled(!showReview && list.review.isEmpty)
                    }.padding(.horizontal,16).padding(.vertical,6)
                    HStack {
                        let count = history.values.filter { $0.views > 0 && !$0.angle.isEmpty }.count
                        Text(learning ? (count == 0 ? "学习中 · 暂无播放数据" : "学习中 · \(count) 条播放数据") : "学习已关闭")
                            .font(.caption).lineLimit(1).help(expressionStatus)
                        Spacer()
                        Button("视频号数据") { reportsOpen = true }.font(.caption)
                    }.padding(.horizontal,16)
                    .sheet(isPresented:$reportsOpen) { ChannelReportPanel() }
                    if let priorSelection, let selected {
                        CourseStoryPreview(model:model,asset:asset,original:priorSelection,expanded:selected,story:trial) {
                            self.selected = priorSelection
                            self.priorSelection = nil
                            trial = nil
                        }
                        .id(selected.time)
                    } else {
                        recommendationList(document, picks: displayed)
                        .task(id:ExpressionRequest(source:sourceKey,picks:topics.recommendations[asset.url],offline:offline)) {
                            await analyzeExpressions(document)
                        }
                    }
                } else {
                    CourseReadingText(document: document, play: { if !offline { model.audition(asset, from: $0) } },
                                      selectPick: { selected = document.excerpt(for: $0, asset: asset.id) },
                                      selectionChanged: { selection in
                        selected = selection.map { CourseExcerpt(assetID: asset.id, time: $0.0, text: $0.1, topic: $0.2) }
                    })
                }
                Hairline()
                VStack(alignment: .leading, spacing: 8) {
                    if offline {
                        Text("重新连接原片后可试听或剪辑。")
                    } else if let selected {
                        if let issue = selected.reviewIssue {
                            Text("需复核 · " + issue).font(.caption).foregroundStyle(.orange).lineLimit(3)
                        }
                        if magicEnabled, priorSelection == nil, asset.kind == .video, model.project.clips.isEmpty {
                            Button("整课同题试剪") { assembly = true }
                                .sheet(isPresented:$assembly) {
                                    CourseAssemblyPanel(model:model,asset:asset,anchor:selected,
                                        choices:CourseAssembly.suggestions(for:selected,in:document.reviewSentences))
                                }
                        }
                        if magicEnabled, let expanded = document.contextProposal(selected) {
                            Button("补入上下文并复审  " + expanded.timeLabel) {
                                model.prepareCourseEdit(expanded)
                            }.buttonStyle(CourseSelectionButtonStyle(primary:true)).disabled(offline)
                            .help("点击后将扩大的原声范围交给剪辑面板。仅复审通过才会应用。")
                        }
                        HStack {
                            Text(selected.timeLabel).monospacedDigit()
                            if recommendedOnly, priorSelection == nil, selected.time.upperBound-selected.time.lowerBound <= 300 {
                                Button("复核问答") {
                                    self.priorSelection = selected
                                    trial = courseReading.flatMap { CourseStoryPlan.propose(selected,transcript:$0.transcript,fps:model.project.fps) }
                                }.trialTarget("复核问答")
                            }
                            if recommendedOnly, priorSelection == nil, let expanded = document.includingPriorContext(selected) {
                                Button("补入上文 " + CourseReadingDocument.clock(expanded.time.lowerBound)) {
                                    self.priorSelection = selected
                                    self.selected = expanded
                                    trial = courseReading.flatMap { CourseStoryPlan.propose(expanded,transcript:$0.transcript,fps:model.project.fps) }
                                }.trialTarget("补入上文").help("上文提到了同一问题的依据。点按扩大选段后可试听，点还原选段可撤回。")
                            }
                        }
                    } else if recommendedOnly && !displayed.isEmpty {
                        Text("点选推荐，即可试听原声或交给智能剪辑。")
                    } else if !recommendedOnly {
                        Text("点一句回听原声，拖选正文后可试听或剪辑。")
                    }
                    HStack(spacing: 8) {
                        Button {
                            guard let selected else { return }
                            model.audition(asset, from: selected.time.lowerBound, to: selected.time.upperBound)
                        } label: {
                            Label("试听选段", systemImage: "play.fill")
                        }
                        .buttonStyle(CourseSelectionButtonStyle(primary: false))
                        Button {
                            guard let selected else { return }
                            let sentences = document.reviewSentences
                            let before = sentences.last { $0.end <= selected.time.lowerBound }
                            let after = sentences.first { $0.start >= selected.time.upperBound }
                            let start = max(0, selected.time.lowerBound - 12, before?.start ?? selected.time.lowerBound)
                            let end = min(asset.duration, selected.time.upperBound + 12, after?.end ?? selected.time.upperBound)
                            model.audition(asset, from: start, to: end)
                        } label: {
                            Label("听前后句", systemImage: "waveform")
                        }
                        .buttonStyle(CourseSelectionButtonStyle(primary: false))
                        if magicEnabled {
                            Button {
                                if let selected { model.prepareCourseEdit(selected) }
                            } label: {
                                let short = selected.map { $0.reviewIssue != nil && $0.time.upperBound - $0.time.lowerBound < LessonLength.minimum } ?? false
                                Label(short ? "手动指定剪法" : (selected?.reviewIssue != nil ? "按原范围复审" : (priorSelection == nil ? "交给智能剪辑" : "整段交给助手")), systemImage: "wand.and.stars")
                            }
                            .buttonStyle(CourseSelectionButtonStyle(primary: priorSelection == nil && selected?.reviewIssue == nil))
                        }
                    }
                    .disabled(selected == nil || offline)
                }
                .font(.system(size: 12)).foregroundStyle(Theme.textDim)
                .padding(.horizontal, 14).padding(.vertical, 10)
            } else {
                emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.panel)
        .onAppear {
            offline = !FileManager.default.fileExists(atPath: asset.url.path)
            if offline {
                model.returnToEditedPreview()
            } else if model.project.clips.isEmpty || model.originalPreview != nil {
                model.previewOriginal(asset)
            }
            loadTranscript()
        }
        .onChange(of: [route,audience]) { _,_ in
            guard let document else { return }
            viewerScores.removeAll()
            selected = nil
            priorSelection = nil
            trial = nil
            topics.generate(document.paragraphs,sentences:document.reviewSentences,source:asset.url, media:asset, fps:model.project.fps,
                            file:model.fileURL,reading:courseReading)
        }
        .onChange(of: transcripts.state(for: asset.url)) { _, state in
            if state == .ready { loadTranscript() }
        }
        .task(id: asset.url) {
            sourceKey = ""
            let key = await topics.loadCompleted(for: asset, file:model.fileURL)
            guard !Task.isCancelled else { return }
            sourceKey = key
            if model.project.courseSelection != nil { topics.recordCut(model.project,reopened:true) }
        }
        .onChange(of: topics.titles[asset.url]) { _, titles in
            if let titles, let original = courseReading?.transcript {
                document = CourseReadingDocument(original, topics: titles, recommendations: list.pending)
            }
        }
        .onChange(of: list.pending) { _, pending in
            if let original = courseReading?.transcript {
                document = CourseReadingDocument(original, topics: topics.titles[asset.url] ?? [], recommendations: pending)
            }
        }
        .alert("讲稿导出失败", isPresented: Binding(get: { exportFailure != nil }, set: { if !$0 { exportFailure = nil } })) {
            Button("好") { exportFailure = nil }
        } message: { Text(exportFailure ?? "") }
    }

    private func loadTranscript() {
        guard document == nil else { return }
        let saved = CourseReadingArchive.read(model.fileURL, assetID: asset.id)
        if let existing = transcripts.transcript(for: asset.url) ?? saved?.transcript {
            let archive = saved.flatMap { $0.transcript == existing ? $0 : nil }
                ?? CourseReadingArchive(assetID: asset.id, transcript: existing, topics: [])
            let oldTitles = archive.topics
            let oldPicks = archive.currentRecommendations
            courseReading = archive
            let reading = CourseReadingDocument(existing, topics: oldTitles, recommendations: oldPicks ?? [])
            document = reading
            topics.generate(reading.paragraphs, sentences: reading.reviewSentences, source: asset.url, media:asset, fps:model.project.fps, file: model.fileURL, reading: archive)
            let picks = pickList.pending
            if let labels = topics.titles[asset.url], labels != oldTitles || picks != (oldPicks ?? []) {
                document = CourseReadingDocument(existing, topics: labels, recommendations: picks)
            }
        } else if !offline && transcripts.state(for: asset.url) == nil {
            transcripts.make(asset.url, soon: true)
        }
    }

    private func analysisProgress(_ state: CourseAnalysisProgress) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(state.title)
                Spacer(minLength: 4)
                if let percent = state.percent { Text(percent).fontWeight(.semibold).monospacedDigit() }
            }
            if let fraction = state.fraction {
                ProgressView(value: fraction).tint(Theme.accent)
                Text(state.detail).font(.caption).monospacedDigit().foregroundStyle(Theme.textDim)
            }
        }
        .font(.system(size: 13)).foregroundStyle(Theme.text)
    }

    @ViewBuilder private func recommendationList(_ doc: CourseReadingDocument, picks: [CourseRecommendation]) -> some View {
        let records = history
        let scores = preferenceScores(picks,doc:doc,saved:records)
        let visible = ordered(picks,doc:doc,scores:scores)
        if visible.isEmpty {
            VStack(spacing: 9) {
                if topics.isGenerating(asset.url) {
                    Text("正在分析整课讲稿").font(.headline).foregroundStyle(Theme.text)
                    if let state = topics.status[asset.url] {
                        analysisProgress(state).frame(maxWidth: 320).padding(.horizontal, 20)
                    }
                } else if topics.recommendations[asset.url] != nil {
                    Text(showReview ? "暂无待复核的片段" : (pickList.review.isEmpty ? "暂无新的精选片段，可查看已剪内容或从全文选段。" : "没有通过初审的待剪片段，可在「待复核」中补入上下文。"))
                } else {
                    Text("推荐尚未生成")
                }
            }
            .font(.system(size: 13)).foregroundStyle(Theme.textDim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(visible) { pick in
                        if let time = pick.time(in: doc.reviewSentences) {
                            let chosen = selected?.time == time
                            let completed = topics.completed[sourceKey] ?? []
                            let key = topics.selectionKey(time,source:sourceKey)
                            let files = topics.cutFiles[sourceKey]?[key]
                            Button {
                                selected = doc.excerpt(for: pick, asset: asset.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 7) {
                                        Text(CourseReadingDocument.clock(time.lowerBound) + " – " + CourseReadingDocument.clock(time.upperBound))
                                            .monospacedDigit()
                                        Text(completed.contains(key) ? (files?.export == nil ? "已成片" : "已导出") : "待剪")
                                            .foregroundStyle(Theme.accent)
                                        if !completed.contains(key), CourseTopics.overlapsCut(time, ranges: completed) {
                                            Text("与已剪片段重叠")
                                        }
                                        Spacer(minLength: 1)
                                        if chosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                                    }.font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
                                    if let score = CourseSelectionScore.evaluate(pick,in:doc.reviewSentences) {
                                        HStack {
                                            Text((pick.reviewIssue(in:doc.reviewSentences) == nil ? pick.badge : "需复核") + " · " + score.angle)
                                            Spacer()
                                            Text("\(Int((time.upperBound-time.lowerBound).rounded())) 秒")
                                            if let rank = scores[pick.id] {
                                                Text((scoreOrder == 1 ? "智能 " : "偏好 ") + "\(rank.total) 分").bold().foregroundStyle(Theme.accent)
                                            } else {
                                                Text("规则 \(score.total) 分").bold().foregroundStyle(Theme.accent)
                                            }
                                        }.font(.system(size:13,weight:.medium))
                                        if let review = pick.audienceReview, scoreOrder != 3 {
                                            Text("观众复评 \(review.score) · " + review.motive).font(.caption)
                                                .foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true)
                                        } else {
                                            Text(score.detail).font(.caption).foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true)
                                        }
                                    } else {
                                        Text("原话备选 · 未评分").font(.caption).foregroundStyle(Theme.textDim)
                                    }
                                    Text(pick.title).font(.system(size: 16, weight: .semibold))
                                    (Text(pick.isSourceAlternative ? "原话依据　" : "推荐理由　").fontWeight(.semibold) + Text(pick.reason))
                                        .font(.system(size: 14)).lineSpacing(3)
                                    let evidence = pick.evidence ?? pick.last
                                    Text("原话 " + CourseReadingDocument.clock(doc.reviewSentences[evidence].start) + "　" + pick.originalText(at:evidence,in:doc.reviewSentences)).font(.system(size: 12)).lineSpacing(2)
                                        .foregroundStyle(Theme.textDim).lineLimit(2)
                                }
                                .foregroundStyle(Theme.text).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(11)
                                .background(chosen ? Theme.accent.opacity(0.09) : Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(chosen ? Theme.accent : Theme.stroke))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).trialTarget(pick.title).accessibilityLabel(pick.title)
                            .accessibilityValue(pick.reason).accessibilityAddTraits(chosen ? .isSelected : [])
                            if let score = CourseSelectionScore.evaluate(pick,in:doc.reviewSentences) {
                                let token = sourceKey + ":" + key
                                if let rank = scores[pick.id] {
                                    DisclosureGroup("排序依据 · \(rank.total) 分") {
                                        Text("前 3 秒原话 · " + CourseSelectionScore.opening(pick,in:doc.reviewSentences))
                                            .fixedSize(horizontal:false,vertical:true)
                                        Text(rank.detail).fixedSize(horizontal:false,vertical:true)
                                            .frame(maxWidth:.infinity,alignment:.leading)
                                    }.font(.caption)
                                }
                                if let review = pick.audienceReview {
                                    AudienceReviewDetails(review:review,pick:pick,sentences:doc.reviewSentences, offline:offline) { start in
                                        model.audition(asset,from:start,to:time.upperBound)
                                    }
                                } else if !topics.isGenerating(asset.url) {
                                    Text("自动复评未完成，可手动复评").font(.caption).foregroundStyle(Theme.textDim)
                                }
                                let ending = doc.reviewSentences[pick.last].start
                                Button {
                                    if !offline { model.audition(asset,from:ending,to:time.upperBound) }
                                } label: {
                                    Text("回听末句 " + CourseReadingDocument.clock(ending) + "　" + pick.originalText(at:pick.last,in:doc.reviewSentences))
                                        .fixedSize(horizontal:false,vertical:true).multilineTextAlignment(.leading)
                                }.buttonStyle(.plain).font(.caption).disabled(offline)
                                if let cue = expressions[token] {
                                    Text(cue.description).font(.caption).foregroundStyle(Theme.textDim).help(cue.detail)
                                }
                                if !sourceKey.isEmpty {
                                    ChannelLink(token:token,angle:score.angle,theme:pick.audienceReview?.theme)
                                }
                                CourseInsight(pick:pick,doc:doc,asset:asset,waveform:model.media.waveforms[asset.id],
                                              cue:expressions[token],angle:score.angle,record:records[token],report:$viewerScores[token],replay:{ t in if !offline { model.audition(asset,from:t) } }) { entry in
                                    var updated = history
                                    var value = entry
                                    if let theme = pick.audienceReview?.theme { value?.theme = theme }
                                    updated[token] = value
                                    if let data = try? JSONEncoder().encode(updated) { feedback = data }
                                }.id(token + pick.title).disabled(sourceKey.isEmpty)
                            }
                            if completed.contains(key) {
                                Button("恢复待剪") { topics.returnToPending(key,key:sourceKey) }
                                    .font(.caption).help("保留成片工程、导出文件和已有评价，仅将选段移回待剪列表。")
                            }
                            if let files {
                                HStack {
                                    if let url = files.project, FileManager.default.fileExists(atPath: url.path) {
                                        Button("打开成片工程") { Workspace.shared.open(url) }
                                    }
                                    if let url = files.export, FileManager.default.fileExists(atPath: url.path) {
                                        Button("查看导出文件") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                    }
                                }
                            }
                        }
                    }
                }.padding(.horizontal, 12).padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if offline {
            Text("请先重新连接原片文件。")
        } else if document != nil {
            Text("这份素材没有识别到口播。")
        } else if !Transcripts.available || transcripts.state(for: asset.url) == .unsupported {
            Text("当前系统或语音识别语言不支持本机转写。")
        } else if transcripts.state(for: asset.url) == .failed {
            VStack(spacing: 12) {
                Text(transcripts.failureReasons[asset.url.path] ?? "整课转写未完成")
                Button("重新识别") { transcripts.make(asset.url, soon: true) }
            }
        } else if let progress = transcripts.progress(for: asset.url) {
            VStack(alignment: .leading, spacing: 10) {
                switch progress.step {
                case .recognizing(let seconds):
                    let total = asset.duration
                    if total.isFinite && total > 0 {
                        let done = min(seconds, total)
                        let fraction = done / total
                        HStack {
                            Text("正在本机转写原片")
                            Spacer()
                            Text("\(Int((fraction * 100).rounded(.down)))%").monospacedDigit()
                        }
                        ProgressView(value: fraction).tint(Theme.accent)
                        Text("已处理 \(CourseReadingDocument.clock(done)) / \(CourseReadingDocument.clock(total))")
                            .font(.caption).monospacedDigit()
                    } else {
                        Text("正在本机转写原片")
                        Text("已处理 \(CourseReadingDocument.clock(seconds))").monospacedDigit()
                    }
                case .waitingForPlayback: Label("等待当前播放结束后转写", systemImage: "pause.circle")
                case .preparing: Label("正在准备原片音频和语音识别", systemImage: "waveform")
                case .installingLanguage: Label("正在安装本机语音识别资源", systemImage: "arrow.down.circle")
                case .organizing: Label("正在整理逐字稿和时间码", systemImage: "text.alignleft")
                }
                TimelineView(.periodic(from: progress.updated, by: 5)) { tick in
                    let elapsed = max(0, Int(tick.date.timeIntervalSince(progress.updated)))
                    if elapsed >= 30 {
                        Text("上次进度更新于 \(Duration.seconds(elapsed).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))前")
                            .font(.caption).foregroundStyle(Theme.textDim)
                    }
                }
            }
            .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
            .frame(maxWidth: 340).padding(.horizontal, 20)
        } else {
            Text(transcripts.state(for: asset.url) == .waiting ? "已排队，等待本机转写" : "正在读取讲稿")
        }
    }

    private func export(_ doc: CourseReadingDocument) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = asset.name + "-整课讲稿.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = courseReading.map { CourseReadingDocument($0.transcript, topics: doc.topics).text } ?? doc.text
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { exportFailure = error.localizedDescription }
    }
}

private struct CourseSelectionButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = primary ? Theme.accent : Theme.text
        let ink = primary ? Color.black : Theme.onText
        return configuration.label
            .labelStyle(.titleAndIcon)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 36)
            .foregroundStyle(enabled ? ink : Theme.textDim)
            .background(enabled ? fill : Theme.button, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Native selectable text allows a drag across lines or paragraphs without seeking.
private struct CourseReadingText: NSViewRepresentable {
    let document: CourseReadingDocument
    let play: (Double) -> Void
    let selectPick: (CourseRecommendation) -> Void
    let selectionChanged: (((ClosedRange<Double>, String, String?))?) -> Void

    final class ReaderTextView: NSTextView {
        var seekAtCharacter: ((Int) -> Void)?
        override func mouseDown(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            super.mouseDown(with: event)
            guard event.clickCount == 1, selectedRange().length == 0,
                  event.modifierFlags.intersection([.shift, .command, .option]).isEmpty,
                  let container = textContainer, let manager = layoutManager else { return }
            let origin = textContainerOrigin
            let location = CGPoint(x: p.x - origin.x, y: p.y - origin.y)
            let glyph = manager.glyphIndex(for: location, in: container)
            guard glyph < manager.numberOfGlyphs,
                  manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).contains(location) else { return }
            seekAtCharacter?(manager.characterIndexForGlyph(at: glyph))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var document: CourseReadingDocument?
        var refreshing = false
        var selected: (((ClosedRange<Double>, String, String?))?) -> Void = { _ in }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !refreshing, let view = notification.object as? NSTextView else { return }
            selected(document?.selection(view.selectedRange()))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = ReaderTextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isRichText = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 16, height: 16)
        view.delegate = context.coordinator
        view.setAccessibilityLabel("整课讲稿正文")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ReaderTextView else { return }
        context.coordinator.selected = selectionChanged
        view.seekAtCharacter = { [weak view] index in
            if let note = document.notes.first(where: { NSLocationInRange(index, NSUnionRange($0.badge, $0.reason)) }),
               let range = document.range(for: note.pick) {
                view?.setSelectedRange(range)
                selectPick(note.pick)
            } else if let sentence = document.sentence(atCharacter: index) {
                play(sentence.start)
            }
        }
        guard context.coordinator.document !== document else { return }
        let previous = context.coordinator.document
        let selected = view.selectedRange()
        let origin = scroll.contentView.bounds.origin
        context.coordinator.refreshing = true
        defer { context.coordinator.refreshing = false }
        context.coordinator.document = document
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        let body = NSMutableAttributedString(string: document.text, attributes: [
            .font: NSFont.systemFont(ofSize: 16), .foregroundColor: Theme.NS.text, .paragraphStyle: style,
        ])
        let timeStyle = NSMutableParagraphStyle()
        timeStyle.paragraphSpacing = 5
        for heading in document.headings {
            body.addAttributes([.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                                .foregroundColor: Theme.NS.accent, .paragraphStyle: timeStyle], range: heading)
            if heading.length > 12 {
                body.addAttributes([.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: Theme.NS.text],
                                   range: NSRange(location: heading.location + 12, length: heading.length - 12))
            }
        }
        for note in document.notes {
            body.addAttributes([.font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: Theme.NS.accent], range: note.badge)
            body.addAttributes([.font: NSFont.systemFont(ofSize: 13, weight: .regular), .foregroundColor: Theme.NS.textDim], range: note.reason)
        }
        view.textStorage?.setAttributedString(body)
        if let previous {
            let start = document.character(selected.location, from: previous)
            let end = document.character(NSMaxRange(selected), from: previous)
            view.setSelectedRange(NSRange(location: start, length: max(0, end - start)))
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            view.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
    }
}

struct CoursePreferenceScore {
    let rule: Int
    let review: Int?
    let vote, delivery, feedback: Int
    let length: Double
    let median: Double?
    let similar, sampleCount: Int
    var earlier = 0, earlierSimilar = 0
    var measured = 0, personalized = true
    static func earlierCounts(_ registered:[String:String], excluding learned:Set<String>) -> [String:Int] {
        registered.reduce(into:[:]) { counts, entry in
            if !learned.contains(entry.key) { counts[entry.value,default:0] += 1 }
        }
    }
    // Old registrations do not carry an ordered history, duration or audience evidence.
    var earlierBonus: Int {
        guard earlier >= 3, earlierSimilar >= 2, sampleCount < 20 else { return 0 }
        let share = Double(earlierSimilar) / Double(earlier)
        return Int((min(2,5 * share) * Double(20 - sampleCount) / 20).rounded())
    }

    var base: Int { review.map { (4 * $0 + rule + 2) / 5 } ?? rule }
    var timing: Int { median.map { abs($0-length) <= 10 ? 4 : 0 } ?? 0 }
    // A frequently exported angle is a weak preference, never evidence of audience retention.
    var familiarity: Int { similar > 10 ? max(-3, 5 - (similar - 10)) : min(5,similar) }
    var total: Int {
        guard rule > 0 else { return 0 }
        return base + vote*10 + feedback + timing + delivery + familiarity + earlierBonus
    }
    var detail: String {
        let initial = review.map { "复评 \($0) × 80% ＋ 规则 \(rule) × 20% ≈ \(base)" } ?? "规则 \(rule)，暂无复评"
        let performance = "。发布表现调整 \(measured)，表达加 \(delivery)。"
        if !personalized { return initial + performance + "智能分仅用于排序。" }
        let learned = median.map {
            "近期 \(sampleCount) 条导出中位时长 \(Int($0.rounded())) 秒，时长加 \(timing)。最近 \(min(20,sampleCount)) 条有 \(similar) 条同类，选题调整 \(familiarity)。"
        } ?? (earlier > 0 ? "尚无新导出的时长样本。" : "未使用自动学习样本。")
        let prior = earlier > 0 ? "历史导出选题中同类 \(earlierSimilar)/\(earlier) 条，加 \(earlierBonus) 分。" : ""
        return initial + performance + "本条投票 \(vote*10)，同类投票调整 \(feedback-measured)。\n" + learned + prior + "\n偏好分用于排序，不代表完播率。"
    }
}

struct SelectionFeedback: Codable {
    var angle: String
    var vote = 0
    var views = 0
    var likes = 0
    var completion: Double?
    // Missing metrics stay nil for legacy reports. Zero is a measured value.
    var retention3: Double?
    var comments: Int?
    var shares: Int?
    var saves: Int?
    var account: String?
    var theme: String? = nil

    private var confidence: Double { min(1, max(0, Double(views) / 500)) }
    private var metrics: [(String, Double, Double)] {
        guard views > 0 else { return [] }
        var result = [(String, Double, Double)]()
        if let x = retention3, (0...100).contains(x) { result.append(("开场", (x - 50)/50, 0.32)) }
        if let x = completion, (0...100).contains(x) { result.append(("完播", (x - 50)/50, 0.38)) }
        for (label,count,weight) in [("点赞",Optional(likes),0.06),("评论",comments,0.05),("转发",shares,0.10),("收藏",saves,0.09)] {
            if let count, count >= 0 {
                result.append((label,min(1,Double(count) / Double(views) * 25),weight))
            }
        }
        return result
    }

    // Compare each available metric only against comparable posts from the same account.
    // Shrink small samples, cap influence and never treat publishing the same cut twice as two votes.
    static func performance(_ history:[String:Self]) -> [String:Int] {
        let posts = history.values.filter { $0.views > 0 && !$0.angle.isEmpty }
        var groups = [String:(Double,Double)]()
        for cohort in Dictionary(grouping:posts,by:{ $0.account ?? "" }).values {
            var baselines = [String:(sum:Double,n:Double)]()
            for post in cohort {
                for (name,value,_) in post.metrics {
                    baselines[name,default:(0,0)].sum += value * post.confidence
                    baselines[name,default:(0,0)].n += post.confidence
                }
            }
            for post in cohort {
                let evidence = post.metrics.reduce(0.0) { total,metric in
                    let (name,value,weight) = metric
                    let base = baselines[name] ?? (0.0,0.0)
                    return total + weight * (value - base.0 / (base.1 + 1.0))
                }
                groups[post.angle,default:(0,0)].0 += post.confidence * evidence
                groups[post.angle,default:(0,0)].1 += post.confidence
            }
        }
        return groups.mapValues { Int((10 * tanh(2 * $0.0 / (1 + $0.1))).rounded()) }
    }

    // A post can describe the same subject with different hooks. Use one bounded adjustment,
    // falling back to the original angle when older reports have no topic metadata.
    static func themePerformance(_ history:[String:Self]) -> [String:Int] {
        performance(history.compactMapValues { entry in
            guard let theme = entry.theme, !theme.isEmpty, theme != "其他" else { return nil }
            var tagged = entry
            tagged.angle = theme
            return tagged
        })
    }

    static func measured(angle:String,theme:String?,angles:[String:Int],themes:[String:Int]) -> Int {
        guard let theme, let subject = themes[theme] else { return angles[angle] ?? 0 }
        guard let style = angles[angle] else { return subject }
        return Int((0.6 * Double(subject) + 0.4 * Double(style)).rounded())
    }

    static func adjustment(_ angle:String, history:[String:Self], excluding:String? = nil, performance scores:[String:Int]? = nil) -> Int {
        let votes = history.filter { $0.key != excluding && $0.value.angle == angle }.values.reduce(0.0) { $0 + Double($1.vote) }
        return max(-10, min(10, Int((5 * tanh(votes/3)).rounded()) + ((scores ?? performance(history))[angle] ?? 0)))
    }

    static func recap(_ history:[String:Self]) -> String {
        let posts = history.values.filter { $0.views > 0 }
        guard !posts.isEmpty else { return "尚无已关联的播放数据。导出只代表剪辑偏好。" }
        let changes = performance(history)
        let trends = changes.keys.sorted().map { angle in
            let n = changes[angle] ?? 0
            return angle + " " + (n > 0 ? "+" : "") + String(n)
        }
        let hooks = posts.filter { $0.retention3 != nil }.count
        var summary = "\(posts.count) 条有播放数据，其中 \(hooks) 条含 3 秒留存。按账号比较同类作品，样本少时降低影响。\n" + trends.joined(separator:" · ")
        // Only compare paired metrics in the same account. Show a testable idea, not a causal verdict.
        let usable = posts.filter { $0.views >= 500 && $0.retention3 != nil && $0.completion != nil && !$0.angle.isEmpty }
        let accounts = Dictionary(grouping:usable,by:{ $0.account ?? "" })
        var gap = 10.0, suggestion = ""
        for account in accounts.keys.sorted() {
            guard let cohort = accounts[account], cohort.count >= 4 else { continue }
            let grouped = Dictionary(grouping:cohort,by:{ $0.angle })
            for angle in grouped.keys.sorted() {
                guard let group = grouped[angle], group.count >= 2, cohort.count - group.count >= 2 else { continue }
                let others = cohort.filter { $0.angle != angle }
                func difference(_ metric: (Self) -> Double?) -> Double {
                    others.compactMap(metric).reduce(0,+) / Double(others.count) -
                        group.compactMap(metric).reduce(0,+) / Double(group.count)
                }
                let early = difference { $0.retention3 }, finish = difference { $0.completion }
                let loss = max(early,finish)
                guard loss > gap else { continue }
                gap = loss
                let label = account.isEmpty ? "" : account + " · "
                let test = early >= finish ? "3 秒留存" : "完播率"
                let change = early >= finish ? "试试从原话中的具体问题开场。" : "试试缩短中段铺垫，提前交代做法。"
                suggestion = "\n" + label + angle + "（\(group.count) 条）的平均" + test +
                    "比其他选题低 \(Int(loss.rounded())) 个百分点。" + change
            }
        }
        let themes = themePerformance(history)
        if !themes.isEmpty {
            summary += "\n话题调整 · " + themes.keys.sorted().map { "\($0) \(themes[$0] ?? 0)" }.joined(separator:" · ")
        }
        summary += suggestion
        return summary
    }
}

private struct SelectionFeedbackForm: View {
    @Environment(\.dismiss) private var dismiss
    let angle:String
    let save:(SelectionFeedback?) -> Void
    @State var record:SelectionFeedback
    @State var percent:String
    @State var retention = ""
    @State var discussion = ""
    @State var forwarding = ""
    @State var favorites = ""
    private func rateOK(_ text:String) -> Bool {
        text.isEmpty || (record.views > 0 && (0...100).contains(Double(text) ?? -1))
    }
    private func countOK(_ text:String) -> Bool {
        text.isEmpty || (record.views > 0 && (0...1_000_000_000_000).contains(Int(text) ?? -1))
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("选题偏好与发布反馈").font(.headline)
            Text(angle + " · 仅存本机。投票影响偏好，发布数据用于学习。").font(.caption)
            Picker("偏好",selection:$record.vote) {
                Text("少推荐").tag(-1)
                Text("中立").tag(0)
                Text("喜欢").tag(1)
            }.pickerStyle(.segmented)
            TextField("播放量",value:$record.views,format:.number)
            TextField("点赞数",value:$record.likes,format:.number)
            TextField("完播率 %（可留空）",text:$percent)
            TextField("3 秒留存率 %（可留空）",text:$retention)
            HStack {
                TextField("评论数",text:$discussion)
                TextField("转发数",text:$forwarding)
                TextField("收藏数",text:$favorites)
            }
            Text("没有的数据请留空，百分比填 0 到 100。").font(.caption)
            let valid = record.views >= 0 && record.likes >= 0 && record.likes <= record.views &&
                rateOK(percent) && rateOK(retention) && countOK(discussion) && countOK(forwarding) && countOK(favorites)
            if !valid { Text("请核对播放、互动次数和百分比。").foregroundStyle(.orange) }
            HStack {
                Button("清除此条反馈") { save(nil); dismiss() }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    record.angle = angle
                    record.completion = Double(percent)
                    record.retention3 = Double(retention)
                    record.comments = Int(discussion)
                    record.shares = Int(forwarding)
                    record.saves = Int(favorites)
                    save(record)
                    dismiss()
                }.disabled(!valid)
            }
        }.padding(20).frame(width:390)
    }
}

private struct AudienceReviewDetails: View {
    let review: CourseAudienceReview
    let pick: CourseRecommendation
    let sentences: [CourseReviewSentence]
    let offline: Bool
    let replay: (Double) -> Void

    @ViewBuilder private func evidence(_ offset: Int, label: String) -> some View {
        if (0...(pick.last - pick.first)).contains(offset) {
            let index = pick.first + offset
            let start = sentences[index].start
            Button { replay(start) } label: {
                Text(label + " " + CourseReadingDocument.clock(start) + "　" + pick.originalText(at:index,in:sentences))
                    .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
            }.buttonStyle(.plain).disabled(offline).foregroundStyle(Theme.accent)
        }
    }
    var body: some View {
        DisclosureGroup("观众复评 \(review.score) 分 · 查看原话") {
            VStack(alignment:.leading,spacing:5) {
                Text(review.theme + " · " + review.audience)
                Text("可能的顾虑 · " + review.motive)
                Text("前 3 秒 · " + review.opening)
                Text("可能划走 · " + review.risk)
                evidence(review.riskLine,label:"回听风险句")
                Text("看完收获 · " + review.takeaway)
                evidence(review.line,label:"回听依据")
                Text("开场 \(review.hook) · 共鸣 \(review.empathy) · 新意 \(review.insight) · 收获 \(review.value) · 连贯 \(review.coherence)（各 20 分）")
                    .foregroundStyle(Theme.textDim)
            }.fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
        }.font(.caption)
    }
}

private struct CourseInsight: View {
    let pick: CourseRecommendation
    let doc: CourseReadingDocument
    let asset:MediaAsset
    let waveform:Waveform?
    let cue:CourseExpression?
    let angle:String
    let record:SelectionFeedback?
    @Binding var report:ViewerReport?
    let replay:(Double)->Void
    let save:(SelectionFeedback?) -> Void
    @State private var editing = false
    @State private var working = false
    @State private var task:Task<Void,Never>?
    @State private var status = ""
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Button(working ? "停止复评" : "重新复评") {
                    if working { task?.cancel() } else { review() }
                }
                Button(record == nil ? "偏好与数据" : "编辑反馈") { editing = true }
                    .sheet(isPresented:$editing) {
                        SelectionFeedbackForm(angle:angle,save:save,record:record ?? SelectionFeedback(angle:angle),percent:record?.completion.map { String($0) } ?? "",
                            retention:record?.retention3.map { String($0) } ?? "", discussion:record?.comments.map(String.init) ?? "",
                            forwarding:record?.shares.map(String.init) ?? "", favorites:record?.saves.map(String.init) ?? "")
                    }
                if let report { Text("AI 复评 \(report.score) 分").bold().foregroundStyle(Theme.accent) }
            }
            if let i = doc.topicIndex.related(pick.paragraph...pick.paragraph).first,
               let sentence = doc.reviewSentences.first(where: { $0.paragraph == i }) {
                Button("关联段落 · " + CourseReadingDocument.clock(sentence.start) + " " + doc.topics[i]) {
                    replay(sentence.start)
                }.lineLimit(1)
            }
            if !status.isEmpty { Text(status).foregroundStyle(Theme.textDim) }
            if let report {
                Text("受众 · "+report.audience)
                Text("开场 · "+report.opening)
                Text("可能划走 · "+report.risk)
                Text("收藏理由 · "+report.takeaway)
                Text("原话「"+report.quote+"」").foregroundStyle(Theme.textDim)
            }
        }.font(.caption).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,8)
        .onDisappear { task?.cancel() }
    }
    private func review() {
        let sentences = doc.reviewSentences
        guard let time = pick.time(in:sentences) else { return }
        let lines = (pick.first...pick.last).map { pick.originalText(at:$0,in:sentences) }
        let text = lines.joined()
        working = true
        report = nil
        status = "正在采样原片…"
        task = Task { @MainActor in
            defer { working = false }
            let duration = time.upperBound-time.lowerBound
            let pauses = (pick.first..<pick.last).filter { sentences[$0+1].start-sentences[$0].end > 0.8 }.count
            var notes = [String(format:"约 %.1f 字/秒 · %d 处长停顿",Double(text.filter { $0.isLetter }.count)/duration,pauses)]
            if let wf = waveform, wf.peaksPerSecond > 0 {
                let from = max(0,Int(time.lowerBound*wf.peaksPerSecond))
                let to = min(wf.rms.count,Int(time.upperBound*wf.peaksPerSecond))
                if from < to {
                    let levels = wf.rms[from..<to].filter { $0 > 0.001 }.sorted()
                    if levels.count > 10 {
                        let swing = 20*log10(levels[levels.count*9/10]/levels[levels.count/10])
                        notes.append(String(format:"音量起伏 %.1f dB",swing))
                    }
                }
            }
            if let cue {
                notes = [cue.description,cue.detail]
            } else {
                let video = await CourseVisualSample.summary(asset.url,time:time)
                if !video.isEmpty { notes.append(video) }
            }
            notes.append("前 3 秒原话「" + CourseSelectionScore.opening(pick,in:sentences) + "」")
            let signals = notes.joined(separator:" · ")
            status = signals + " · 复评中"
            do {
                try Task.checkCancellation()
                let result = try await CourseTopics.shared.viewerReport(lines:lines,signals:signals)
                try Task.checkCancellation()
                report = result
                status = signals
            } catch { status = Task.isCancelled ? "已停止" : signals + " · 复评未通过，请重试" }
        }
    }
}

enum CourseVisualSample {
    static func summary(_ url:URL,time:ClosedRange<Double>) async -> String {
        var frames = 0, faces = 0, groups = 0, hands = 0, handSamples = 0
        var openings = [CGFloat]()
        let target = max(5,CourseExpression.windows(time).count)
        for n in 0..<target {
            if Task.isCancelled { return "" }
            let t = time.lowerBound + (Double(n)+0.5)*(time.upperBound-time.lowerBound)/Double(target)
            guard let seed = try? await TeacherTracker.seed(url,time:t) else { continue }
            frames += 1
            if !seed.faces.isEmpty { faces += 1 }
            if seed.faces.count > 1 { groups += 1 }
            let handsRequest = VNDetectHumanHandPoseRequest()
            let faceRequest = VNDetectFaceLandmarksRequest()
            do {
                try VNImageRequestHandler(cgImage:seed.image).perform([handsRequest,faceRequest])
                handSamples += 1
                if handsRequest.results?.contains(where:{ $0.confidence > 0.5 }) == true { hands += 1 }
                if let observations = faceRequest.results, observations.count == 1,
                   let lips = observations.first?.landmarks?.innerLips?.normalizedPoints, lips.count >= 3 {
                    let y = lips.map(\.y)
                    openings.append((y.max() ?? 0) - (y.min() ?? 0))
                }
            } catch { continue }
        }
        guard frames > 0 else { return "画面取样不足" }
        var result = "画面取样 \(frames)/\(target) 帧 · 有人脸 \(faces)/\(frames) 帧 · 多人 \(groups) 帧"
        if handSamples > 0 { result += " · 手部 \(hands)/\(handSamples) 帧" }
        if openings.count >= 3, let lo = openings.min(), let hi = openings.max() {
            result += hi-lo > 0.035 ? " · 口型有变化" : " · 口型变化小"
        }
        return result
    }
}
