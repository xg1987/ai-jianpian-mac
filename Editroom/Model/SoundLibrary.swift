import AppKit
import Foundation

@MainActor
final class SoundLibrary: ObservableObject {
    static let shared = SoundLibrary()
    static let autoMusic = "sound.generate.beds", autoEffects = "sound.generate.effects"
    static let enabled = "sound.connected"
    static let preferences = "sound.styleVotes"
    static let cache = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("AIJianpianMac/CloudAudio")
    @Published private(set) var items = [CloudTrack]()
    @Published private(set) var account = ""
    @Published private(set) var busy = false
    @Published private(set) var failure = ""
    @Published private(set) var retryIDs = Set<String>()
    @Published private(set) var pending = [URL]()
    private var waiters = [CheckedContinuation<Void,Never>]()
    private var deletionStyles = [String:String]()
    private var deletionFile: URL { queue.appendingPathComponent("deletions.state") }
    private var service:SoundService?
    private let readCredential: @MainActor () async throws -> SoundCredential.Entry
    // Keep a user-authorized client in memory across a failed first refresh.
    // No background caller can use it until the server confirms the saved account.
    private var pendingConnection: (client:SoundService, account:String)?
    private var usage = Set<String>()
    private var scope = ""
    private var lastSync = Date.distantPast
    var configured:Bool { service != nil || UserDefaults.standard.bool(forKey:Self.enabled) }
    var connected:Bool { service != nil }
    var canRetryConnection:Bool { pendingConnection != nil }
    init(readCredential: @escaping @MainActor () async throws -> SoundCredential.Entry = {
        try await Task.detached(priority:.userInitiated) { try SoundCredential.readForUserRequest() }.value
    }) {
        self.readCredential = readCredential
    }
    var directory:URL { Self.cache.appendingPathComponent(scope) }
    private var queue:URL { PersonalLibrary.folder.appendingPathComponent("待上传").appendingPathComponent(scope) }
    var recent:[CloudTrack] { items.filter { $0.used > 0 }.sorted { $0.used > $1.used } }
    var scores:[String:Int] {
        guard UserDefaults.standard.bool(forKey:ClassroomDefaults.enabledKey) else { return [:] }
        let all = UserDefaults.standard.dictionary(forKey:Self.preferences) as? [String:[String:Int]]
        return all?[scope] ?? [:]
    }
    private func vote(_ style:String, _ change:Int) {
        guard UserDefaults.standard.bool(forKey:ClassroomDefaults.enabledKey) else { return }
        var counts = scores
        counts[style] = min(6,max(-6,counts[style,default:0] + change))
        var all = UserDefaults.standard.dictionary(forKey:Self.preferences) as? [String:[String:Int]] ?? [:]
        all[scope] = counts
        UserDefaults.standard.set(all,forKey:Self.preferences)
    }
    private func perform(_ job:() async throws -> Void) async {
        let expected = scope
        if busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            if waiters.isEmpty {
                busy = false
                if !usage.isEmpty { flushUsage() }
            } else { waiters.removeFirst().resume() }
        }
        guard !Task.isCancelled else { return }
        guard expected == scope else { failure = "声音库已切换，请重新操作"; return }
        failure = ""
        do { try await job() }
        catch { failure = error.localizedDescription }
    }
    private func saveDeletions(_ values:[String:String]) throws {
        try FileManager.default.createDirectory(at:queue,withIntermediateDirectories:true)
        try JSONEncoder().encode(values).write(to:deletionFile,options:.atomic)
        deletionStyles = values
        retryIDs = Set(values.keys)
    }
    private func refresh(_ client:SoundService) async throws {
        let operations = pending.map { $0.deletingPathExtension().lastPathComponent }.filter { UUID(uuidString:$0) != nil }
        if operations.isEmpty { try install(await client.manifest()); return }
        for start in stride(from:0,to:operations.count,by:64) {
            let group = Array(operations.dropFirst(start).prefix(64))
            try install(await client.manifest(pending:group))
        }
    }
    private func install(_ list:SoundManifest) throws {
        guard list.account == account else { throw SoundFailure("账号发生变化，请重新连接") }
        let remaining = Set(list.items.map(\.id))
        for row in items where !remaining.contains(row.id) {
            if PersonalLibrary.shared.playing == row.key { PersonalLibrary.shared.stop() }
            try? FileManager.default.removeItem(at:cached(row))
        }
        items = list.items
        lastSync = Date()
        let done = retryIDs.subtracting(remaining)
        if !done.isEmpty {
            let styles = done.compactMap { deletionStyles[$0] }
            try saveDeletions(deletionStyles.filter { remaining.contains($0.key) })
            for style in styles { vote(style,-2) }
        }
        for url in pending {
            let operation = url.deletingPathExtension().lastPathComponent
            guard let id = list.receipts[operation] else { continue }
            if id.isEmpty { failure = "该次上传的声音已从云端删除，已取消重试" }
            if id.isEmpty || remaining.contains(id) { discard(url) }
        }
        trimCache()
    }
    private func open(_ client:SoundService, _ list:SoundManifest) throws {
        let next = CloudTrack.hash(Data((client.base.absoluteString+"|"+list.account).utf8))
        let state = PersonalLibrary.folder.appendingPathComponent("待上传").appendingPathComponent(next)
            .appendingPathComponent("deletions.state")
        let stored = FileManager.default.fileExists(atPath:state.path)
            ? try JSONDecoder().decode([String:String].self,from:Data(contentsOf:state)) : [:]
        PersonalLibrary.shared.stop()
        items = []
        retryIDs = []
        usage = []
        account = list.account
        scope = next
        deletionStyles = stored
        retryIDs = Set(stored.keys)
        pending = []
        service = client
        try install(list)
        readQueue()
    }
    func connect(address:String, token:String, persist:Bool = true) async {
        await perform {
            pendingConnection = nil
            let client = try SoundService(address:address,token:token)
            let list = try await client.manifest()
            if persist {
                try SoundCredential.save(.init(address:address,token:token,account:list.account))
                UserDefaults.standard.set(true,forKey:Self.enabled)
            }
            try open(client,list)
            if !pending.isEmpty { try await refresh(client) }
        }
    }
    func disconnect() async {
        await perform {
            pendingConnection = nil
            try SoundCredential.save(nil)
            UserDefaults.standard.removeObject(forKey:Self.enabled)
            PersonalLibrary.shared.stop()
            UserDefaults.standard.removeObject(forKey:Self.autoMusic)
            UserDefaults.standard.removeObject(forKey:Self.autoEffects)
            service = nil
            scope = ""
            account = ""
            usage = []
            retryIDs = []
            items = []
            pending = []
        }
    }
    // Called only by the explicit restore button. Do not queue duplicate password
    // requests, particularly if the user cancels the first one.
    func restoreSavedConnection() async {
        guard configured, !connected, !busy else { return }
        await perform {
            if pendingConnection == nil {
                let saved = try await readCredential()
                try Task.checkCancellation()
                pendingConnection = (try SoundService(address:saved.address,token:saved.token), saved.account)
            }
            guard let candidate = pendingConnection else { return }
            let list = try await candidate.client.manifest()
            try Task.checkCancellation()
            guard list.account == candidate.account else {
                pendingConnection = nil
                throw SoundFailure("声音库账号已改变，请重新连接")
            }
            try open(candidate.client,list)
            pendingConnection = nil
            if !pending.isEmpty { try await refresh(candidate.client) }
        }
    }
    // 'force' only bypasses the refresh interval. Never open the keychain here.
    func sync(force:Bool = false) async {
        guard connected, force || Date().timeIntervalSince(lastSync) > 45 else { return }
        await perform {
            guard let service else { return }
            try await refresh(service)
        }
    }
    func remove(_ ids:Set<String>) async {
        guard let service, !ids.isEmpty else { return }
        await perform {
            var requested = deletionStyles
            for row in items where ids.contains(row.id) { requested[row.id] = row.style }
            try saveDeletions(requested)
            let targets = ids.intersection(retryIDs)
            guard !targets.isEmpty else { return }
            let list = try await service.manifest("DELETE",fields:["ids":Array(targets)])
            try install(list)
            guard targets.isDisjoint(with:retryIDs) else { throw SoundFailure("删除未确认，请重试") }
        }
    }
    func edit(_ item:CloudTrack, fields:[String:Any]) async {
        guard let service, items.contains(where:{ $0.id == item.id }) else { return }
        await perform {
            try install(await service.manifest("PATCH",id:item.id,fields:fields))
            if let flag = fields["favorite"] as? Bool { vote(item.style,flag ? 2 : -1) }
        }
    }
    func used(_ ids:Set<String>) {
        usage.formUnion(items.filter { ids.contains($0.key) }.map(\.id))
        flushUsage()
    }
    private func flushUsage() {
        guard !busy, let id = usage.first else { return }
        usage.remove(id)
        if let item = items.first(where:{ $0.id == id }) {
            Task { await edit(item,fields:["used":true]) }
        }
    }
    func pendingName(_ meta:URL) -> String {
        guard pending.contains(meta), let data = try? Data(contentsOf:meta),
              let row = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let name = row["name"] as? String else { return "声音" }
        return name
    }
    private func readQueue() {
        pending = ((try? FileManager.default.contentsOfDirectory(at:queue,includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.pathExtension == "json" }
    }
    func upload(_ url:URL, name:String, music:Bool, style:String, original:Bool = false) async {
        await perform { try await stage(url,name:name,music:music,style:style,original:original) }
    }
    private func stage(_ url:URL, name:String, music:Bool, style:String, original:Bool) async throws {
        let ext = url.pathExtension.lowercased()
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        let info = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard service != nil, !title.isEmpty, title.count <= 64, CloudTrack.formats.contains(ext),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= SoundService.maxBytes else {
            throw SoundFailure("请连接声音库并选择不超过 64 MB 的普通音频文件，名称最多 64 字")
        }
        let (seconds,signature) = try await Task.detached { try CloudTrack.analyze(url) }.value
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        let digest = CloudTrack.hash(data)
        guard data.count <= SoundService.maxBytes else { throw SoundFailure("音频超过 64 MB") }
        let operation = UUID().uuidString.lowercased()
        let fields:[String:Any] = ["operation":operation,"name":title,"kind":music ? "music":"effect","ext":ext,"style":style,
                                   "original":original,"seconds":seconds,"signature":signature,"digest":digest]
        try FileManager.default.createDirectory(at:queue,withIntermediateDirectories:true)
        let meta = queue.appendingPathComponent(operation+".json")
        let bytes = meta.deletingPathExtension().appendingPathExtension("audio")
        try data.write(to:bytes,options:.atomic)
        do { try JSONSerialization.data(withJSONObject:fields).write(to:meta,options:.atomic) }
        catch { try? FileManager.default.removeItem(at:bytes); throw error }
        readQueue()
        // FileManager can return /private/var for a /var user folder. Match the operation ID inside this account only.
        guard let stored = pending.first(where:{ $0.lastPathComponent == meta.lastPathComponent }) else { throw SoundFailure("待上传文件未找到") }
        try await send(stored)
    }
    private func send(_ meta:URL) async throws {
        guard let service, pending.contains(meta),
              let fields = try JSONSerialization.jsonObject(with:Data(contentsOf:meta)) as? [String:Any] else {
            throw SoundFailure("待上传文件不可用")
        }
        let bytes = meta.deletingPathExtension().appendingPathExtension("audio")
        let data = try Data(contentsOf:bytes,options:.mappedIfSafe)
        let digest = CloudTrack.hash(data)
        guard let operation = fields["operation"] as? String, UUID(uuidString:operation) != nil,
              operation == meta.deletingPathExtension().lastPathComponent else {
            throw SoundFailure("旧版任务无法确认是否已删除，请核对云端后手动重新上传")
        }
        let list:SoundManifest
        do { list = try await service.manifest("POST",fields:fields,file:data) }
        catch let error as SoundFailure where error.terminal { discard(meta); throw error }
        guard let item = list.items.first(where:{ $0.digest == digest }) else { throw SoundFailure("上传未确认") }
        try install(list)
        try? cacheData(data,row:item)
        discard(meta)
    }
    func discard(_ meta:URL) {
        guard pending.contains(meta) else { return }
        try? FileManager.default.removeItem(at:meta.deletingPathExtension().appendingPathExtension("audio"))
        try? FileManager.default.removeItem(at:meta)
        readQueue()
    }
    func retry(_ meta:URL) async { await perform { try await send(meta) } }
    func generate(music:Bool,style:String,seconds:Double) async {
        guard connected else { return }
        await perform {
            let folder = try MediaAssistant.workspace()
            defer { try? FileManager.default.removeItem(at:folder) }
            let url = try await MediaAssistant.sound(in:folder,music:music,style:style,seconds:seconds)
            try await stage(url,name:style + (music ? "配乐":"音效") + " " + String(UUID().uuidString.prefix(6)),
                            music:music,style:style,original:true)
        }
    }
    private func cached(_ row:CloudTrack) -> URL { directory.appendingPathComponent(row.key+"."+row.ext) }
    private func cacheData(_ data:Data,row:CloudTrack) throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try data.write(to:cached(row),options:.atomic)
        trimCache(keeping:cached(row))
    }
    private func trimCache(keeping:URL? = nil) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.fileSizeKey,.contentModificationDateKey])) ?? []
        let valid = Set(items.map { cached($0).lastPathComponent })
        var total = 0
        let entries = files.map { ($0,try? $0.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey])) }
        let sorted = entries.sorted { ($0.1?.contentModificationDate ?? .distantPast) > ($1.1?.contentModificationDate ?? .distantPast) }
        for (url,info) in sorted {
            let size = info?.fileSize ?? 0
            if url.lastPathComponent != keeping?.lastPathComponent &&
                (!valid.contains(url.lastPathComponent) || total + size > 256*1024*1024) {
                try? fm.removeItem(at:url)
            } else { total += size }
        }
    }
    func recording(_ row:CloudTrack) async throws -> PersonalLibrary.Recording {
        guard let service, items.contains(where:{ $0.id == row.id }), !retryIDs.contains(row.id) else {
            throw SoundFailure("云端素材已移除或正在删除")
        }
        let current = scope
        let expected = row
        await sync(force:true)
        guard current == scope, failure.isEmpty, !retryIDs.contains(expected.id),
              let row = items.first(where:{ $0.id == expected.id && $0.digest == expected.digest }) else {
            throw SoundFailure(failure.isEmpty ? "云端素材已移除或正在删除" : failure)
        }
        try Task.checkCancellation()
        let url = cached(row)
        if let data = try? Data(contentsOf:url,options:.mappedIfSafe), CloudTrack.hash(data) == row.digest {
            try? FileManager.default.setAttributes([.modificationDate:Date()],ofItemAtPath:url.path)
        } else {
            let data = try await service.download(row)
            guard url == cached(row), items.contains(where:{ $0.id == row.id }), !retryIDs.contains(row.id) else {
                throw SoundFailure("声音库已变化，请重新选择")
            }
            try cacheData(data,row:row)
        }
        return .init(id:row.key,name:row.key,group:row.music ? "音乐":"特效音",seconds:row.seconds,
                     theme:row.music ? "口播配乐":row.style,localURL:url,cloudTitle:row.name)
    }
}

