import AppKit
import AVFoundation

/// Finish a speech-led classroom cut on its private draft before the timeline is revealed.
@MainActor
enum ClassroomCut {
    struct Outcome {
        var project: Project
        var summary: String
    }

    static func assessmentOnly(_ request: String) -> Bool {
        ["只做选题", "只列选题", "只做评估", "先列选题", "先评估", "不要动时间线", "不要改时间线",
         "暂时不剪", "先不剪", "先别剪", "只给选题", "不要剪辑"].contains(where: request.contains)
    }

    static func requested(_ request: String) -> Bool {
        ["成片", "创作吧", "就剪这个", "按这个剪", "做成短视频", "生成短视频", "剪个短视频",
         "剪一条短片", "剪一个视频", "剪成短片", "完成剪辑"].contains(where: request.contains)
    }

    static func applies(base: Project, draft: Project, request: String) -> Bool {
        guard (base.classroomBackground == true || draft.classroomBackground == true),
              !["不要课堂背景", "关闭课堂背景", "去掉金色背景", "不用课堂模板"].contains(where: request.contains),
              !assessmentOnly(request), !draft.defaultCaptionTargets.isEmpty else { return false }
        if requested(request) { return true }
        let original = Set(base.clips.filter { $0.kind == .video }.map(\.id))
        let final = Set(draft.clips.filter { $0.kind == .video }.map(\.id))
        return !final.isEmpty && original.isDisjoint(with: final)
    }

