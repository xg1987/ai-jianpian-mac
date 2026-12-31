import CryptoKit
import Foundation

@main
struct UpdateResumeTestDriver {
    static func main() async throws {
        let arguments = CommandLine.arguments
        let root = URL(fileURLWithPath: arguments[2])
        if arguments[1] == "prune" {
            ReleaseArchive.prune(in: root, budget: 120)
            return
        }
        if arguments[1] == "generate" {
            let data = Data((0..<(1024 * 1024 + 137)).map { UInt8(truncatingIfNeeded: ($0 * 79) ^ ($0 >> 8)) })
            let key = Curve25519.Signing.PrivateKey()
            try data.write(to: root.appending(path: "fixture.zip"))
            try key.publicKey.rawRepresentation.write(to: root.appending(path: "public"))
            try key.signature(for: data).write(to: root.appending(path: "signature"))
            return
        }
        let zip = try Data(contentsOf: root.appending(path: "fixture.zip"), options: .alwaysMapped)
        let key = try Data(contentsOf: root.appending(path: "public"))
        let signature = try Data(contentsOf: root.appending(path: "signature"))
        // Advertise an impossible size to exercise preflight without filling the disk.
        let size = arguments[1] == "oversize" ? 1 << 50 : zip.count
        let asset = ReleaseArchive(id: Int(arguments[6])!, size: size, signature: signature)
        let cache = root.appending(path: arguments[5])
        let transport: ArchiveTransport
        if arguments[3] == "gh" {
            transport = .cli(executable: arguments[7], endpoint: arguments[4])
        } else {
            var request = URLRequest(url: URL(string: arguments[4])!)
            request.setValue("Bearer local-test-only", forHTTPHeaderField: "Authorization")
            transport = .token(request)
        }
        do {
            let actual = try await asset.download(in: cache, publicKey: key, transport: transport)
            guard actual == zip else { fatalError("byte mismatch") }
            print("verified")
        } catch UpdateAccessError.authorization { print("authorization") }
        catch UpdateAccessError.insufficientSpace { print("low disk") }
        catch UpdateAccessError.invalidRelease { print("invalid") }
        catch UpdateAccessError.github(let status) { print("http", status) }
        catch let error as URLError { print("network", error.code.rawValue) }
    }
}
