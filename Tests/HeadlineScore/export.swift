import Foundation
import AppKit

@main enum HeadlineExportTest {
    @MainActor static func main() async throws {
        setbuf(stdout,nil)
        await BaseVideo.load()
        let input = URL(fileURLWithPath:CommandLine.arguments[1])
        let folder = URL(fileURLWithPath:CommandLine.arguments[2])
        let model = EditorModel(slot:"headline-test-" + UUID().uuidString,background:true)
        guard let asset = await model.media.importFile(input) else { throw MCPToolError("Missing test video") }
        var project = Project()
        project.classroomBackground = true
        project.width = 720
        project.height = 1280
        project.fps = 30
        project.assets = [asset]
        project.clips = [Clip(trackID:project.videoTracks[0].id,kind:.video,assetID:asset.id,start:0,duration:2)]
        let line = "为什么同样努力结果却不同？"
        project.captions = CaptionTrack(manual:[ManualCue(start:0,end:1.8,text:line)])

        let route = HeadlineRoute.command(HeadlineCommand(kind:.chatgpt,executable:URL(fileURLWithPath:"/usr/bin/false"),model:"test",effort:""))
        let request = "严格按选段剪成短片。只要原声，不要提示音。"
        let named = "严格按选段剪成短片，不要标题，背景音乐用《良宵引》，特效音用《按键轻响》。"
        let mixed = try await ClassroomCut.finish(project,base:project,request:named,model:model,headlineRoute:route) { _ in }.project
        let assets = mixed.clips.filter { $0.kind == .audio }.compactMap { mixed.asset($0.assetID)?.name }
        precondition(assets.contains(where:{ $0.contains("良宵引") }) && assets.contains("按键轻响"))
        let again = try await ClassroomCut.finish(mixed,base:mixed,request:named,model:model,headlineRoute:route) { _ in }
        precondition(again.project == mixed)
        let manual = try await ClassroomCut.finish(project,base:project,request:"剪成短片，不要标题，不要动配乐，不加特效音",model:model,headlineRoute:route) { _ in }
        precondition(manual.project.clips == project.clips)
        print("PASS applied music and cue, repeated cut and manual opt-out")
        let result = try await ClassroomCut.finish(project,base:project,request:request,model:model,headlineRoute:route) { print($0) }
        let draft = result.project
        print(result.summary)
        guard let cover = draft.firstFrameCover, cover.headlineReview != nil, cover.headlinePlan == nil,
              cover.classroomPlate != nil, cover.title.replacingOccurrences(of:"\n",with:"") == line,
              draft.clips == project.clips, draft.captions?.manual == project.captions?.manual else {
            throw MCPToolError("Fallback or timeline mismatch")
        }
        try cover.classroomPlate?.write(to:folder.appendingPathComponent("provisional.jpg"))
        if cover.usesLiveFirstFrame == true {
            let preview = CompositionBuilder.build(project:draft,media:model.media,renderSize:CGSize(width:720,height:1280),includeAudio:false)
            guard let preview, preview.scrubInstruction.classroomPlate != nil, preview.scrubInstruction.cover == nil else {
                throw MCPToolError("Live frame was hidden by a static image")
            }
        }
        let data = try JSONEncoder().encode(SavedDocument(project:draft))
        let reopened = try JSONDecoder().decode(SavedDocument.self,from:data).project
        precondition(reopened == draft)
        let title = "两个人同样努力\n结果为什么不同？"
        let corrected = try await ClassroomCut.setCoverTitle(title,in:reopened,model:model)
        precondition(corrected.firstFrameCover?.title == title && corrected.firstFrameCover?.headlineReview == nil)
        precondition(corrected.firstFrameCover?.classroomPlate != cover.classroomPlate && corrected.clips == project.clips)
        try corrected.firstFrameCover?.classroomPlate?.write(to:folder.appendingPathComponent("corrected.jpg"))
        let skipped = try await ClassroomCut.finish(project,base:project,request:request + "不要标题",model:model,headlineRoute:route) { _ in }
        precondition(skipped.project.firstFrameCover == nil)
        print("PASS saved and reopened live title, confirmed replacement and opt-out")
        if ProcessInfo.processInfo.environment["HEADLINE_PLATES_ONLY"] == "1" { return }
        for (name,p) in [("provisional",draft),("corrected",corrected)] {
            let exporter = Exporter()
            exporter.start(project:p,media:model.media,settings:ExportSettings(),url:folder.appendingPathComponent(name + ".mp4"))
            while exporter.state == .running { try await Task.sleep(for:.milliseconds(100)) }
            guard case .done = exporter.state else { throw MCPToolError("Export failure \(exporter.state)") }
        }
        print("PASS fallback, save, reopen, retitle, opt-out and both MP4 exports")
    }
}
