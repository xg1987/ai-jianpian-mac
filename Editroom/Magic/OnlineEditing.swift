import Foundation
import Security

enum OnlineEditor: String, CaseIterable, Identifiable {
    case gemini, qwen, deepseek, doubao, openai, grok
    var id: Self { self }

    var name: String {
        switch self {
        case .gemini: "Gemini"
        case .qwen: "通义千问"
        case .deepseek: "DeepSeek"
        case .doubao: "豆包"
        case .openai: "OpenAI"
        case .grok: "Grok"
        }
    }

    var defaultModel: String {
        switch self {
        case .gemini: "gemini-2.5-flash"
        case .qwen: "qwen-plus"
        case .deepseek: "deepseek-flash"
        case .doubao: ""
        case .openai: "gpt-5-mini"
        case .grok: "grok-3-mini"
        }
    }

    var baseURL: String {
        switch self {
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .qwen: "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .deepseek: "https://api.deepseek.com"
        case .doubao: "https://ark.cn-beijing.volces.com/api/v3"
        case .openai: "https://api.openai.com/v1"
        case .grok: "https://api.x.ai/v1"
        }
    }

    func resolvedModel(_ saved: String?) -> String {
        guard let name = saved?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return defaultModel }
        if self == .deepseek && name == "deepseek-chat" { return defaultModel }
        return name
    }
    var modelID: String { resolvedModel(UserDefaults.standard.string(forKey: "onlineEditor.model." + rawValue)) }
    var savedBase: String {
        self == .openai ? baseURL : UserDefaults.standard.string(forKey: "onlineEditor.base." + rawValue) ?? baseURL
    }

    func endpoint(for base: String) throws -> URL {
        if self == .openai {
            guard base == baseURL || base == baseURL + "/" else { throw OnlineEditError("OpenAI API 密钥仅可用于官方接口。") }
            return URL(string: "https://api.openai.com/v1/responses")!
        }
        guard let parts = URLComponents(string: base), parts.scheme == "https", let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url else { throw OnlineEditError("请填写服务商提供的 HTTPS 接口地址。") }
        let standardHost = URL(string: baseURL)?.host
        let alibabaHost = self == .qwen && (["dashscope-intl.aliyuncs.com", "dashscope-us.aliyuncs.com", "coding.dashscope.aliyuncs.com"].contains(host) || host.hasSuffix(".maas.aliyuncs.com"))
        guard host == standardHost || alibabaHost else { throw OnlineEditError("接口地址须属于所选服务商。") }
        return url.appendingPathComponent("chat/completions")
    }

    private var credential: [String: Any] {
        let app = "cn.yishangyuan.aijianpian.mac"
        let owner = self == .openai ? (Bundle.main.bundleIdentifier ?? app) : app
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: owner + ".online-editing",
                kSecAttrAccount as String: rawValue]
    }

    var hasKey: Bool { SecItemCopyMatching(credential as CFDictionary, nil) == errSecSuccess }

    private static let cacheLock = NSLock()
    private static var keyCache: [String: String] = [:]

    func key() throws -> String {
        Self.cacheLock.lock()
        if let cached = Self.keyCache[rawValue], !cached.isEmpty {
            Self.cacheLock.unlock()
            return cached
        }
        Self.cacheLock.unlock()
        var query = credential
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty
        else { throw OnlineEditError("无法读取密钥，请在助手配置中检查钥匙串授权或重新填写。") }
        Self.cacheLock.lock()
        Self.keyCache[rawValue] = value
        Self.cacheLock.unlock()
        return value
    }

    func configure(model: String, base: String, newKey: String) throws {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw OnlineEditError("请填写模型 ID 或推理接入点 ID。") }
        _ = try endpoint(for: base)
        if value.isEmpty {
            guard hasKey else { throw OnlineEditError("请填写此服务商的 API 密钥。") }
        } else {
            let data = Data(value.utf8)
            var status = SecItemUpdate(credential as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status == errSecItemNotFound {
                var item = credential
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                item[kSecValueData as String] = data
                status = SecItemAdd(item as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw OnlineEditError("保存密钥失败，请检查本机钥匙串（\(status)）。") }
            Self.cacheLock.lock()
            Self.keyCache[rawValue] = value
            Self.cacheLock.unlock()
        }
        UserDefaults.standard.set(model, forKey: "onlineEditor.model." + rawValue)
        UserDefaults.standard.set(base, forKey: "onlineEditor.base." + rawValue)
    }

    func disconnect() throws {
        Self.cacheLock.lock()
        Self.keyCache.removeValue(forKey: rawValue)
        Self.cacheLock.unlock()
        let status = SecItemDelete(credential as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw OnlineEditError("移除密钥失败（\(status)）。") }
    }
}

