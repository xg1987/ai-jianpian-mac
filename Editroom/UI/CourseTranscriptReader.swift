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
        var sentenceCharacters = 0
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
                for pick in byParagraph[headings.count] ?? [] {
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
            sentenceCharacters += value.count
            let last = index + 1 == tokens.count
            let stop = value.last.map { "。！？.!?".contains($0) } ?? false
            let gap = last ? 0 : tokens[index + 1].start - token.end
            let softBreak = value.last.map { "，；,;".contains($0) } ?? false
            var endParagraph = last || (stop && (paragraphCharacters >= 140 || (paragraphCharacters >= 85 && gap >= 1.1)))
                || (paragraphCharacters >= 265 && softBreak) || (paragraphCharacters >= 300 && gap >= 0.8)
                || paragraphCharacters >= 400
            var speechBreak = transcript.isTimedChineseASR && (gap >= 0.8 ||
                (token.segmentEnd == true && (sentenceCharacters >= 16 || gap >= 0.35)))
            // Recognizer chunks can end in the middle of a word. A caption's
            // protected boundary must not become a selectable half-word.
            if transcript.isTimedChineseASR, !last, !stop, (speechBreak || endParagraph), gap < 0.35,
               paragraphCharacters < 420, sentenceCharacters < 80,
               value.last.map(ChineseCaptions.isHan) == true,
               tokens[index+1].text.first.map(ChineseCaptions.isHan) == true {
                let start = max(sentenceStart,index-9)
                let context = tokens[start...min(tokens.count-1,index+10)].map {
                    CaptionBlock.Word(start:$0.start,end:$0.end,text:$0.text,source:$0.start,covers:[$0.start])
                }
                if !ChineseCaptions.boundaries(context).contains(index-start) {
                    endParagraph = false
                    speechBreak = false
                }
            }
            if stop || endParagraph || speechBreak {
                sentenceCharacters = 0
                let firstWord = words[sentenceStart]
                let range = NSRange(location: firstWord.range.location, length: result.length - firstWord.range.location)
                sentences.append(Passage(range: range, start: firstWord.start, end: token.end))
                let wordEnds = words[sentenceStart...].map {
                    CourseReviewSentence.WordEnd(offset: NSMaxRange($0.range) - range.location, time: $0.end, start: $0.start)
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
        if let work = pick.work {
            guard pick.isReady(in:reviewSentences), let first = work.parts.first else { return nil }
            return CourseExcerpt(assetID:asset,time:first.span,text:work.parts.map(\.text).joined(),topic:work.title,
                selectionTheme:work.audience.theme,selectionAngle:"整课策划",editorialIntent:pick.reason,
                sections:work.parts.count > 1 ? work.parts.map(\.span) : nil,work:work)
        }
        guard let range = range(for: pick), let (time, quote, _) = selection(range) else { return nil }
        return CourseExcerpt(assetID: asset, time: time, text: quote, topic: pick.title, selectionTheme: pick.audienceReview?.theme, selectionAngle: CourseSelectionScore.evaluate(pick,in:reviewSentences)?.angle,
                             editorialIntent:pick.audienceReview.map { String((pick.reason + " " + $0.takeaway).prefix(145)) },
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
    @State private var reviewingTerms = false
    @State private var proofTask:Task<Void,Never>?
    @State private var proofStatus:String?
    @State private var proofID = UUID()
    @State private var upgradingTranscript = false
    @State private var courseReading: CourseReadingArchive?
    @State private var selected: CourseExcerpt?
    @State private var mode = CourseReaderMode.fullText
    @State private var stepStarted = Date()
    @AppStorage("course.order.v2") private var scoreOrder = 1
    @AppStorage(CourseTopicRoute.key) private var route = CourseTopicRoute.selected.rawValue
    @State private var expressions = [String:CourseExpression]()
    @State private var expressionStatus = ""
    @AppStorage(ClassroomDefaults.enabledKey) private var learning = false
    @AppStorage(ChannelReports.priorAnglesKey) private var priorAngles = Data()
    @AppStorage(ClassroomDefaults.samplesKey) private var learnedData = Data()
    @State private var reportsOpen = false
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
            let text = pick.work?.parts.first?.text ?? (pick.first...pick.last).map { pick.originalText(at:$0,in:sentences) }.joined()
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
            scores[pick.id] = CoursePreferenceScore(rule:score.total,review:pick.audienceReview?.score,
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
            if scoreOrder == 1, let a = $0.audienceReview, let b = $1.audienceReview, a.score != b.score {
                return a.score > b.score
            }
            return (scores[$0.id]?.total ?? -100) > (scores[$1.id]?.total ?? -100)
        }
    }

    @AppStorage("magicEnabled") private var magicEnabled = true
    @State private var exportAccepted = true
    @State private var exportFailure: String?
    @State private var offline = false

    @State private var sourceKey = ""
    @State private var archivedPicks: [CourseRecommendation]?
    private var allPicks: [CourseRecommendation]? {
        if offline { return archivedPicks }
        return topics.provisional[asset.url] ?? topics.recommendations[asset.url]
    }

    private var canSupplement: Bool {
        guard !offline, !topics.isGenerating(asset.url), topics.status[asset.url] == nil,
              topics.recommendations[asset.url] != nil else { return false }
        guard let queue = topics.queueStatus[asset.url] else { return true }
        return !queue.paused && queue.failed == 0 && queue.completed == queue.total
    }

    private func resumeAnalysis(retryFailed:Bool = false) {
        guard !offline, let document, !topics.isGenerating(asset.url),
              !retryFailed || topics.queueStatus[asset.url]?.canRetry == true else { return }
        topics.generate(document.paragraphs, sentences:document.reviewSentences, source:asset.url,
                        media:asset, fps:model.project.fps, file:model.fileURL,
                        reading:courseReading, retryFailed:retryFailed)
    }

    // Queue counts describe the current analysis. The two tabs instead count
    // available picks and historical edits, possibly from earlier analyses.
    @ViewBuilder private var analysisHeader: some View {
        let url = asset.url
        let state = topics.status[url]
        let running = topics.isGenerating(url)
        if !offline, document != nil {
            if let queue = topics.queueStatus[url], queue.total > 0 {
                CourseQueueProgress(queue:queue, state:state, running:running, canPause:topics.canPause(url),
                    pause:{ topics.pauseQueue(url) }, resume:{ resumeAnalysis() },
                    retry:{ resumeAnalysis(retryFailed:true) })
            } else if let state {
                HStack {
                    analysisProgress(state)
                    if running && topics.canPause(url) {
                        Button("暂停分析") { topics.pauseQueue(url) }.controlSize(.small)
                    } else if !running {
                        Button("继续生成") { resumeAnalysis() }.controlSize(.small)
                    }
                }
            }
        }
    }
    // Completion markers belong to the source, independent of model, score and cache revision.
    private var otherCuts: [String] {
        var keys = topics.completed[sourceKey] ?? []
        if let rows = document?.reviewSentences {
            for pick in allPicks ?? [] {
                if let range = pick.time(in:rows),
                   let key = CourseTopics.matchingRange(range,in:topics.completed[sourceKey] ?? []) {
                    keys.remove(key)
                }
            }
        }
        return keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    @ViewBuilder private func historyRow(_ key:String) -> some View {
        let files = topics.cutFiles[sourceKey]?[key]
        let bounds = key.split(separator:"-").compactMap { Int($0) }
        if bounds.count == 2, bounds[0] >= 0, bounds[1] > bounds[0] {
            let start = Double(bounds[0])/1000, end = Double(bounds[1])/1000
            VStack(alignment:.leading,spacing:6) {
                Text(files?.export?.deletingPathExtension().lastPathComponent ??
                     files?.project?.deletingPathExtension().lastPathComponent ?? "已剪辑片段").lineLimit(2)
                Button {
                    model.audition(asset,from:start,to:end)
                } label: {
                    Label(CourseReadingDocument.clock(start) + " – " + CourseReadingDocument.clock(end),systemImage:"play.fill")
                }.disabled(offline || end > asset.duration + 0.1)
                if let url = files?.project, FileManager.default.fileExists(atPath:url.path) {
                    Button("打开成片工程") { Workspace.shared.open(url) }
                }
                if let url = files?.export, FileManager.default.fileExists(atPath:url.path) {
                    Button("查看导出文件") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(11)
                .background(Theme.raised,in:RoundedRectangle(cornerRadius:8))
        }
    }

    private var pickList: CoursePickList {
        CoursePickList(allPicks ?? [], sentences: document?.reviewSentences ?? [],
                       completed: topics.completed[sourceKey] ?? [], mode: mode)
    }

    var body: some View {
        let list = pickList
        let recommendedOnly = mode.showsRecommendations
        let displayed = list.visible
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("整课讲稿").font(.system(size: 19, weight: .semibold))
                Spacer()
                if let document, !document.words.isEmpty {
                    if let script = courseReading?.transcript, script.language.hasPrefix("zh"), !offline {
                        Button("校字与复核") { reviewingTerms = true }
                            .help("本机复听疑似术语，可手动选择 GPT 核对少量文字。")
                    }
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
            analysisHeader.padding(.horizontal, 16).padding(.bottom, 8)
            Hairline()
            if let script = courseReading?.transcript, script.language.hasPrefix("zh"), !offline {
                HStack {
                    Text(script.recognizer ?? "已有讲稿 · 识别来源未记录").lineLimit(1)
                        .help(script.recognizer ?? "已有讲稿未记录识别引擎")
                    Spacer()
                    Button("重新识别…") { upgradingTranscript = true }
                        .help("按设置中的中文语音识别引擎生成预览，确认后才替换原稿。")
                }.font(.caption).foregroundStyle(Theme.textDim).padding(.horizontal,16).padding(.vertical,5)
            }
            if let document, !document.words.isEmpty {
                HStack(spacing: 6) {
                    CourseReaderFilters(mode: mode, count: (allPicks == nil || (topics.isGenerating(asset.url) && list.pending.isEmpty)) ? nil : list.pending.count,
                                        completedCount: topics.completed[sourceKey]?.count ?? 0) { next in
                        if next == .fullText, let original = courseReading?.transcript {
                            self.document = CourseReadingDocument(original, topics: document.topics, recommendations: list.pending)
                        }
                        mode = next
                        selected = nil
                    }
                    Spacer(minLength: 2)
                    if !offline, topics.recommendations[asset.url] != nil, topics.status[asset.url] == nil {
                        Text("已通读 \(document.headings.count) 段")
                            .font(.system(size: 11)).foregroundStyle(Theme.textDim).lineLimit(1)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 9)
                Hairline()
                if recommendedOnly {
                    HStack {
                        if offline {
                            Text("原片离线 · 仅显示已保存的选题").foregroundStyle(Theme.textDim)
                        } else {
                            CourseModelMenu()
                            Text(topics.modelLabels[asset.url] ?? "正在准备模型").lineLimit(1)
                                .foregroundStyle(Theme.textDim)
                        }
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
                        if mode == .pending, canSupplement, !document.reviewSentences.isEmpty {
                            Button("再找选题") {
                                guard canSupplement else { return }
                                topics.generate(document.paragraphs, sentences:document.reviewSentences, source:asset.url, media:asset, fps:model.project.fps,
                                                file:model.fileURL, reading:courseReading, supplement:true)
                            }.font(.caption).help("保留已有选题，重新核对其他不重叠的原话。")
                        }
                    }
                    .padding(.horizontal,16)
                    HStack {
                        let count = history.values.filter { $0.views > 0 && !$0.angle.isEmpty }.count
                        Text(learning ? (count == 0 ? "学习中 · 暂无播放数据" : "学习中 · \(count) 条播放数据") : "学习已关闭")
                            .font(.caption).lineLimit(1).help(expressionStatus)
                        Spacer()
                        Button("视频号数据") { reportsOpen = true }.font(.caption)
                    }.padding(.horizontal,16)
                    .sheet(isPresented:$reportsOpen) { ChannelReportPanel() }
                    if !offline, mode == .pending, !displayed.isEmpty, let reason = topics.emptyReasons[asset.url],
                       !topics.isGenerating(asset.url), topics.status[asset.url] == nil {
                        Text(reason).font(.caption).foregroundStyle(Theme.textDim).padding(.horizontal,16)
                    }
                    recommendationList(document, picks: displayed)
                        .task(id:ExpressionRequest(source:sourceKey,picks:topics.recommendations[asset.url],offline:offline)) {
                            await analyzeExpressions(document)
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
                    let automatic = mode == .pending && model.project.clips.isEmpty && asset.kind == .video
                    if offline {
                        Text("重新连接原片后可试听或剪辑。")
                    } else if let selected {
                        Text((selected.work == nil ? "" : "开场原声　") + selected.timeLabel).monospacedDigit()
                    } else {
                        Text(recommendedOnly ? "点选片段即可试听原声。" : "在讲稿中选中要剪辑的原话。")
                    }
                    HStack {
                        Button {
                            guard let selected else { return }
                            model.audition(asset, from: selected.time.lowerBound, to: selected.time.upperBound)
                        } label: { Label("试听原声", systemImage: "play.fill") }
                        .buttonStyle(CourseSelectionButtonStyle(primary: false)).disabled(selected == nil).trialTarget("试听原声")
                        if magicEnabled, automatic, mode != .includingCompleted, selected != nil || !list.pending.isEmpty {
                            Toggle("验收后导出",isOn:$exportAccepted).toggleStyle(.checkbox)
                                .help("通过验收后加入本机导出队列，保存到影片/一宸国学文化/自动成片，每次使用新文件名。")
                        }
                        if magicEnabled && mode != .includingCompleted && (!automatic || selected != nil) {
                            Button {
                                guard let selected, selected.assetID == asset.id else { return }
                                if mode == .pending {
                                    guard pickList.pending.contains(where: { document.excerpt(for:$0,asset:asset.id) == selected })
                                    else { self.selected = nil; return }
                                }
                                model.prepareCourseEdit(selected)
                                if automatic, model.courseExcerpt == selected {
                                    ClassroomCut.startExcerpt(selected,request:"按选段剪成短片",model:model,approvedPick:true,exportAccepted:exportAccepted)
                                }
                            } label: {
                                Label(automatic ? "一键智能剪辑" : "交给智能剪辑", systemImage:"wand.and.stars")
                            }
                            .buttonStyle(CourseSelectionButtonStyle(primary:true)).disabled(selected == nil).trialTarget(automatic ? "一键智能剪辑" : "交给智能剪辑")
                        }
                        if magicEnabled, automatic, selected == nil, !offline, !list.pending.isEmpty {
                            let batch = list.pending.count > 1 && list.pending.allSatisfy { $0.work?.jointReview == true }
                            Button(batch ? "批量剪辑 \(list.pending.count) 条" : "自动选剪一条") {
                                let picks = ordered(list.pending,doc:document,scores:preferenceScores(list.pending,doc:document,saved:history))
                                let options = picks.filter { $0.isReady(in:document.reviewSentences) }
                                    .compactMap { document.excerpt(for:$0,asset:asset.id) }
                                guard let first = options.first else { return }
                                model.prepareCourseEdit(first)
                                if model.courseExcerpt == first {
                                    if batch {
                                        ClassroomCut.startBatch(options,model:model,export:exportAccepted)
                                    } else {
                                        ClassroomCut.startExcerpt(first,request:"按选段剪成短片",model:model,
                                            approvedPick:true,alternatives:Array(options.dropFirst()),exportAccepted:exportAccepted)
                                    }
                                }
                            }.buttonStyle(CourseSelectionButtonStyle(primary:true))
                            .help(batch ? "按排序逐条剪辑，分别保存到「已剪辑」。勾选导出后，每条通过验收再独立排队。点选卡片可只剪一条。" : "按当前排序选剪一条。点选卡片只剪指定主题。")
                        }
                    }.disabled(offline)
                }
                .font(.system(size: 12)).foregroundStyle(Theme.textDim)
                .padding(.horizontal, 14).padding(.vertical, 10)
            } else if let proofStatus {
                VStack(spacing:12) {
                    if proofTask != nil { ProgressView() }
                    Text(proofStatus).textSelection(.enabled)
                    Text("Whisper 在本机复听，GPT 每批只接收最多 12 处术语和附近文字。完成后按当前设置分析讲稿。")
                        .font(.caption).foregroundStyle(.secondary)
                    if proofTask == nil {
                        Button("继续校对") { loadTranscript() }
                    }
                    Button("跳过校对，用原稿选题") {
                        stopProof()
                        loadTranscript(skipProof:true)
                    }
                }.padding().frame(maxWidth:.infinity,maxHeight:.infinity)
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
        .onDisappear { stopProof() }
        .onChange(of: topics.status[asset.url]?.title) { _,_ in stepStarted = Date() }
        .onChange(of: route) { _,_ in
            if proofStatus != nil { stopProof(); loadTranscript(); return }
            guard !offline, let document else { return }
            selected = nil
            topics.generate(document.paragraphs,sentences:document.reviewSentences,source:asset.url, media:asset, fps:model.project.fps,
                            file:model.fileURL,reading:courseReading,automatic:true)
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
            if !offline, let titles, let original = courseReading?.transcript {
                document = CourseReadingDocument(original, topics: titles, recommendations: list.pending)
            }
        }
        .onChange(of: list.visible) { _, picks in
            if mode.showsRecommendations, let selected,
               !picks.contains(where:{ document?.excerpt(for:$0,asset:asset.id) == selected }) {
                self.selected = nil
            }
        }
        .onChange(of: list.pending) { _, pending in
            // While browsing cards, defer the full transcript rebuild until
            // the reader switches back. Cards use only the source sentences.
            if !mode.showsRecommendations, let original = courseReading?.transcript {
                document = CourseReadingDocument(original, topics: document?.topics ?? [], recommendations: pending)
            }
        }
        .sheet(isPresented:$upgradingTranscript) {
            if let prior = courseReading?.transcript {
                WhisperUpgrade(url:asset.url,prior:prior,duration:asset.duration) { fresh in
                    guard courseReading?.transcript == prior, model.project.asset(asset.id)?.url == asset.url else {
                        throw MCPToolError("素材或讲稿已改变，原稿已保留。")
                    }
                    try transcripts.promoteWhisper(fresh,replacing:prior,for:asset.url)
                    reloadReviewed()
                }
            }
        }
        .sheet(isPresented:$reviewingTerms) {
            if let script = courseReading?.transcript {
                CourseSpeechPanel(url:asset.url,script:script) { start,end in
                    model.audition(asset,from:start,to:end)
                } save: { edited in
                    guard courseReading?.transcript == script, model.media.soundURL(asset.id) == asset.url else {
                        throw MCPToolError("素材或讲稿已改变，请关闭后重新复核。")
                    }
                    var confirmed = edited
                    confirmed.courseProofread = true
                    try transcripts.saveReviewed(confirmed,replacing:script,for:asset.url)
                    reloadReviewed()
                }
            }
        }
        .alert("讲稿导出失败", isPresented: Binding(get: { exportFailure != nil }, set: { if !$0 { exportFailure = nil } })) {
            Button("好") { exportFailure = nil }
        } message: { Text(exportFailure ?? "") }
    }

    private func reloadReviewed() {
        topics.transcriptChanged(asset.url)
        selected = nil
        courseReading = nil
        document = nil
        loadTranscript()
    }

    private func stopProof() {
        proofID = UUID()
        proofTask?.cancel()
        proofTask = nil
        proofStatus = nil
    }

    private func loadTranscript(skipProof:Bool = false) {
        guard document == nil, proofTask == nil else { return }
        let saved = CourseReadingArchive.read(model.fileURL, assetID: asset.id)
        if let existing = transcripts.transcript(for: asset.url) ?? saved?.transcript {
            // Never start remote work on an offline or archived transcript.
            // The course route already authorizes text analysis, not media review.
            if !skipProof, !offline, CourseTopicRoute.selected == .chatGPT, existing.isTimedChineseASR,
               (!existing.isTinyASR || LocalSpeechWitness.installed != nil),
               existing.courseProofread != true, !existing.hasConfirmedTerms,
               saved?.transcript != existing, transcripts.transcript(for:asset.url) == existing {
                let run = UUID()
                proofID = run
                proofStatus = "正在筛查术语"
                proofTask = Task { @MainActor in
                    do {
                        let result = try await CourseSpeechReview.automatic(existing,url:asset.url,
                            command:MagicAgent.shared.courseCodexCommand()) { text in
                                if proofID == run { proofStatus = text }
                            }
                        try Task.checkCancellation()
                        guard proofID == run else { return }
                        try transcripts.saveReviewed(result,replacing:existing,for:asset.url)
                        stopProof()
                        reloadReviewed()
                    } catch {
                        guard proofID == run else { return }
                        proofTask = nil
                        proofStatus = "校对暂停，原稿已保留。" + error.localizedDescription
                    }
                }
                return
            }
            let archive = saved.flatMap { $0.transcript == existing ? $0 : nil }
                ?? CourseReadingArchive(assetID: asset.id, transcript: existing, topics: [])
            let oldTitles = archive.topics
            courseReading = archive
            let reading = CourseReadingDocument(existing, topics: oldTitles, recommendations: [])
            document = reading
            // Returning to a tab restores the queue without manually resuming
            // a paused request or spending another retry on a failed task.
            if offline {
                var seen = Set<Int>()
                archivedPicks = archive.currentRecommendations?.filter {
                    $0.isReady(in:reading.reviewSentences) && seen.insert($0.id).inserted
                }
            } else {
                topics.generate(reading.paragraphs, sentences:reading.reviewSentences, source:asset.url,
                                media:asset, fps:model.project.fps, file:model.fileURL, reading:archive, automatic:true)
            }
            let picks = pickList.pending
            let labels = offline ? oldTitles : topics.titles[asset.url] ?? oldTitles
            if labels != oldTitles || !picks.isEmpty {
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
                if topics.isGenerating(asset.url) {
                    TimelineView(.periodic(from:stepStarted,by:1)) { context in
                        let elapsed = max(0,Int(context.date.timeIntervalSince(stepStarted)))
                        if elapsed >= 5 {
                            Text("\(elapsed) 秒").font(.caption).monospacedDigit().foregroundStyle(Theme.textDim)
                        }
                    }
                    ProgressView().controlSize(.small)
                }
                if let percent = state.percent { Text(percent).fontWeight(.semibold).monospacedDigit() }
            }
            if let fraction = state.fraction {
                ProgressView(value: fraction).tint(Theme.accent)
            }
            if !state.detail.isEmpty {
                Text(state.detail).font(.caption).monospacedDigit().foregroundStyle(Theme.textDim)
            }
        }
        .font(.system(size: 13)).foregroundStyle(Theme.text)
    }

    @ViewBuilder private func recommendationList(_ doc: CourseReadingDocument, picks: [CourseRecommendation]) -> some View {
        let records = history
        let scores = preferenceScores(picks,doc:doc,saved:records)
        let visible = ordered(picks,doc:doc,scores:scores)
        let previous = mode == .includingCompleted ? otherCuts : []
        if visible.isEmpty && previous.isEmpty {
            VStack(spacing: 9) {
                if mode == .includingCompleted {
                    Text("暂无已剪辑的选题")
                } else if offline {
                    Text("请重新连接原片后再分析选题。")
                } else if topics.isGenerating(asset.url) {
                    Text("正在分析整课讲稿").font(.headline).foregroundStyle(Theme.text)
                    Text("通过审核的选题会陆续出现在这里。")
                } else if topics.queueStatus[asset.url]?.canRetry == true {
                    Text("尚有失败任务，可在上方单独重试。")
                } else if topics.status[asset.url] != nil || topics.queueStatus[asset.url]?.paused == true {
                    Text("本次分析尚未完成。请按上方提示继续生成。")
                } else if topics.recommendations[asset.url] != nil {
                    if allPicks?.isEmpty == true, let reason = topics.emptyReasons[asset.url], topics.status[asset.url] == nil {
                        Text(reason).multilineTextAlignment(.center).padding(.horizontal,20)
                    }
                    Text(allPicks?.isEmpty == false ? "本轮通过的选题均已剪辑，可在「已剪辑」中查看。" : "本轮没有可直接剪辑的新选题，可点「再找选题」或从全文选段。")
                        .multilineTextAlignment(.center).padding(.horizontal,20)
                } else {
                    Text("推荐尚未生成")
                }
            }
            .font(.system(size: 13)).foregroundStyle(Theme.textDim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(previous,id:\.self) { historyRow($0) }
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
                                        Text(completed.contains(key) ? (files?.export == nil ? "已剪辑" : "已导出") : (offline ? "已存档" : "可剪辑"))
                                            .foregroundStyle(Theme.accent)
                                        if !completed.contains(key), CourseTopics.overlapsCut(time, ranges: completed) {
                                            Text("与已剪片段重叠")
                                        }
                                        Spacer(minLength: 1)
                                        if chosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                                    }.font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
                                    if let review = pick.audienceReview {
                                        HStack {
                                            Text("\(Int((pick.work?.duration ?? (time.upperBound-time.lowerBound)).rounded())) 秒")
                                            Spacer()
                                            Text("选题 \(review.score) 分").bold().foregroundStyle(Theme.accent)
                                        }.font(.system(size:13,weight:.medium))
                                    }
                                    Text(pick.title).font(.system(size: 16, weight: .semibold))
                                    if let work = pick.work {
                                        Text("整课策划 · \(work.parts.count) 段原声 · 按播放顺序")
                                            .font(.system(size:12)).foregroundStyle(Theme.accent)
                                        if let hook = work.firstThreeSeconds {
                                            Text("前三秒　"+(hook.isEmpty ? "没有可辨认的原话" : hook))
                                                .font(.system(size:13,weight:.medium))
                                            Text(work.audience.opening).font(.system(size:12)).foregroundStyle(Theme.textDim)
                                        }
                                        ForEach(work.parts.indices,id:\.self) { n in
                                            let part = work.parts[n]
                                            Text("\(n+1)　" + CourseReadingDocument.clock(part.start) + " – " + CourseReadingDocument.clock(part.end) + "　" + String(part.text.prefix(24)))
                                                .font(.system(size:12)).foregroundStyle(Theme.textDim)
                                        }
                                    }
                                    (Text(pick.isSourceAlternative ? "原话依据　" : "推荐理由　").fontWeight(.semibold) + Text(pick.reason))
                                        .font(.system(size: 14)).lineSpacing(3)
                                    let evidence = pick.evidence ?? pick.last
                                    let evidenceStart = pick.work?.parts.first?.start ?? doc.reviewSentences[evidence].start
                                    Text("原话 " + CourseReadingDocument.clock(evidenceStart) + "　" + pick.proofText(in:doc.reviewSentences)).font(.system(size: 12)).lineSpacing(2)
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
                                if !sourceKey.isEmpty {
                                    ChannelLink(token:token,angle:score.angle,theme:pick.audienceReview?.theme)
                                }
                                CourseInsight(angle:score.angle,record:records[token]) { entry in
                                    var updated = history
                                    var value = entry
                                    if let theme = pick.audienceReview?.theme { value?.theme = theme }
                                    updated[token] = value
                                    if let data = try? JSONEncoder().encode(updated) { feedback = data }
                                }.id(token + pick.title).disabled(sourceKey.isEmpty)
                            }
                            if completed.contains(key) {
                                Button("移回推荐选题") { topics.returnToPending(key,key:sourceKey) }
                                    .font(.caption).help("保留成片工程、导出文件和已有评价，仅将选段移回推荐列表。")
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

private struct CourseQueueProgress: View {
    let queue: CourseQueueStatus
    let state: CourseAnalysisProgress?
    let running, canPause: Bool
    let pause, resume, retry: () -> Void

    private var detail: String? {
        if !running { return queue.message ?? state?.title }
        if let state, !state.detail.isEmpty { return state.title + " · " + state.detail }
        return state?.title ?? queue.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text("本批候选 \(queue.total)　已处理 \(queue.completed)")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    .help("已处理包括通过和未保留的选题。推荐选题列表还会排除已剪辑的作品。")
                Spacer(minLength: 0)
                if running {
                    if canPause {
                        Button("暂停分析", action:pause).help("保留已有进度，可稍后继续。")
                    }
                } else if queue.canRetry {
                    Button("重试失败任务", action:retry).help("只重试技术失败的任务，已通过的方案保持不变。")
                } else if queue.paused || state != nil || queue.waiting > 0 || queue.retrying > 0 {
                    Button("继续生成", action:resume).help("从保存的进度继续。")
                }
            }.controlSize(.small)
            if queue.completed < queue.total {
                ProgressView(value: Double(queue.completed), total: Double(queue.total)).tint(Theme.accent)
            }
            HStack {
                Text("通过 \(queue.passed)").foregroundStyle(Theme.text)
                Text("未保留 \(queue.rejected)")
                if queue.failed > 0 {
                    Text("失败 \(queue.failed)").foregroundStyle(Theme.accent)
                }
                if queue.paused { Text("已暂停").foregroundStyle(Theme.accent) }
            }
            .foregroundStyle(Theme.textDim)
            if running || queue.active + queue.waiting + queue.retrying > 0 {
                Text("处理中 \(queue.active)　待处理 \(queue.waiting)　待重试 \(queue.retrying)")
                    .foregroundStyle(Theme.textDim)
            }
            if let detail, !detail.isEmpty {
                Text(detail).lineLimit(2).help(detail).textSelection(.enabled)
                    .foregroundStyle(running ? Theme.textDim : Theme.text)
            }
        }
        .font(.system(size: 12)).monospacedDigit()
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

private struct CourseInsight: View {
    let angle:String
    let record:SelectionFeedback?
    let save:(SelectionFeedback?) -> Void
    @State private var editing = false
    var body: some View {
                Button(record == nil ? "偏好与数据" : "编辑反馈") { editing = true }
                    .sheet(isPresented:$editing) {
                        SelectionFeedbackForm(angle:angle,save:save,record:record ?? SelectionFeedback(angle:angle),percent:record?.completion.map { String($0) } ?? "",
                            retention:record?.retention3.map { String($0) } ?? "", discussion:record?.comments.map(String.init) ?? "",
                            forwarding:record?.shares.map(String.init) ?? "", favorites:record?.saves.map(String.init) ?? "")
                    }
                    .font(.caption)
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
