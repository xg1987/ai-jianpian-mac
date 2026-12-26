import SwiftUI

struct CourseSpeechPanel: View {
    typealias Review = CourseSpeechReview
    let url: URL
    let script: Transcript
    var captionName: String? = nil
    let audition: (Double,Double) -> Void
    let save: (Transcript) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CourseTopicRoute.key) private var route = CourseTopicRoute.selected.rawValue
    @State private var items = [Review.Item]()
    @State private var confirmed = Set<Int>()
    @State private var status = "正在本机筛查术语与低置信度字词…"
    @State private var stamp = ""
    @State private var task: Task<Void,Never>?
    @State private var ready = false
    @State private var restore = false
    @State private var manual = false
    @State private var draft: Transcript?
    @State private var checked = Set<Int>()
    @State private var remember = false
    @State private var witnessLabel = "Whisper"
    @State private var judgementSource = ""
    @State private var spans = [Review.Window]()
    @State private var command: HeadlineCommand?

    private var canJudge: Bool {
        route == CourseTopicRoute.chatGPT.rawValue && items.contains { $0.canAsk }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(captionName.map { "字幕复核 · " + $0 } ?? "整课术语复核").font(.title2.bold()).lineLimit(1)
                Spacer()
                Button("手动校字") {
                    do {
                        try validateSelection()
                        draft = try Review.applying(items,confirmed:confirmed,to:script)
                        manual = true
                    } catch { status = error.localizedDescription }
                }.disabled(!ready || task != nil)
                if task != nil {
                    ProgressView().controlSize(.small)
                    Button("停止本批") { task?.cancel() }
                }
                Button(captionName == nil ? "关闭" : "保留原文并继续") { task?.cancel(); dismiss() }
            }
            Text((script.recognizer ?? "已有讲稿") + " · 原声只在本机复听。每批最多 6 个短片段。点「GPT 校对」仅发送最多 12 处候选词及附近文字。建议默认采用，保存前可取消或手改。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("本机复听下一批") { listen() }.disabled(!ready || task != nil || checked.count >= spans.count)
                Button("GPT 校对") { judge() }.disabled(task != nil || !canJudge)
                Text("已复听 \(checked.count)/\(spans.count) 段 · \(items.count) 处候选").monospacedDigit()
                Spacer()
            }
            Text(status).font(.callout).textSelection(.enabled)
            if !judgementSource.isEmpty { Text(judgementSource).font(.caption) }
            List(items.sorted { a,b in
                let rankA = a.eligible ? 0 : a.supported ? 1 : a.second != nil ? 2 : 3
                let rankB = b.eligible ? 0 : b.supported ? 1 : b.second != nil ? 2 : 3
                return rankA == rankB ? a.id < b.id : rankA < rankB
            }) { item in
                VStack(alignment:.leading,spacing:5) {
                    HStack {
                        Button { audition(max(0,item.start-3),item.end+3) } label: {
                            Label(CourseReadingDocument.clock(item.start),systemImage:"play.fill")
                        }.buttonStyle(.borderless)
                        Text(item.term.isEmpty ? "需听辨" : "\(item.original) → \(item.term)").bold()
                        Spacer()
                        Text(label(item)).foregroundStyle(.secondary)
                        if item.second == nil && task == nil {
                            Button("复听此处") { listen(only:item.id) }.buttonStyle(.bordered)
                        }
                        if item.eligible {
                            Toggle("采用",isOn:Binding(get:{ confirmed.contains(item.id) },set:{ value in
                                if value { confirmed.insert(item.id) } else { confirmed.remove(item.id) }
                            })).disabled(task != nil)
                        }
                    }
                    Text(confirmed.contains(item.id) ? item.left + "【" + item.term + "】" + item.right : item.context)
                    if let witness = item.second { Text(witnessLabel + " 复听 · " + witness).font(.caption).foregroundStyle(.secondary) }
                }.padding(.vertical,6)
            }
            Toggle("将本次确认的术语加入个人词库，用于后续筛查",isOn:$remember).disabled(confirmed.isEmpty)
            Text(captionName == nil ? "确认后会更新此素材在本机共用的讲稿缓存，并按当前选题设置重新分析整课。不会直接改写时间线上的手工字幕。" : "只应用在本次识别的字幕中。不会更改整课讲稿和其他工程。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if captionName == nil && script.hasConfirmedTerms {
                    Button("恢复初始转写…") { restore = true }
                }
                Spacer()
                Button(captionName == nil ? "应用 \(confirmed.count) 处并重算选题" : "确认 \(confirmed.count) 处并继续") { apply(false) }.disabled(confirmed.isEmpty)
            }.disabled(task != nil)
        }
        .padding(20).frame(width:680,height:580)
        .sheet(isPresented:$manual) {
            ManualSpeechCorrections(script:draft ?? script,course:captionName == nil,audition:audition) { result in
                try validateSelection()
                try save(result)
                rememberTerms(in:result)
                manual = false
                dismiss()
            }
        }
        .confirmationDialog("恢复此素材的原始转写并重新分析整课？",isPresented:$restore) {
            Button("恢复并重算选题") { apply(true) }
        }
        .task {
            stamp = CourseTopics.sourceStamp(url)
            let glossary = Transcripts.reviewVocabulary(locale:Locale(identifier:script.language))
            let worker = Task.detached(priority:.utility) { [script] in Review.scan(script,vocabulary:glossary) }
            let found = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            items = found
            spans = Review.windows(found)
            ready = true
            if found.isEmpty { status = "未筛到候选。这不代表转写无误。" }
            else { listen() }
        }
        .onDisappear { task?.cancel() }
    }

    private func label(_ item:Review.Item) -> String {
        if item.eligible { return item.supported ? "GPT 与复听一致" : "GPT 建议 · 复听写法不同" }
        if item.judgement == "term" { return "复听定位不清或有冲突 · 仅手动" }
        if item.judgement == "keep" { return "GPT 建议保留" }
        if item.judgement == "unclear" { return "语境不确定" }
        if item.supported { return "复听字形一致，待 GPT 校对" }
        if item.soundOnly { return "同音，待 GPT 校对" }
        if !item.term.isEmpty && !Review.safe(item.original,item.term) { return "涉及保护字，仅试听" }
        return item.second == nil ? "未复听" : "证据不足，保留原文"
    }

    private func validate() throws {
        guard CourseTopics.sourceStamp(url) == stamp else { throw MCPToolError("素材已改变，请关闭后重新复核。") }
    }

    private func listen(only id:Int? = nil) {
        guard let engine = LocalSpeechWitness.witness(for:script) else {
            status = "未找到本机 Whisper，可继续手动校字。"
            return
        }
        witnessLabel = engine.label
        task = Task {
            defer { task = nil }
            do {
                let targets = spans.indices.filter { index in
                    guard !checked.contains(index) else { return false }
                    if let id { return spans[index].indices.contains { items[$0].id == id } }
                    return true
                }
                for index in targets.prefix(6) {
                    try validate()
                    status = engine.label + " 正在本机复听第 \(index+1) 段…"
                    let result = try await engine.verify(url,items:items,window:spans[index])
                    try Task.checkCancellation()
                    try validate()
                    items = result
                    checked.insert(index)
                }
                status = canJudge ? "可让 GPT 判断术语是否符合原句。" :
                    (route == CourseTopicRoute.chatGPT.rawValue ? "本批复听结束。未获支持的候选保留原文。" : "选题没有选择 ChatGPT。仅做本机复听。")
            } catch is CancellationError { status = "已停止。已完成的复听结果仍可查看。" }
            catch { status = error.localizedDescription }
        }
    }

    private func judge() {
        let chosen = MagicAgent.shared.courseCodexCommand()
        guard command == nil || command == chosen else { status = "模型设置已变更，请关闭后重新复核。"; return }
        task = Task {
            defer { task = nil }
            do {
                try validate()
                status = "正在用 ChatGPT 核对文字语境…"
                let result = try await Review.judge(items,command:chosen)
                try Task.checkCancellation()
                try validate()
                command = chosen
                let added = Review.newSelections(previous:items,reviewed:result)
                confirmed.formUnion(added)
                items = result
                judgementSource = "ChatGPT · \(chosen.model) · \(chosen.effort)"
                status = "本批采用 \(added.count) 处，共 \(confirmed.count) 处待保存。可直接手动校字或取消勾选。"
            } catch is CancellationError { status = "已停止本批校对，之前的选择保留。" }
            catch { status = "本批未完成，之前的选择保留。" + error.localizedDescription.replacingOccurrences(of:"标题",with:"术语校对") }
        }
    }

    private func validateSelection() throws {
        try validate()
        guard confirmed.isEmpty || (CourseTopicRoute.selected == .chatGPT && command == MagicAgent.shared.courseCodexCommand())
        else { throw MCPToolError("模型设置已变更，请重新复核。") }
    }

    private func rememberTerms(in result:Transcript) {
        guard remember, !confirmed.isEmpty else { return }
        let key = "captionPanel.vocabulary"
        var words = (UserDefaults.standard.string(forKey:key) ?? "").components(separatedBy:.newlines)
        for item in items where confirmed.contains(item.id) && !words.contains(item.term) {
            if result.words[item.range].map(\.text).joined() == item.term { words.append(item.term) }
        }
        UserDefaults.standard.set(words.filter { !$0.isEmpty }.joined(separator:"\n"),forKey:key)
    }

    private func apply(_ restoring:Bool) {
        do {
            if restoring { try validate() } else { try validateSelection() }
            let edited = try restoring ? script.uncorrected : Review.applying(items,confirmed:confirmed,to:script)
            try save(edited)
            if !restoring { rememberTerms(in:edited) }
            dismiss()
        } catch { status = error.localizedDescription }
    }
}
