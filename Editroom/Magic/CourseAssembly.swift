import SwiftUI

/// Look up original sentences locally. Only the ranges checked by the reader enter the draft.
enum CourseAssembly {
    static func suggestions(for anchor:CourseExcerpt, in lines:[CourseReviewSentence]) -> [CourseExcerpt] {
        let terms = CourseClaim.terms(anchor.text)
        let focus = terms.intersection(CourseClaim.terms(anchor.topic ?? ""))
        guard terms.count >= 2 else { return [] }
        var candidates = [(Int,CourseExcerpt)]()
        for i in lines.indices {
            let line = lines[i]
            guard line.end < anchor.time.lowerBound - 2 || line.start > anchor.time.upperBound + 2,
                  !CourseContinuity.dependsOnSubject(line.text), !CourseContinuity.startsWithLink(line.text),
                  !CourseClaim.weakOpening(line.text) else { continue }
            let shared = CourseClaim.terms(line.text).intersection(terms)
            guard shared.count >= 2, focus.isEmpty || !shared.isDisjoint(with:focus) else { continue }
            for j in i...min(i+2,lines.count-1) {
                let end = lines[j].end
                guard end > line.start, end-line.start <= 45,
                      end < anchor.time.lowerBound - 2 || line.start > anchor.time.upperBound + 2 else { break }
                let body = lines[i...j].map(\.text).joined()
                let following = lines.dropFirst(j+1).prefix(2).map(\.text).joined()
                guard end-line.start >= 4, lines[j].text.last.map({ "。！.!".contains($0) }) == true,
                      !CourseContinuity.unresolved(body,following:following),
                      !CourseSelectionScore.missingTakeaway(body) else { continue }
                let rank = shared.count + 3*shared.intersection(focus).count
                candidates.append((rank,.init(assetID:anchor.assetID,time:line.start...end,text:body)))
                break
            }
        }
        var result = [CourseExcerpt]()
        for (_,part) in candidates.sorted(by:{ $0.0 > $1.0 }) {
            if !result.contains(where:{ $0.time.overlaps(part.time) }) { result.append(part) }
            if result.count == 6 { break }
        }
        return result.sorted { $0.time.lowerBound < $1.time.lowerBound }
    }

    @MainActor static func trial(base:Project, anchor:CourseExcerpt, additions:[CourseExcerpt], script:Transcript) -> Project? {
        let parts = ([anchor]+additions).sorted { $0.time.lowerBound < $1.time.lowerBound }
        guard base.clips.isEmpty, (2...4).contains(parts.count), base.fps.isFinite, base.fps > 0,
              let asset = base.asset(anchor.assetID), asset.kind == .video, asset.hasAudio,
              let video = base.videoTracks.first, let audio = base.audioTracks.first,
              !video.locked, !audio.locked, !video.hidden, base.isAudible(audio) else { return nil }
        var cursor = 0.0, previous = -1.0
        var clips = [Clip]()
        for part in parts {
            let start = floor(part.time.lowerBound*base.fps)/base.fps
            let end = min(floor(asset.duration*base.fps),ceil(part.time.upperBound*base.fps))/base.fps
            guard part.assetID == asset.id, start >= 0, start >= previous, end > start,
                  part.time.upperBound <= asset.duration + 0.001 else { return nil }
            let words = script.words.filter { $0.start >= start-0.001 && $0.end <= end+0.001 }
            guard let first = words.first, let last = words.last,
                  abs(first.start-part.time.lowerBound) < 0.01, abs(last.end-part.time.upperBound) < 0.01,
                  CourseClaim.normalized(words.map(\.text).joined()) == CourseClaim.normalized(part.text) else { return nil }
            let link = UUID()
            for track in [video,audio] {
                let kind:ClipKind = track.id == video.id ? .video : .audio
                clips.append(Clip(trackID:track.id,kind:kind,assetID:asset.id,start:cursor,duration:end-start,sourceStart:start,linkID:link))
            }
            previous = end
            cursor += end-start
        }
        guard cursor >= LessonLength.minimum, cursor <= LessonLength.maximum else { return nil }
        var scope = anchor
        scope.originalWindow = anchor.originalWindow ?? anchor.time
        scope.sections = parts.map(\.time)
        scope.markReview(.pending,issue:"跨段试剪，请逐处回听剪口，核对人物、条件、转折与原意。")
        var draft = base
        scope.install(clips,in:&draft)
        draft.addCaptions(draft.defaultCaptionTargets)
        let actual = ClassroomDirector.lines(draft,script:script,source:asset.id)
        guard scope.containsSpeech(in:draft),
              CourseClaim.normalized(HeadlinePlan.transcript(actual)) == CourseClaim.normalized(parts.map(\.text).joined()) else { return nil }
        return draft
    }
}

struct CourseAssemblyPanel: View {
    @ObservedObject var model:EditorModel
    let asset:MediaAsset
    let anchor:CourseExcerpt
    let choices:[CourseExcerpt]
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<Int>()
    @State private var warning = ""
    private var additions:[CourseExcerpt] { selected.sorted().map { choices[$0] } }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("整课同题试剪").font(.headline)
            Text("保留原选段，另选 1 至 3 段。按原课顺序拼接，仅生成本机待复核草稿。").foregroundStyle(.secondary)
            Text(anchor.timeLabel + "  " + anchor.text).lineLimit(3)
            Divider()
            if choices.isEmpty { Text("没有找到可独立试听的同题原句。") }
            ScrollView {
                ForEach(choices.indices,id:\.self) { i in
                    let part = choices[i]
                    HStack(alignment:.top) {
                        Toggle("",isOn:Binding(get:{ selected.contains(i) },set:{
                            if $0 { selected.insert(i) } else { selected.remove(i) }
                            warning = ""
                        })).labelsHidden().disabled(!selected.contains(i) && selected.count >= 3)
                        VStack(alignment:.leading) {
                            Text(part.timeLabel).monospacedDigit().foregroundStyle(.secondary)
                            Text(part.text).fixedSize(horizontal:false,vertical:true)
                        }
                        Spacer()
                        Button("听上下文") {
                            model.audition(asset,from:max(0,part.time.lowerBound-5),to:min(asset.duration,part.time.upperBound+5))
                        }
                    }.padding(.vertical,6)
                }
            }
            if !warning.isEmpty { Text(warning).foregroundStyle(.orange) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("按原声试剪") {
                    guard Workspace.shared.active === model, model.project.readingSource?.id == asset.id,
                          let script = model.media.transcript(asset.id),
                          let draft = CourseAssembly.trial(base:model.project,anchor:anchor,additions:additions,script:script) else {
                        warning = "请核对讲稿、原声和整句范围。合计需 20 至 300 秒，且时间线为空。"
                        return
                    }
                    model.pause()
                    model.returnToEditedPreview()
                    model.mutate(origin:.smartEdit) { $0 = draft }
                    model.courseExcerpt = nil
                    model.seek(to:0)
                    model.zoomToFit()
                    dismiss()
                    model.showsCourseTranscript = false
                    model.magicPlacement = .sidebar
                }.disabled(selected.isEmpty || !model.project.clips.isEmpty)
            }
        }.padding(20).frame(width:560,height:500)
    }
}
