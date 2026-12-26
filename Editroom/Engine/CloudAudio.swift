import Foundation
import AVFoundation
import CryptoKit
import Security

struct SoundFailure: LocalizedError {
    let errorDescription: String?
    let terminal: Bool
    init(_ text: String, terminal:Bool = false) { errorDescription = text; self.terminal = terminal }
}

struct CloudTrack: Codable, Identifiable, Equatable {
    let id, name, kind, style, ext, digest, signature: String
    let seconds: Double
    let original, favorite, used: Int
    var key: String { "cloud-" + id }
    var music: Bool { kind == "music" }
    static let styles = ["沉静","温暖","坚定","紧张","开阔"]
    static let cues = ["提问","反转","方法","金句"]
    static let formats = ["wav","mp3","m4a","aiff","aif","caf"]
    var valid: Bool {
        UUID(uuidString:id)?.uuidString.lowercased() == id && Self.formats.contains(ext)
        && (music || kind == "effect") && seconds > 0 && seconds <= 600
        && digest.count == 64 && digest.allSatisfy(\.isHexDigit)
        && signature.count == 32 && signature.allSatisfy(\.isHexDigit)
        && !name.isEmpty && name.count <= 64 && !style.isEmpty && style.count <= 64
    }
    static func hash(_ data: Data) -> String {
        SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }
    // Coarse gain-independent energy contour. Only used to lower rank, never to delete files.
    static func analyze(_ url: URL) throws -> (Double,String) {
        let file = try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        let rate = file.processingFormat.sampleRate
        let duration = Double(file.length)/rate
        guard rate > 0, duration.isFinite, duration > 0, duration <= 600,
              let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:2048) else {
            throw SoundFailure("音频需要在 10 分钟以内")
        }
        var levels = Array(repeating:0.0,count:32)
        var counts = Array(repeating:0,count:32)
        let limit = min(file.length,Int64(rate*30))
        while file.framePosition < limit {
            try Task.checkCancellation()
            let start = file.framePosition
            try file.read(into:buffer,frameCount:AVAudioFrameCount(min(2048,limit-start)))
            guard let pcm = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            for i in stride(from:0,to:Int(buffer.frameLength),by:8) {
                let bin = Int((start + Int64(i))*32/limit)
                let v = Double(pcm[0][i])
                levels[bin] += v*v
                counts[bin] += 1
            }
        }
        let rms = levels.indices.map { sqrt(levels[$0]/Double(max(1,counts[$0]))) }
        guard let peak = rms.max(), peak.isFinite, peak > 0.00001, rms.allSatisfy(\.isFinite) else {
            throw SoundFailure("音频无有效声音，请重新选择")
        }
        return (duration,rms.map { String(Int(($0/peak*15).rounded()),radix:16) }.joined())
    }
    func resembles(_ other:Self) -> Bool {
        guard kind == other.kind, abs(seconds-other.seconds) < max(0.08,seconds*0.02) else { return false }
        let delta = zip(signature,other.signature).reduce(0) { $0 + abs(($1.0.hexDigitValue ?? 0)-($1.1.hexDigitValue ?? 0)) }
        return delta <= 24
    }
}

struct SoundManifest: Codable {
    let account: String
    let items: [CloudTrack]
    let receipts: [String:String]
}

