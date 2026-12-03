import CryptoKit
import Darwin
import Foundation

/// A partial file belongs to one immutable GitHub asset and one signed Sparkle enclosure.
struct ReleaseArchive {
    let id: Int
    let size: Int
    let signature: Data

    var cacheName: String {
        let fingerprint = SHA256.hash(data: signature).map { String(format: "%02x", $0) }.joined()
        return "\(id)-\(size)-\(fingerprint).partial"
    }

    func download(in directory: URL, publicKey: Data, transport: ArchiveTransport) async throws -> Data {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent(cacheName)
        let fd = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw URLError(.resourceUnavailable) }
        Self.pruneOldFiles(in: directory, keeping: file)

        if try handle.seekToEnd() > UInt64(size) { try handle.truncate(atOffset: 0) }
        var retries = 0, restarted = false
        while try handle.seekToEnd() < UInt64(size) {
            let offset = try handle.seekToEnd()
            let writer = ArchiveWriter(file: handle, offset: Int(offset), total: size)
            do {
                try await transport.transfer(to: writer)
            } catch UpdateAccessError.github(416) where offset > 0 && !restarted {
                // A server can stop honoring a previously supported range. Restart once from zero.
                try handle.truncate(atOffset: 0)
                restarted = true
            } catch {
                guard retries < 2, Self.isTemporary(error) else { throw error }
                retries += 1
                try await Task.sleep(for: .seconds(retries))
            }
        }
        try handle.synchronize()
        guard try handle.seekToEnd() == size else { throw UpdateAccessError.invalidRelease }
        let bytes = try Data(contentsOf: file, options: .alwaysMapped)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        guard key.isValidSignature(signature, for: bytes) else {
            try handle.truncate(atOffset: 0)
            throw UpdateAccessError.invalidRelease
        }
        return bytes
    }

    private static func isTemporary(_ error: Error) -> Bool {
        if let network = error as? URLError {
            return [.networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost,
                    .dnsLookupFailed, .timedOut].contains(network.code)
        }
        if case UpdateAccessError.github(let status) = error { return (500...599).contains(status) }
        return false
    }

    private static func pruneOldFiles(in directory: URL, keeping current: URL) {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        for file in files where file.pathExtension == "partial" && file != current {
            guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date < cutoff else { continue }
            let fd = open(file.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { try? manager.removeItem(at: file) }
            close(fd)
        }
    }
}

/// Called serially by the URLSession delegate or by the CLI reader.
final class ArchiveWriter {
    let file: FileHandle
    let offset: Int
    let total: Int
    private var received = 0
    private var expected: Int?

    init(file: FileHandle, offset: Int, total: Int) {
        self.file = file
        self.offset = offset
        self.total = total
    }

    func begin(status: Int, headers: [String: String]) throws {
        switch status {
        case 200:
            // Range was ignored. Validate headers before replacing the old prefix.
            expected = total
        case 206:
            guard headers["content-range"] == "bytes \(offset)-\(total - 1)/\(total)" else {
                throw UpdateAccessError.invalidRelease
            }
            expected = total - offset
        default:
            throw UpdateAccessError.http(status, headers: headers)
        }
        if let encoding = headers["content-encoding"], encoding.lowercased() != "identity" { throw UpdateAccessError.invalidRelease }
        if let length = headers["content-length"], Int(length) != expected { throw UpdateAccessError.invalidRelease }
        if status == 200 { try file.truncate(atOffset: 0) }
        try file.seek(toOffset: status == 200 ? 0 : UInt64(offset))
    }

    func append(_ bytes: Data) throws {
        guard let expected, bytes.count <= expected - received else { throw UpdateAccessError.invalidRelease }
        try file.write(contentsOf: bytes)
        received += bytes.count
    }

    func finish() throws {
        guard let expected, received == expected else { throw URLError(.networkConnectionLost) }
    }
}

enum ArchiveTransport {
    case token(URLRequest)
    case cli(executable: String, endpoint: String)

