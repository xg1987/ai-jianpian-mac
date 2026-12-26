import Foundation
import AVFoundation
import SwiftUI

extension DirectorTests {
    private static func renderLibrary(_ target:String) async throws {
        _ = NSApplication.shared
        let model = EditorModel(background:true)
        let panel = EditingLibrary(model:model,section:.audio,directoryWidth:96,resizeDirectory:{ _ in }).frame(width:390,height:550)
            .background(Theme.panel).environment(\.colorScheme,.dark).font(EditingLibrary.directoryFont).buttonStyle(LibraryActionButtonStyle())
        let host = NSHostingView(rootView:panel)
        let window = NSWindow(contentRect:NSRect(x:-12000,y:-12000,width:390,height:550),
                              styleMask:[.borderless],backing:.buffered,defer:false)
        window.contentView = host
        window.orderFront(nil)
        try await Task.sleep(for:.milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
        host.cacheDisplay(in:host.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:target))
        window.orderOut(nil)
    }

    private static func savedSounds(address:String, token:String, wrongAccountToken:String) async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey:SoundLibrary.enabled)
        defaults.set(true,forKey:SoundLibrary.enabled)
        defer { defaults.set(previous,forKey:SoundLibrary.enabled) }

        if let target = ProcessInfo.processInfo.environment["QA_RENDER"] {
            try await renderLibrary(target + ".saved.png")
            try require(!SoundLibrary.shared.connected && SoundLibrary.shared.failure.isEmpty,
                        "panel opened a saved connection automatically")
        }
        // Repeated panel refreshes and automatic edits must not trigger an unlock,
        // even after denial or while a manually approved connection awaits retry.
        func passive(_ library:SoundLibrary) async throws {
            try require(library.configured && !library.connected,"saved library fixture is not locked")
            for _ in 0..<3 {
                await library.sync()
                await library.sync(force:true)
                for music in [true,false] {
                    let choice = await library.choose(music:music,style:music ? "沉静":"提问",
                        duration:music ? 20:1,recentKeys:[],request:"",allowGeneration:false)
                    try require(choice == nil,"locked library supplied audio")
                }
            }
            try require(!library.connected && library.account.isEmpty && library.items.isEmpty,
                        "background refresh activated a saved library")
        }

        var denials = 0
        let denied = SoundLibrary {
            denials += 1
            throw SoundFailure("QA denied")
        }
        try await passive(denied)
        try require(denials == 0,"automatic credential read")
        await denied.restoreSavedConnection()
        try await passive(denied)
        try require(denials == 1 && denied.failure == "QA denied" && !denied.canRetryConnection,
                    "denied credential read was repeated or silently cleared")

        var reads = 0
        let prompt = AsyncStream<CheckedContinuation<Void,Never>>.makeStream()
        let saved = SoundLibrary {
            reads += 1
            if reads == 1 {
                await withCheckedContinuation { (gate: CheckedContinuation<Void,Never>) in
                    _ = prompt.continuation.yield(gate)
                }
            }
            return .init(address:address,token:token,account:"2")
        }
        // Hold the first fake prompt open until the second click reaches the
        // main actor. Resume on the next turn, without timing-based sleeps.
        let first = Task { @MainActor in
            await saved.restoreSavedConnection()
            prompt.continuation.finish()
        }
        var events = prompt.stream.makeAsyncIterator()
        guard let resume = await events.next() else { throw MCPToolError("no explicit credential read") }
        Task { @MainActor in resume.resume() }
        await saved.restoreSavedConnection()
        await first.value
        try require(reads == 1 && !saved.busy && !saved.connected && saved.canRetryConnection &&
                    !saved.failure.isEmpty,"double click repeated the prompt or retried the first 503")
        try await passive(saved)
        try require(reads == 1 && saved.canRetryConnection,"pending connection was retried in background")
        await saved.restoreSavedConnection()
        try require(saved.connected && saved.account == "2" && !saved.canRetryConnection && saved.failure.isEmpty,
                    "manual retry did not activate the verified account")
        for _ in 0..<3 {
            await saved.sync()
            await saved.sync(force:true)
            try require(saved.connected && saved.failure.isEmpty && reads == 1,"sync reread credentials or failed")
        }

        var mismatches = 0
        let mismatch = SoundLibrary {
            mismatches += 1
            return .init(address:address,token:wrongAccountToken,account:"2")
        }
        await mismatch.restoreSavedConnection()
        try await passive(mismatch)
        try require(mismatches == 1 && !mismatch.canRetryConnection && mismatch.failure.contains("账号"),
                    "account mismatch activated or retained the unverified credentials")
        print("PASS explicit unlock only, denial, double click, manual retry after 503, active sync and account mismatch")
    }

    static func sounds() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["QA_SOUND_URL"], let a = env["QA_SOUND_A"], let b = env["QA_SOUND_B"],
              let saved = env["QA_SOUND_SAVED"], let wrong = env["QA_SOUND_WRONG"],
              address.hasPrefix("http://127.0.0.1:"), let home = env["CFFIXED_USER_HOME"],
              URL(string:address)?.host == "127.0.0.1", env["HOME"] == home,
              PersonalLibrary.folder.path.hasPrefix(home) else { throw MCPToolError("requires isolated test environment") }
        try await savedSounds(address:address,token:saved,wrongAccountToken:wrong)
        let one = SoundLibrary.shared, two = SoundLibrary(), other = SoundLibrary()
        for client in [one,two,other] {
            await client.connect(address:address,token:client === other ? b:a,persist:false)
            try require(client.connected && client.items.isEmpty,"connect " + client.failure)
        }
        let folder = Bundle.main.resourceURL!.appendingPathComponent("AudioLibrary")
        let bell = folder.appendingPathComponent("bell.mp3")
        await one.upload(bell,name:"测试声音",music:false,style:"提问")
        try require(!one.failure.isEmpty && one.pending.count == 1,"failed upload lost")
        await one.retry(one.pending[0])
        try require(one.pending.isEmpty && one.items.count == 1,"upload " + one.failure)
        await one.upload(bell,name:"另一个名称",music:false,style:"反转")
        try require(one.items.count == 1,"duplicate stored")
        let row = one.items[0]
        try require(one.recentlyUsed(row.key,in:[row.key],window:5) &&
                    !one.recentlyUsed(row.key,in:[row.key] + Array(repeating:"本地曲",count:30),window:5),
                    "cloud rotation did not expire after local works")
        await one.edit(row,fields:["name":"修改名称"])
        await one.edit(row,fields:["favorite":true])
        await one.edit(row,fields:["used":true])
        await two.sync(force:true)
        try require(two.items.first?.favorite == 1 && two.items.first?.name == "修改名称" && two.recent.count == 1,"same-account metadata")
        await other.sync(force:true)
        try require(other.items.isEmpty,"account list leaked")
        let foreign = try SoundService(address:address,token:b)
        _ = try await foreign.manifest("DELETE",fields:["ids":[row.id]])
        do { _ = try await foreign.download(row); throw MCPToolError("foreign download") } catch is SoundFailure {}
        try FileManager.default.removeItem(at:one.directory)
        guard let chosen = await two.choose(music:false,style:"提问",duration:1,recentKeys:[],request:"",allowGeneration:false)
        else { throw MCPToolError("could not match or fetch sound") }
        let copy = try PersonalLibrary.shared.timelineURL(for:chosen)
        try require(copy != chosen.localURL,"referenced cache")
        await two.upload(folder.appendingPathComponent("impact.mp3"),name:"修改名称",music:false,style:"反转")
        try require(two.items.count == 2,"duplicate display name collision")
        let ids = Set(two.items.map(\.id))
        await two.remove(ids)
        try require(two.retryIDs == ids && !two.failure.isEmpty && two.items.count == 2,"failed deletion hidden")
        let restarted = SoundLibrary()
        await restarted.connect(address:address,token:a,persist:false)
        try require(restarted.retryIDs == ids && restarted.ranked(music:false,style:"提问",recentKeys:[],request:"修改名称").isEmpty,
                    "restart forgot unconfirmed deletion")
        await restarted.remove(ids)
        do { _ = try await one.recording(row); throw MCPToolError("stale cache played after delete") } catch is SoundFailure {}
        await two.sync(force:true)
        await one.sync(force:true)
        try require(two.retryIDs.isEmpty && one.items.isEmpty && two.items.isEmpty,"delete propagation")
        try require(!FileManager.default.fileExists(atPath:chosen.localURL!.path),"cache survived")
        for scenario in ["lost-response","lost-sync"] {
            await one.upload(bell,name:scenario,music:false,style:"提问")
            try require(one.pending.count == 1 && !one.failure.isEmpty,"missing unconfirmed upload")
            await two.sync(force:true)
            try require(two.items.count == 1,"commit was not simulated")
            await two.remove(Set(two.items.map(\.id)))
            if scenario == "lost-response" { await one.retry(one.pending[0]) }
            else { await one.sync(force:true) }
            try require(one.pending.isEmpty && one.failure.contains("删除"),"old upload not retired")
            await two.sync(force:true)
            try require(two.items.isEmpty,"deleted sound was resurrected")
        }
        UserDefaults.standard.set(true,forKey:ClassroomDefaults.enabledKey)
        for _ in 0..<3 {
            await one.upload(bell,name:"同类声音",music:false,style:"提问")
            try require(one.items.count == 1,"new intentional upload rejected")
            await one.remove(Set(one.items.map(\.id)))
        }
        await one.upload(bell,name:"另一条声音",music:false,style:"提问")
        await one.upload(bell,name:"错误分类",music:true,style:"沉静")
        try require(one.failure.contains("分类") && one.pending.isEmpty && one.items.count == 1,"cross-kind duplicate")
        try require(one.scores["提问"] == -6 && !one.ranked(music:false,style:"提问",recentKeys:[],request:"").isEmpty,
                    "negative style disabled remaining items")
        try require(one.ranked(music:false,style:"提问",recentKeys:[],request:"不用《另一条声音》").isEmpty,"negated explicit sound")
        await one.remove(Set(one.items.map(\.id)))
        print("PASS lost acknowledgements, stale cache, restart, soft preferences, explicit re-upload and category conflict")
        if let target = env["QA_RENDER"] {
            await one.upload(bell,name:"云端试听测试",music:true,style:"沉静")
            try require(one.items.first?.music == true,"music fixture missing")
            try await renderLibrary(target)
            await one.remove(Set(one.items.map(\.id)))
        }
        let store = MediaStore()
        guard let fixture = await store.importFile(copy) else { throw MCPToolError("cloud copy import") }
        var mix = Project()
        mix.assets = [fixture]
        var clip = Clip(trackID:mix.audioTracks[0].id,kind:.audio,assetID:fixture.id,start:0,duration:fixture.duration)
        clip.fadeIn = 0.02
        clip.fadeOut = 0.02
        func measured(_ clip:Clip) -> Double? {
            mix.clips = [clip]
            guard let built = CompositionBuilder.build(project:mix,media:store,renderSize:CGSize(width:2,height:2),includeVideo:false)
                else { return nil }
            return LoudnessMeter.measure(built)?.lufs
        }
        let originalLevel = measured(clip)
        clip.bedLevels = [.init(time:0,db:-6),.init(time:fixture.duration,db:-6)]
        guard let originalLevel, let lower = measured(clip), abs(originalLevel-lower-6) < 0.2 else {
            throw MCPToolError("automatic gain did not reach the actual AVFoundation mix")
        }
        print("PASS rendered mix attenuation",originalLevel-lower)
        let expected = try Data(contentsOf:bell)
        let actual = try Data(contentsOf:copy)
        let player = try AVAudioPlayer(contentsOf:copy)
        try require(expected == actual && player.duration > 0.5,"project media broken")
        print("PASS account isolation, upload retry, deduplication, rotation, cloud fetch, rename, favorite, history, batch delete retry, cache eviction and decodable project copy")
    }
}
