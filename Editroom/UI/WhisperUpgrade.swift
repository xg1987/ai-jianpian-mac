import SwiftUI

/// A historical transcript stays readable while Whisper runs. Only an explicit
/// second action promotes the completed result and reanalyses the new text.
struct WhisperUpgrade:View {
    let url:URL
    let prior:Transcript
    let duration:Double
    let save:(Transcript)throws->Void
    @Environment(\.dismiss) private var dismiss
    @State private var result:Transcript?
    @State private var message = "原讲稿仍然保留。正在准备 Whisper…"
    @State private var stamp = ""
    @State private var seconds = 0.0

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("用 Whisper 重新转写").font(.title2.bold())
            Text(message).textSelection(.enabled)
            if let result {
                ScrollView { Text(result.words.prefix(360).map(\.text).joined()).textSelection(.enabled) }.frame(maxHeight:160)
                Text("应用后备份原讲稿，更新本机共用缓存，并按当前选题设置重新分析整课。原稿校字不会自动迁入。").foregroundStyle(.secondary)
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
            do {
                let progress = AsyncStream<TranscriptionStep>.makeStream(bufferingPolicy:.bufferingNewest(1))
                let observe = Task { @MainActor in
                    for await event in progress.stream {
                        if case .recognizing(let time) = event {
                            seconds = time
                            message = "Whisper 已处理 " + CourseReadingDocument.clock(time)
                        }
                    }
                }
                defer { progress.continuation.finish(); observe.cancel() }
                guard let fresh = try await Transcripts.read(url,locale:Locale(identifier:prior.language),report:{ progress.continuation.yield($0) }),
                      !fresh.words.isEmpty, fresh.isWhisper else { throw MCPToolError("没有可用的 Whisper 讲稿，原稿已保留。") }
                try Task.checkCancellation()
                progress.continuation.finish()
                await observe.value
                result = fresh
                message = (fresh.recognizer ?? "Whisper") + " 转写完成，以下为开头预览。"
            } catch { message = error.localizedDescription }
        }
    }
}
