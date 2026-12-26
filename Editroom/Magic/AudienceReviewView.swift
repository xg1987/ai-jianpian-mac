import SwiftUI

extension AudienceReview {
    init(project: Project, captions: [CaptionBlock], transcript: (UUID) -> Transcript?) {
        let visible = captions.filter { block in
            guard block.start.isFinite, block.start >= 0, block.start < project.duration,
                  block.text.contains(where:{ $0.isLetter || $0.isNumber }) else { return false }
            if let pass = block.passID {
                return project.savedCaptionTracks?.first(where:{ $0.id == pass })?.track.hidden == false
            }
            return project.captions?.hidden == false
        }
        // A retained caption pass is often a second copy of the same speech.
        let row = visible.map(\.row).min()
        let spoken = visible.filter { $0.row == row }
        let lines = spoken.map { Line(time:$0.start,text:$0.text) }
        let title = project.firstFrameCover?.title ?? ""
        var following = ""
        if !title.isEmpty, let last = spoken.last, last.passID == nil,
           let clip = project.captionedClips.max(by:{ $0.end < $1.end }),
           clip.assetID == last.assetID, let id = clip.assetID,
           let track = project.track(clip.trackID), project.isAudible(track),
           abs(clip.end - last.end) < 2, project.duration - clip.end < 2,
           let script = project.captions?.recognition?[id] ?? transcript(id) {
            let end = clip.sourceStart + clip.sourceLength
            following = script.words.lazy.filter { $0.start >= end && $0.start < end + 6 }
                .prefix(45).map(\.text).joined()
        }
        // Reusing a teaser may change caption boundaries and corrected characters.
        // Compare the actual source ranges before falling back to a text match.
        var repeatedSource: Int?
        if let first = spoken.first, first.start < 3, first.passID == nil,
           let opening = project.clip(first.clipID), opening.kind == .audio, opening.playsSource,
           let track = project.track(opening.trackID), project.isAudible(track) {
            let start = opening.sourceTime(at:first.start)
            let end = opening.sourceTime(at:min(opening.end,first.start + 5))
            for clip in project.captionedClips.sorted(by:{ $0.start < $1.start })
                where clip.id != opening.id && clip.assetID == first.assetID {
                guard let track = project.track(clip.trackID), project.isAudible(track),
                      clip.sourceStart <= start + 0.2,
                      min(end,clip.sourceStart + clip.sourceLength) - max(start,clip.sourceStart) >= 1.8 else { continue }
                let position = clip.start + clip.timelineSpan(from:clip.sourceStart,to:max(start,clip.sourceStart))
                guard position >= 10, let index = spoken.firstIndex(where:{
                    $0.assetID == first.assetID && $0.end > position && $0.start < position + 0.6
                }) else { continue }
                repeatedSource = index
                break
            }
        }
        self.init(title:title, lines:lines, following:following, repeatedSource:repeatedSource)
    }
}

struct AudienceReviewView: View {
    let report: AudienceReview?
    let running: Bool
    let go: (Double) -> Void
    @State private var viewer = AudienceReview.Viewer.owner

    var body: some View {
        if let report, !report.lines.isEmpty {
            Picker("代入观众",selection:$viewer) {
                ForEach(AudienceReview.Viewer.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            Text("模拟初看体验 · 非平台数据 · 点原句定位")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if let response = report.responses[viewer] {
                        Text(viewer.interest + " · " + (response.usedAI
                            ? "\(report.aiSource ?? "AI") 抽读 \(report.samples.count)/\(report.lines.count) 条字幕"
                            : (running ? "字幕初查，等待语义复核" : "仅字幕初查，未取得有效 AI 判断")))
                            .font(.caption).foregroundStyle(.secondary)
                        card("可能划走", response.leaving, color:.orange, empty:"暂未找到明确的划走风险。")
                        card("愿意继续听", response.staying, color:.teal, empty:"没有找到明确的继续观看理由。")
                        card(response.wouldShare.map { $0 ? "愿意转发" : "暂不转发" } ?? "转发意愿",
                             response.sharing, color:.blue, empty:"依据不足，暂不判断。")
                    }
                    if !report.checks.isEmpty {
                        Divider()
                        Text("剪辑复核 · 四种视角共用").bold()
                        ForEach(report.checks.indices,id:\.self) { i in point(report.checks[i]) }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.trailing,6)
            }.id(viewer)
        } else {
            Text(report == nil && running ? "正在读取成片字幕…" : "没有可用的成片字幕。请先生成或显示字幕，再重新审片。")
                .foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }

    private func card(_ title: String, _ item: AudienceReview.Moment?, color: Color, empty: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).bold().foregroundStyle(color)
            if let item { point(item) }
            else { Text(empty).foregroundStyle(.secondary) }
        }
    }

    private func point(_ item:AudienceReview.Moment) -> some View {
        Button { go(item.line.time) } label: {
            VStack(alignment:.leading,spacing:4) {
                HStack(alignment:.firstTextBaseline,spacing:7) {
                    Image(systemName:"scope").accessibilityHidden(true)
                    Text(String(format:"%02d:%02d",Int(item.line.time)/60,Int(item.line.time)%60))
                        .monospacedDigit().foregroundStyle(.orange)
                    Text("「\(item.line.text)」").bold()
                }
                Text(item.reason)
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
            .padding(9).frame(maxWidth:.infinity,alignment:.leading)
            .background(.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help("定位到成片中的这句话")
    }
}
