import Foundation

/// Uses the real tool handler and project draft with an isolated URLProtocol in place of all network I/O.
@MainActor
enum OnlineEditingSelfTest {
    static func run() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnlineEditingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let model = EditorModel(slot: UUID().uuidString, background: true)
        for provider in OnlineEditor.allCases {
            let draft = MCPDraft.open(model.project, model: model)
            defer { draft.close() }
            let endpoint = try provider.endpoint(for: provider.baseURL)
            func send(_ scenario: String, assessment: Bool = false) async throws -> String {
                try await OnlineEditing.run(provider: provider, modelID: scenario, key: "local-test-only", endpoint: endpoint,
                                            brief: "测试草稿标题", draft: draft, assessment: assessment, transport: session)
            }
            if provider == .openai {
                guard endpoint.absoluteString == "https://api.openai.com/v1/responses" else {
                    throw OnlineEditError("OpenAI 接口地址错误")
                }
                do {
                    _ = try await OnlineEditing.run(provider: provider, modelID: "good", key: "",
                                                    endpoint: endpoint, brief: "空密钥", draft: draft,
                                                    assessment: false, transport: session)
                    throw OnlineEditError("缺少凭据时仍发起了请求")
                } catch let error as OnlineEditError {
                    guard error.message.contains("密钥") else { throw error }
                }
            }
            let reply = try await send("good")
            guard reply == "已写入标题", draft.project.clips.contains(where: { $0.text.string == "草稿标题" }),
                  model.project == draft.openedProject, draft.calls == 2 else { throw OnlineEditError("草稿工具校验失败 \(provider.name)") }
            let readOnly = try await send("assessment", assessment: true)
            guard readOnly == "已评估", draft.calls == 2 else { throw OnlineEditError("只读评估调用修改了工程") }
            var failures = ["401": "401", "403": "403", "404": "404", "429": "429", "503": "503",
                            "invalid": "无法读取", "partial": "提前结束", "empty": "空答复", "interrupted": "503",
                            "bad_call": "工具调用不完整"]
            if provider == .openai { failures["failed"] = "失败" }
            for (scenario, expected) in failures {
                do {
                    _ = try await send(scenario)
                    throw OnlineEditError("测试未见预期错误")
                } catch let error as OnlineEditError {
                    guard error.message.contains(expected), model.project == draft.openedProject else {
                        throw OnlineEditError("错误处理失败：\(provider.name) \(scenario)")
                    }
                }
            }
            do { _ = try await send("offline"); throw OnlineEditError("未检测到断网") }
            catch let error as URLError where error.code == .notConnectedToInternet {}

            let cancelled = Task { try await send("ongoing") }
            try await wait { OnlineEditingFixture.waiting.value }
            cancelled.cancel()
            do { _ = try await cancelled.value; throw OnlineEditError("已取消的请求仍运行") }
            catch is CancellationError {}
            try await wait { !OnlineEditingFixture.waiting.value }
            guard model.project == draft.openedProject else { throw OnlineEditError("取消改变了原工程") }
        }
        try testGeminiDiagnostics()
    }

    private static func testGeminiDiagnostics() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("gemini-check-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tempHome.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempHome) }
        let savedHome = AgentConnect.shared.home
        AgentConnect.shared.home = tempHome
        defer { AgentConnect.shared.home = savedHome }

        let accounts = tempHome.appendingPathComponent(".gemini/google_accounts.json")
        try Data(#"{"active":null,"old":["user@gmail.com"]}"#.utf8).write(to: accounts)
        guard !AgentConnect.shared.geminiSignedIn else {
            throw OnlineEditError("geminiSignedIn 将 active:null 误判为已登录")
        }
        try Data(#"{"active":"user@company.com","old":[]}"#.utf8).write(to: accounts)
        guard AgentConnect.shared.geminiSignedIn else {
            throw OnlineEditError("geminiSignedIn 未识别有效 active 账号")
        }

        let blocked = MagicAgent.readableFailure(
            kind: .gemini,
            code: 1,
            failure: nil,
            stderr: "Warning: True color (24-bit) support not detected.\nYOLO mode is enabled. All tool calls will be automatically approved.\n[STARTUP] Phase 'cleanup_ops'\nAn unexpected critical error occurred: This client is no longer supported for Gemini Code Assist for individuals."
        )
        guard blocked.contains("API Key"), !blocked.contains("YOLO mode"), !blocked.contains("True color"), !blocked.contains("[STARTUP]") else {
            throw OnlineEditError("Gemini 噪音过滤或中文报错异常：\(blocked)")
        }

        let notRateLimit = MagicAgent.readableFailure(kind: .gemini, code: 42, failure: nil, stderr: "Error code 4291 at line 42")
        guard !notRateLimit.contains("额度") else {
            throw OnlineEditError("4291 被误判为 429 限流")
        }

        let savedConn = MagicAgent.shared.geminiConnection
        MagicAgent.shared.geminiConnection = .cli
        defer { MagicAgent.shared.geminiConnection = savedConn }
        let savedMcpEnabled = MCPServer.shared.enabled
        MCPServer.shared.enabled = true
        defer { MCPServer.shared.enabled = savedMcpEnabled }

        try Data(#"{"mcpServers":{"ai_jianpian_mac":{"command":"/bin/sh","args":["/tmp/x"]}}}"#.utf8)
            .write(to: tempHome.appendingPathComponent(".gemini/settings.json"))
        if AgentConnect.shared.geminiCLI != nil {
            try Data(#"{"active":null,"old":["user@gmail.com"]}"#.utf8).write(to: accounts)
            guard !MagicAgent.shared.connected(.gemini) else {
                throw OnlineEditError("active:null 时 connected(.gemini) 仍误判为 true")
            }
            try Data(#"{"active":"user@company.com","old":[]}"#.utf8).write(to: accounts)
            guard MagicAgent.shared.connected(.gemini) else {
                throw OnlineEditError("active 有效且已配置 MCP 时 connected(.gemini) 为 false")
            }
        }

        let geminiModels = MagicAgent.shared.models(for: .gemini)
        guard geminiModels.first?.id == "gemini-3.5-flash",
              MagicAgent.shared.models(for: .claude).allSatisfy({ !$0.blurb.contains("Best") && !$0.blurb.contains("Fast") }) else {
            throw OnlineEditError("Gemini 最新模型或中文标签校验失败")
        }

        guard OnlineEditor.deepseek.resolvedModel(nil) == "deepseek-flash",
              OnlineEditor.deepseek.resolvedModel("deepseek-chat") == "deepseek-flash",
              OnlineEditor.deepseek.resolvedModel("deepseek-v4-pro") == "deepseek-v4-pro",
              OnlineEditor.qwen.resolvedModel("custom") == "custom" else {
            throw OnlineEditError("模型配置迁移失败")
        }
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
        <channel><item><sparkle:version>92</sparkle:version><sparkle:shortVersionString>1.4.43</sparkle:shortVersionString></item></channel>
        </rss>
        """
        let doc = try XMLDocument(data: Data(xml.utf8), options: [.nodeLoadExternalEntitiesNever])
        guard let info = PrivateReleaseSource.parseFeedInfo(from: doc), info == .init(build: 92, version: "1.4.43") else {
            throw OnlineEditError("appcast 版本解析失败")
        }
        let now = Date()
        guard Updates.shouldAutoPrompt(remoteBuild: 92, currentBuild: 91, skippedBuild: nil, sparkSkipped: nil, snoozedBuild: nil, snoozedUntil: .distantPast, now: now),
              !Updates.shouldAutoPrompt(remoteBuild: 91, currentBuild: 91, skippedBuild: nil, sparkSkipped: nil, snoozedBuild: nil, snoozedUntil: .distantPast, now: now),
              !Updates.shouldAutoPrompt(remoteBuild: 92, currentBuild: 91, skippedBuild: 92, sparkSkipped: nil, snoozedBuild: nil, snoozedUntil: .distantPast, now: now),
              !Updates.shouldAutoPrompt(remoteBuild: 92, currentBuild: 91, skippedBuild: nil, sparkSkipped: "92", snoozedBuild: nil, snoozedUntil: .distantPast, now: now),
              !Updates.shouldAutoPrompt(remoteBuild: 92, currentBuild: 91, skippedBuild: nil, sparkSkipped: nil, snoozedBuild: 92, snoozedUntil: now.addingTimeInterval(600), now: now),
              Updates.shouldAutoPrompt(remoteBuild: 93, currentBuild: 91, skippedBuild: 92, sparkSkipped: "92", snoozedBuild: 92, snoozedUntil: now.addingTimeInterval(600), now: now) else {
            throw OnlineEditError("自动弹窗更新条件判断异常")
        }
    }

    private static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw OnlineEditError("HTTP 取消超时")
    }
}

private final class OnlineEditingFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    final class WaitingState: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting = false
        var value: Bool { lock.withLock { waiting } }
        func set(_ value: Bool) { lock.withLock { waiting = value } }
    }
    static let waiting = WaitingState()
    private var outstanding = false
    override func stopLoading() {
        if outstanding { Self.waiting.set(false) }
    }

    override func startLoading() {
        do {
            let data: Data
            if let body = request.httpBody { data = body }
            else if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = Data()
                var buffer = [UInt8](repeating: 0, count: 8192)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count >= 0 else { throw OnlineEditError("模拟请求体读取失败") }
                    if count == 0 { break }
                    bytes.append(buffer, count: count)
                }
                data = bytes
            } else { throw OnlineEditError("模拟请求体为空") }
            let provider = try OnlineEditor.allCases.first { try request.url == $0.endpoint(for: $0.baseURL) }
            guard let provider, request.httpMethod == "POST", request.value(forHTTPHeaderField: "Authorization") == "Bearer local-test-only",
                  let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let scenario = body["model"] as? String,
                  let tools = body["tools"] as? [[String: Any]] else { throw OnlineEditError("模拟请求格式错误") }
            let responses = provider == .openai
            let functions = responses ? tools : tools.compactMap { $0["function"] as? [String: Any] }
            let names = Set(functions.compactMap { $0["name"] as? String })
            guard names.contains("get_project"), !names.contains("export"), !names.contains("save_project"),
                  !names.contains("new_project"), !names.contains("open_project"),
                  names.contains("add_title") == (scenario != "assessment") else { throw OnlineEditError("工具权限错误") }
            if scenario == "ongoing" {
                outstanding = true
                Self.waiting.set(true)
                return
            }
            if scenario == "offline" { throw URLError(.notConnectedToInternet) }
            var status = Int(scenario) ?? 200
            let answer: [String: Any]
            if responses {
                let input = body["input"] as? [[String: Any]] ?? []
                if scenario == "interrupted", input.contains(where: { $0["type"] as? String == "function_call_output" }) {
                    status = 503
                }
                answer = try responsesAnswer(body: body, input: input, tools: tools, scenario: scenario, status: status)
            } else {
                guard let messages = body["messages"] as? [[String: Any]] else { throw OnlineEditError("对话消息缺失") }
                if scenario == "interrupted", messages.last?["role"] as? String == "tool" { status = 503 }
                answer = try chatAnswer(scenario: scenario, messages: messages)
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: answer))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    private func chatAnswer(scenario: String, messages: [[String: Any]]) throws -> [String: Any] {
        let last = messages.last
        let answer: [String: Any]
        if scenario == "invalid" { answer = [:] }
        else if scenario == "empty" { answer = ["choices": [["message": ["role": "assistant", "content": ""]]]] }
        else if scenario == "bad_call" { answer = ["choices": [["message": ["role": "assistant", "tool_calls": [["type": "function"]]]]]] }
        else if scenario == "partial" { answer = ["choices": [["finish_reason": "length", "message": ["role": "assistant", "content": "未完成"]]]] }
        else if last?["role"] as? String == "tool" {
            if scenario == "assessment" {
                guard (last?["content"] as? String)?.contains("不可用") == true else { throw OnlineEditError("越权工具未被拦截") }
            } else {
                guard messages.count == 5, messages[3]["tool_call_id"] as? String == "read",
                      last?["tool_call_id"] as? String == "write", (last?["content"] as? String)?.contains("added") == true,
                      messages[2]["reasoning_content"] as? String == "fixture",
                      let calls = messages[2]["tool_calls"] as? [[String: Any]], calls.first?["extra_content"] != nil
                else { throw OnlineEditError("多工具回传错误") }
            }
            answer = ["choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": scenario == "assessment" ? "已评估" : "已写入标题"]]]]
        } else {
            func call(_ id: String, _ name: String, _ args: String) -> [String: Any] {
                ["id": id, "type": "function", "function": ["name": name, "arguments": args],
                 "extra_content": ["google": ["thought_signature": "fixture"]]]
            }
            let read = call("read", "get_project", "{}")
            let write = call("write", "add_title", #"{"text":"草稿标题","start":0,"duration":1}"#)
            let calls = scenario == "assessment" ? [write] : [read, write]
            answer = ["choices": [["finish_reason": "tool_calls", "message": ["role": "assistant", "content": NSNull(),
                                                                              "reasoning_content": "fixture", "tool_calls": calls]]]]
        }
        return answer
    }

    private func responsesAnswer(body: [String: Any], input: [[String: Any]], tools: [[String: Any]],
                                 scenario: String, status: Int) throws -> [String: Any] {
        guard body["store"] as? Bool == false, body["previous_response_id"] == nil, body["messages"] == nil,
              (body["include"] as? [String])?.contains("reasoning.encrypted_content") == true,
              !(body["instructions"] as? String ?? "").isEmpty, input.first?["role"] as? String == "user",
              input.first?["content"] as? String == "测试草稿标题",
              tools.allSatisfy({ $0["type"] as? String == "function" && $0["function"] == nil &&
                  $0["strict"] as? Bool == false && $0["parameters"] is [String: Any] })
        else { throw OnlineEditError("Responses 请求格式错误") }

        let reasoning: [String: Any] = ["type": "reasoning", "id": "rs_test", "encrypted_content": "opaque-test-value", "summary": []]
        let read: [String: Any] = ["type": "function_call", "id": "fc_read", "call_id": "read", "name": "get_project", "arguments": "{}"]
        let write: [String: Any] = ["type": "function_call", "id": "fc_write", "call_id": "write", "name": "add_title",
                                    "arguments": #"{"text":"草稿标题","start":0,"duration":1}"#]
        if status != 200 { return ["error": ["message": "模拟服务商错误", "type": "test_error"]] }
        var answer: [String: Any] = ["object": "response", "id": "resp_test", "status": "completed"]
        switch scenario {
        case "invalid": return [:]
        case "empty": answer["output"] = []
        case "failed":
            answer["status"] = "failed"
            answer["error"] = ["code": "server_error", "message": "模拟失败"]
        case "partial":
            answer["status"] = "incomplete"
            answer["incomplete_details"] = ["reason": "max_output_tokens"]
        case "bad_call": answer["output"] = [["type": "function_call", "name": "get_project", "arguments": "{}"]]
        default:
            if input.count == 1 {
                answer["output"] = scenario == "assessment" ? [reasoning, write] : [reasoning, read, write]
            } else {
                guard input.contains(where: { $0["type"] as? String == "reasoning" && $0["encrypted_content"] as? String == "opaque-test-value" })
                else { throw OnlineEditError("Responses 遗失推理上下文") }
                let calls = input.filter { $0["type"] as? String == "function_call" }.compactMap { $0["call_id"] as? String }
                let outputs = input.filter { $0["type"] as? String == "function_call_output" }
                let expected = scenario == "assessment" ? ["write"] : ["read", "write"]
                guard calls == expected, outputs.compactMap({ $0["call_id"] as? String }) == expected,
                      (outputs.last?["output"] as? String)?.contains(scenario == "assessment" ? "不可用" : "added") == true
                else { throw OnlineEditError("Responses 工具返回未对应调用或越权限制") }
                let text = scenario == "assessment" ? "已评估" : "已写入标题"
                answer["output"] = [["type": "message", "role": "assistant", "status": "completed",
                                     "content": [["type": "output_text", "text": text, "annotations": []]]]]
            }
        }
        return answer
    }
}
