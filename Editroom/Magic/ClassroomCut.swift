import AppKit
import AVFoundation

/// Finish a speech-led classroom cut on its private draft before the timeline is revealed.
@MainActor
enum ClassroomCut {
    // Keeping the title when trimming a lesson must not flash the previous opening for one frame.
    // Leave an explicitly sampled later frame and newly authored covers alone.
    static func alignOpening(_ project: inout Project, with base: Project) {
        guard let cover = project.firstFrameCover, cover.classroomPlate != nil,
              cover.id == base.firstFrameCover?.id, cover.sourceTime == 0,
              let old = base.clips.filter({ $0.kind == .video }).min(by: { $0.start < $1.start }),
              let first = project.clips.filter({ $0.kind == .video }).min(by: { $0.start < $1.start }),
              first.start == 0, old.assetID != first.assetID || old.start != 0 ||
              abs(old.sourceTime(at: 0) - first.sourceTime(at: 0)) >= 0.5 / max(1, project.fps)
        else { return }
        project.firstFrameCover?.usesLiveFirstFrame = true
    }

    private static var excerptTask: Task<Void, Never>?

    // Session rotation includes accepted drafts. Durable preferences still require a successful export.
    private struct Use {
        let bed, accent:String
    }
    private static var rotation:[Use]?
    private static var recentWorks:[Use] {
        if let rotation { return rotation }
        guard UserDefaults.standard.bool(forKey:ClassroomDefaults.enabledKey) else { return [] }
        return ClassroomDefaults.samples.suffix(30).map { Use(bed:$0.settings.bed ?? "",accent:$0.accent ?? "") }
    }
    static func lastEffect(in project: Project, excluding existing: Set<UUID> = []) -> String? {
        let effects = PersonalLibrary.shared.recordings.filter { $0.group == "特效音" }
        for clip in project.clips.sorted(by:{ $0.start > $1.start }) where clip.kind == .audio && !existing.contains(clip.id) {
            guard let track = project.track(clip.trackID), project.isAudible(track),
                  let asset = project.asset(clip.assetID), asset.kind == .audio else { continue }
            if SoundLibrary.shared.items.contains(where:{ !$0.music && $0.key == asset.name }) { return asset.name }
            if let effect = effects.first(where:{ $0.name == asset.name }) { return effect.id }
        }
        return nil
    }

    static func noteAppliedAudio(_ project:Project, replacing old:Project) {
        guard project.courseSelection?.reviewPassed != false else { return }
        let library = PersonalLibrary.shared.recordings
        let existing = Set(old.clips.map(\.id))
        let names = project.clips.filter { $0.kind == .audio && !existing.contains($0.id) }.sorted { $0.start < $1.start }
            .compactMap { project.asset($0.assetID)?.name }
        let cloud = SoundLibrary.shared
        cloud.used(Set(names))
        let bed = names.first { name in
            cloud.items.contains { $0.music && $0.key == name } || library.contains { $0.isNarrationMusic && $0.name == name }
        }
        let accent = lastEffect(in:project,excluding:existing)
        guard bed != nil || accent != nil || project.clips.contains(where:{ $0.kind == .video && !existing.contains($0.id) }) else { return }
        rotation = Array((recentWorks + [Use(bed:bed ?? "",accent:accent ?? "")]).suffix(30))
    }

    static func clearRotation() { rotation = nil }

    static func stopExcerpt() {
        guard let task = excerptTask else { return }
        task.cancel()
        excerptTask = nil
        MagicState.shared.stage = nil
    }