    static func finish(_ input: Project, base: Project, request: String, model: EditorModel,
                       status: (String) -> Void) async throws -> Outcome {
        var project = input
        project.classroomBackground = true
        var warnings = [String]()
        func omitted(_ names: [String]) -> Bool {
            names.contains { name in ["不要", "不用", "不加", "不需要", "去掉", "关闭", "取消", "不添加", "无"].contains { request.contains($0 + name) } }
        }
        // A creative cut inherits the classroom mix. Leave the operator's existing edits alone.
        let customMix = ["音量", "分贝", "淡入", "淡出"].contains(where: request.contains)
        let customTransition = request.contains("加转场") || request.contains("加叠化")
        let customGrade = ["滤镜", "调色", "曝光", "黑白画面"].contains(where: request.contains)
        let speech = project.defaultCaptionTargets
        for index in project.clips.indices where base.clip(project.clips[index].id) == nil {
            let clip = project.clips[index]
            if clip.kind == .video {
                if !customTransition { project.clips[index].transitionIn = nil }
                if !customGrade {
                    // A new ID can still refer to footage the operator has already graded.
                    let reference = base.clips.first { previous in
                        previous.kind == .video && previous.assetID == clip.assetID &&
                        previous.sourceStart <= clip.sourceStart && previous.sourceStart + previous.sourceLength >= clip.sourceStart + clip.sourceLength - 1/base.fps
                    }
                    project.clips[index].classroomPicture = reference?.classroomPicture
                    project.clips[index].grade = reference?.grade
                    project.clips[index].hueSaturation = reference?.hueSaturation
                    project.clips[index].levels = reference?.levels
                }
            } else if speech.contains(clip.id), !customMix {
                // The audio renderer applies the established half-second ramp only at actual cuts.
                project.clips[index].gainDB = 0
                project.clips[index].fadeIn = 0
                project.clips[index].fadeOut = 0
            }
        }
        let speechAssets = Set(project.clips.filter { speech.contains($0.id) }.compactMap(\.assetID))
        status("正在核对原声字幕和老师取景")
        for id in speechAssets {
            try Task.checkCancellation()
            if let url = model.media.soundURL(id), model.media.transcript(id) == nil {
                _ = await Transcripts.shared.ready(url)
            }
        }
        if !["精确时间码", "严格按", "固定时长", "不要改切点"].contains(where: request.contains) {
            try await protectSpeechOpening(&project, model: model)
        }
        if !omitted(["字幕"]) {
            var style = PersonalLibrary.shared.defaultStyle ?? base.captions?.style ?? CaptionStyle.classroomDefault
            if style.fontName?.isEmpty != false { style.fontName = EditorTypeface.font(ofSize: style.size).fontName }
            project.addCaptions(speech, initialStyle: style)
            // Leave explicit style requests to the editing tools.
            let explicitStyle = ["字幕字号", "字幕位置改", "字幕改成", "字幕颜色改", "关闭逐词", "取消逐词"].contains(where: request.contains)
            if !explicitStyle { project.captions?.style = style }
            project.captions?.hidden = false
        }

        let videos = project.clips.filter { $0.kind == .video }.sorted { $0.start < $1.start }
        var missedFollow = false
        for video in videos where video.teacherFollow?.samples.isEmpty != false && !project.isLocked(video.trackID) {
            try Task.checkCancellation()
            guard !video.playsBackwards, let id = video.assetID, speechAssets.contains(id),
                  let url = model.media.runtimes[id]?.asset.url, let index = project.index(of: video.id) else { continue }
            var track: TeacherFollow?
            for offset in [0.0, 0.35, 0.65] {
                let time = video.sourceStart + offset * video.sourceLength
                guard let seed = try? await TeacherTracker.seed(url, time: time), seed.faces.count == 1 else { continue }
                track = try? await TeacherTracker.scan(url, from: video.sourceStart, until: video.sourceStart + video.sourceLength,
                                                      seed: seed, face: seed.faces[0]) { _ in }
                break
            }
            if let track, !track.samples.isEmpty { project.clips[index].teacherFollow = track }
            else { missedFollow = true }
        }
        if missedFollow { warnings.append("有片段未能确定老师，需核对取景") }
        let blocks = CaptionLayout.blocks(project) { model.media.transcript($0.id) }
        if blocks.isEmpty && !omitted(["字幕"]) { warnings.append("本次未取得可显示的原声字幕") }
        try Task.checkCancellation()
        let end = videos.map(\.end).max() ?? 0
        if !omitted(["标题", "封面"]), let first = videos.first {
            status("正在生成课堂封面和固定标题")
            let tolerance = 1 / project.fps
            let fixedHeading = project.clips.first { clip in
                clip.kind == .text && !project.isLocked(clip.trackID) && clip.start <= first.start + tolerance &&
                clip.end >= end - tolerance && (base.clip(clip.id) == nil || project.firstFrameCover == nil)
            }
            // Local Magic may supply the requested heading as a short opening title.
            let opening = project.clips.filter { $0.kind == .text && base.clip($0.id) == nil &&
                !project.isLocked($0.trackID) && abs($0.start - first.start) <= tolerance }
            let heading = fixedHeading ?? (project.firstFrameCover == nil && opening.count == 1 ? opening.first : nil)
            var clean = project
            if let heading { clean.clips.removeAll { $0.id == heading.id } }
            let previous = project.firstFrameCover
            let title = specifiedHeading(in: request) ?? heading?.text.string.components(separatedBy: .newlines).joined()
                ?? [previous?.title, blocks.first?.text].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            let reference = base.firstFrameCover?.titleStyle
            let style = reference?.fixedClassroomHeading == true ? reference! : CoverTitleStyle.classroomDefault
            if previous == nil || previous?.title != title || previous?.classroomPlate == nil || previous?.titleStyle != style {
                if !title.isEmpty, let cover = await FirstFrameCover.classroom(for: clean, title: title, at: first.start, model: model, style: style) {
                    project.firstFrameCover = cover
                    if let heading { project.clips.removeAll { $0.id == heading.id } }
                } else { warnings.append("课堂封面未生成") }
            } else if let heading { project.clips.removeAll { $0.id == heading.id } }
        }
        status("正在铺配乐和提示音")
        let library = PersonalLibrary.shared
        let beds = library.recordings.filter(\.isNarrationMusic)
        let effects = library.recordings.filter { $0.group == "特效音" }
        let originalOnly = request.contains("只要原声") || request.contains("只保留原声")
        func containsRecording(_ choices: [PersonalLibrary.Recording]) -> Bool {
            project.clips.contains { c in
                guard c.kind == .audio, let asset = project.asset(c.assetID), asset.kind == .audio else { return false }
                let filename = URL(fileURLWithPath: asset.path).deletingPathExtension().lastPathComponent
                return choices.contains { asset.name == $0.name || filename == $0.name || filename == $0.id }
            }
        }
        if !originalOnly, !omitted(["配乐","背景音乐","背景音","音乐"]), !containsRecording(beds) {
            let chosen = beds.first { request.contains($0.displayName) } ?? beds.first { $0.displayName == "良宵引" } ?? beds.first
            // Honor a bed already placed by the editor, including a recording from outside the personal library.
            let supplied = project.clips.contains { c in
                c.kind == .audio && project.asset(c.assetID)?.kind == .audio && c.duration >= min(8, end * 0.8)
            }
            if !supplied {
                if let chosen, let asset = try? await asset(for: chosen, in: &project, model: model) {
                    add(asset, to: &project, from: 0, until: end, gain: -18, loop: true)
                } else { warnings.append("口播曲库没有可读取的配乐") }
            }
        }
        if !customMix {
            let voiceIDs = project.defaultCaptionTargets
            var voice = project
            voice.clips.removeAll { !voiceIDs.contains($0.id) }
            let mixes = project.clips.filter { c in
                c.kind == .audio && project.asset(c.assetID)?.kind == .audio && base.clip(c.id) == nil &&
                    (c.duration >= min(8, end * 0.8) || beds.contains { $0.name == project.asset(c.assetID)?.name })
            }
            if !mixes.isEmpty,
               let reference = CompositionBuilder.build(project: voice, media: model.media, renderSize: CGSize(width: 2,height: 2), includeVideo: false) {
                let voiceRange = CMTimeRange(start: .zero, duration: CompositionBuilder.time(min(end, 30)))
                let voiceLevel = await Task.detached {
                    LoudnessMeter.measure(reference.composition, mix: reference.audioMix, range: voiceRange)?.lufs
                }.value ?? -18
                for mix in mixes {
                    try Task.checkCancellation()
                    guard let url = project.asset(mix.assetID)?.url, let index = project.index(of: mix.id) else { continue }
                    let range = CMTimeRange(start: CompositionBuilder.time(mix.sourceStart),
                                            duration: CompositionBuilder.time(min(30, mix.sourceLength)))
                    let music = await Task.detached { LoudnessMeter.measure(AVURLAsset(url: url), mix: nil, range: range) }.value
                    if let music {
                        let target = min(-30, max(-39, voiceLevel - 18))
                        project.clips[index].gainDB = max(-48, min(6, target - music.lufs, -13 - music.truePeakDB))
                    }
                }
            }
        }
        if !originalOnly, !omitted(["提示音","音效","特效音"]), !containsRecording(effects) {
            let chosen = effects.first { request.contains($0.displayName) } ?? effects.first { $0.id == "bell" }
            if let chosen, let asset = try? await asset(for: chosen, in: &project, model: model) {
                let cue = blocks.last(where: { $0.start <= end - asset.duration })?.start ?? end * 0.8
                add(asset, to: &project, from: min(cue, max(0,end-asset.duration)), until: end, gain: -11, loop: false)
            } else { warnings.append("提示音文件无法读取") }
        }
        try Task.checkCancellation()
        let audio = project.clips.filter { $0.kind == .audio }.compactMap { project.asset($0.assetID) }
        let usedNames = Set(audio.map(\.name))
        let audibleItems = (beds + effects).filter { usedNames.contains($0.name) }.map(\.displayName)
        var summary = project.firstFrameCover.map { "《" + $0.title + "》" } ?? "课堂剪辑"
        summary += String(format: "，%.1f 秒", project.duration) + "，\(blocks.count) 条字幕。"
        if !audibleItems.isEmpty { summary += "已铺入" + audibleItems.joined(separator: "、") + "。" }
        if !warnings.isEmpty { summary += "待核对：" + warnings.joined(separator: "；") + "。" }
        return Outcome(project: project, summary: summary)
    }

