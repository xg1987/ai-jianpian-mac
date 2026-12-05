import SwiftUI
import AVFoundation
import Speech
import Translation

struct SpeechToolsPanel: View {
    @ObservedObject var model: EditorModel
    @AppStorage("captionPanel.source") private var source = ""
    @AppStorage("captionPanel.vocabulary") private var vocabulary = ""
    @AppStorage("captionPanel.target") private var target = "en"
    @State private var translate = false
    @State private var highlight = true
    @State private var clean = true
    @State private var removePauses = false
    @State private var expandedLanguage: String?
    @State private var refine = true
    @State private var forceReread = false
    @State private var aiProofread = false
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
                    Toggle("AI 语义精修错别字", isOn: $aiProofread)
                    Toggle("重新识别原声（忽略缓存）", isOn: $forceReread)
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
        .onAppear {
            highlight = model.project.captions?.style.highlight ?? true
            refine = model.project.captions?.refineChinese ?? true
        }
        .sheet(isPresented: $editingWords) {
            VStack(alignment: .leading, spacing: 12) {
                Text("自定义词汇识别")
                Text("每行输入一个人名、地名或专业词。")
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

    @MainActor private func recognize() async {
        guard !running, Transcripts.available else { return }
        let base = model.project, document = model.fileURL, selected = targets
        guard !selected.isEmpty else { return }
        running = true
        message = "正在识别原声…"
        await Task.yield()
        defer { running = false }
        do {
            let ids = Set(base.clips.filter { selected.contains($0.id) }.compactMap(\.assetID))
            let words = vocabulary.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var scripts: [UUID: Transcript] = [:]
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
                let expectedTag = Transcripts.vocabularyDigest(words, locale: supported)
                if !forceReread, words.isEmpty, let cached = model.media.transcript(id),
                   Locale(identifier: cached.language) == supported, cached.vocabularyTag == expectedTag {
                    scripts[id] = cached
                } else if let result = try await Transcripts.read(url, locale: supported, vocabulary: words) {
                    scripts[id] = result
                    Transcripts.shared.cache(result, for: url)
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
            if aiProofread {
                message = "正在 AI 精修错别字…"
                let fixes = await CaptionProofreader.proofread(blocks: blocks)
                for (block, fixed) in fixes { next.setCaptionText(block, to: fixed) }
                if !fixes.isEmpty {
                    blocks = CaptionLayout.blocks(next) { model.media.transcript($0.id) }.filter { ids.contains($0.assetID) }
                }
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
            message = "识别完成，C\(next.captionRowCount) 共 \(blocks.count) 条字幕。" + cutResult
        } catch { message = error.localizedDescription }
    }

    private struct PanelError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
