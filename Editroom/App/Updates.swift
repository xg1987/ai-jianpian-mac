import AppKit
import Combine
import Network
import Sparkle

/// Sparkle resolves relative enclosures against this per-launch, loopback-only URL.
final class PersonalUpdateFeed {
    let source = PrivateReleaseSource()
    var archiveProblem: ((String) -> Void)?
    private let route = "/" + UUID().uuidString + "/"
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "cn.yishangyuan.update-feed")

    func start(ready: @escaping (Result<URL, Error>) -> Void) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak listener, route] state in
            if case .ready = state, let port = listener?.port {
                ready(.success(URL(string: "http://127.0.0.1:\(port)\(route)appcast.xml")!))
            } else if case .failed(let error) = state { ready(.failure(error)) }
        }
        listener.newConnectionHandler = { [weak self, queue] connection in
            connection.start(queue: queue)
            self?.receive(connection, data: Data())
        }
        listener.start(queue: queue)
    }

    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [self] chunk, _, done, error in
            var request = data
            if let chunk { request.append(chunk) }
            guard error == nil, request.count <= 16384 else { connection.cancel(); return }
            guard let end = request.range(of: Data("\r\n\r\n".utf8)) else {
                if done { connection.cancel() } else { receive(connection, data: request) }
                return
            }
            let line = String(decoding: request[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")[0]
            let parts = line.components(separatedBy: " ")
            let path = parts.count == 3 ? parts[1].components(separatedBy: "?")[0] : ""
            guard parts.first == "GET", path.hasPrefix(route) else {
                Self.reply(connection, status: "404 Not Found"); return
            }
            let name = String(path.dropFirst(route.count))
            Task {
                do {
                    let data: Data
                    if name == "appcast.xml" {
                        data = try await source.feedForSparkle()
                    } else if name.range(of: #"^AIJianpian-[0-9]+\.zip$"#, options: .regularExpression) != nil {
                        data = try await source.archive(name)
                    } else { Self.reply(connection, status: "404 Not Found"); return }
                    Self.reply(connection, status: "200 OK", body: data)
                } catch {
                    if name != "appcast.xml" { archiveProblem?(error.localizedDescription) }
                    if case UpdateAccessError.authorization = error {
                        Self.reply(connection, status: "403 Forbidden")
                    } else if error is URLError {
                        Self.reply(connection, status: "503 Service Unavailable")
                    } else {
                        Self.reply(connection, status: "502 Bad Gateway")
                    }
                }
            }
        }
    }
    private static func reply(_ connection: NWConnection, status: String, body: Data = Data()) {
        let header = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { error in
            guard error == nil else { connection.cancel(); return }
            connection.send(content: body, completion: .contentProcessed { _ in connection.cancel() })
        })
    }

}

private final class PersonalFeedDelegate: NSObject, SPUUpdaterDelegate {
    var url: URL?
    func feedURLString(for updater: SPUUpdater) -> String? { url?.absoluteString }
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        // The private feed responds after the remote download and signature check have finished.
        // Remote requests have their own shorter idle timeout and resume from the saved prefix.
        if request.url?.host == "127.0.0.1" { request.timeoutInterval = 60 * 60 }
    }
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
    private var checkedAtLaunch = false
    private var lastAutoCheck = Date.distantPast
    private var activeWatch: NSObjectProtocol?
    func start() {
        guard !started, !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) else { return }
        started = true
        feed.archiveProblem = { [weak self] message in
            Task { @MainActor in self?.problem = message }
        }
        activeWatch = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        do {
            try feed.start { result in
                Task { @MainActor in
                    switch result {
                    case .success(let url):
                        self.delegate.url = url
                        self.controller.startUpdater()
                        if self.controller.updater.updateCheckInterval > 300 {
                            self.controller.updater.updateCheckInterval = 300
                        }
                        self.controller.updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &self.$canCheck)
                        self.scheduleLaunchCheck()
                    case .failure(let error): self.problem = error.localizedDescription
                    }
                }
            }
        } catch { problem = error.localizedDescription }
    }

    private func scheduleLaunchCheck() {
        guard !checkedAtLaunch else { return }
        checkedAtLaunch = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            checkIfDue(force: true)
        }
    }

    private func checkIfDue(force: Bool = false) {
        guard canCheck, controller.updater.automaticallyChecksForUpdates, !contacting else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastAutoCheck) >= 300 else { return }
        lastAutoCheck = now
        controller.updater.checkForUpdatesInBackground()
    }
    var automatic: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyChecksForUpdates = newValue }
    }
    @Published private(set) var contacting = false

    func check() {
        guard canCheck, !contacting else { return }
        checkOnline()
    }

    func configureAccess() {
        guard !contacting else { return }
        let alert = NSAlert()
        alert.messageText = "连接私有更新库"
        alert.informativeText = "为这台 Mac 创建仅能读取 ai-jianpian-mac 仓库内容的 GitHub 令牌。验证成功后会保存到本机钥匙串。"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 325, height: 24))
        field.placeholderString = "GitHub 只读令牌"
        alert.accessoryView = field
        alert.addButton(withTitle: "验证并检查更新")
        alert.addButton(withTitle: "去 GitHub 创建")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { checkOnline(token: value) }
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(UpdateAccess.tokenPage)
        default: break
        }
    }

    private func checkOnline(token: String? = nil) {
        guard canCheck, !contacting else { return }
        contacting = true
        problem = nil
        Task {
            do {
                try await feed.source.prepareCheck(token: token)
                contacting = false
                controller.updater.checkForUpdates()
            } catch {
                contacting = false
                problem = error.localizedDescription
                if case UpdateAccessError.authorization = error {
                    if token == nil { configureAccess(); return }
                }
                let alert = NSAlert()
                alert.messageText = "在线检查更新失败"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }
}