    /// ASR word stamps can land after the initial consonant. Extend a clean opening pair back
    /// into the preceding breath only when the recording contains a measured quiet interval.
    private static func protectSpeechOpening(_ p: inout Project, model: EditorModel) async throws {
        let targets = p.defaultCaptionTargets
        let voices = p.clips.filter { targets.contains($0.id) && abs($0.start) < 0.0001 }
        guard voices.count == 1, let voice = voices.first, let link = voice.linkID,
              let id = voice.assetID, let url = model.media.soundURL(id),
              let words = model.media.transcript(id)?.words else { return }
        let pair = p.clips.filter { $0.linkID == link }
        guard pair.count == 2, pair.contains(where: { $0.kind == .video }),
              pair.allSatisfy({ $0.assetID == id && abs($0.sourceStart - voice.sourceStart) < 0.001 &&
                  abs($0.start) < 0.0001 && $0.speed == 1 && !$0.isRamped && !$0.isReversed && !$0.isFreeze }),
              !p.clips.contains(where: { p.isLocked($0.trackID) }) else { return }
        let start = voice.sourceStart
        let speech = words.filter { $0.text.rangeOfCharacter(from: .alphanumerics) != nil }
        guard let i = speech.firstIndex(where: { $0.end > start }),
              abs(speech[i].start - start) <= 0.12 else { return }
        let lower = max(0, start - 0.45, i > 0 ? speech[i-1].end : 0)
        guard start - lower >= 0.08 else { return }
        let range = CMTimeRange(start: CompositionBuilder.time(lower), duration: CompositionBuilder.time(start - lower + 0.14))
        guard let samples = await MediaAnalyzer.readMono(url, rate: 16000, range: range) else { return }
        try Task.checkCancellation()
        let levels = stride(from: 0, to: samples.count / 160, by: 1).map { bin -> Float in
            let slice = samples[(bin * 160)..<((bin + 1) * 160)]
            return slice.reduce(0) { $0 + $1 * $1 } / 160
        }
        let edge = min(Int((start - lower) * 100), levels.count)
        guard edge > 5, let peak = levels[max(0, edge-4)...].max(), peak > 0.0001 else { return }
        let quiet = min(Float(0.00025), peak * 0.02)
        // An existing quiet lead already protects the word, including on a repeated finish.
        guard levels[edge-3..<edge].contains(where: { $0 > quiet }) else { return }
        var quietBins = 0
        var boundary: Double?
        for bin in (0..<edge).reversed() {
            if levels[bin] <= quiet {
                quietBins += 1
                if quietBins >= 16 { boundary = lower + Double(bin)/100; break }
            } else {
                if quietBins >= 4 { boundary = lower + Double(bin+1)/100; break }
                quietBins = 0
            }
        }
        if boundary == nil, quietBins >= 4 { boundary = lower }
        guard let boundary else { return }
        let lead = floor((start-boundary)*p.fps)/p.fps
        guard lead >= 1/p.fps else { return }
        let oldEnd = p.duration
        for n in p.clips.indices {
            let c = p.clips[n]
            if c.linkID == link {
                p.clips[n].trimHead(to: -lead)
                p.clips[n].start = 0
            } else if c.start == 0 && c.end >= oldEnd - 1/p.fps && (c.kind == .text || c.kind == .solid ||
                        (c.kind == .audio && p.asset(c.assetID)?.kind == .audio && c.speed == 1 && !c.isRamped &&
                         !c.isReversed && (p.sourceLimit(c) ?? 0) >= c.sourceStart + c.sourceLength + lead)) {
                p.clips[n].duration += lead
            } else { p.clips[n].start += lead }
        }
        if var markers = p.markers { for i in markers.indices { markers[i].time += lead }; p.markers = markers }
        if let t = p.inPoint, t > 0 { p.inPoint = t + lead }
        if let t = p.outPoint { p.outPoint = t + lead }
        if let t = p.firstFrameCover?.sourceTime { p.firstFrameCover?.sourceTime = t + lead }
        func shifted(_ cues: [ManualCue]?) -> [ManualCue]? {
            cues?.map { original in var c = original; c.start += lead; c.end += lead; return c }
        }
        if let cues = p.captions?.manual { p.captions?.manual = shifted(cues) }
        if var saved = p.savedCaptionTracks {
            for i in saved.indices { saved[i].track.manual = shifted(saved[i].track.manual) }
            p.savedCaptionTracks = saved
        }
    }

