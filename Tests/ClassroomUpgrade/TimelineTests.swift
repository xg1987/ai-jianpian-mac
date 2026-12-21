import Foundation

// Run with bash Tests/HeadlineScore/export.sh --timeline-tests on the macOS build host.
@main @MainActor enum TimelineTests {
    typealias Args = [String: Any]

    static func call(_ name: String, _ args: Args, _ model: EditorModel, _ draft: MCPDraft? = nil) async throws -> [Args] {
        let content = try await MCPTools.call(name, args, model: model, client: nil, draft: draft)
        return try content.compactMap { item -> Args? in
            guard let text = item["text"] as? String else { return nil }
            return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Args
        }
    }

    static func rejected(_ name: String, _ args: Args, _ model: EditorModel, _ draft: MCPDraft? = nil) async throws {
        do { _ = try await call(name, args, model, draft) }
        catch is MCPToolError { return }
        throw MCPToolError("Unexpected success: \(name) \(args)")
    }

    static func main() async throws {
        setbuf(stdout, nil)
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let cache = ScrubCache.Store(data: Data(), ranges: [], times: [0, 0.033, 1.73, 1.77, 2.00])
        precondition(cache.index(at: 1.72) == 1 && cache.index(at: 1.73) == 2)
        precondition(cache.index(at: 1.73, backwards: true) == 1 && cache.index(at: 5) == 4)
        print("PASS variable frame times and reverse edge")
        let model = EditorModel(slot: UUID().uuidString, background: true)
        precondition(!model.needsRestore)
        let schemas = MCPTools.definitions
        precondition(JSONSerialization.isValidJSONObject(schemas))
        let previewNames = schemas.compactMap { tool -> String? in
            guard let schema = tool["inputSchema"] as? Args, let props = schema["properties"] as? Args,
                  props["dry_run"] != nil else { return nil }
            return tool["name"] as? String
        }
        precondition(Set(previewNames) == ["add_clip","add_title","add_solid","duplicate_clip","move_clip","trim_clip","remove_range","split_clip","delete_clips"])
        var p = Project()
        p.fps = 30
        p.videoTracks[1].locked = true
        let link = UUID()
        let background = Clip(trackID: p.videoTracks[0].id, kind: .solid, start: 0, duration: 12, linkID: link)
        let sound = Clip(trackID: p.audioTracks[0].id, kind: .audio, start: 0, duration: 12, linkID: link)
        let locked = Clip(trackID: p.videoTracks[1].id, kind: .solid, start: 2, duration: 4)
        p.clips = [background, sound, locked]
        p.markers = [Marker(time: 3, name: "cut"), Marker(time: 11, name: "end")]
        p.inPoint = 3
        p.outPoint = 11
        p.captions = CaptionTrack(manual: [ManualCue(start: 2, end: 4, text: "删掉"), ManualCue(start: 7, end: 11, text: "课堂")])
        p.savedCaptionTracks = [SavedCaptionTrack(track: p.captions!)]
        let draft = MCPDraft(project: p)
        for name in ["save_project", "open_project", "new_project"] {
            try await rejected(name, ["path": folder.appendingPathComponent("bad.room").path], model, draft)
        }
        let cuts: [[String: Double]] = [["start": 8, "end": 9], ["start": 3, "end": 5], ["start": 2.001, "end": 4]]
        let before = try await call("remove_range", ["ranges": cuts, "dry_run": true], model, draft)
        precondition(before.first?["seconds"] as? Double == 4 && before.first?["duration_after"] as? Double == 8)
        let changes = before.first?["changes"] as? Args
        let split = changes?["cut"] as? [Args]
        precondition(split?.count == 2 && split?.first?["change"] as? String == "split")
        precondition((split?.first?["now"] as? [Args])?.count == 3)
        precondition(draft.project == p && !draft.canUndo)
        for bad: Args in [["start": 0, "end": 13], ["start": -1, "end": 1], ["start": 1, "end": 1.001],
                          ["ranges": []], ["ranges": cuts, "start": 1], ["start": true, "end": 2],
                          ["start": 1, "end": 2, "tracks": []], ["start": 1, "end": 2, "tracks": ["V2"]],
                          ["ranges": cuts, "dry_run": "true"], ["ranges": cuts + [["start": 3, "end": 2]]]] {
            try await rejected("remove_range", bad, model, draft)
        }
        precondition(draft.project == p && !draft.canUndo)
        _ = try await call("remove_range", ["ranges": cuts], model, draft)
        let after = draft.project
        let video = after.clips.filter { $0.trackID == background.trackID }.sorted { $0.start < $1.start }
        precondition(video.map(\.start) == [0, 2, 5] && video.map(\.duration) == [2, 3, 3])
        precondition(after.clip(locked.id) == locked && after.duration == 8)
        for c in video {
            precondition(c.linkID != nil && after.clips.contains { $0.kind == .audio && $0.linkID == c.linkID && $0.start == c.start && $0.end == c.end })
        }
        precondition(after.markers?.map(\.time) == [7] && after.inPoint == 2 && after.outPoint == 7)
        precondition(after.captions?.manual?.map(\.start) == [4] && after.captions?.manual?.map(\.end) == [7])
        precondition(after.captions?.manual == after.savedCaptionTracks?.first?.track.manual)
        draft.undo()
        precondition(draft.project == p && !draft.canUndo)
        draft.redo()
        precondition(Set(after.clips.map(\.id)) == Set(draft.project.clips.map(\.id)))
        draft.undo()
        _ = try await call("remove_range", ["start": 2, "end": 4, "tracks": ["V1"]], model, draft)
        precondition(draft.project.clip(sound.id) == sound && draft.project.markers == p.markers && draft.project.captions == p.captions)
        draft.undo()
        print("PASS batch cuts, frame snapping, links, captions, markers, locked and selected tracks, invalid requests, undo/redo")
        var overlay = p
        overlay.clips = [Clip(trackID: background.trackID, kind: .solid, start: 0, duration: 10)]
        let paint = MCPDraft(project: overlay)
        var insert: Args = ["track": "V1", "start": 3, "duration": 2, "dry_run": true]
        let preview = try await call("add_solid", insert, model, paint)
        let report = preview.last?["overwrote"] as? [Args]
        precondition(report?.first?["change"] as? String == "split" && !paint.canUndo && paint.project == overlay)
        insert["dry_run"] = false
        let done = try await call("add_solid", insert, model, paint)
        precondition((done.last?["overwrote"] as? [Args])?.first?["change"] as? String == "split")
        precondition(paint.project.clips.count == 3)
        paint.undo()
        precondition(paint.project == overlay)
        insert["dry_run"] = true
        for (duration, outcome) in [(4, "trimmed"), (10, "removed")] {
            insert["start"] = 0
            insert["duration"] = duration
            let outcomePreview = try await call("add_solid", insert, model, paint)
            precondition((outcomePreview.last?["overwrote"] as? [Args])?.first?["change"] as? String == outcome)
        }
        try await rejected("save_project", ["dry_run": true], model)
        let id = overlay.clips[0].id.uuidString
        for (name, args): (String, Args) in [
            ("trim_clip", ["clip_id": id, "start": 2.01, "end": 3, "dry_run": true]),
            ("move_clip", ["clip_id": id, "start": 1, "dry_run": true]),
            ("split_clip", ["clip_id": id, "at": 2, "dry_run": true]),
            ("delete_clips", ["clip_ids": [id], "dry_run": true]),
            ("duplicate_clip", ["clip_id": id, "start": 2, "dry_run": true])
        ] {
            _ = try await call(name, args, model, paint)
            precondition(!paint.canUndo && paint.project == overlay)
        }
        print("PASS overwrite preview, trim, removal, committed split and read-only actions")
        try await projectIO(folder)
        if let sample = ProcessInfo.processInfo.environment["EDITROOM_SCRUB_FIXTURE"] {
            // The optional video fixture is 4.25 seconds at 60 fps with no audio.
            let url = URL(fileURLWithPath: sample)
            guard let page = await ScrubCache.build(url, duration: 4.25, page: 1) else {
                throw MCPToolError("AVFoundation could not build the preview page.")
            }
            precondition(page.times.count == 15 && page.times.first == 4)
            precondition(abs(page.times.last! - (4.25 - 1.0 / 60)) < 1e-6)
            precondition(page.index(at: 4.2) == 12 && page.index(at: 4.2, backwards: true) == 11)
            let again = await ScrubCache.build(url, duration: 4.25, page: 1)
            precondition(again?.times == page.times && again?.data == page.data)
            print("PASS 60 fps video, final frame, reverse boundary and cache reload")
        }
    }

