import Foundation

/// Pin the transport as well as the model. A signed-in CLI has no OnlineEditor.
enum HeadlineRoute: Equatable {
    case local
    case api(OnlineEditor, String, String)
    case command(HeadlineCommand)

    var isGPT: Bool {
        switch self {
        case .command(let command): return command.kind == .chatgpt
        case .api(.openai, _, _): return true
        default: return false
        }
    }
    var isLocal: Bool { self == .local }
    var name: String {
        switch self {
        case .local: return "本机千问"
        case let .api(editor, id, _): return editor.name + " · " + id
        case let .command(c): return c.kind.name + " · " + (c.model.isEmpty ? "默认模型" : c.model)
        }
    }
    var identity: String {
        switch self {
        case .local: return "local/qwen"
        case let .api(editor, id, _): return "api/" + editor.rawValue + "/" + id
        case let .command(c): return "cli/" + c.kind.rawValue + "/" + c.model + "/" + c.effort
        }
    }

    @MainActor
    func provider(runtime: CourseTopicRuntime) async throws -> CourseTopics.Provider {
        switch self {
        case .local: return .qwen(try await runtime.endpoint())
        case .command(let command):
            guard command.executable != nil else { throw MCPToolError("未找到 \(command.kind.name) 客户端，请检查连接。") }
            return .headlineCLI(command)
        case let .api(editor, id, base):
            guard !id.isEmpty, editor.hasKey, editor.savedBase == base else {
                throw MCPToolError("模型配置已变更或缺少 API Key，请重新选择助手。")
            }
            return .online(editor, id, try editor.endpoint(for: base), try editor.key())
        }
    }
}

extension MagicAgent {
    @MainActor func headlineRoute(for kind: Kind?) -> HeadlineRoute {
        guard let kind else { return .local }
        if let editor = onlineEditor(for: kind) {
            return .api(editor, editor.modelID, editor.savedBase)
        }
        let cli: URL?
        switch kind {
        case .claude: cli = AgentConnect.shared.claudeCLI
        case .chatgpt: cli = AgentConnect.shared.codexCLI
        case .gemini: cli = AgentConnect.shared.geminiCLI
        default: cli = nil
        }
        return .command(HeadlineCommand(kind:kind, executable:cli, model:model(for:kind), effort:effort(for:kind)))
    }
}

struct HeadlineCommand: Equatable {
    let kind: MagicAgent.Kind
    let executable: URL?
    let model: String
    let effort: String

    var codexSelectionArguments: [String] {
        var args = [String]()
        if !model.isEmpty, model != "auto" { args += ["--model",model] }
        if !effort.isEmpty { args += ["-c", "model_reasoning_effort=\"\(effort)\""] }
        return args
    }

    // No draft connection, editing tools or transcript in command-line arguments.
    func arguments() throws -> [String] {
        var args: [String]
        switch kind {
        case .chatgpt:
            args = ["exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config",
                    "-s", "read-only", "--disable", "shell_tool", "--disable", "unified_exec",
                    "-c", "web_search=\"disabled\"", "-c", "approval_policy=\"never\""]
            args += codexSelectionArguments
        case .claude:
            args = ["-p", "--output-format", "text", "--no-session-persistence", "--tools", "",
                    "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#, "--permission-mode", "dontAsk"]
            if !effort.isEmpty { args += ["--effort", effort] }
        case .gemini:
            args = ["-p", "只按输入的要求返回 JSON。", "--output-format", "text",
                    "--approval-mode", "plan", "--allowed-mcp-server-names", "none", "-e", "none"]
        default: throw MCPToolError("未识别的标题助手。")
        }
        if kind != .chatgpt, !model.isEmpty, model != "auto" { args += ["--model", model] }
        if kind == .chatgpt { args.append("-") }
        return args
    }

    func reply(instruction: String, prompt: String, schema: [String:Any], timeout: Duration = .seconds(150)) async throws -> String {
        try Task.checkCancellation()
        guard let executable else { throw MCPToolError("未找到 \(kind.name) 客户端，请检查连接。") }
        let format = try JSONSerialization.data(withJSONObject:schema, options:.sortedKeys)
        let request = instruction + "\n不调用工具。仅输出一个符合以下 JSON Schema 的对象，不含代码块或解释。\n"
            + String(decoding:format, as:UTF8.self) + "\n" + prompt
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
        try fm.createDirectory(at:dir, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        let input = dir.appendingPathComponent("stdin"), output = dir.appendingPathComponent("stdout"), errFile = dir.appendingPathComponent("stderr")
        try Data(request.utf8).write(to:input)
        try Data().write(to:output)
        try Data().write(to:errFile)
        let reader = try FileHandle(forReadingFrom:input), writer = try FileHandle(forWritingTo:output), errWriter = try FileHandle(forWritingTo:errFile)
        defer { try? reader.close(); try? writer.close(); try? errWriter.close() }
        // Unlink the input before the child starts. Only stdin needs access.
        try fm.removeItem(at:input)
        let child = Process()
        child.executableURL = executable
        child.arguments = try arguments()
        child.environment = await MagicAgent.environment
        child.currentDirectoryURL = dir
        child.standardInput = reader
        child.standardOutput = writer
        child.standardError = errWriter
        try Task.checkCancellation()
        try child.run()
        let deadline = ContinuousClock.now.advanced(by:timeout)
        do {
            while child.isRunning {
                if ContinuousClock.now >= deadline { throw MCPToolError("\(kind.name) 标题请求超时，请重试。") }
                try await Task.sleep(for:.milliseconds(100))
            }
        } catch {
            if child.isRunning { child.terminate() }
            throw error
        }
        try Task.checkCancellation()
        guard child.terminationStatus == 0 else {
            let errText = ((try? String(contentsOf: errFile, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = errText.isEmpty ? "请检查登录和额度。" : String(errText.suffix(180))
            throw MCPToolError("\(kind.name) 标题调用失败（退出码 \(child.terminationStatus)）：\(detail)")
        }
        let answer = try String(contentsOf:output, encoding:.utf8)
        guard answer.contains("{"), answer.contains("}") else { throw MCPToolError("\(kind.name) 未返回标题 JSON，请重试。") }
        return answer
    }
}
