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

private final class PersonalFeedDelegate: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    var url: URL?
    var allowScheduled: ((Int) -> Bool)?
    static let suppressed = "cn.yishangyuan.update.suppressed"
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        // Sparkle also runs its own scheduled checks. Filter them before the UI appears.
        if updateCheck == .updatesInBackground, let build = Int(item.versionString), allowScheduled?(build) == false {
            throw NSError(domain: Self.suppressed, code: 1, userInfo: [NSLocalizedDescriptionKey: "已按设置延后更新提醒"])
        }
    }
    var onUpdateFound: ((Int, String) -> Void)?
    var onDeferredUpdate: ((Int, String) -> Void)?
    var onChoice: ((SPUUserUpdateChoice, Int) -> Void)?
    var onCycleFinished: ((NSError?) -> Void)?

    func feedURLString(for updater: SPUUpdater) -> String? { url?.absoluteString }
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        // The private feed responds after the remote download and signature check have finished.
        // Remote requests have their own shorter idle timeout and resume from the saved prefix.
        if request.url?.host == "127.0.0.1" { request.timeoutInterval = 60 * 60 }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate && !state.userInitiated {
            let build = Int(update.versionString) ?? 0
            onDeferredUpdate?(build, update.displayVersionString)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let build = Int(item.versionString) ?? 0
        onUpdateFound?(build, item.displayVersionString)
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        onChoice?(choice, Int(updateItem.versionString) ?? 0)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        onCycleFinished?(error as NSError?)
    }
}