    func transfer(to writer: ArchiveWriter) async throws {
        let range = writer.offset == 0 ? nil : "bytes=\(writer.offset)-"
        switch self {
        case .token(var request):
            request.setValue(range, forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let stream = TokenArchiveStream(writer: writer, continuation: continuation)
                let configuration = URLSessionConfiguration.ephemeral
                configuration.urlCache = nil
                configuration.httpShouldSetCookies = false
                configuration.timeoutIntervalForRequest = 35
                let session = URLSession(configuration: configuration, delegate: stream, delegateQueue: nil)
                session.dataTask(with: request).resume()
                session.finishTasksAndInvalidate()
            }
        case .cli(let executable, let endpoint):
            try await Task.detached(priority: .utility) {
                try Self.readCLI(executable, endpoint: endpoint, range: range, writer: writer)
            }.value
        }
        try writer.finish()
    }

    private static func readCLI(_ executable: String, endpoint: String, range: String?, writer: ArchiveWriter) throws {
        let process = Process(), output = Pipe()
        var arguments = ["api", "--include", "--hostname", "github.com", endpoint,
                         "-H", "Accept: application/octet-stream", "-H", "Accept-Encoding: identity"]
        if let range { arguments += ["-H", "Range: \(range)"] }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        // A file avoids a deadlock if CLI debugging is enabled while stdout is streaming.
        let errorsURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let errorsFD = open(errorsURL.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard errorsFD >= 0 else { throw URLError(.cannotCreateFile) }
        let errors = FileHandle(fileDescriptor: errorsFD, closeOnDealloc: true)
        unlink(errorsURL.path) // The open handle also works after an app exit without leaving a diagnostic file.
        defer { try? errors.close() }
        process.standardError = errors
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            try? output.fileHandleForReading.close()
            process.waitUntilExit()
        }

        var header = Data(), parsed = false
        let separator = Data("\r\n\r\n".utf8)
        while true {
            let block = output.fileHandleForReading.availableData
            if block.isEmpty { break }
            if parsed { try writer.append(block); continue }
            header.append(block)
            guard let end = header.range(of: separator) else {
                guard header.count <= 65536 else { throw UpdateAccessError.invalidRelease }
                continue
            }
            guard end.lowerBound <= 65536,
                  let text = String(data: header[..<end.lowerBound], encoding: .utf8) else { throw UpdateAccessError.invalidRelease }
            let lines = text.components(separatedBy: "\n")
            guard let statusLine = lines.first, statusLine.hasPrefix("HTTP/"),
                  let number = statusLine.split(separator: " ").dropFirst().first, let status = Int(number) else {
                throw UpdateAccessError.invalidRelease
            }
            var fields = [String: String]()
            for line in lines.dropFirst() {
                guard let split = line.firstIndex(of: ":") else { continue }
                fields[line[..<split].lowercased()] = line[line.index(after: split)...].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try writer.begin(status: status, headers: fields)
            parsed = true
            try writer.append(Data(header[end.upperBound...]))
            header.removeAll()
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try errors.seek(toOffset: 0)
            let message = String(decoding: try errors.read(upToCount: 65536) ?? Data(), as: UTF8.self)
            throw UpdateAccessError.cliFailure(message)
        }
        guard parsed else { throw UpdateAccessError.invalidRelease }
    }
}

private final class TokenArchiveStream: ReleaseRedirects, URLSessionDataDelegate, @unchecked Sendable {
    let writer: ArchiveWriter
    let continuation: CheckedContinuation<Void, Error>
    private var failure: Error?

    init(writer: ArchiveWriter, continuation: CheckedContinuation<Void, Error>) {
        self.writer = writer
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw UpdateAccessError.invalidRelease }
            var headers = [String: String]()
            for (key, value) in http.allHeaderFields { headers[String(describing: key).lowercased()] = String(describing: value) }
            try writer.begin(status: http.statusCode, headers: headers)
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do { try writer.append(data) }
        catch { failure = error; dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error { continuation.resume(throwing: error) }
        else { continuation.resume() }
    }
}
