import SwiftUI

/// A historical transcript stays readable while the recognizer runs. Only an explicit
/// second action promotes the completed result and reanalyses the new text.
struct WhisperUpgrade:View {
    let url:URL
    let prior:Transcript
    let duration:Double
    let save:(Transcript)throws->Void
    @Environment(\.dismiss) private var dismiss
    @State private var result:Transcript?
    @State private var message = "原讲稿仍然保留。正在准备本机转写…"
    @State private var stamp = ""
    @State private var seconds = 0.0

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("重新识别整课原声").font(.title2.bold())
            Text(message).textSelection(.enabled)
            if let result {
                ScrollView { Text(result.words.prefix(360).map(\.text).joined()).textSelection(.enabled) }.frame(maxHeight:160)
                if prior.hasConfirmedTerms {
                    Text("已有校字仅保留在原稿备份中，不会自动迁入新稿。").foregroundStyle(.orange)
                }
                Text("确认后会先备份原讲稿，再更新本机共用缓存，按当前设置重新校对和选题。选择 ChatGPT 时会联网分析讲稿文字。").foregroundStyle(.secondary)
            } else if seconds > 0 && duration > 0 {
                ProgressView(value:min(duration,seconds),total:duration)
            }
            HStack {
                Button("关闭并保留原稿") { dismiss() }
                Spacer()
                Button("应用并重算选题") {
                    do {
                        guard let result, CourseTopics.sourceStamp(url) == stamp else { throw MCPToolError("素材发生变化，请重新识别。") }
                        try save(result)
                        dismiss()
                    } catch { message = error.localizedDescription }
                }.disabled(result == nil)
            }
        }
        .padding(20).frame(width:490)
        .task {
            stamp = CourseTopics.sourceStamp(url)
            message = "原稿已保留。正在准备 \(ChineseASR.preferredLabel)…"
            do {
                let progress = AsyncStream<TranscriptionStep>.makeStream(bufferingPolicy:.bufferingNewest(1))
                let observe = Task { @MainActor in
                    for await event in progress.stream {
                        if case .recognizing(let time) = event {
                            seconds = time
                            message = "本机已处理 " + CourseReadingDocument.clock(time)
                        }
                    }
                }
                defer { progress.continuation.finish(); observe.cancel() }
                guard let fresh = try await Transcripts.read(url,locale:Locale(identifier:prior.language),report:{ progress.continuation.yield($0) }),
                      !fresh.words.isEmpty, fresh.isTimedChineseASR else { throw MCPToolError("没有可用的逐字讲稿，原稿已保留。") }
                try Task.checkCancellation()
                progress.continuation.finish()
                await observe.value
                result = fresh
                message = (fresh.recognizer ?? "本机") + " 转写完成，以下为开头预览。"
            } catch { message = error.localizedDescription }
        }
    }
}