    static func projectIO(_ folder: URL) async throws {
        let workspace = Workspace.shared
        let old = workspace.active
        let a = folder.appendingPathComponent("First.room")
        let b = folder.appendingPathComponent("Second.room")
        let bad = folder.appendingPathComponent("Broken.room")
        try Data("invalid".utf8).write(to: bad)
        try await rejected("open_project", ["path": bad.path], old)
        try await rejected("new_project", ["path": "relative.room"], old)
        try await rejected("new_project", ["path": bad.path], old)
        precondition(workspace.tabs.count == 1)
        _ = try await call("new_project", ["path": a.deletingPathExtension().path], old)
        precondition(workspace.active === old && old.fileURL == a)
        old.mutate { $0.classroomBackground = true; $0.markers = [Marker(time: 0, name: "保存")] }
        let firstBytes = try Data(contentsOf: a)
        _ = try await call("save_project", ["path": b.path], old)
        let restored = try PortableProject.read(b)
        let unchanged = try Data(contentsOf: a)
        precondition(unchanged == firstBytes && restored.classroomBackground == true && restored.markers?.first?.name == "保存")
        try await rejected("save_project", ["path": a.path], old)
        try await rejected("save_project", ["path": bad.path, "overwrite": true], old)
        old.mutate { $0.markers = [Marker(time: 0, name: "未保存")] }
        _ = try await call("open_project", ["path": a.path], old)
        let other = workspace.active
        precondition(old !== other && other.fileURL == a && old.isDirty && workspace.tabs.count == 2)
        try await rejected("save_project", ["path": b.path, "overwrite": true], other)
        let alias = folder.appendingPathComponent("Alias.room")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: b)
        let active = try await call("open_project", ["path": alias.path], other)
        precondition(active.first?["was_open"] as? Bool == true && workspace.active === old && workspace.tabs.count == 2)
        precondition(old.project.markers?.first?.name == "未保存")
        _ = try await call("new_project", [:], old)
        precondition(workspace.tabs.count == 3 && workspace.active.isBlank && !workspace.active.needsRestore)
        print("PASS project create, open, save as, aliases, invalid file protection, unsaved tab preservation")
    }
}
