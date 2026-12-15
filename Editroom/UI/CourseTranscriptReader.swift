import AppKit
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
        return CourseExcerpt(assetID: asset, time: time, text: quote, topic: pick.title)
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
    @State private var selected: CourseExcerpt?
    @State private var recommendedOnly = false
    @State private var includeCompleted = false
    @State private var scoreOrder = false
    @AppStorage("magicEnabled") private var magicEnabled = true
    @State private var exportFailure: String?
    @State private var offline = false

    @State private var sourceKey = ""
    private var allPicks: [CourseRecommendation]? { topics.recommendations[asset.url] ?? topics.provisional[asset.url] }
    private var picks: [CourseRecommendation] {
        guard let document, let completed = topics.completed[sourceKey], !completed.isEmpty else { return allPicks ?? [] }
        return (allPicks ?? []).filter { pick in
            guard let time = pick.time(in: document.reviewSentences) else { return true }
            return !completed.contains(CourseTopics.rangeKey(time))
        }
    }

    var body: some View {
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
               !(recommendedOnly && picks.isEmpty && topics.isGenerating(asset.url)) {
                HStack {
                    analysisProgress(state)
                    if !topics.isGenerating(asset.url), let document {
                        Button("继续生成") {
                            topics.generate(document.paragraphs, sentences: document.reviewSentences, source: asset.url,
                                            file: model.fileURL, reading: courseReading)
                        }
                            .font(.system(size: 11))
                    }
                }.padding(.horizontal, 20).padding(.bottom, 8)
            }
            Hairline()
            if let document, !document.words.isEmpty {
                HStack(spacing: 6) {
                    filterButton("全文", active: !recommendedOnly) { recommendedOnly = false; selected = nil }
                    filterButton("只看推荐", count: allPicks == nil ? nil : picks.count, active: recommendedOnly) {
                        recommendedOnly = true; selected = nil
                    }
                    if recommendedOnly, (topics.completed[sourceKey]?.isEmpty == false) {
                        filterButton(includeCompleted ? "含已剪" : "显示已剪", active: includeCompleted) {
                            includeCompleted.toggle()
                            selected = nil
                        }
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
                        Picker("排序", selection: $scoreOrder) {
                            Text("AI 优先").tag(false)
                            Text("评分优先").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:190)
                        Spacer()
                        if let existing = topics.recommendations[asset.url], !topics.isGenerating(asset.url),
                           let start = document.reviewSentences.first?.start, let end = document.reviewSentences.last?.end,
                           end-start >= 5400, existing.filter({ !$0.isSourceAlternative }).count < 20 {
                            Button("补选到 20 条") {
                                topics.generate(document.paragraphs, sentences:document.reviewSentences, source:asset.url,
                                                file:model.fileURL, reading:courseReading, supplement:true)
                            }.font(.caption).help("保留已有推荐，复核其余段落。内容不足时可能少于 20 条。")
                        }
                    }
                    .padding(.horizontal,16)
                    HStack {
                        Text("本机规则评分 · 仅供参考").font(.caption).foregroundStyle(Theme.textDim)
                        Spacer()
                        Text("待剪 \(picks.filter { !$0.isSourceAlternative }.count) · 原话备选 \(picks.filter { $0.isSourceAlternative }.count)").font(.caption).foregroundStyle(Theme.textDim)
                    }.padding(.horizontal,16).padding(.vertical,6)
                    recommendationList(document)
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
                        Text(selected.timeLabel).monospacedDigit()
                    } else if recommendedOnly && !picks.isEmpty {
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
                                Label("交给智能剪辑", systemImage: "wand.and.stars")
                            }
                            .buttonStyle(CourseSelectionButtonStyle(primary: true))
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
        .onChange(of: transcripts.state(for: asset.url)) { _, state in
            if state == .ready { loadTranscript() }
        }
        .task(id: asset.url) {
            sourceKey = CourseTopics.sourceKey(URL(fileURLWithPath: asset.path))
            if model.project.courseSelection != nil { topics.recordCut(model.project) }
            await topics.loadCompleted(for: asset, file: model.fileURL)
        }
        .onChange(of: topics.titles[asset.url]) { _, titles in
            if let titles, let original = courseReading?.transcript {
                document = CourseReadingDocument(original, topics: titles, recommendations: picks)
            }
        }
        .onChange(of: picks) { _, _ in
            if let original = courseReading?.transcript {
                document = CourseReadingDocument(original, topics: topics.titles[asset.url] ?? [], recommendations: picks)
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
            topics.generate(reading.paragraphs, sentences: reading.reviewSentences, source: asset.url, file: model.fileURL, reading: archive)
            if let labels = topics.titles[asset.url], labels != oldTitles || picks != (oldPicks ?? []) {
                document = CourseReadingDocument(existing, topics: labels, recommendations: picks)
            }
        } else if !offline && transcripts.state(for: asset.url) == nil {
            transcripts.make(asset.url, soon: true)
        }
    }

    private func filterButton(_ title: String, count: Int? = nil, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            if !active { action() }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                if let count { Text("\(count)").monospacedDigit() }
            }
            .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 11).padding(.vertical, 5)
            .foregroundStyle(active ? Theme.onText : Theme.text)
            .background(active ? Theme.text : Theme.raised, in: Capsule())
        }
        .buttonStyle(.plain).accessibilityLabel(title)
        .accessibilityValue(count.map { String($0) } ?? "").accessibilityAddTraits(active ? .isSelected : [])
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

    @ViewBuilder private func recommendationList(_ doc: CourseReadingDocument) -> some View {
        let available = includeCompleted ? (allPicks ?? []) : picks
        let visible = scoreOrder ? CourseSelectionScore.sorted(available,in:doc.reviewSentences) : available
        if visible.isEmpty {
            VStack(spacing: 9) {
                if topics.isGenerating(asset.url) {
                    Text("正在分析整课讲稿").font(.headline).foregroundStyle(Theme.text)
                    if let state = topics.status[asset.url] {
                        analysisProgress(state).frame(maxWidth: 320).padding(.horizontal, 20)
                    }
                } else if topics.recommendations[asset.url] != nil {
                    Text(allPicks?.isEmpty == false ? "这堂课的推荐片段已全部剪完" : "这份讲稿暂未找到适合独立剪出的段落")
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
                            let key = CourseTopics.rangeKey(time)
                            let completed = topics.completed[sourceKey] ?? []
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
                                            Text(pick.badge + " · " + score.angle)
                                            Spacer()
                                            Text("\(Int((time.upperBound-time.lowerBound).rounded())) 秒")
                                            Text("\(score.total) 分").bold().foregroundStyle(Theme.accent)
                                        }.font(.system(size:13,weight:.medium))
                                        Text(score.detail).font(.caption).foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true)
                                    } else {
                                        Text("原话备选 · 未评分").font(.caption).foregroundStyle(Theme.textDim)
                                    }
                                    Text(pick.title).font(.system(size: 16, weight: .semibold))
                                    (Text(pick.isSourceAlternative ? "原话依据　" : "推荐理由　").fontWeight(.semibold) + Text(pick.reason))
                                        .font(.system(size: 14)).lineSpacing(3)
                                    Text("原话　" + pick.originalText(at: pick.evidence ?? pick.last, in: doc.reviewSentences)).font(.system(size: 12)).lineSpacing(2)
                                        .foregroundStyle(Theme.textDim).lineLimit(2)
                                }
                                .foregroundStyle(Theme.text).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(11)
                                .background(chosen ? Theme.accent.opacity(0.09) : Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(chosen ? Theme.accent : Theme.stroke))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityLabel(pick.title)
                            .accessibilityValue(pick.reason).accessibilityAddTraits(chosen ? .isSelected : [])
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