    private static func specifiedHeading(in request: String) -> String? {
        for pattern in [#"标题(?:为|用|叫|写成|写|是)?[：:\s]*[“「《"]([^”」》"\n]+)[”」》"]"#,
                        #"^\s*[.、0-9）)\s]*([^\n]{2,60}?)\s+\d{1,2}:\d{2}"#] {
            if let re = try? NSRegularExpression(pattern: pattern),
               let group = re.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
               let range = Range(group.range(at: 1), in: request) { return String(request[range]) }
        }
        return nil
    }

    private static func asset(for recording: PersonalLibrary.Recording, in project: inout Project, model: EditorModel) async throws -> MediaAsset? {
        try Task.checkCancellation()
        let url = try PersonalLibrary.shared.timelineURL(for: recording)
        if let existing = project.assets.first(where: { $0.path == url.path }), model.media.runtimes[existing.id] != nil { return existing }
        let old = project.assets.first { $0.path == url.path }
        guard let new = await model.media.importFile(url, replacing: old), new.duration.isFinite, new.duration > 0 else { return nil }
        if let index = project.assets.firstIndex(where: { $0.id == new.id }) { project.assets[index] = new }
        else { project.assets.append(new) }
        return new
    }

    private static func add(_ asset: MediaAsset, to p: inout Project, from start: Double, until end: Double, gain: Double, loop: Bool) {
        guard end > start, asset.duration >= 1 / p.fps else { return }
        let used = Set(p.clips.map(\.trackID))
        let track = p.audioTracks.first { !used.contains($0.id) && !$0.locked && !$0.muted && !$0.hidden && $0.duckUnder == nil && $0.gainDB == 0 }?.id ?? p.addTrack(.audio)
        var cursor = start
        repeat {
            let length = min(end - cursor, asset.duration)
            var clip = Clip(trackID: track, kind: .audio, assetID: asset.id, start: cursor, duration: length)
            clip.gainDB = gain
            if loop { clip.fadeIn = min(0.5, length/4); clip.fadeOut = min(0.8, length/4) }
            p.clips.append(clip)
            cursor += length
        } while loop && end - cursor >= 1 / p.fps
    }
}
