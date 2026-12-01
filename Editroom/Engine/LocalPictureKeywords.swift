import AppKit
import Foundation
import ImageIO

/// A private, offline fallback for Macs without Apple's image-capable system model.
/// Each indexing job loads the model on demand and releases the server when it finishes.
final class LocalPictureKeywords {
    private static let executable = Bundle.main.resourceURL?.appendingPathComponent("VisionRuntime/ollama")
    static var installed: Bool { executable.map { FileManager.default.isExecutableFile(atPath: $0.path) } == true }
    private let store = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIJianpianMac/PictureModels")
    private let model = "gemma4:e4b"
    private var ready = false

    private var server: Process?
    private var terminationObserver: NSObjectProtocol?
    private let port = Int.random(in: 49152...65535)
    private var base: URL { URL(string: "http://127.0.0.1:\(port)/api/")! }
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 90
        return URLSession(configuration: configuration)
    }()
    private var failed = false

    func stop() {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        terminationObserver = nil
        session.invalidateAndCancel()
        if let server, server.isRunning { server.terminate() }
        server = nil
    }

    private func start() async throws {
        if ready, let server, server.isRunning { return }
        guard let runtime = Self.executable else { throw URLError(.fileDoesNotExist) }
        let preparation = Process()
        preparation.executableURL = URL(fileURLWithPath: "/bin/bash")
        let script = runtime.deletingLastPathComponent().appendingPathComponent("PictureModel/prepare.sh")
        preparation.arguments = [script.path, store.path]
        try preparation.run()
        preparation.waitUntilExit()
        guard preparation.terminationStatus == 0 else { throw URLError(.badServerResponse) }
        let process = Process()
        process.executableURL = runtime
        process.arguments = ["serve"]
        var environment = ProcessInfo.processInfo.environment
        environment["OLLAMA_HOST"] = "127.0.0.1:\(port)"
        environment["OLLAMA_NO_CLOUD"] = "1"
        environment["OLLAMA_NOPRUNE"] = "1"
        environment["OLLAMA_MODELS"] = store.path
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        server = process
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                     object: nil, queue: nil) { [weak process] _ in
            if let process, process.isRunning { process.terminate() }
        }
        for _ in 0..<50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            guard process.isRunning else { throw URLError(.cannotConnectToHost) }
            if let (_, response) = try? await session.data(from: base.appendingPathComponent("version")),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                ready = true
                return
            }
        }
        throw URLError(.timedOut)
    }

    func describe(_ image: CGImage) async -> [String]? {
        guard !failed, Self.installed, let data = CFDataCreateMutable(nil, 0),
              let encoder = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { return nil }
        do {
            try await start()
            var request = URLRequest(url: base.appendingPathComponent("chat"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let message: [String: Any] = [
                "role": "user", "images": [(data as Data).base64EncodedString()],
                "content": "用简体中文返回最多八个简短的画面搜索词，描述清楚可见的物品、动作和场景。不要推测身份、声音或画面外的事情。只输出含 keywords 字符串数组的 JSON 对象。"]
            let body: [String: Any] = ["model": model, "messages": [message], "format": "json",
                "stream": false, "think": false, "keep_alive": "1m",
                "options": ["temperature": 0, "num_predict": 450, "num_ctx": 4096]]
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (reply, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            struct Message: Decodable { var content: String }
            struct Chat: Decodable { var message: Message }
            struct Keywords: Decodable { var keywords: [String] }
            let text = try JSONDecoder().decode(Chat.self, from: reply).message.content
            guard let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}"), first < last else { return nil }
            let decoded = try JSONDecoder().decode(Keywords.self, from: Data(text[first...last].utf8))
            let words = decoded.keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.count <= 30 && $0.range(of: #"\p{Han}"#, options: .regularExpression) != nil }
            return words.isEmpty ? nil : Array(words.prefix(10))
        } catch {
            failed = true
            return nil
        }
    }
}
