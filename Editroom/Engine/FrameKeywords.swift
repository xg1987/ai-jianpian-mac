import Foundation
import CoreGraphics
import ImageIO
#if !PERSONAL_SDK26
import FoundationModels

@available(macOS 27.0, *)
enum FrameKeywords {
    static func describe(_ image: CGImage) async -> [String]? {
        let model = SystemLanguageModel.default
        guard model.isAvailable, model.capabilities.contains(.vision) else { return nil }
        let session = LanguageModelSession(instructions: "用简体中文给视频画面标记最多十二个可见关键词，涵盖场景、人物、动作和物品。只返回逗号分隔的词。")
        guard let reply = try? await session.respond(to: Prompt { "这帧画面有哪些关键词？"; Attachment(image) }) else { return nil }
        let words = reply.content.components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
            .filter { !$0.isEmpty && $0.count <= 30 }
        return words.isEmpty ? nil : Array(words.prefix(12))
    }
}
#endif

#if PERSONAL_VISION_TOOL
@main enum FrameKeywordsTool {
    static func main() async {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let words = await FrameKeywords.describe(image),
              let output = try? JSONEncoder().encode(words) else { return }
        FileHandle.standardOutput.write(output)
    }
}
#endif
