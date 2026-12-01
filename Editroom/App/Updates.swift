import AppKit
import Combine
import Network
import Sparkle

/// Personal releases stay in a folder on this Mac. Sparkle accepts HTTP(S) enclosures
/// and verifies each archive with this application's own Ed25519 public key.
final class PersonalUpdateFeed {
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIJianpianMac/Updates", isDirectory: true)
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "cn.yishangyuan.update-feed")

    func start(ready: @escaping (Result<URL, Error>) -> Void) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak listener] state in
            if case .ready = state, let port = listener?.port {
                ready(.success(URL(string: "http://127.0.0.1:\(port)/appcast.xml")!))
            } else if case .failed(let error) = state { ready(.failure(error)) }
        }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.receive(connection, data: Data())
        }
        listener.start(queue: queue)
    }

    private static func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { chunk, _, done, error in
            var request = data
            if let chunk { request.append(chunk) }
            guard error == nil, request.count <= 16384 else { connection.cancel(); return }
            guard let end = request.range(of: Data("\r\n\r\n".utf8)) else {
                if done { connection.cancel() } else { receive(connection, data: request) }
                return
            }
            let line = String(decoding: request[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")[0]
            let parts = line.components(separatedBy: " ")
            var body: Data?
            if parts.count == 3, parts[0] == "GET" {
                let path = parts[1].components(separatedBy: "?")[0]
                if path == "/appcast.xml" {
                    body = try? Data(contentsOf: folder.appendingPathComponent("appcast.xml"))
                    if body == nil { body = Data("<rss version=\"2.0\"><channel><title>AI剪片 Mac</title></channel></rss>".utf8) }
                } else if path.range(of: #"^/AIJianpian-[0-9]+\.zip$"#, options: .regularExpression) != nil {
                    body = try? Data(contentsOf: folder.appendingPathComponent(String(path.dropFirst())), options: .mappedIfSafe)
                }
            }
            let header = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8), completion: .contentProcessed { err in
                if err != nil { connection.cancel(); return }
                connection.send(content: body ?? Data(), completion: .contentProcessed { _ in connection.cancel() })
            })
        }
    }
}

private final class PersonalFeedDelegate: NSObject, SPUUpdaterDelegate {
    var url: URL?
    func feedURLString(for updater: SPUUpdater) -> String? { url?.absoluteString }
}

@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    @Published private(set) var canCheck = false
    @Published private(set) var problem: String?
    private let feed = PersonalUpdateFeed()
    private let delegate = PersonalFeedDelegate()
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: nil)
    private var started = false
    func start() {
        guard !started, !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) else { return }
        started = true
        do {
            try feed.start { result in
                Task { @MainActor in
                    switch result {
                    case .success(let url):
                        self.delegate.url = url
                        self.controller.startUpdater()
                        self.controller.updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &self.$canCheck)
                    case .failure(let error): self.problem = error.localizedDescription
                    }
                }
            }
        } catch { problem = error.localizedDescription }
    }
    var automatic: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyChecksForUpdates = newValue }
    }
    func check() { controller.updater.checkForUpdates() }
}