extension SoundLibrary {
    func cooldown(for key:String,style:String) -> Int {
        let opinion = scores[style,default:0]
        let favorite = items.contains { $0.key == key && $0.favorite == 1 }
        return favorite ? 5 : max(5,5 - opinion)
    }
    func recentlyUsed(_ key:String,in recent:[String],window:Int) -> Bool {
        let keys = Set(recent.suffix(window))
        guard let row = items.first(where:{ $0.key == key }) else { return false }
        return items.contains { keys.contains($0.key) && row.resembles($0) }
    }

    func ranked(music:Bool, style:String, recentKeys:[String], request:String) -> [CloudTrack] {
        let intent = ClassroomSound.Intent(request)
        guard intent.allows(music) else { return [] }
        let choices = items.filter { $0.music == music && !retryIDs.contains($0.id) && !intent.excludes($0.name) }
        let named = choices.filter { intent.names($0.name) && $0.name.count >= 2 }
        if let explicit = named.max(by:{ $0.name.count < $1.name.count }) { return [explicit] }
        let recentIDs = Set(recentKeys.suffix(30))
        let history = recentKeys.suffix(30).reversed().map { id in choices.first { $0.key == id } }
        let votes = scores[style,default:0]
        let pool = choices.filter { $0.style == style && (music ? $0.seconds >= 8 : $0.seconds <= 4) }
        func cost(_ row:CloudTrack) -> Int {
            let similar = history.firstIndex(where:{ $0.map { row.resembles($0) } ?? false })
            let penalty = similar.map { (30-$0)*10 } ?? 0
            return penalty + (recentIDs.contains(row.key) ? 100 : 0) - row.favorite*max(2,8-votes)
        }
        return pool.map { ($0,cost($0)) }.sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    func choose(music:Bool, style:String, duration:Double, recentKeys:[String], request:String,
                allowGeneration:Bool) async -> PersonalLibrary.Recording? {
        let intent = ClassroomSound.Intent(request)
        guard connected, !Task.isCancelled, intent.allows(music) else { return nil }
        await sync(force:true)
        guard failure.isEmpty, !Task.isCancelled else { return nil }
        var options = ranked(music:music,style:style,recentKeys:recentKeys,request:request)
        let enabled = UserDefaults.standard.bool(forKey:music ? Self.autoMusic:Self.autoEffects)
        let excluded = items.contains { $0.music == music && (intent.excludes($0.name) || retryIDs.contains($0.id)) }
        if options.isEmpty, !excluded, allowGeneration, intent.canGenerate(music), enabled, failure.isEmpty, pending.isEmpty,
           !busy {
            await generate(music:music,style:style,seconds:music ? duration:1)
            options = ranked(music:music,style:style,recentKeys:recentKeys,request:request)
        }
        for item in options.prefix(2) {
            guard !Task.isCancelled else { break }
            if let result = try? await recording(item) { return result }
        }
        return nil
    }
}