    static func startExcerpt(_ excerpt: CourseExcerpt, request: String, model: EditorModel, story: CourseStoryPlan? = nil, repair: CourseStoryPlan.Repair = .init(), trialOnly: Bool = false, approvedPick: Bool = false) {
        let state = MagicState.shared
        guard excerptTask == nil, !state.busy, state.stage == nil, !MagicAgent.shared.running else {
            if approvedPick { model.magicNote = .init(agent:nil,text:"正在处理其他剪辑，请稍后重试。",changed:false) }
            return
        }
        guard !approvedPick || (model.project.clips.isEmpty && model.courseExcerpt == excerpt) else { return }
        var clips = model.clips(for: excerpt)
        if let story {
            guard model.project.clips.isEmpty, let script = model.media.transcript(excerpt.assetID),
                  let ordered = story.clips(clips,for:excerpt,transcript:script,fps:model.project.fps) else {
                model.magicNote = .init(agent:nil,text:"原声或选段已改变，未试剪。请重新核对讲稿。",changed:false)
                return
            }
            clips = ordered
        }
        guard !clips.isEmpty else {
            model.magicNote = .init(agent: nil, text: "请在原课讲稿里重新选择一段。", changed: false)
            return
        }
        guard !assessmentOnly(request) else {
            model.magicNote = .init(agent: nil, text: "如需分析这段原话，请在上方选用已连接的剪辑助手。", changed: false)
            return
        }
        model.pause()
        let base = model.project, file = model.fileURL
        var draft = base
        excerpt.install(clips, in: &draft)
        guard excerpt.containsSpeech(in: draft) else {
            model.magicNote = .init(agent: nil, text: "选段原声缺失或已静音，请检查原声轨和独奏设置。", changed: false)
            return
        }
        state.busy = true
        state.stage = "讲稿选段"
        state.status = "正在准备选段原声"
        let run = MagicShow.runID
        excerptTask = Task { @MainActor in
            defer {
                if run == MagicShow.runID {
                    state.busy = false
                    state.status = nil
                    state.stage = nil
                    excerptTask = nil
                }
            }
            do {
                for _ in 0..<100 where model.media.soundURL(excerpt.assetID) == nil {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard model.media.soundURL(excerpt.assetID) != nil else {
                    model.magicNote = .init(agent: nil, text: "原课声音未就绪，请检查原片后重试。", changed: false)
                    return
                }
                let result = try await finish(draft, base: base, request: "严格按选段剪成短片。\n" + request, model: model, excerpt: excerpt, story: story, repair: repair, trialOnly:trialOnly, approvedPick:approvedPick) { state.status = $0 }
                try Task.checkCancellation()
                let scope = approvedPick ? result.project.courseSelection : excerpt
                if approvedPick {
                    guard let scope, scope.assetID == excerpt.assetID, scope.time == excerpt.time,
                          scope.reviewPassed == true, scope.isEditoriallyComplete(in:result.project) else {
                        throw MCPToolError("成片检查未通过，原时间线保持不变。")
                    }
                }
                guard model.project == base, model.fileURL == file, Workspace.shared.active === model,
                      model.courseExcerpt == excerpt, scope?.containsSpeech(in: result.project) == true else {
                    model.magicNote = .init(agent: nil, text: "工程或选段有变化，请核对后重试。", changed: false)
                    return
                }
                model.returnToEditedPreview()
                model.mutate(origin: .smartEdit) { $0 = result.project }
                model.courseExcerpt = nil
                model.seek(to: 0)
                model.zoomToFit()
                model.magicNote = .init(agent: nil, text: result.summary, changed: true, detail: "讲稿选段 · 可编辑草稿")
            } catch {
                guard !Task.isCancelled else { return }
                model.magicNote = .init(agent: nil, text: "选段剪辑未完成。" + error.localizedDescription, changed: false)
            }
        }
    }

    struct Outcome {
        var project: Project
        var summary: String
    }

    static func canSetHeading(_ project: Project) -> Bool {
        project.classroomBackground == true && (project.firstFrameCover != nil || project.clips.contains { $0.kind == .video })
    }

    private static func coveringHeadings(in p: Project) -> [Clip] {
        let videos = p.clips.filter { $0.kind == .video }
        guard let first = videos.map(\.start).min(), let end = videos.map(\.end).max() else { return [] }
        let frame = 1 / max(1, p.fps)
        return p.clips.filter {
            $0.kind == .text && !p.isLocked($0.trackID) && $0.start <= first + frame && $0.end >= end - frame
        }
    }

    // Spoken commands often end in “不要动视频和配乐”. That clause protects the timeline.
    private static func withoutProtectedItems(_ request: String) -> String {
        let item = "(?:视频|画面|素材|镜头|切点|字幕|音乐|配乐|音轨|原声|时间线)"
        let keepOthers = "(?:其他|其它|其余|剩下的|别的)(?:部分)?(?:都)?(?:不动|别动|保持原样|保持不变|不变)"
        let keepItems = "(?:不要|不用|别|不必)(?:再)?(?:动|改动|改|调整|重新剪|重剪)(?:原来的|现有的)?" + item + "(?:(?:[、和与及]|以及)" + item + ")*"
        return request.replacingOccurrences(of: #"[，,。；;、\s]*(?:"# + keepOthers + "|" + keepItems + ")", with: "", options: .regularExpression)
    }

    // Content inside a quoted title cannot authorize (or veto) another edit.
    private static func commandWords(_ request: String) -> String {
        request.replacingOccurrences(of: #"[“「『《"][^”」』》"]*[”」』》"]"#, with: "", options: .regularExpression)
            .filter { !$0.isWhitespace }
    }

    static func protectsTitle(_ request: String) -> Bool {
        let words = commandWords(request)
        let pattern = #"(?:不要|不用|别|不必|无需|禁止|不)(?:再|去|把|将|给我|动|改动|改|换|更换|更改|修改|调整|更新|刷新|重写|重新生成|这个|当前|原来|原有|原|旧|的|封面)*标题|(?:保留|沿用)(?:原来|原有|原|现有|的|封面)*(?:标题|原题)|标题(?:先|暂时|暂|保持)?(?:不要|别|不动|不改|不换|不变|保持原样|不用)"#
        return words.range(of: pattern, options: .regularExpression) != nil
    }

    static func isHeadingRequest(_ request: String) -> Bool {
        let words = withoutProtectedItems(commandWords(request))
        guard words.contains("标题"), !assessmentOnly(words), !protectsTitle(words) else { return false }
        let alsoEditing = ["剪成", "剪辑", "重剪", "剪掉", "删除", "剪短", "字幕", "音乐", "配乐", "音量", "调色", "转场", "并且", "同时", "顺便", "然后", "再剪", "再加", "加一段", "换镜头", "换素材", "换画面", "换视频"]
        let negatedOrQuestion = ["不要改标题", "不改标题", "不用改标题", "标题别改", "先别改", "不要更新", "先别更新", "备选", "只给建议", "只列", "的原因", "为什么", "吗"]
        guard !(alsoEditing + negatedOrQuestion).contains(where: words.contains) else { return false }
        return words == "标题" || ["补", "加", "改", "换", "更新", "刷新", "起", "拟", "生成", "写", "想", "设", "标题为", "标题用", "标题叫", "标题是", "标题：", "标题:"].contains(where: words.contains)
    }

    /// An explicit title edit reuses the saved photograph and is one undoable document edit.
    static func setCoverTitle(_ title: String, in p: Project, model: EditorModel) async throws -> Project {
        let words = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.classroomBackground == true, !words.isEmpty else { throw MCPToolError("请先选择课堂工程并提供标题。") }
        var result = p
        let compact = words.filter { !$0.isWhitespace }
        let oldOverlay = coveringHeadings(in: p).filter { $0.text.string.filter { !$0.isWhitespace } == compact }
        let ids = Set(oldOverlay.map(\.id))
        result.clips.removeAll { ids.contains($0.id) }
        if let saved = p.firstFrameCover, saved.classroomPlate != nil {
            guard let cover = saved.replacingClassroomTitle(words) else { throw MCPToolError("未能刷新已保存的课堂封面。") }
            result.firstFrameCover = cover
        } else {
            guard let start = p.clips.filter({ $0.kind == .video }).map(\.start).min(),
                  let cover = await FirstFrameCover.classroom(for: result, title: words, at: start, model: model) else {
                throw MCPToolError("请先将课堂片段加入时间线，再设置封面标题。")
            }
            result.firstFrameCover = cover
        }
        result.firstFrameCover?.headlineReview = nil
        result.firstFrameCover?.headlinePlan = p.headlinePlan
        result.pendingHeadline = nil
        return result
    }

    static func applyNamedHeading(_ request: String, model: EditorModel) -> Bool {
        let base = model.project
        guard canSetHeading(base), isHeadingRequest(request),
              let title = specifiedHeading(in: request) else { return false }
        let file = model.fileURL
        Task { @MainActor in
            do {
                let result = try await setCoverTitle(title, in: base, model: model)
                guard model.fileURL == file, model.project == base else { return }
                model.mutate { $0 = result }
                model.magicNote = .init(agent: nil, text: "封面标题已更新为《" + title + "》。", changed: result != base)
            } catch {
                model.magicNote = .init(agent: nil, text: error.localizedDescription, changed: false)
            }
        }
        return true
    }

    static func assessmentOnly(_ request: String) -> Bool {
        let words = commandWords(request)
        let review = #"(?:只|仅|先)(?:需要|要|想|帮我|给我|做|给|列出|列|提供|进行|看|做个|出)*(?:分析|评估|评价|审片|检查|建议|方案|选题|看看|预览|讨论|推荐|提建议|列标题)|(?:只|仅|先)(?:给|列|出|想|拟).{0,8}(?:备选|候选|建议|方案)|只读"#
        let veto = #"(?:不要|不用|别|不必|无需|禁止|暂不|先不|暂时不|还不|不)(?:再|去|直接|实际|给我|帮我|开始|进行|自动)*(?:剪|重剪|删|去掉|移除|动时间线|动手|修改|改动|调整时间线|改时间线|改工程|改项目|执行|应用|生成成片|做成片)|(?:时间线|工程|项目)(?:先|暂时|暂)?(?:不要动|别动|不动|保持不变|不改)"#
        if [review, veto].contains(where: { words.range(of: $0, options: .regularExpression) != nil }) { return true }
        if words.contains("标题") {
            if ["怎么样", "如何", "好吗", "可以吗", "合适吗", "好不好", "是否", "考虑", "建议", "候选", "备选", "？", "?"].contains(where: words.contains) { return true }
            if protectsTitle(words) && !requested(words) &&
                !["剪掉","剪成","删除","配上","加字幕","加配乐","重剪","换音乐","改字幕","调色"].contains(where: words.contains) { return true }
        }
        return false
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
        if coveringHeadings(in: draft).contains(where: { base.clip($0.id)?.text.string != $0.text.string }) { return true }
        let original = Set(base.clips.filter { $0.kind == .video }.map(\.id))
        let final = Set(draft.clips.filter { $0.kind == .video }.map(\.id))
        return !final.isEmpty && original.isDisjoint(with: final)
    }

    static func finish(_ input: Project, base: Project, request: String, model: EditorModel, excerpt: CourseExcerpt? = nil, proposedTitle: String? = nil, headlineRoute: HeadlineRoute = .local, story: CourseStoryPlan? = nil, repair: CourseStoryPlan.Repair = .init(),
                       trialOnly:Bool = false, approvedPick:Bool = false, status: (String) -> Void) async throws -> Outcome {
        guard !assessmentOnly(request) else { throw MCPToolError("本次只分析，未修改时间线。") }
        var project = input
        project.classroomBackground = true
        if let excerpt {
            // A replacement can also arrive from an already prepared external draft.
            if excerpt.assetID != base.courseSelection?.assetID || excerpt.time != base.courseSelection?.time {
                project.firstFrameCover = nil
                project.pendingHeadline = nil
                if project.captions == base.captions {
                    project.removeCaptionTrack(preservingCorrectionsFor:excerpt.assetID)
                }
            }
            project.courseSelection = excerpt
        }
        if proposedTitle != nil, project.firstFrameCover?.title == proposedTitle,
           excerpt == nil || (excerpt?.assetID == base.courseSelection?.assetID && excerpt?.time == base.courseSelection?.time) {
            project.firstFrameCover = base.firstFrameCover
        }
        var warnings = [String]()
        let commands = commandWords(request)
        func omitted(_ names: [String]) -> Bool {
            ClassroomSound.omitted(names, in:commands)
        }
        // A creative cut inherits the classroom mix. Leave the operator's existing edits alone.
        let customMix = ["音量", "分贝", "淡入", "淡出"].contains(where: request.contains)
        let customTransition = request.contains("加转场") || request.contains("加叠化")
        let customGrade = ["滤镜", "调色", "曝光", "黑白画面"].contains(where: request.contains)
        var focus: HeadlinePlan.Focus?
        var checkedWords: String?
        var continuityEdits = [String]()
        var pendingReview: String?
        let wantsReview = UserDefaults.standard.bool(forKey:MediaAssistant.enabled)
        var sourceChecked = false
        if approvedPick {
            guard base.clips.isEmpty, let excerpt, let topic = excerpt.topic, excerpt.reviewIssue == nil,
                  let script = model.media.transcript(excerpt.assetID), excerpt.containsSpeech(in:project) else {
                throw MCPToolError("选段或原片已改变，请重新打开讲稿。")
            }
            let original = ClassroomDirector.lines(project,script:script,source:excerpt.assetID)
            guard !original.isEmpty,
                  CourseClaim.normalized(HeadlinePlan.transcript(original)) == CourseClaim.normalized(excerpt.text) else {
                throw MCPToolError("当前原声字幕与选题不一致，未更改时间线。")
            }
            status("正在检查整课的同题讲解")
            let rows = CourseReadingDocument(script).reviewSentences
            let options = CourseAssembly.suggestions(for:excerpt,in:rows).filter {
                $0.time.lowerBound > excerpt.time.upperBound &&
                $0.time.upperBound - $0.time.lowerBound + project.duration <= LessonLength.maximum
            }
            if let combined = try? await CourseTopics.shared.supplement(for:excerpt,options:options,base:base,script:script) {
                project = combined
                project.classroomBackground = true
                continuityEdits.append("已按原顺序补入同题讲解")
            }
            try Task.checkCancellation()
            let actual = ClassroomDirector.lines(project,script:script,source:excerpt.assetID)
            let opening = ClassroomDirector.speech(actual,until:3)
            guard !CourseClaim.weakOpening(opening), !CourseContinuity.dependsOnSubject(opening),
                  project.courseSelection?.containsSpeech(in:project) == true else {
                throw MCPToolError("原声或开头已改变，未更改时间线。")
            }
            checkedWords = HeadlinePlan.transcript(actual)
            focus = .init(subject:topic,opening:opening,lead:excerpt.text)
            if wantsReview {
                status("正在检查选段画面和声音")
                let check = try await MediaAssistant.review(project,media:model.media,source:true)
                guard check.issue != "待确认", check.issue != "原意" else {
                    throw MCPToolError("音视频检查未通过，未更改时间线。")
                }
                sourceChecked = true
                project.courseSelection?.markReview(.pending)
            } else {
                project.courseSelection?.markReview(.transcript)
            }
        } else if trialOnly {
            let notice = "已按你的选择保留整段原声，未执行 AI 复审。"
            guard base.clips.isEmpty, story == nil, let excerpt,
                  let original = ClassroomDirector.reviewDraft(project,excerpt:excerpt,reason:notice,manual:true)
            else { throw MCPToolError("原段试剪仅适用于空时间线和完整的原声音画。") }
            project = original
            pendingReview = notice
        } else if story == nil, let excerpt,
           ClassroomDirector.shouldDirect(request,excerpt:excerpt,fresh:base.clips.isEmpty) {
            status("正在分析原选段的开场和主题")
            if model.media.transcript(excerpt.assetID) == nil, let url = model.media.soundURL(excerpt.assetID) {
                _ = await Transcripts.shared.ready(url)
            }
            guard let script = model.media.transcript(excerpt.assetID) else { throw MCPToolError("讲稿未就绪，无法核对前三秒。") }
            do {
                var observation = ""
                if wantsReview,
                   ClassroomDirector.reviewDraft(project,excerpt:excerpt,reason:"") != nil {
                    status("正在分析所选片段的语气、动作和停顿")
                    do {
                        let result = try await MediaAssistant.review(project,media:model.media,source:true)
                        observation = String(format:"%.1f 秒 · ",result.second) + result.reason
                        continuityEdits.append("选段观察：" + observation)
                        sourceChecked = result.issue != "待确认" && result.issue != "原意"
                    } catch {
                        try Task.checkCancellation()
                        warnings.append("选段音视频理解不可用，已继续按原声时间码与讲稿剪辑：" + error.localizedDescription)
                    }
                }
                let directed = try await ClassroomDirector.edit(project,excerpt:excerpt,script:script,route:headlineRoute,
                                                             observation:observation,status:status)
                project = directed.project
                if wantsReview {
                    project.courseSelection?.markReview(.pending, issue:sourceChecked ? "成片音视频尚未复核" : "选段音视频未确认，请回听原声")
                } else { project.courseSelection?.markReview(.transcript) }
                let sectionCount = project.clips.filter { $0.kind == .video }.count
                if sectionCount > 1 { continuityEdits.append("已按原顺序组合 \(sectionCount) 段同步原声") }
                focus = directed.focus
                checkedWords = HeadlinePlan.transcript(directed.lines)
                continuityEdits.append("第 \(directed.attempt) 轮复审通过，前三秒「\(directed.focus.opening)」，主线「\(directed.focus.subject)」，收获「\(directed.gain)」")
            } catch let refusal as ClassroomDirector.NeedsReview {
                try Task.checkCancellation()
                guard let original = ClassroomDirector.reviewDraft(project,excerpt:excerpt,reason:refusal.reason) else {
                    throw refusal
                }
                project = original
                pendingReview = refusal.reason
                status("正在保留原选段和同步字幕，供你继续剪辑")
            }
        }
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
        var localCaptions: Transcript?
        if let story {
            guard let excerpt, base.clips.isEmpty, let script = model.media.transcript(excerpt.assetID),
                  story == CourseStoryPlan.propose(excerpt, transcript:script, fps:base.fps) else {
                throw MCPToolError("转写与方案不一致，请重新核对选段。")
            }
            if !repair.empty {
                guard !omitted(["字幕"]), project.captionFixes?[story.source]?.isEmpty != false,
                      let corrected = story.repaired(repair,in:script) else {
                    throw MCPToolError("回答时间或原字幕已经变化，请重新复听后修正。")
                }
                localCaptions = corrected
                continuityEdits.append("仅试剪字幕已按复听修正回答，原声和原课讲稿不变")
            }
            warnings.append(story.warning)
            var corrections = project.captionFixes ?? [:]
            for mark in story.punctuation where corrections[story.source]?.contains(where: { $0.start == mark.start }) != true {
                corrections[story.source,default:[]].append(mark)
            }
            project.captionFixes = corrections
            if let fix = story.spellingFix, project.captionFixes?[story.source]?.contains(where:{ $0.start == fix.start }) != true {
                var fixes = project.captionFixes ?? [:]
                fixes[story.source,default:[]].append(fix)
                project.captionFixes = fixes
                continuityEdits.append("已按预览校正成语用字")
            }
        } else if focus == nil, pendingReview == nil, let excerpt, base.clips.isEmpty, let script = model.media.transcript(excerpt.assetID) {
            var proposal = project
            let edits = CourseContinuity.refine(&proposal, excerpt:excerpt, script:script, request:request)
            if !edits.isEmpty {
                warnings.append("首尾已保留，建议回听后决定是否调整。" + edits.joined(separator:"、"))
            }
        }
        if excerpt == nil, !["精确时间码", "严格按", "固定时长", "不要改切点"].contains(where: request.contains) {
            try await protectSpeechOpening(&project, model: model)
        }
        if !omitted(["字幕"]) {
            let learnedStyle = base.clips.isEmpty ? ClassroomDefaults.current?.style : nil
            var style = learnedStyle ?? PersonalLibrary.shared.defaultStyle ?? base.captions?.style ?? CaptionStyle.classroomDefault
            if style.fontName?.isEmpty != false { style.fontName = EditorTypeface.font(ofSize: style.size).fontName }
            project.addCaptions(speech, initialStyle: style)
            if let localCaptions, let story {
                var tracks = project.captions?.recognition ?? [:]
                tracks[story.source] = localCaptions
                project.captions?.recognition = tracks
            }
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
        if let checkedWords, !omitted(["字幕"]), HeadlinePlan.transcript(blocks) != checkedWords {
            throw MCPToolError("最终字幕发生变化，未应用未经复核的剪辑。")
        }
        if blocks.isEmpty && !omitted(["字幕"]) { warnings.append("本次未取得可显示的原声字幕") }
        try Task.checkCancellation()
        if let pendingReview {
            let duration = String(format:"%.1f",project.duration)
            let notice = "待复核草稿，保留原选段 \(duration) 秒、\(blocks.count) 条字幕。可直接调整时间线或撤销后重选。未自动添加标题和配乐。"
            return Outcome(project:project, summary:notice + pendingReview + warnings.joined(separator:"。"))
        }
        let end = videos.map(\.end).max() ?? 0
        if !omitted(["标题", "封面"]), let first = videos.first {
            status("正在生成课堂封面和固定标题")
            let tolerance = 1 / project.fps
            let fixedHeadings = coveringHeadings(in: project).filter { clip in
                base.clip(clip.id)?.text.string != clip.text.string || project.firstFrameCover == nil
            }
            // Local Magic may supply the requested heading as a short opening title.
            let opening = project.clips.filter { $0.kind == .text && base.clip($0.id) == nil &&
                !project.isLocked($0.trackID) && abs($0.start - first.start) <= tolerance }
            let heading = fixedHeadings.last ?? (project.firstFrameCover == nil && opening.count == 1 ? opening.first : nil)
            var clean = project
            if focus != nil {
                // Only model-supplied overlays on a new, directed timeline.
                let intro = opening.filter { $0.id == heading?.id || $0.text.string == proposedTitle }
                let proposals = Set((fixedHeadings + intro).filter { base.clip($0.id) == nil }.map(\.id))
                clean.clips.removeAll { proposals.contains($0.id) }
            } else if let heading {
                clean.clips.removeAll { $0.id == heading.id }
            }
            let previous = project.firstFrameCover
            let sameSelection = excerpt == nil || (excerpt?.assetID == base.courseSelection?.assetID && excerpt?.time == base.courseSelection?.time)
            let explicit = (approvedPick ? excerpt?.topic : nil) ?? story?.title ?? specifiedHeading(in: request)
            let keepTitle = protectsTitle(request)
            let original = (keepTitle || (focus == nil && sameSelection)) ? base.firstFrameCover?.title : nil
            let empty = HeadlinePlan.key(original ?? "").isEmpty
            var decision: HeadlinePlan.Decision?
            if explicit == nil && !keepTitle && (proposedTitle != nil || empty || !sameSelection || base.clips.isEmpty) {
                let words = checkedWords ?? HeadlinePlan.transcript(blocks)
                let proposal = proposedTitle ?? heading?.text.string ?? (focus == nil ? excerpt?.topic : nil)
                let seed = proposal.flatMap { focus?.supports($0,evidence:words) == false ? nil : $0 }
                decision = try await HeadlinePlan.resolve(words, proposal:seed,
                                                          previous:original, route:headlineRoute, focus:focus, progress:status)
                if let notice = decision?.notice { warnings.append(notice) }
            }
            try Task.checkCancellation()
            let title = (explicit ?? decision?.title ?? original ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            // The AI's draft may already have a proposed text clip or cover. It
            // must not be visible when the final review rejects that proposal.
            if focus != nil || (decision?.provisional == true && title.isEmpty) {
                project = clean
                project.firstFrameCover = nil
                project.pendingHeadline = nil
            }
            let reference = base.firstFrameCover?.titleStyle
            let style = reference?.fixedClassroomHeading == true ? reference! : CoverTitleStyle.classroomDefault
            if !title.isEmpty {
                let needsCover = focus != nil || !sameSelection || previous == nil || previous?.title != title ||
                    previous?.classroomPlate == nil || previous?.titleStyle != style
                if needsCover {
                    let time = first.start + (story == nil ? 0 : min(1.5,first.duration/2))
                    var rendered = await FirstFrameCover.classroom(for:clean,title:title,at:time,model:model,style:style)
                    try Task.checkCancellation()
                    if focus == nil, sameSelection, rendered == nil || rendered?.usesLiveFirstFrame == true,
                       let restored = base.firstFrameCover?.replacingClassroomTitle(title) { rendered = restored }
                    if let rendered {
                        if rendered.usesLiveFirstFrame == true { warnings.append("未取得封面静帧，标题已叠加在原视频上") }
                        project.firstFrameCover = rendered
                        project.pendingHeadline = nil
                    } else {
                        warnings.append("已取得标题《" + title + "》，封面取帧失败，请检查原视频后重试")
                    }
                }
                if project.firstFrameCover?.title == title, project.firstFrameCover?.classroomPlate != nil {
                    if let heading { project.clips.removeAll { $0.id == heading.id } }
                    if let plan = decision?.plan, !plan.picks.isEmpty {
                        project.firstFrameCover?.headlinePlan = plan
                        project.firstFrameCover?.headlineReview = nil
                    } else if decision?.provisional == true {
                        project.firstFrameCover?.headlineReview = decision?.notice
                    } else if explicit == nil, sameSelection, title == original {
                        project.firstFrameCover?.headlineReview = base.firstFrameCover?.headlineReview
                        project.firstFrameCover?.headlinePlan = base.firstFrameCover?.headlinePlan
                    }
                }
            }
            if let decision, focus != nil || (title.isEmpty && decision.provisional) {
                let words = checkedWords ?? HeadlinePlan.transcript(blocks)
                let matched = decision.plan.flatMap { $0.source == words && $0.focus == focus ? $0 : nil }
                if let plan = matched, let best = plan.picks.first,
                   project.firstFrameCover?.headlinePlan == plan, project.firstFrameCover?.title == best.title {
                    continuityEdits.append("标题策划保留 \(plan.picks.count) 个达标标题")
                } else {
                    let plan = matched ?? HeadlinePlan(source:words,picks:[],generatedBy:headlineRoute.identity,focus:focus)
                    let notice = title.isEmpty ? decision.notice : nil
                    project.firstFrameCover = nil
                    project.pendingHeadline = .init(plan:plan,notice:notice ?? "封面未应用，请在「标题策划」中重新选择。")
                    continuityEdits.append("已保留剪辑，可预览并单独补标题")
                }
            }
        }
        alignOpening(&project, with: base)
        status("正在铺配乐和提示音")
        let library = PersonalLibrary.shared
        let cloud = SoundLibrary.shared
        var beds = library.recordings.filter(\.isNarrationMusic)
        var effects = library.recordings.filter { $0.group == "特效音" }
        let originalOnly = ["只要原声","只保留原声","仅保留原声","只用原声","仅用原声","纯原声"].contains(where: commands.contains)
        func containsRecording(_ choices: [PersonalLibrary.Recording]) -> Bool {
            project.clips.contains { c in
                guard c.kind == .audio, let asset = project.asset(c.assetID), asset.kind == .audio else { return false }
                let filename = URL(fileURLWithPath: asset.path).deletingPathExtension().lastPathComponent
                return choices.contains { asset.name == $0.name || filename == $0.name || filename == $0.id }
            }
        }
        let intent = ClassroomSound.Intent(request)
        effects.removeAll { intent.excludes($0.displayName) }
        let musicAllowed = !originalOnly && intent.allows(true)
        let effectsAllowed = !originalOnly && intent.allows(false)
        if cloud.configured && (musicAllowed || effectsAllowed) {
            status("正在核对云端声音库")
            await cloud.sync(force:true)
            try Task.checkCancellation()
        }
        let text = HeadlinePlan.transcript(blocks)
        let plan = project.headlinePlan
        let hint = plan?.source == text ? plan?.sound : nil
        let mood = hint?.mood ?? ClassroomSound.mood(text.isEmpty ? (excerpt?.text ?? request) : text)
        let voiceIDs = project.defaultCaptionTargets
        let narration = project.clips.filter { voiceIDs.contains($0.id) && $0.kind == .audio }
        let primary = narration.max { $0.duration < $1.duration }?.trackID
        let voiceTrack = !customMix && Set(narration.map(\.trackID)).count == 1 ? primary : nil
        let learned = ClassroomDefaults.current
        let works = recentWorks
        var newBed: UUID?
        if musicAllowed, end > 0, !containsRecording(beds) {
            let supplied = project.clips.contains { c in
                c.kind == .audio && project.asset(c.assetID)?.kind == .audio && c.duration >= min(8, end * 0.8)
            }
            if !supplied {
                let recent = works.map(\.bed)
                var ordered = ClassroomSound.beds(beds.map(\.name), request:request,mood:mood,
                    seed:text + (project.firstFrameCover?.title ?? request),recent:recent,favorite:learned?.bed)
                let namedCloud = cloud.items.contains { $0.music && intent.names($0.name) }
                let namedLocal = beds.contains { intent.names($0.displayName) }
                if namedCloud && !namedLocal { ordered = [] }
                if !namedLocal,
                   let chosen = await cloud.choose(music:true,style:mood,duration:end,recentKeys:recent,request:request,allowGeneration:!namedCloud) {
                    beds.append(chosen)
                    let named = intent.names(chosen.displayName)
                    let window = cloud.cooldown(for:chosen.id,style:mood)
                    if named { ordered = [chosen.id] }
                    else if cloud.recentlyUsed(chosen.id,in:recent,window:window),
                            ordered.contains(where:{ !recent.suffix(5).contains($0) }) { ordered.append(chosen.id) }
                    else { ordered.insert(chosen.id,at:0) }
                }
                for name in ordered {
                    try Task.checkCancellation()
                    guard let choice = beds.first(where:{ $0.name == name }),
                          let track = try? await asset(for:choice,in:&project,model:model),
                          track.duration >= 1 / project.fps else { continue }
                    let intro = !customMix && end >= 12 ? min(2,max(0.6,blocks.first?.end ?? 1.2)) : 0
                    newBed = add(track,to:&project,from:intro,until:end,gain:-18,loop:true)
                    if let newBed, !customMix {
                        let lines = blocks.map { ClassroomSound.Line(start:$0.start-intro,end:$0.end-intro,text:$0.text) }
                        let levels = ClassroomSound.envelope(lines,duration:end-intro)
                        for i in project.clips.indices where project.clips[i].trackID == newBed {
                            let clip = project.clips[i]
                            let offset = clip.start-intro
                            var knots = levels.filter { $0.time > offset && $0.time < offset+clip.duration }
                                .map { ClassroomSound.Level(time:$0.time-offset,db:$0.db) }
                            knots.insert(.init(time:0,db:ClassroomSound.attenuation(levels,at:offset)),at:0)
                            knots.append(.init(time:clip.duration,db:ClassroomSound.attenuation(levels,at:offset+clip.duration)))
                            project.clips[i].bedLevels = knots
                        }
                    }
                    if let newBed, let voiceTrack, let i = project.audioTracks.firstIndex(where:{ $0.id == newBed }) {
                        project.audioTracks[i].duckUnder = voiceTrack
                        project.audioTracks[i].duckDB = -5
                    }
                    if newBed != nil { break }
                }
                if newBed == nil { warnings.append("未找到可读取的指定配乐或口播曲目") }
            }
        }
        if !customMix {
            var voice = project
            voice.clips.removeAll { !voiceIDs.contains($0.id) }
            let mixes = project.clips.filter { c in
                c.kind == .audio && project.asset(c.assetID)?.kind == .audio && base.clip(c.id) == nil && !project.isLocked(c.trackID) &&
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
                        project.clips[index].gainDB = ClassroomSound.bedGain(voice:voiceLevel,music:music.lufs,
                            peak:music.truePeakDB,ducked:voiceTrack != nil && mix.trackID == newBed)
                    }
                }
            }
        }
        let suppliedAccent = project.clips.contains { c in
            c.kind == .audio && project.asset(c.assetID)?.kind == .audio && c.duration < min(8, end * 0.8)
                && c.trackID != newBed && !beds.contains { $0.name == project.asset(c.assetID)?.name }
        }
        if effectsAllowed, !suppliedAccent, !containsRecording(effects) {
            if let named = cloud.items.first(where:{ !$0.music && $0.name.count >= 2 && intent.names($0.name) }),
               let recording = try? await cloud.recording(named) { effects.insert(recording,at:0) }
            let named = effects.first { intent.names($0.displayName) }
            // Titles are reviewed line by line. A two-line subtitle still has one start time.
            let lines = blocks.flatMap { block in
                block.text.components(separatedBy:"\n").map { ClassroomSound.Line(start:block.start,end:block.end,text:$0) }
            }
            let previous = works.last?.accent
            let cues = ClassroomSound.cues(lines,duration:end,hint:hint,explicit:named?.id,lastEffect:previous)
            var usedEffects = Set<String>()
            for (offset,cue) in cues.enumerated() {
                try Task.checkCancellation()
                var selected = cue.effect
                if named == nil,
                   let sound = await cloud.choose(music:false,style:cue.purpose,duration:1,recentKeys:works.map(\.accent),
                                                  request:request,allowGeneration:offset == 0),
                   !usedEffects.contains(sound.id), previous != sound.id {
                    selected = sound.id
                    effects.append(sound)
                    usedEffects.insert(sound.id)
                }
                guard let choice = effects.first(where:{ $0.id == selected }),
                      let sound = try? await asset(for:choice,in:&project,model:model) else {
                    warnings.append("提示音文件无法读取")
                    continue
                }
                let boundary = lines.indices.contains(cue.index) ? lines[cue.index].start : 0
                let lead = cue.effect == "sweep" ? min(sound.duration,0.35) : 0.06
                let at = max(0,min(boundary-lead,end-sound.duration))
                add(sound,to:&project,from:at,until:end,gain:cue.gain,loop:false)
            }
        }
        try Task.checkCancellation()
        if wantsReview, focus != nil, let excerpt, UserDefaults.standard.bool(forKey:MediaAssistant.enabled) {
            let initial = project
            let initialBed = newBed
            for round in 1...2 {
                try Task.checkCancellation()
                status("第 \(round) 轮 · 正在渲染并复核成片画面和声音")
                do {
                    let verdict = try await MediaAssistant.review(project,media:model.media)
                    try Task.checkCancellation()
                    if verdict.issue == "通过" {
                        if sourceChecked { project.courseSelection?.markReview(.audiovisual) }
                        continuityEdits.append("第 \(round) 轮成片音视频抽检通过")
                        break
                    }
                    let detail = String(format:"%.1f 秒 · ",verdict.second) + verdict.issue + " · " + verdict.reason
                    if round == 1 {
                        if let track = newBed, !customMix, !beds.contains(where:{ intent.names($0.displayName) }),
                           verdict.issue == "配乐过响" || verdict.issue == "配乐不符" {
                            if verdict.issue == "配乐过响" {
                                for i in project.clips.indices where project.clips[i].trackID == track {
                                    project.clips[i].gainDB = max(-48,project.clips[i].gainDB-5)
                                }
                                continuityEdits.append("复审后配乐降低 5 dB")
                            } else {
                                project.clips.removeAll { $0.trackID == track }
                                newBed = nil
                                continuityEdits.append("复审后移除不合适的自动配乐，保留原声")
                            }
                            continue
                        }
                        if verdict.issue == "标题", !protectsTitle(request), specifiedHeading(in:request) == nil,
                           let cover = project.firstFrameCover, let plan = cover.headlinePlan,
                           let next = plan.picks.first(where:{ $0.title != cover.title }),
                           var updated = cover.replacingClassroomTitle(next.title) {
                            updated.headlinePlan = plan
                            project.firstFrameCover = updated
                            continuityEdits.append("复审后换用已核对原话的备选标题")
                            continue
                        }
                    }
                    if verdict.issue == "原意", let original = ClassroomDirector.reviewDraft(input,excerpt:excerpt,reason:detail) {
                        return Outcome(project:original,summary:"成片可能改变原意，已恢复原选段供复核。" + detail)
                    }
                    project.courseSelection?.markReview(.pending,issue:detail)
                    warnings.append(detail)
                    break
                } catch {
                    try Task.checkCancellation()
                    if round == 2 {
                        project = initial
                        newBed = initialBed
                        continuityEdits.removeLast()
                    }
                    project.courseSelection?.markReview(.pending, issue:round == 2 ? "复审中断，已恢复修片前草稿" : "成片音视频抽检未完成")
                    warnings.append("成片音视频抽检未完成：" + error.localizedDescription)
                    break
                }
            }
        }
        if project.courseSelection?.reviewPassed == false {
            warnings.append("待复核草稿，未标为已剪。" + (project.courseSelection?.reviewIssue ?? ""))
        }
        let audio = project.clips.filter { $0.kind == .audio }.compactMap { project.asset($0.assetID) }
        if (musicAllowed || effectsAllowed) && cloud.configured && !cloud.failure.isEmpty {
            warnings.append("云端声音未完全同步，已保留可用素材：" + cloud.failure)
        }
        let usedNames = Set(audio.map(\.name))
        let audibleItems = (beds + effects).filter { usedNames.contains($0.name) }.map(\.displayName)
        if excerpt != nil, base.clips.isEmpty {
            let findings = CourseContinuity.inspect(project,lines:blocks,transcript:model.media.transcript)
            if findings.contains(where:{ $0.issue == .context }) {
                warnings.append("开场可能缺少依据，请回讲稿试听上文再选段")
            }
            if findings.contains(where:{ $0.issue == .contrast || $0.issue == .payoff }) {
                warnings.append("片尾转折或标题回应待核，请回听末句和原课后文")
            }
            if findings.contains(where:{ $0.issue == .reference || $0.issue == .transition || $0.issue == .fragment }) {
                warnings.append("有指代或剪口需要回听，请查看审片时间点")
            }
        }
        var summary = project.firstFrameCover.map { "《" + $0.title + "》" } ?? "课堂剪辑"
        summary += String(format: "，%.1f 秒", project.duration) + "，\(blocks.count) 条字幕。"
        if !audibleItems.isEmpty { summary += "已铺入" + audibleItems.joined(separator: "、") + "。" }
        if newBed != nil {
            let named = beds.contains { intent.names($0.displayName) }
            summary += named ? "已使用指定配乐。" : "配乐依据：" + (hint == nil ? "本机分析" : "模型建议") + "·" + mood + "。"
        }
        if !continuityEdits.isEmpty { summary += continuityEdits.joined(separator: "；") + "。" }
        if !warnings.isEmpty {
            let notes = warnings.map { $0.trimmingCharacters(in: CharacterSet(charactersIn:"。；")) }
            summary += "待核对：" + notes.joined(separator: "；") + "。"
        }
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

    static func specifiedHeading(in request: String) -> String? {
        guard !assessmentOnly(request), !protectsTitle(request) else { return nil }
        let quoted = #"标题(?:文字)?(?:更?改为|改成|改为|换成|更新为|设为|设置为|为|用|叫|写成|写|是)?[：:\s]*[“「《"]([^”」》"]+)[”」》"]"#
        let unquoted = #"^\s*(?:请|帮我|只|把|将|这个|封面|主|\s)*标题(?:改成|改为|换成|更新为|设为|设置为)[：:\s]*([^“「《"\n]+)\s*$"#
        // Only numbered topic entries carry an implicit title. A prose command
        // before a timecode ("请帮我剪 00:20 到 01:30") is never a heading.
        let timed = #"^\s*\d+[.、）)]\s*([^\n]{2,60}?)\s+\d{1,2}:\d{2}"#
        for (text, pattern) in [(request, quoted), (withoutProtectedItems(request), unquoted), (request, timed)] {
            if let re = try? NSRegularExpression(pattern: pattern),
               let group = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(group.range(at: 1), in: text) {
                let title = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if pattern == timed, ["剪","请","帮我","截取","选取","保留","删除"].contains(where: title.contains) { return nil }
                if !title.isEmpty { return title }
            }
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

    @discardableResult
    private static func add(_ asset: MediaAsset, to p: inout Project, from start: Double, until end: Double, gain: Double, loop: Bool) -> UUID? {
        guard end > start, asset.duration >= 1 / p.fps else { return nil }
        let used = Set(p.clips.map(\.trackID))
        let track = p.audioTracks.first { !used.contains($0.id) && !$0.locked && !$0.muted && !$0.hidden && $0.duckUnder == nil && $0.gainDB == 0 }?.id ?? p.addTrack(.audio)
        var cursor = start
        repeat {
            let length = min(end - cursor, asset.duration)
            var clip = Clip(trackID: track, kind: .audio, assetID: asset.id, start: cursor, duration: length)
            clip.gainDB = gain
            if loop { clip.fadeIn = min(0.5, length/4); clip.fadeOut = min(0.8, length/4) }
            else { clip.fadeIn = min(0.006,length/4); clip.fadeOut = min(0.06,length/4) }
            p.clips.append(clip)
            cursor += length
        } while loop && end - cursor >= 1 / p.fps
        return track
    }
}