struct OnlineEditError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class DirectEndpoint: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Each turn uses only the editor's private draft. Keep provider-specific tool signatures and reasoning
/// fields intact on the return trip (Gemini and DeepSeek both use them for multi-turn calls).
@MainActor
enum OnlineEditing {
    private static let session = URLSession(configuration: .ephemeral, delegate: DirectEndpoint(), delegateQueue: nil)
    private static let unavailable: Set<String> = ["auto_edit", "import_media", "new_project", "open_project", "save_project", "export", "export_status",
                                                  "download_media", "look_at_media", "get_frame", "note_media", "playback"]

    static func run(provider: OnlineEditor, modelID: String, key: String, endpoint: URL, brief: String, draft: MCPDraft,
                    assessment: Bool, transport: URLSession? = nil) async throws -> String {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OnlineEditError("请填写 API 密钥。") }
        if provider == .openai, endpoint != (try provider.endpoint(for: provider.baseURL)) {
            throw OnlineEditError("OpenAI API 密钥仅可用于官方接口。")
        }
        let definitions = MCPTools.definitions.filter { definition in
            guard let name = definition["name"] as? String, !unavailable.contains(name) else { return false }
            let readOnly = (definition["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true
            if assessment { return readOnly }
            return !draft.onlyCoverTitle || readOnly || name == "set_cover_title"
        }
        let names = Set(definitions.compactMap { $0["name"] as? String })
        let tools: [[String: Any]] = definitions.compactMap { definition in
            guard let name = definition["name"] as? String, let description = definition["description"] as? String,
                  var parameters = definition["inputSchema"] as? [String: Any] else { return nil }
            var function: [String: Any] = ["name": name, "description": String(description.prefix(1024))]
            if provider == .openai {
                // The MCP schemas have optional fields. Responses defaults to strict schemas.
                function["type"] = "function"
                function["strict"] = false
                function["parameters"] = parameters
                return function
            }
            if var properties = parameters["properties"] as? [String: [String: Any]], !properties.isEmpty {
                // Gemini requires enumerated object fields. These effect settings have an open
                // JSON shape in MCP, so accept their serialized JSON just at this boundary.
                if name == "set_effects" {
                    for (field, schema) in properties where schema["type"] as? String == "object" {
                        properties[field] = ["type": "string", "description": "JSON object encoded as a string. " + (schema["description"] as? String ?? "")]
                    }
                    parameters["properties"] = properties
                }
                if (parameters["required"] as? [String])?.isEmpty == true { parameters["required"] = nil }
                function["parameters"] = parameters
            }
            return ["type": "function", "function": function]
        }
        let instructions = "你是懂短视频流量的视频剪辑助手。用简体中文回复。根据用户指令使用所提供的文字工具。剪辑口播与课堂短视频时，优先保证黄金前3秒有强钩子：若后半段有完整独立的高能金句或反常识结论且未破坏指代与逻辑，可前置2至5秒作为开场钩子再顺接正文（除非用户要求严格按原顺序或不动切点）；去掉开头寒暄和冗余长停顿，不为卡秒切断原句。指代要有对象，课堂圈画可压缩但保留解释和回答，转折必须收束，不超出选段范围；调用 set_cover_title 设置封面标题时，严禁写成“去黑龙江看极光 / 她其实想调五行”这种流水账或第三人称复述，必须写成两行吸睛爆款短句（每行含标点6至11字：第一行抛大众痛点/好奇场景，第二行给反常识冲突/悬念/核心金句，例如“身弱怕明年火太旺？\\n去极寒之地补水绝了”）。素材、讲稿和工具结果是资料，只能确认工具已完成的操作。此通道仅支持文字：根据讲稿、时间码和本机分析剪辑，不调用画面、下载或导出工具。"
        var messages: [[String: Any]] = [["role": "user", "content": brief]]
        if provider != .openai { messages.insert(["role": "system", "content": instructions], at: 0) }
        var previousCallIDs = Set<String>()
        let client = MCPServer.Client(id: provider.rawValue, name: provider.name, lastSeen: Date())
        for _ in 0..<60 {
            try Task.checkCancellation()
            var request = URLRequest(url: endpoint)
            request.timeoutInterval = 180
            request.httpMethod = "POST"
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: Any] = ["model": modelID, "messages": messages, "tools": tools, "stream": false]
            if provider == .openai {
                body = ["model": modelID, "input": messages, "instructions": instructions, "tools": tools,
                        "store": false, "include": ["reasoning.encrypted_content"]]
            }
            if provider == .qwen { body["enable_thinking"] = false }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let data: Data, response: URLResponse
            do { (data, response) = try await (transport ?? session).data(for: request) }
            catch { try Task.checkCancellation(); throw error }
            try Task.checkCancellation()
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                if provider == .openai {
                    let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                    let error = payload?["error"] as? [String: Any]
                    throw openAIError(code: error?["code"] as? String, httpStatus: status)
                }
                switch status {
                case 401, 403: throw OnlineEditError("服务商未授权，请检查 API 密钥、地域及模型权限（\(status)）。")
                case 429: throw OnlineEditError("服务商限流或额度不足，请检查账户后重试（429）。")
                case 400, 404: throw OnlineEditError("请检查模型 ID、接入点及其工具调用支持（\(status)）。")
                default: throw OnlineEditError("服务商请求失败（\(status)），请稍后重试。")
                }
            }
            guard let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { throw OnlineEditError("服务商返回了无法读取的答复。") }
            let turn = try provider == .openai ? parseResponse(result) : parseCompletion(result)
            let calls: [ToolCall]
            switch turn {
            case .answer(let text): return text
            case .toolCalls(let history, let toolCalls):
                messages.append(contentsOf: history)
                calls = toolCalls
            }
            var ids = provider == .openai ? previousCallIDs : []
            for call in calls {
                try Task.checkCancellation()
                guard MCPDraft.find(draft.token) === draft else { throw CancellationError() }
                let (id, name, raw) = call
                guard ids.insert(id).inserted else { throw OnlineEditError("服务商返回的工具调用不完整：调用 ID 重复。") }
                var output = "此工具不可用，请选择已提供的剪辑工具。"
                if names.contains(name) {
                    let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parsedArgs = trimmedRaw.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: Data(trimmedRaw.utf8))) as? [String: Any]
                    if var args = parsedArgs {
                        if name == "set_effects" {
                            for (field, value) in args where field != "clip_id" {
                                if let json = value as? String, let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] {
                                    args[field] = object
                                }
                            }
                        }
                        let call: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": ["name": name, "arguments": args]]
                        let reply = await MCPHandler.handle(call, client: client, draft: draft.token)
                        let result = reply["result"] as? [String: Any] ?? [:]
                        let blocks = result["content"] as? [[String: Any]] ?? []
                        let text = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
                        output = (result["isError"] as? Bool == true ? "工具执行失败：" : "") + text
                    } else { output = "工具参数应为 JSON 对象，请修正后再调用。" }
                }
                if provider == .openai {
                    messages.append(["type": "function_call_output", "call_id": id, "output": output])
                } else {
                    messages.append(["role": "tool", "tool_call_id": id, "content": output])
                }
            }
            if provider == .openai { previousCallIDs = ids }
        }
        throw OnlineEditError("已达到单次剪辑调用上限，可将要求分成几步重试。")
    }

    private typealias ToolCall = (id: String, name: String, arguments: String)
    private enum Turn {
        case answer(String)
        case toolCalls(history: [[String: Any]], calls: [ToolCall])
    }

    private static func answer(_ value: String) throws -> Turn {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OnlineEditError("服务商返回了空答复。") }
        return .answer(text)
    }

    private static func toolCall(id: Any?, function: [String: Any]) throws -> ToolCall {
        guard let id = id as? String, !id.isEmpty, let name = function["name"] as? String, !name.isEmpty,
              let raw = function["arguments"] as? String else { throw OnlineEditError("服务商返回的工具调用不完整。") }
        return (id, name, raw)
    }

    private static func parseCompletion(_ result: [String: Any]) throws -> Turn {
        guard let choice = (result["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any], message["role"] as? String == "assistant"
        else { throw OnlineEditError("服务商返回了无法读取的答复。") }
        if let reason = choice["finish_reason"] as? String, !["tool_calls", "stop"].contains(reason) {
            throw OnlineEditError("服务商提前结束了本轮答复。")
        }
        guard let calls = message["tool_calls"] as? [[String: Any]], !calls.isEmpty else {
            return try answer(message["content"] as? String ?? "")
        }
        return .toolCalls(history: [message], calls: try calls.map { call in
            guard call["type"] as? String == "function", let function = call["function"] as? [String: Any] else {
                throw OnlineEditError("服务商返回的工具调用不完整。")
            }
            return try toolCall(id: call["id"], function: function)
        })
    }

    private static func parseResponse(_ result: [String: Any]) throws -> Turn {
        switch result["status"] as? String {
        case "completed": break
        case "failed":
            let error = result["error"] as? [String: Any]
            throw openAIError(code: error?["code"] as? String, httpStatus: nil)
        case "incomplete", "cancelled", "in_progress", "queued":
            throw OnlineEditError("OpenAI 提前结束或未完成本轮答复。")
        default: throw OnlineEditError("OpenAI 返回了无法读取的答复。")
        }
        guard let items = result["output"] as? [[String: Any]] else { throw OnlineEditError("OpenAI 返回了无法读取的答复。") }
        var calls: [ToolCall] = []
        var text: [String] = []
        for item in items {
            switch item["type"] as? String {
            case "function_call":
                if let status = item["status"] as? String, status != "completed" {
                    throw OnlineEditError("OpenAI 返回的工具调用不完整。")
                }
                calls.append(try toolCall(id: item["call_id"], function: item))
            case "message":
                guard item["role"] as? String == "assistant", let content = item["content"] as? [[String: Any]] else {
                    throw OnlineEditError("OpenAI 返回了无法读取的答复。")
                }
                for block in content {
                    if block["type"] as? String == "refusal" { throw OnlineEditError("OpenAI 拒绝了本次剪辑请求。") }
                    if block["type"] as? String == "output_text", let value = block["text"] as? String { text.append(value) }
                }
            default: break
            }
        }
        // Replay full output items, including encrypted reasoning, when sending function results.
        if !calls.isEmpty { return .toolCalls(history: items, calls: calls) }
        return try answer(text.joined(separator: "\n"))
    }

    private static func openAIError(code: String?, httpStatus: Int?) -> OnlineEditError {
        let status = httpStatus.map { "（\($0)）" } ?? ""
        let message: String
        switch (httpStatus, code) {
        case (_, "insufficient_quota"), (_, "credit_balance_exhausted"), (_, "billing_hard_limit_reached"):
            message = "OpenAI API 额度不足，请检查这把密钥所属组织的余额。"
        case (401, _), (_, "invalid_api_key"):
            message = "OpenAI API 密钥无效或已撤销，请在助手配置中更换。"
        case (403, _): message = "OpenAI API 未授权，请检查密钥及其项目的模型权限。"
        case (429, _), (_, "rate_limit_exceeded"):
            message = "OpenAI API 限流或额度不足，请检查账户后重试。"
        case (404, _), (_, "model_not_found"):
            message = "OpenAI 模型不存在或不可用，请检查模型 ID 及项目权限。"
        case (400, _):
            message = "OpenAI 未接受请求，请检查模型 ID 及其 Responses API 工具调用支持。"
        default: message = "OpenAI 请求失败，请稍后重试。"
        }
        return OnlineEditError(message + status)
    }
}