final class NoSoundRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct SoundService {
    let base: URL
    private let token: String
    static let maxBytes = 64*1024*1024
    private static let session = URLSession(configuration:.ephemeral,delegate:NoSoundRedirect(),delegateQueue:nil)
    init(address:String, token:String) throws {
        guard let url = URL(string:address), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme == "https" || (url.scheme == "http" && host == "127.0.0.1"),
              token.utf8.count >= 32, token.utf8.allSatisfy({ $0 >= 33 && $0 < 127 }) else {
            throw SoundFailure("请输入 HTTPS 服务地址和有效的声音库访问令牌")
        }
        base = url.appendingPathComponent("v1/sounds")
        self.token = token
    }
    private func request(_ method:String, id:String? = nil, body:Data? = nil, meta:Data? = nil, pending:[String] = []) async throws -> Data {
        var r = URLRequest(url:id.map { base.appendingPathComponent($0) } ?? base)
        r.httpMethod = method
        r.timeoutInterval = method == "GET" && id == nil ? 8 : 60
        r.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        if let body {
            r.httpBody = body
            r.setValue(meta == nil ? "application/json" : "application/octet-stream",forHTTPHeaderField:"Content-Type")
        }
        if !pending.isEmpty { r.setValue(pending.prefix(64).joined(separator:","),forHTTPHeaderField:"X-Pending-Uploads") }
        if let meta { r.setValue(meta.base64EncodedString(),forHTTPHeaderField:"X-Audio-Meta") }
        let (data,response) = try await Self.session.data(for:r)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            switch (response as? HTTPURLResponse)?.statusCode {
            case 401,403: throw SoundFailure("声音库访问凭证无效，请重新连接")
            case 404: throw SoundFailure("云端素材不存在，请刷新声音库")
            case 409: throw SoundFailure("相同音频已在其他分类，未重复上传",terminal:true)
            case 410: throw SoundFailure("该次上传的声音已删除，已取消重试",terminal:true)
            case 507: throw SoundFailure("声音库空间不足，请清理后重试")
            default: throw SoundFailure("声音库请求未确认，请检查服务后重试")
            }
        }
        return data
    }
    func manifest(_ method:String = "GET",id:String? = nil,fields:[String:Any]? = nil,
                  file:Data? = nil,pending:[String] = []) async throws -> SoundManifest {
        let json = try fields.map { try JSONSerialization.data(withJSONObject:$0) }
        let data = try await request(method,id:id,body:file ?? json,meta:file == nil ? nil : json,pending:pending)
        let list = try JSONDecoder().decode(SoundManifest.self,from:data)
        guard !list.account.isEmpty, list.items.allSatisfy(\.valid), Set(list.items.map(\.id)).count == list.items.count else {
            throw SoundFailure("云端声音目录无效")
        }
        return list
    }
    func download(_ row:CloudTrack) async throws -> Data {
        let data = try await request("GET",id:row.id)
        guard data.count <= Self.maxBytes, CloudTrack.hash(data) == row.digest else { throw SoundFailure("声音文件校验失败") }
        return data
    }
}

// Save the URL and token as a single credential so changing an address can never redirect an old token.
enum SoundCredential {
    struct Entry: Codable { let address, token, account:String }
    private static var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"cn.yishangyuan.editroom.sounds",
         kSecAttrAccount as String:"active"]
    }
    // The login keychain may display a system dialog even for a nominally silent
    // lookup of a legacy item. Only an explicit action in the audio panel may read it.
    static func readForUserRequest() throws -> Entry {
        var search = query
        search[kSecReturnData as String] = true
        var value:CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary,&value)
        if status == errSecUserCanceled || status == errSecAuthFailed || status == errSecInteractionNotAllowed {
            throw SoundFailure("未获钥匙串授权，仍可使用本地声音。")
        }
        guard status == errSecSuccess, let data = value as? Data,
              let entry = try? JSONDecoder().decode(Entry.self,from:data) else {
            throw SoundFailure("无法读取已保存的连接，请在云端管理中重新连接。")
        }
        return entry
    }
    static func save(_ entry:Entry?) throws {
        var status:OSStatus
        if let entry {
            let changes:[String:Any] = [kSecValueData as String:try JSONEncoder().encode(entry)]
            status = SecItemUpdate(query as CFDictionary,changes as CFDictionary)
            if status == errSecItemNotFound {
                var add = query.merging(changes) { _,new in new }
                add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(add as CFDictionary,nil)
            }
        } else {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        }
        guard status == errSecSuccess else { throw SoundFailure("钥匙串操作失败，未切换账号") }
    }
}
