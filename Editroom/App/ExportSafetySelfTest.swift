import AppKit
import AVFoundation

/// A completed classroom short with a transcript, tested in a separate, disposable directory.
@MainActor
enum ExportSafetySelfTest {
    static func run(file:URL, folder:URL) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fm = FileManager.default
        let dir = folder.appendingPathComponent("export-safety-" + UUID().uuidString)
        try fm.createDirectory(at:dir, withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:dir) }
        func check(_ condition:Bool, _ message:String) throws {
            if !condition { throw ProjectFileIssue(message) }
        }
        let project = try PortableProject.read(file)
        guard let i = project.assets.firstIndex(where: { $0.kind == .video }) else {
            throw ProjectFileIssue("Need a classroom fixture with a video source")
        }
        let existing = dir.appendingPathComponent("previous.mp4")
        let original = Data("completed movie".utf8)
        try original.write(to:existing)
        let hardLink = dir.appendingPathComponent("source.mp4")
        try fm.linkItem(at:existing,to:hardLink)
        var alias = project
        alias.assets[i].path = hardLink.path
        try check(ExportSafety.destinationIssue(existing, project:alias) != nil, "Source alias was accepted")
        let missingPath = dir.appendingPathComponent("lost.mov")
        var missing = project
        missing.assets[i].path = missingPath.path
        missing.assets[i].relativePath = nil
        missing.assets[i].bookmark = nil
        missing.assets[i].playablePath = nil
        let model = EditorModel(slot:"offline-"+UUID().uuidString,background:true)
        await BaseVideo.load()
        _ = await model.media.restore(missing.assets)
        model.mutate { $0 = missing }
        model.cutReview.start(model)
        for _ in 0..<100 where !model.cutReview.ready { try await Task.sleep(for:.milliseconds(100)) }
        try check(model.cutReview.ready && model.cutReview.notes.contains { $0.role == .qa && $0.message.contains("重新关联") }, "Review missed offline video")
        let exporter = Exporter()
        exporter.start(project:missing,media:model.media,settings:ExportSettings(),url:existing)
        guard case .failed(let message) = exporter.state, message.contains("重新关联") else {
            throw ProjectFileIssue("Offline video didn't stop export")
        }
        try check(try Data(contentsOf:existing) == original, "Preflight replaced destination")
        print("Missing original stopped review and export. Existing output preserved.")
        var manual = project
        var pass = CaptionTrack()
        pass.manual = [ManualCue(start:2,end:3,text:"outside"),ManualCue(start:9,end:11,text:"head"),
                       ManualCue(start:12,end:13,text:"middle"),ManualCue(start:19,end:25,text:"tail")]
        manual.captions = pass
        manual.savedCaptionTracks = [SavedCaptionTrack(track:pass)]
        let slice = manual.cropped(to:(10,20))
        let cues = slice.captions?.manual ?? []
        try check(cues.map(\.start) == [0,2,9] && cues.map(\.end) == [1,3,10] &&
                  slice.savedCaptionTracks?.first?.track.manual == cues, "Range export displaced captions")
        let media = MediaStore()
        _ = await media.restore(project.assets)
        if let issue = ExportSafety.mediaIssue(project,media:media,settings:ExportSettings()) { throw ProjectFileIssue(issue.detail) }
        var xml = ExportSettings()
        xml.format = .fcpxml
        try check(ExportSafety.mediaIssue(missing,media:model.media,settings:xml) == nil, "Offline XML blocked")
        var retained = project
        retained.retainCaptionPass()
        try check(ExportSafety.mediaIssue(retained,media:media,settings:ExportSettings()) == nil, "Retained recognition not found")
        retained.savedCaptionTracks?[0].track.recognition = nil
        retained.savedCaptionTracks?[0].track.manual = [ManualCue(start:0,end:1,text:"manual")]
        if media.transcript(project.assets[i].id) == nil {
            try check(ExportSafety.mediaIssue(retained,media:media,settings:ExportSettings())?.detail.contains("字幕") == true,
                      "Retained automatic captions were hidden by a manual cue")
        }
        var short = project
        if let j = short.clips.firstIndex(where: { $0.kind == .video }) {
            short.clips[j].sourceStart = short.assets[i].duration - 0.01
            try check(ExportSafety.mediaIssue(short,media:media,settings:ExportSettings())?.detail.contains("范围") == true, "Truncated footage accepted")
            var edge = project
            edge.clips = [edge.clips[j]]
            edge.clips[0].start = 1 - 0.1/max(project.fps,1)
            edge.clips[0].duration = 2 + 0.2/max(project.fps,1)
            let segment = edge.cropped(to:(1,3))
            try check(segment.clips.first?.start == 0 && abs(segment.duration-2) < 0.00001, "Subframe clip edges not trimmed")
        }
        print("Retained caption mapping, offline XML, source length and subframe crop passed.")
        var noVoice = project
        for j in noVoice.audioTracks.indices { noVoice.audioTracks[j].muted = true }
        let review = CutReview()
        review.inspect(noVoice, [])
        try check(review.notes.contains { $0.role == .sound }, "Review missed muted voice")
        try check(noVoice.courseSelection?.containsSpeech(in:noVoice) == false, "Mute accepted as speech")
        let queue = ExportQueue()
        queue.add(project:project,media:media,settings:ExportSettings(),url:existing)
        try check(ExportQueue.reserved(existing), "Queued file not reserved")
        queue.add(project:project,media:media,settings:ExportSettings(),url:existing)
        guard case .failed = queue.items.last?.status else { throw ProjectFileIssue("Duplicate destination accepted") }
        try await Task.sleep(for:.milliseconds(100))
        queue.cancel(queue.items[0].id)
        for _ in 0..<300 where queue.isBusy { try await Task.sleep(for:.milliseconds(100)) }
        try check(queue.items.first?.status == .cancelled && !ExportQueue.reserved(existing), "Cancellation unsuccessful")
        try check(try Data(contentsOf:existing) == original,"Cancellation lost existing file")
        let target = ExportTarget(existing)
        let staged = target.stagingURL
        try Data("new".utf8).write(to:staged)
        let concurrent = Data("other export".utf8)
        try concurrent.write(to:existing,options:.atomic)
        do { try target.publish(staged); throw ProjectFileIssue("Race replaced another export") }
        catch { try check(try Data(contentsOf:existing) == concurrent, "Target change lost") }
        let updated = ExportTarget(existing)
        try updated.publish(staged)
        try check(try Data(contentsOf:existing) == Data("new".utf8), "Safe replacement failed")
        print("Source alias, range captions, muted voice, queue conflict, cancellation and safe replacement passed.")
    }
}
