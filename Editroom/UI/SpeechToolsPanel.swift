import SwiftUI
import AVFoundation
import Speech
import Translation

struct SpeechToolsPanel: View {
    @ObservedObject var model: EditorModel
    @AppStorage("captionPanel.source") private var source = ""
    @AppStorage("captionPanel.vocabulary") private var vocabulary = ""
    @AppStorage(ChineseASR.preferenceKey) private var recognitionEngine = "auto"
    @AppStorage("captionPanel.target") private var target = "en"
    @State private var translate = false
    @State private var highlight = true
    @State private var clean = true
    @State private var removePauses = false
    @State private var expandedLanguage: String?
    @State private var refine = true
    @State private var forceReread = false
    @AppStorage(CourseTopicRoute.key) private var proofModel = CourseTopicRoute.selected.rawValue
    @State private var aiProofread = false
    private struct Pending: Identifiable {
        let asset: MediaAsset
        let url: URL
        let script: Transcript
        var id: UUID { asset.id }
    }
    @State private var pending: Pending?
    @State private var reviewResult: Transcript?
    @State private var reviewContinuation: CheckedContinuation<Transcript?,Never>?
    @State private var panelVisible = false

    private func finishReview() {
        let waiting = reviewContinuation
        reviewContinuation = nil
        waiting?.resume(returning:reviewResult)
        reviewResult = nil
    }
    @State private var replace = false
    @State private var editingWords = false
    @State private var draft = ""
    @State private var running = false
    @State private var message = ""

