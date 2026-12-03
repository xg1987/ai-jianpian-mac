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
            let reply = try await send("good")
            guard reply == "已写入标题", draft.project.clips.contains(where: { $0.text.string == "草稿标题" }),
                  model.project == draft.openedProject, draft.calls == 2 else { throw OnlineEditError("草稿工具校验失败 \(provider.name)") }
            let readOnly = try await send("assessment", assessment: true)
            guard readOnly == "已评估", draft.calls == 2 else { throw OnlineEditError("只读评估调用修改了工程") }
            let failures = ["401": "401", "403": "403", "404": "404", "429": "429", "503": "503",
                            "invalid": "无法读取", "partial": "提前结束", "empty": "空答复", "interrupted": "503",
                            "bad_call": "工具调用不完整"]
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
            guard provider != nil, request.httpMethod == "POST", request.value(forHTTPHeaderField: "Authorization") == "Bearer local-test-only",
                  let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let scenario = body["model"] as? String, let messages = body["messages"] as? [[String: Any]],
                  let tools = body["tools"] as? [[String: Any]] else { throw OnlineEditError("模拟请求格式错误") }
            let names = Set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
            guard names.contains("get_project"), !names.contains("export"), !names.contains("save_project"),
                  names.contains("add_title") == (scenario != "assessment") else { throw OnlineEditError("工具权限错误") }
            if scenario == "ongoing" {
                outstanding = true
                Self.waiting.set(true)
                return
            }
            if scenario == "offline" { throw URLError(.notConnectedToInternet) }
            var status = Int(scenario) ?? 200
            let answer: [String: Any]
            let last = messages.last
            if scenario == "invalid" { answer = [:] }
            else if scenario == "empty" { answer = ["choices": [["message": ["role": "assistant", "content": ""]]]] }
            else if scenario == "bad_call" { answer = ["choices": [["message": ["role": "assistant", "tool_calls": [["type": "function"]]]]]] }
            else if scenario == "partial" { answer = ["choices": [["finish_reason": "length", "message": ["role": "assistant", "content": "未完成"]]]] }
            else if last?["role"] as? String == "tool" {
                if scenario == "interrupted" { status = 503 }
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
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: answer))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}