@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    @Published private(set) var canCheck = false
    @Published private(set) var sessionInProgress = false
    @Published private(set) var availableVersion: String?
    @Published private(set) var problem: String?
    private let feed = PersonalUpdateFeed()
    private let delegate = PersonalFeedDelegate()
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: delegate)
    private var started = false
    private var checkedAtLaunch = false
    private var lastAutoCheck = Date.distantPast
    private var autoChecking = false
    private var activeWatch: NSObjectProtocol?
    private var timerTask: Task<Void, Never>?
    private var deferredBuild: Int?
    private var checkObserver: AnyCancellable?
    private let defaults = UserDefaults.standard
    private var skippedBuild: Int? {
        get { defaults.object(forKey: "updates.skipped") as? Int }
        set { defaults.set(newValue, forKey: "updates.skipped") }
    }
    private var snoozedBuild: Int? {
        get { defaults.object(forKey: "updates.snoozed") as? Int }
        set { defaults.set(newValue, forKey: "updates.snoozed") }
    }
    private var snoozedUntil: Date {
        get { defaults.object(forKey: "updates.until") as? Date ?? .distantPast }
        set { defaults.set(newValue, forKey: "updates.until") }
    }

    private func allowsPrompt(_ build: Int) -> Bool {
        automatic && Self.shouldAutoPrompt(remoteBuild: build, currentBuild: currentBuild,
            skippedBuild: skippedBuild, sparkSkipped: defaults.string(forKey: "SUSkippedVersion"),
            snoozedBuild: snoozedBuild, snoozedUntil: snoozedUntil, now: Date())
    }

    // Sparkle keeps a deferred session open. Asking it to check focuses that very session.
    private func presentDeferredIfReady() {
        guard let build = deferredBuild, controller.updater.canCheckForUpdates else { return }
        deferredBuild = nil
        guard allowsPrompt(build) else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller.updater.checkForUpdates()
    }

    private var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    static func shouldAutoPrompt(remoteBuild: Int, currentBuild: Int, skippedBuild: Int?, sparkSkipped: String?,
                                 snoozedBuild: Int?, snoozedUntil: Date, now: Date) -> Bool {
        guard remoteBuild > currentBuild else { return false }
        if skippedBuild == remoteBuild || sparkSkipped == String(remoteBuild) { return false }
        if snoozedBuild == remoteBuild && now < snoozedUntil { return false }
        return true
    }

    func start() {
        guard !started, !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) else { return }
        started = true
        Task.detached(priority: .utility) {
            ReleaseArchive.prune(in: ReleaseArchive.cacheDirectory)
        }
        UserDefaults.standard.removeObject(forKey: "SUAutomaticallyUpdate")
        delegate.allowScheduled = { [weak self] in self?.allowsPrompt($0) ?? false }
        delegate.onUpdateFound = { [weak self] build, display in
            guard let self, build > self.currentBuild else { return }
            self.availableVersion = display
            self.problem = nil
        }
        delegate.onDeferredUpdate = { [weak self] build, _ in
            guard let self, self.allowsPrompt(build) else { return }
            self.deferredBuild = build
            Task { @MainActor [weak self] in self?.presentDeferredIfReady() }
        }
        delegate.onChoice = { [weak self] choice, build in
            guard let self, build > 0 else { return }
            self.deferredBuild = nil
            switch choice {
            case .skip:
                self.skippedBuild = build
            case .dismiss:
                self.snoozedBuild = build
                self.snoozedUntil = Date().addingTimeInterval(4 * 3600)
            case .install:
                self.snoozedBuild = nil
            @unknown default: break
            }
        }
        delegate.onCycleFinished = { [weak self] error in
            guard let self else { return }
            self.deferredBuild = nil
            guard let error, error.domain != PersonalFeedDelegate.suppressed else { return }
            // Ignore Sparkle's normal "already up to date" (SUNoUpdateError = 1001) or user cancel (SUInstallationCanceledError = 4007).
            if error.domain == SUSparkleErrorDomain && error.code == 1001 {
                self.availableVersion = nil
                return
            }
            if error.domain == SUSparkleErrorDomain && error.code == 4007 { return }
            self.problem = error.localizedDescription
        }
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
                        self.controller.updater.automaticallyDownloadsUpdates = false
                        if self.controller.updater.updateCheckInterval > 300 {
                            self.controller.updater.updateCheckInterval = 300
                        }
                        self.checkObserver = self.controller.updater.publisher(for: \.canCheckForUpdates)
                            .receive(on: RunLoop.main).sink { [weak owner = self] ready in
                                owner?.canCheck = ready
                                if ready { owner?.presentDeferredIfReady() }
                            }
                        self.controller.updater.publisher(for: \.sessionInProgress).receive(on: RunLoop.main).assign(to: &self.$sessionInProgress)
                        self.scheduleLaunchCheck()
                        self.schedulePeriodicChecks()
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

    private func schedulePeriodicChecks() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled else { return }
                self?.checkIfDue()
            }
        }
    }

    private func checkIfDue(force: Bool = false) {
        guard controller.updater.canCheckForUpdates, controller.updater.automaticallyChecksForUpdates,
              !contacting, !autoChecking, !controller.updater.sessionInProgress else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastAutoCheck) >= 300 else { return }
        lastAutoCheck = now
        autoChecking = true
        Task {
            defer { self.autoChecking = false }
            do {
                guard let remote = try await feed.source.prepareCheck() else { return }
                guard remote.build > currentBuild else {
                    availableVersion = nil
                    return
                }
                availableVersion = remote.version
                problem = nil
                guard allowsPrompt(remote.build), !contacting, controller.updater.canCheckForUpdates,
                      !controller.updater.sessionInProgress else { return }
                NSApp.activate(ignoringOtherApps: true)
                controller.updater.checkForUpdates()
            } catch UpdateAccessError.authorization {
                // Keep quiet in background checks unless user opens Update settings, avoiding unexpected modal prompts.
                problem = UpdateAccessError.authorization.errorDescription
            } catch {
                problem = error.localizedDescription
            }
        }
    }
    var automatic: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyChecksForUpdates = newValue }
    }
    @Published private(set) var contacting = false

    func check() {
        guard canCheck, !contacting else { return }
        if controller.updater.sessionInProgress {
            NSApp.activate(ignoringOtherApps: true)
            controller.updater.checkForUpdates()
            return
        }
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
        // Credential validation is independent of Sparkle readiness, even during an install.
        guard !contacting, token != nil || canCheck else {
            problem = "正在检查更新，请稍后重新验证。"
            return
        }
        contacting = true
        problem = nil
        Task {
            do {
                if let remote = try await feed.source.prepareCheck(token: token), remote.build > currentBuild {
                    availableVersion = remote.version
                }
                contacting = false
                guard controller.updater.canCheckForUpdates else {
                    if token != nil { problem = "更新访问已验证并保存。当前更新任务结束后可再次检查。" }
                    return
                }
                NSApp.activate(ignoringOtherApps: true)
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
