import Foundation
import Security

/// GitHub handles access to this private repository. Only the signed release assets are delivered to Sparkle.
enum UpdateAccessError: LocalizedError {
    case authorization, invalidRelease, insufficientSpace, github(Int), keychain(OSStatus)
    var errorDescription: String? {
        switch self {
        case .authorization: return "这台 Mac 需要访问私有更新库。请在“设置 → 更新”中配置 GitHub 访问权限。"
        case .insufficientSpace: return "磁盘空间不足，请清理后再下载更新。已下载的部分可继续使用。"
        case .invalidRelease: return "在线发布缺少完整的更新清单或签名安装包。"
        case .github(let status): return "无法读取 GitHub 更新（\(status)），请检查网络后重试。"
        case .keychain(let status): return "无法访问更新凭据的钥匙串项目（\(status)）。"
        }
    }
}

extension UpdateAccessError {
    static func http(_ status: Int, headers: [String: String]) -> Self {
        if status == 403, headers["retry-after"] != nil || headers["x-ratelimit-remaining"] == "0" { return .github(status) }
        if [401, 403, 404].contains(status) { return .authorization }
        return .github(status)
    }

    static func cliFailure(_ message: String) -> Error {
        let text = message.lowercased()
        if text.contains("rate limit") { return UpdateAccessError.github(429) }
        for status in [401, 403, 404] where text.contains("http " + String(status)) { return UpdateAccessError.authorization }
        if text.contains("gh auth login") || text.contains("not logged") { return UpdateAccessError.authorization }
        return URLError(.cannotConnectToHost)
    }
}

enum UpdateAccess {
    static let repository = "xg1987/ai-jianpian-mac"
    static let releasePage = URL(string: "https://github.com/\(repository)/releases/latest")!
    static let tokenPage = URL(string: "https://github.com/settings/personal-access-tokens/new?target_name=xg1987&name=AIJianpian-Mac-Updates&contents=read")!
    static let cli = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile)
    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "cn.yishangyuan.aijianpian.mac.release-reader",
        kSecAttrAccount as String: repository
    ]

    static func savedToken() throws -> String? {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw UpdateAccessError.keychain(status)
        }
        return value
    }

    static func save(_ token: String) throws {
        let data = Data(token.utf8)
        var status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var query = item
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw UpdateAccessError.keychain(status) }
    }
}

class ReleaseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", let host = url.host,
              host == "api.github.com" || host.hasSuffix(".githubusercontent.com") else {
            completionHandler(nil); return
        }
        var next = request
        if let range = task.originalRequest?.value(forHTTPHeaderField: "Range") {
            next.setValue(range, forHTTPHeaderField: "Range")
            next.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        if host != "api.github.com" { next.setValue(nil, forHTTPHeaderField: "Authorization") }
        completionHandler(next)
    }
}