    static let accent = Color(red: 0.17, green: 0.75, blue: 0.78)
    private let languages = [("zh-CN","普通话"), ("en-US","英语"), ("ja-JP","日语"), ("ko-KR","韩语"),
                             ("fr-FR","法语"), ("de-DE","德语"), ("es-ES","西班牙语"), ("pt-BR","葡萄牙语"),
                             ("it-IT","意大利语"), ("ru-RU","俄语")]
    private var targets: Set<UUID> {
        let project = model.project
        let picked = project.captionTargets(model.selection)
        return project.unlocked(picked.isEmpty ? project.defaultCaptionTargets : picked)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("源语言")
                    languageMenu("源语言", choice: $source, automatic: true)
                    Divider()
                    HStack {
                        Text("自定义词汇识别")
                        Spacer()
                        Button(vocabulary.isEmpty ? "新增" : "编辑") { draft = vocabulary; editingWords = true }
                    }
                    Divider()
                    if #available(macOS 26, *) {
                        Toggle("翻译语言", isOn: $translate)
                        languageMenu("翻译目标语言", choice: $target, automatic: false).disabled(!translate)
                    }
                    Divider()
                    Toggle("智能划重点", isOn: $highlight)
                    Divider()
                    Toggle("智能去水词", isOn: $clean)
                    Toggle("字幕纠错与断句", isOn: $refine)
                    Toggle("识别后校字 · 可选 GPT", isOn: $aiProofread)
                        .onChange(of:proofModel) { _,_ in aiProofread = false }
                    if aiProofread {
                        Text("仅在复核窗口点击 GPT 校对时发送少量候选文字。需在选题中选择 ChatGPT。").font(.caption)
                    }
                    Toggle("重新识别原声（仅用于本次字幕）", isOn: $forceReread)
                    if source.isEmpty || source.hasPrefix("zh") {
                        Text("中文转写首选 \(ChineseASR.preferredLabel)。默认保留已校字的讲稿。")
                            .font(.caption).foregroundStyle(Theme.textDim)
                    }
                    Toggle("自动剪停顿", isOn: $removePauses)
                    if targets.isEmpty { Text("请先将有声音的视频或音频加入时间线").foregroundStyle(Theme.textDim) }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            if !message.isEmpty {
                HStack(spacing: 6) {
                    if running { ProgressView().controlSize(.small) }
                    Text(message).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 12).padding(.top, 8)
            }
            ViewThatFits(in: .horizontal) {
                HStack { clearOption; Spacer(); startButton }
                VStack(alignment: .leading, spacing: 8) { clearOption; startButton }
            }.padding(12)
        }
        .font(EditingLibrary.directoryFont).buttonStyle(LibraryActionButtonStyle())
        .toggleStyle(.checkbox).tint(Self.accent).disabled(running)
        .onDisappear {
            panelVisible = false
            pending = nil
            finishReview()
        }
        .sheet(item:$pending,onDismiss:finishReview) { request in
            CourseSpeechPanel(url:request.url,script:request.script,captionName:request.asset.name) { start,end in
                model.audition(request.asset,from:start,to:end)
            } save: { result in
                guard reviewContinuation != nil else { throw PanelError("字幕识别已结束。") }
                reviewResult = result
            }
        }
        .onAppear {
            panelVisible = true
            highlight = model.project.captions?.style.highlight ?? true
            refine = model.project.captions?.refineChinese ?? true
        }
        .sheet(isPresented: $editingWords) {
            VStack(alignment: .leading, spacing: 12) {
                Text("自定义词汇识别")
                Text("每行一个人名、地名或术语。中文转写后可按词库筛查，保存词库不会直接改写字幕。")
                TextEditor(text: $draft).frame(width: 310, height: 125)
                HStack { Spacer(); Button("取消") { editingWords = false }
                    Button("保存") { vocabulary = draft; editingWords = false }.keyboardShortcut(.defaultAction) }
            }.padding(18).font(EditingLibrary.directoryFont)
        }
    }

    private var clearOption: some View { Toggle("同时清空已有字幕", isOn: $replace) }
    private var startButton: some View {
        Button { Task { await recognize() } } label: {
            Text(running ? "正在识别…" : "开始识别")
                .font(EditingLibrary.directoryFont).padding(.horizontal, 10).padding(.vertical, 7)
                .background(Self.accent.opacity(targets.isEmpty ? 0.35 : 0.8), in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).disabled(targets.isEmpty || !Transcripts.available)
    }

    private func languageMenu(_ name: String, choice: Binding<String>, automatic: Bool) -> some View {
        let options = automatic ? [("", "自动检测语言")] + languages : languages.map { (String($0.0.prefix(2)), $0.1) }
        let label = !automatic && !translate ? "无" : options.first { $0.0 == choice.wrappedValue }?.1 ?? "请选择"
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                expandedLanguage = expandedLanguage == name ? nil : name
            } label: {
                HStack {
                    Text(label)
                    Spacer()
                    Image(systemName: expandedLanguage == name ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10))
                }.padding(8).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
            }.buttonStyle(.plain).accessibilityLabel(name).accessibilityValue(label)
            if expandedLanguage == name && (automatic || translate) {
                ForEach(options, id: \.0) { code, title in
                    Button {
                        choice.wrappedValue = code
                        expandedLanguage = nil
                    } label: {
                        HStack { Text(title); Spacer(); if code == choice.wrappedValue { Image(systemName: "checkmark") } }
                            .padding(.horizontal, 10).padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.onChange(of: translate) { _, enabled in
            if !enabled && !automatic && expandedLanguage == name { expandedLanguage = nil }
        }
    }

    // Changing engines must never silently undo a user's corrections. A forced
    // reread is an explicit one-shot action and skips cache lookup entirely.
    static func canReuse(_ cached: Transcript, locale: Locale, tag: String, engine: String) -> Bool {
        let original = Locale(identifier: cached.language)
        guard original.language.languageCode == locale.language.languageCode else { return false }
        if cached.hasConfirmedTerms { return true }
        guard locale.language.languageCode?.identifier == "zh" else {
            return original == locale && cached.vocabularyTag == tag
        }
        guard cached.isTimedChineseASR, original.language.script == locale.language.script else { return false }
        if engine == "tinyasr" && !cached.isTinyASR { return false }
        if engine == "whisper" && !cached.isWhisper { return false }
        return !cached.isTinyASR || cached.vocabularyTag == tag
    }

    @MainActor private func recognize() async {
        guard !running, Transcripts.available else { return }
        let base = model.project, document = model.fileURL, selected = targets
        guard !selected.isEmpty else { return }
        let proof = aiProofread, selection = proofModel
        let engine = recognitionEngine, reread = forceReread
        forceReread = false
        running = true
        message = "正在识别原声…"
        await Task.yield()
        defer { running = false }
        do {
            let ids = Set(base.clips.filter { selected.contains($0.id) }.compactMap(\.assetID))
            let words = vocabulary.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var scripts: [UUID: Transcript] = [:]
            var reusedCorrections = false
            for id in ids {
                guard let url = model.media.soundURL(id) else { throw PanelError("找不到原声素材，请重新关联文件。") }
                var code = source
                if code.isEmpty {
                    let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first
                    if let tag = try await track?.load(.extendedLanguageTag), !["und","zxx"].contains(tag) { code = tag }
                    else { code = Transcripts.chosenLanguage }
                }
                let locale = code.isEmpty ? Locale.current : Locale(identifier: code)
                guard let supported = await Transcripts.supportedLocale(locale) else {
                    throw PanelError("本机不支持所选识别语言，请选择其他源语言。")
                }
                if supported.language.languageCode?.identifier == "zh" {
                    guard engine == recognitionEngine else { throw PanelError("中文识别引擎已变更，请重新识别。") }
                    message = "正在准备 \(ChineseASR.preferredLabel) 转写…"
                }
                let expectedTag = Transcripts.vocabularyDigest(words, locale: supported)
                let before = model.media.transcript(id)
                if !reread, let cached = before, Self.canReuse(cached, locale: supported, tag: expectedTag, engine: engine) {
                    scripts[id] = cached
                    reusedCorrections = reusedCorrections || cached.hasConfirmedTerms
                } else if let result = try await Transcripts.read(url, locale: supported, vocabulary: words) {
                    guard model.fileURL == document, model.project == base, !result.isTimedChineseASR || engine == recognitionEngine,
                          model.media.soundURL(id) == url, model.media.transcript(id) == before
                    else { throw PanelError("转写期间素材、讲稿或工程发生了变化，未覆盖现有字幕。") }
                    scripts[id] = result
                    // Re-recognition here belongs only to the new caption track.
                    // Changing the course transcript requires its preview and confirmation.
                    if !reread && before == nil { Transcripts.shared.cache(result, for: url) }
                } else { throw PanelError("无法读取原声，请检查素材后重试。") }
            }
            var next = base
            let currentBlocks = CaptionLayout.blocks(base) { model.media.transcript($0.id) }
            let previousStyle = base.captions?.style
            if replace { next.removeCaptionTrack() }
            else if !currentBlocks.isEmpty { next.retainCaptionPass() }
            if !replace { next.restoreDeletedCaptionWords(for: selected, transcripts: scripts) }
            let creating = next.captions == nil
            next.addCaptions(selected)
            if creating, let style = PersonalLibrary.shared.defaultStyle { next.captions?.style = style }
            if !replace, !currentBlocks.isEmpty, var style = previousStyle {
                style.y = max(0.10, style.y - 0.12)
                next.captions?.style = style
            }
            next.captions?.refineChinese = refine
            next.captions?.style.highlight = highlight
            var stored = next.captions?.recognition ?? [:]
            stored.merge(scripts) { _, new in new }
            next.captions?.recognition = stored
            var cutResult = ""
            if clean || removePauses {
                let linked = next.linked(selected)
                var measured = [UUID: [Range<Double>]]()
                if removePauses {
                    message = "正在检测原声停顿…"
                    for clip in next.clips where linked.contains(clip.id) && clip.kind == .video && !clip.isRamped && !clip.isReversed && abs(clip.speed - 1) < 0.001 {
                        if let id = clip.assetID, let url = model.media.soundURL(id) {
                            measured[clip.id] = await LocalSpeech.quietRanges(url: url, from: clip.sourceStart, duration: clip.duration)
                        }
                    }
                }
                let outcome = LocalSpeech.plan(project: next, only: linked, removeFillers: clean, removePauses: removePauses, measured: measured) { scripts[$0] }
                cutResult = outcome.said
                if let plan = outcome.plan { for task in plan.tasks { task.edit.apply(&next, 1) } }
            }
            var blocks = CaptionLayout.blocks(next) { model.media.transcript($0.id) }.filter { ids.contains($0.assetID) }
            guard !blocks.isEmpty else { throw PanelError("这段原声没有识别出字幕，请核对源语言和声音。") }
            if proof {
                for id in ids {
                    guard let asset = base.asset(id), let script = scripts[id], script.language.hasPrefix("zh"),
                          let url = model.media.soundURL(id) else { continue }
                    // A caption block can straddle a blade cut. Limit even its context to the selection.
                    let ranges = base.clips.filter { $0.assetID == id && selected.contains($0.id) }
                        .map { $0.sourceStart..<($0.sourceStart + max(0,$0.sourceLength)) }
                    let visible = Set(blocks.filter { $0.assetID == id && !$0.clippedMerge && $0.pieceKey == nil }
                        .flatMap { $0.words.map(\.source) }.filter { time in ranges.contains { $0.contains(time) } })
                    let locked = Set((next.captionFixes?[id] ?? []).map(\.start))
                    guard !visible.isEmpty else { continue }
                    guard panelVisible, aiProofread, selection == CourseTopicRoute.selected.rawValue,
                          model.project == base, model.fileURL == document else { throw PanelError("字幕或模型已变更。") }
                    let scope = CaptionProofreader.scoped(script,visible:visible,locked:locked)
                    message = "正在复核字幕术语…"
                    let result = await withCheckedContinuation { continuation in
                        reviewContinuation = continuation
                        pending = Pending(asset:asset,url:url,script:scope)
                    }
                    guard panelVisible, model.project == base, model.fileURL == document,
                          model.media.soundURL(id) == url else { throw PanelError("素材或工程已变更。") }
                    if let result {
                        let updated = try CaptionProofreader.merged(result,into:script)
                        next.captions?.recognition?[id] = updated
                        scripts[id] = updated
                    }
                }
                blocks = CaptionLayout.blocks(next) { model.media.transcript($0.id) }.filter { ids.contains($0.assetID) }
            }
            var translated = next.captions?.translations ?? [:]
            for id in ids {
                translated[id] = nil
                guard #available(macOS 26, *), translate, let script = scripts[id] else { continue }
                let from = Locale.Language(identifier: script.language), to = Locale.Language(identifier: target)
                if from.languageCode == to.languageCode { continue }
                message = "正在翻译字幕…"
                guard await LanguageAvailability().status(from: from, to: to) == .installed else {
                    throw PanelError("请先在系统翻译中下载所选语言，或关闭翻译后开始识别。")
                }
                let session = TranslationSession(installedSource: from, target: to)
                let phrases = Set(blocks.filter { $0.assetID == id }.map(\.text))
                let responses = try await session.translations(from: phrases.map { .init(sourceText: $0) })
                translated[id] = Dictionary(responses.map { ($0.sourceText, $0.targetText) }, uniquingKeysWith: { first, _ in first })
            }
            next.captions?.translations = translated.isEmpty ? nil : translated
            guard model.fileURL == document, model.project == base else { throw PanelError("工程已更改，请在当前时间线上重新识别。") }
            model.mutate { $0 = next }
            let sources = Set(scripts.values.map { $0.recognizer ?? "已有转写" }).sorted().joined(separator:" / ")
            message = sources + " · 识别完成，C\(next.captionRowCount) 共 \(blocks.count) 条字幕。" + cutResult
            if reusedCorrections { message += "已沿用校字稿。可勾选「重新识别原声」改用当前引擎。" }
        } catch { message = error.localizedDescription }
    }

    private struct PanelError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
