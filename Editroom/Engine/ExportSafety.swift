import Foundation
import AVFoundation

/// Keep the user's file in place until the completed sibling passes validation.
struct ExportTarget {
    let url: URL
    private let original: MediaStore.FileStamp?
    init(_ url: URL) {
        self.url = url
        original = MediaStore.FileStamp(url.path)
    }
    var stagingURL: URL {
        url.deletingLastPathComponent().appendingPathComponent(".yichen-\(UUID().uuidString).\(url.pathExtension)")
    }
    func publish(_ staged: URL) throws {
        guard MediaStore.FileStamp(url.path) == original else {
            throw ProjectFileIssue("导出期间目标文件有变化，已保留现有文件，请换名后重试。")
        }
        let result = original == nil
            ? renamex_np(staged.path, url.path, UInt32(RENAME_EXCL))
            : rename(staged.path, url.path)
        if result != 0 {
            throw ProjectFileIssue("未能写入“\(url.lastPathComponent)”，请检查目标目录权限与可用空间。")
        }
    }
}

enum ExportSafety {
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let lhs = a.standardizedFileURL.resolvingSymlinksInPath()
        let rhs = b.standardizedFileURL.resolvingSymlinksInPath()
        if lhs == rhs { return true }
        var x = stat(), y = stat()
        return stat(lhs.path, &x) == 0 && stat(rhs.path, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    @MainActor static func destinationIssue(_ url: URL, project: Project, checkQueue: Bool = true) -> String? {
        let fm = FileManager.default
        if let type = try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType, type != .typeRegular {
            return "目标是目录或链接，请使用新的文件名。"
        }
        let projects = [project] + EditorModel.openModels.allObjects.map(\.project)
        for p in projects {
            for asset in p.assets {
                if [asset.path, asset.playablePath].compactMap({$0}).contains(where: { sameFile(url, URL(fileURLWithPath:$0)) }) {
                    return "导出不能覆盖素材“\(asset.name)”，请换个名称或目录。"
                }
            }
        }
        if checkQueue && ExportQueue.reserved(url) { return "此文件正在排队或导出，请换个名称或等导出完成。" }
        return nil
    }

    static func active(_ clip: Clip, in p: Project, settings: ExportSettings) -> Bool {
        guard clip.duration > 0, let track = p.track(clip.trackID) else { return false }
        if clip.kind == .audio {
            return (settings.format == .wav || settings.includeAudio) && p.isAudible(track)
        }
        return settings.format != .wav && !track.hidden && (clip.kind == .video || clip.kind == .image)
    }

    struct Problem {
        let start: Double
        let detail: String
    }

    @MainActor static func mediaIssue(_ p: Project, media: MediaStore, settings: ExportSettings) -> Problem? {
        guard settings.format != .fcpxml else { return nil }
        var checked = Set<UUID>()
        for c in p.clips.sorted(by: { $0.start < $1.start }) where active(c, in:p, settings:settings) {
            let name = c.kind == .audio ? "声音" : "画面"
            let at = String(format:"%.2f 秒", c.start)
            guard let id = c.assetID, let asset = p.asset(id) else {
                return Problem(start:c.start, detail:"\(at)的\(name)缺少素材，请重新关联。")
            }
            let rt = media.runtimes[id]
            let unavailable = c.kind == .image ? media.still(id) == nil : (c.kind == .audio ? rt?.audioTrack == nil : rt?.videoTrack == nil)
            if unavailable || (checked.insert(id).inserted && !FileManager.default.isReadableFile(atPath:(rt?.asset.url ?? asset.url).path)) {
                return Problem(start:c.start, detail:"\(at)的\(name)不可用，请重新关联“\(asset.name)”或等待素材加载完成。")
            }
            if c.playsSource, let rt {
                // Check the requested cut, excluding any extra handles used for transitions.
                // A track can start late in a valid container. Respect that initial offset.
                let available = c.kind == .audio ? rt.audioRange : rt.videoRange
                let tolerance = max(2 / max(p.fps,1), c.kind == .audio ? 0.10 : 0.02)
                if c.sourceTime(at:c.end) > available.end.seconds + tolerance {
                    return Problem(start:c.start, detail:"\(at)的\(name)超出“\(asset.name)”的可用范围，请核对素材和剪辑终点。")
                }
            }
        }
        if settings.format == .mp4 {
            func checkCaptions(_ passProject: Project) -> Problem? {
                guard let pass = passProject.captions, !pass.hidden else { return nil }
                var seen = Set<UUID>()
                for clip in passProject.captionedClips {
                    guard let id = clip.assetID, seen.insert(id).inserted else { continue }
                    if (pass.recognition?[id] ?? media.transcript(id))?.isEmpty != false {
                        return Problem(start:clip.start, detail:"“\(p.asset(id)?.name ?? "原片")”的字幕尚未就绪，请完成识别，或隐藏不需要的字幕轨。")
                    }
                }
                return nil
            }
            if let issue = checkCaptions(p) { return issue }
            for saved in p.savedCaptionTracks ?? [] where !saved.track.hidden {
                if let issue = checkCaptions(p.captionProject(for:saved)) { return issue }
            }
        }
        return nil
    }

    // Check the rendered classroom picture inside the plate. Text on the plate and
    // the saved first frame may both survive a failed decode of the main movie.
    static func emptyPicture(_ image: CGImage, classroom: Bool) -> String? {
        let size = CGSize(width:image.width, height:image.height)
        var rect = classroom ? ClassroomLayout.window(size) : CGRect(origin:.zero, size:size)
        if classroom { rect.origin.y = size.height - rect.maxY }
        let sample = rect.insetBy(dx:rect.width * 0.05, dy:rect.height * 0.12)
        guard let center = image.cropping(to:sample.integral) else { return "无法读取画面" }
        var pixels = [UInt8](repeating:0, count:1024)
        let ok = pixels.withUnsafeMutableBytes { data -> Bool in
            guard let ctx = CGContext(data:data.baseAddress,width:32,height:32,bitsPerComponent:8,bytesPerRow:32,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else { return false }
            ctx.draw(center, in:CGRect(x:0,y:0,width:32,height:32))
            return true
        }
        guard ok else { return "无法读取画面" }
        if pixels.filter({ $0 < 12 }).count > 985 { return "画面接近全黑" }
        if pixels.filter({ $0 > 243 }).count > 985 { return "画面接近全白" }
        return nil
    }

    static func validate(_ url: URL, project: Project, settings: ExportSettings, hasAudio: Bool) async throws {
        let asset = AVURLAsset(url:url,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        if hasAudio {
            let lastSound = project.clips.filter { $0.kind == .audio && active($0,in:project,settings:settings) }.map(\.end).max() ?? 0
            let tolerance = max(0.1, 2 / max(project.fps,1))
            guard let audio = try await asset.loadTracks(withMediaType:.audio).first,
                  try await audio.load(.timeRange).end.seconds >= max(0.001,lastSound - tolerance) else {
                throw ProjectFileIssue("成片音轨缺失或提前结束，原文件已保留。")
            }
        }
        guard settings.format == .mp4 else { return }
        let frame = 1 / max(project.fps,1)
        guard let video = try await asset.loadTracks(withMediaType:.video).first,
              try await video.load(.timeRange).duration.seconds >= project.duration - frame * 1.5 else {
            throw ProjectFileIssue("导出的视频缺失或时长不足，原文件已保留。")
        }
        let classroom = project.firstFrameCover.map { $0.classroomPlate != nil } ?? (project.classroomBackground == true)
        guard classroom else { return }
        let clips = project.clips.filter { $0.kind == .video && active($0, in:project, settings:settings) && $0.duration > frame*3 }
        guard !clips.isEmpty else { return }
        let reader = AVAssetImageGenerator(asset:asset)
        reader.maximumSize = CGSize(width:480,height:480)
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        let count = min(7,max(3,clips.count))
        var bad = 0
        for i in 0..<count {
            let clip = clips[i * clips.count / count]
            let fraction = [0.30,0.50,0.70][i % 3]
            let t = max(frame,clip.start + fraction*clip.duration)
            let cg = try await reader.image(at:CompositionBuilder.time(t)).image
            if emptyPicture(cg, classroom:true) != nil { bad += 1 }
        }
        if bad == count { throw ProjectFileIssue("抽检的课堂画面均接近全白或全黑，已停止替换。请核对原片和视频轨道。") }
    }
}
