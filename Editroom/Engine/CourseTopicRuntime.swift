import AppKit

/// Prepares the pinned text model on first use. The bundled server only accepts loopback requests.
@MainActor
final class CourseTopicRuntime {
    static let model = "qwen3.5:9b"
    let runtime: URL
    let store: URL
    let seed: URL
    private let port = Int.random(in: 49152...65535)
    private var startup: Task<URL, Error>?
    private var server: Process?
    private var shutdown: NSObjectProtocol?
    private let session: URLSession

    init(runtime: URL = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("VisionRuntime"),
         store: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIJianpianMac/CourseTopicModels"),
         seed: URL = ProcessInfo.processInfo.environment["OLLAMA_MODELS"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ollama/models")) {
        self.runtime = runtime
        self.store = store
        self.seed = seed
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        session = URLSession(configuration: config)
        shutdown = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    private var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

    var preparationStatus: String {
        let manifest = "manifests/registry.ollama.ai/library/qwen3.5/9b"
        let fm = FileManager.default
        if [store, seed].contains(where: { fm.fileExists(atPath: $0.appendingPathComponent(manifest).path) }) {
            return "正在载入本机通义千问"
        }
        return "首次使用，正在自动准备主题模型（约 6.6 GB）"
    }

    private lazy var modelBlobs: [(name: String, size: Int)] = {
        let list = runtime.appendingPathComponent("CourseTopicModel/blobs.txt")
        let text = (try? String(contentsOf: list, encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, let size = Int(fields[1]), size > 0 else { return nil }
            return ("sha256-" + fields[0], size)
        }
    }()

    var preparationProgress: CourseAnalysisProgress {
        guard !modelBlobs.isEmpty else { return .init(preparationStatus) }
        func bytes(_ url: URL) -> Int {
            (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        let staged = ((try? FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(".prepare.") }
        let total = modelBlobs.reduce(0) { $0 + $1.size }
        let present = modelBlobs.reduce(0) { sum, blob in
            let local = max(bytes(store.appendingPathComponent("blobs/" + blob.name)),
                            bytes(seed.appendingPathComponent("blobs/" + blob.name)))
            let partial = bytes(store.appendingPathComponent(".downloads/" + blob.name + ".part"))
            let verifying = staged.map { bytes($0.appendingPathComponent(blob.name)) }.max() ?? 0
            return sum + min(blob.size, max(local, partial, verifying))
        }
        let title = present == total ? "模型文件已备齐，正在载入" : "正在准备本机主题模型"
        return .init(title, present, of: total, unit: "字节")
    }

    func endpoint() async throws -> URL {
        guard CourseTopicRoute.selected == .local else {
            throw MCPToolError("当前选用在线模型，禁止自动启动本机千问。")
        }
        if let startup { return try await startup.value }
        if server?.isRunning == true { return base }
        let task = Task { try await start() }
        startup = task
        defer { startup = nil }
        return try await task.value
    }

    private func start() async throws -> URL {
        let fm = FileManager.default
        let binary = runtime.appendingPathComponent("ollama")
        guard fm.isExecutableFile(atPath: binary.path) else { throw URLError(.fileDoesNotExist) }
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        let args = ["-k", store.appendingPathComponent(".prepare.lock").path, "/bin/bash",
                    runtime.appendingPathComponent("PictureModel/prepare.sh").path, store.path,
                    runtime.appendingPathComponent("CourseTopicModel").path, "library/qwen3.5/9b", seed.path]
        try await Task.detached(priority: .utility) {
            let prepare = Process()
            prepare.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
            prepare.arguments = args
            prepare.standardOutput = FileHandle.nullDevice
            try prepare.run()
            prepare.waitUntilExit()
            guard prepare.terminationStatus == 0 else { throw URLError(.cannotLoadFromNetwork) }
        }.value
        try Task.checkCancellation()
        guard CourseTopicRoute.selected == .local else {
            throw MCPToolError("选题模型已切换，已取消启动本机千问。")
        }
        let child = Process()
        child.executableURL = binary
        child.arguments = ["serve"]
        var env = ProcessInfo.processInfo.environment
        env["OLLAMA_HOST"] = "127.0.0.1:\(port)"
        env["OLLAMA_MODELS"] = store.path
        env["OLLAMA_NO_CLOUD"] = "1"
        env["OLLAMA_NOPRUNE"] = "1"
        env["OLLAMA_NUM_PARALLEL"] = "1"
        child.environment = env
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        server = child
        for _ in 0..<50 where child.isRunning {
            var request = URLRequest(url: base.appendingPathComponent("api/tags"))
            request.timeoutInterval = 1
            if let (data, response) = try? await session.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let models = object["models"] as? [[String: Any]], models.contains(where: { $0["name"] as? String == Self.model }) { return base }
            try await Task.sleep(for: .milliseconds(150))
        }
        stop()
        throw URLError(.cannotConnectToHost)
    }

    func stop() {
        startup?.cancel()
        if server?.isRunning == true { server?.terminate() }
        server = nil
    }
}