actor PrivateReleaseSource {
    struct FeedInfo: Equatable, Sendable {
        let build: Int
        let version: String
    }
    private struct Asset: Decodable { let id: Int; let name: String; let size: Int }
    private struct Release: Decodable { let assets: [Asset] }
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: ReleaseRedirects(), delegateQueue: nil)
    }()
    // Keep previous build IDs resolvable if a new version ships during an open install dialog.
    private var archives: [String: ReleaseArchive] = [:]
    private var downloads: [String: Task<Data, Error>] = [:]

    private var prepared: (data: Data, info: FeedInfo?, time: ContinuousClock.Instant)?

    @discardableResult
    func prepareCheck(token: String? = nil) async throws -> FeedInfo? {
        let (data, info) = try await feed(token: token)
        if let token { try UpdateAccess.save(token) }
        prepared = (data, info, .now)
        return info
    }

    func feedForSparkle() async throws -> Data {
        if let prepared, prepared.time.duration(to: .now) < .seconds(20) {
            self.prepared = nil
            return prepared.data
        }
        return try await feed().0
    }

    private func feed(token: String? = nil) async throws -> (Data, FeedInfo?) {
        let release = try JSONDecoder().decode(Release.self, from: try await fetch("latest", token: token))
        guard let manifest = release.assets.first(where: { $0.name == "appcast.xml" }),
              manifest.size > 0, manifest.size <= 1024 * 1024 else { throw UpdateAccessError.invalidRelease }
        let xml = try await fetch("assets/\(manifest.id)", token: token)
        guard xml.count == manifest.size else { throw UpdateAccessError.invalidRelease }
        let document = try XMLDocument(data: xml, options: [.nodeLoadExternalEntitiesNever])
        guard let enclosure = try document.nodes(forXPath: "/rss/channel/item/enclosure").first as? XMLElement,
              let name = enclosure.attribute(forName: "url")?.stringValue,
              name.range(of: #"^AIJianpian-[0-9]+\.zip$"#, options: .regularExpression) != nil,
              let encoded = enclosure.attribute(forLocalName: "edSignature", uri: "http://www.andymatuschak.org/xml-namespaces/sparkle")?.stringValue,
              let signature = Data(base64Encoded: encoded), signature.count == 64,
              let zip = release.assets.first(where: { $0.name == name }), zip.id > 0,
              Int(enclosure.attribute(forName: "length")?.stringValue ?? "") == zip.size, zip.size > 0
        else { throw UpdateAccessError.invalidRelease }
        archives[name] = ReleaseArchive(id: zip.id, size: zip.size, signature: signature)
        return (xml, Self.parseFeedInfo(from: document))
    }

    nonisolated static func parseFeedInfo(from document: XMLDocument) -> FeedInfo? {
        guard let item = (try? document.nodes(forXPath: "/rss/channel/item"))?.first as? XMLElement else { return nil }
        let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        let buildText = item.elements(forLocalName: "version", uri: sparkle).first?.stringValue
            ?? item.elements(forName: "sparkle:version").first?.stringValue
        guard let buildText = buildText?.trimmingCharacters(in: .whitespacesAndNewlines),
              let build = Int(buildText) else { return nil }
        let short = (item.elements(forLocalName: "shortVersionString", uri: sparkle).first?.stringValue
            ?? item.elements(forName: "sparkle:shortVersionString").first?.stringValue
            ?? buildText).trimmingCharacters(in: .whitespacesAndNewlines)
        return FeedInfo(build: build, version: short)
    }

    func archive(_ name: String) async throws -> Data {
        guard let asset = archives[name] else { throw UpdateAccessError.invalidRelease }
        let identity = asset.cacheName
        if let existing = downloads[identity] { return try await existing.value }
        guard let encoded = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              let key = Data(base64Encoded: encoded) else { throw UpdateAccessError.invalidRelease }
        let path = "repos/\(UpdateAccess.repository)/releases/assets/\(asset.id)"
        let transport: ArchiveTransport
        if let token = try UpdateAccess.savedToken() {
            var request = URLRequest(url: URL(string: "https://api.github.com/\(path)")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.setValue("AIJianpian-Mac-Updater", forHTTPHeaderField: "User-Agent")
            transport = .token(request)
        } else if let cli = UpdateAccess.cli {
            transport = .cli(executable: cli, endpoint: path)
        } else { throw UpdateAccessError.authorization }
        let directory = ReleaseArchive.cacheDirectory
        let download = Task.detached(priority: .utility) {
            try await asset.download(in: directory, publicKey: key, transport: transport)
        }
        downloads[identity] = download
        defer { downloads[identity] = nil }
        return try await download.value
    }

    private func fetch(_ endpoint: String, token override: String? = nil) async throws -> Data {
        let path = "repos/\(UpdateAccess.repository)/releases/\(endpoint)"
        let accept = endpoint == "latest" ? "application/vnd.github+json" : "application/octet-stream"
        if let token = try override ?? UpdateAccess.savedToken() {
            var request = URLRequest(url: URL(string: "https://api.github.com/\(path)")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(accept, forHTTPHeaderField: "Accept")
            request.setValue("AIJianpian-Mac-Updater", forHTTPHeaderField: "User-Agent")
            let (file, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let http = response as? HTTPURLResponse
                var headers: [String: String] = [:]
                headers["retry-after"] = http?.value(forHTTPHeaderField: "Retry-After")
                headers["x-ratelimit-remaining"] = http?.value(forHTTPHeaderField: "X-RateLimit-Remaining")
                throw UpdateAccessError.http(status, headers: headers)
            }
            return try Data(contentsOf: file, options: .alwaysMapped)
        }
        guard let cli = UpdateAccess.cli else { throw UpdateAccessError.authorization }
        // Let an existing CLI login perform the request without reading its credentials.
        return try await Task.detached(priority: .utility) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let output = folder.appendingPathComponent("response")
            try Data().write(to: output)
            let writer = try FileHandle(forWritingTo: output)
            defer { try? writer.close() }
            let process = Process(), errors = Pipe()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = ["api", "--hostname", "github.com", path, "-H", "Accept: \(accept)"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = writer
            process.standardError = errors
            try process.run()
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw UpdateAccessError.cliFailure(message)
            }
            return try Data(contentsOf: output, options: .alwaysMapped)
        }.value
    }
}
