import Foundation

/// Optional local LLM pass that fixes context-dependent Chinese ASR homophone errors in caption blocks.
enum CaptionProofreader {
    @MainActor
    static func proofread(blocks: [CaptionBlock]) async -> [CaptionBlock: String] {
        let chinese = blocks.filter { $0.text.contains(where: ChineseCaptions.isHan) }
        guard !chinese.isEmpty else { return [:] }
        let runtime = CourseTopicRuntime()
        let manifest = "manifests/registry.ollama.ai/library/qwen3.5/9b"
        let fm = FileManager.default
        guard [runtime.store, runtime.seed].contains(where: { fm.fileExists(atPath: $0.appendingPathComponent(manifest).path) }),
              let endpoint = try? await runtime.endpoint() else {
            return [:]
        }

        let topics = CourseTopics(runtime: runtime)
        let instruction = """
        你是中文口播字幕校对员。只修正明显的同音错别字、专有名词误识（如国学、紫微斗数、八字、人名）和不通顺的识别错字。
        严禁改写原意、增删词语或改变语序；没有错字的句子原样返回。
        输入是编号与字幕文本的 JSON 对象，按原编号返回修正后的 JSON 对象。
        """
        var updates: [CaptionBlock: String] = [:]
        let batchSize = 20
        for start in stride(from: 0, to: chinese.count, by: batchSize) {
            if Task.isCancelled { break }
            let slice = Array(chinese[start..<min(start + batchSize, chinese.count)])
            let keys = slice.indices.map { String($0 + 1) }
            let input = Dictionary(uniqueKeysWithValues: zip(keys, slice.map(\.text)))
            guard let promptData = try? JSONEncoder().encode(input) else { continue }
            let prompt = String(decoding: promptData, as: UTF8.self)
            let properties = Dictionary(uniqueKeysWithValues: keys.map { ($0, ["type": "string"]) })
            let schema: [String: Any] = ["type": "object", "properties": properties, "required": keys, "additionalProperties": false]
            guard let data = try? await topics.reply(instruction: instruction, prompt: prompt, schema: schema,
                                                      with: .qwen(endpoint), temperature: 0, outputTokens: 900),
                  let result = try? JSONDecoder().decode([String: String].self, from: data) else {
                continue
            }
            for (idx, block) in slice.enumerated() {
                let key = String(idx + 1)
                guard let fixed = result[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !fixed.isEmpty, fixed != block.text,
                      abs(fixed.count - block.text.count) <= max(2, block.text.count / 4) else { continue }
                updates[block] = fixed
            }
        }
        return updates
    }
}
