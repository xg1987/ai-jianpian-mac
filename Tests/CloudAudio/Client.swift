import Foundation
import AVFoundation
import SwiftUI

extension DirectorTests {
    static func sounds() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["QA_SOUND_URL"], let a = env["QA_SOUND_A"], let b = env["QA_SOUND_B"],
              address.hasPrefix("http://127.0.0.1:"), let home = env["CFFIXED_USER_HOME"],
              PersonalLibrary.folder.path.hasPrefix(home) else { throw MCPToolError("requires isolated test environment") }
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
