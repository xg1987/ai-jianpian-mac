import AVFoundation
import SwiftUI

struct TimelineToolbar: View {
    @ObservedObject var model: EditorModel
    @State private var sheet: ToolbarSheet?
    @State private var notice: String?
    @State private var scanning = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tools
            ScrollView(.horizontal, showsIndicators: true) { tools }
        }
        .padding(.horizontal, 8).frame(height: 44)
        .background(Theme.panel).panelTopLight()
        .sheet(item: $sheet) { item in
            switch item {
            case .speech: SpeechToolsPanel(model: model).frame(width: 330, height: 290)
                    .overlay(alignment: .topTrailing) { Button("关闭") { sheet = nil }.padding(8) }
            case .record: TimelineRecording(model: model)
            case .crop(let clip): TimelineRangeEditor(model: model, clip: clip, crop: true)
            case .slip(let clip): TimelineRangeEditor(model: model, clip: clip, crop: false)
            }
        }
        .alert("时间线", isPresented: Binding(get: {notice != nil}, set: { if !$0 {notice=nil} })) {
            Button("好") { notice = nil }
        } message: { Text(notice ?? "") }
    }

    private var tools: some View {
        HStack(spacing: 3) {
            modeMenu
            Divider().frame(height: 16)
            button("撤销","arrow.uturn.backward",model.canUndo) { model.requestUndo() }
            button("重做","arrow.uturn.forward",model.canRedo) { model.redo() }
            CutControlGroup(model: model, clock: model.clock)
            button("删除所选片段","trash",!model.selection.isEmpty || !model.captionSelection.isEmpty) { model.deleteSelection() }
            button("分离音频","rectangle.split.1x2",model.selectionIsLinked) { model.detachAudio() }
            if let c=model.toolbarClip {
                if c.kind == .video || c.kind == .audio {
                    button("踩点","waveform.path.ecg",model.media.waveform(c) != nil) {
                        let n=model.markBeats(c)
                        notice = n>0 ? "已添加节拍标记，共 \(n) 个。" : "当前片段未检测到新的清晰节拍。"
                    }
                }
                button("添加标记","bookmark") { model.addMarker() }
                if c.kind == .video {
                    button("定格","pause.rectangle",model.canFreezeFrame) { model.freezeFrame() }
                    button("倒放","backward.end",model.canReverse) { model.reverseSelection() }
                }
                if c.isTransformable {
                    button("镜像","arrow.left.and.right.righttriangle.left.righttriangle.right") { model.setFraming(c.id) { $0.mirror.toggle() } }
                    button("旋转","rotate.right") { model.setFraming(c.id) { $0.turns = ($0.turns + 1) % 4 } }
                    button("裁剪画面","crop") { sheet = .crop(c) }
                }
                if c.kind == .video {
                    button("重选时段","timeline.selection",!c.isFreeze && !c.isRamped) { sheet = .slip(c) }
                }
            } else {
                button("添加标记","bookmark") { model.addMarker() }
            }
            button("智能剪口播","captions.bubble") { sheet = .speech }
            if let c=model.toolbarClip,c.kind == .video {
                button(scanning ? "正在检测镜头" : "智能镜头分割","scissors.badge.ellipsis",!scanning && !c.isFreeze) {
                    scanning=true
                    Task {
                        defer { scanning=false }
                        do {
                            let n=try await model.splitShots(c)
                            notice = n>0 ? "已按镜头切换分为 \(n+1) 段。" : "当前片段没有可分割的镜头切换。"
                        } catch { notice = error.localizedDescription }
                    }
                }
            }
            if model.project.inPoint != nil || model.project.outPoint != nil { RangeReadout(model: model) }
            Spacer(minLength: 12)
            button("录音","mic") { sheet = .record }
            Divider().frame(height:16)
            toggle("主轨磁吸","arrow.right.to.line.compact",model.mainMagnet) { model.mainMagnet.toggle() }
            toggle("自动吸附","arrow.right.and.line.vertical.and.arrow.left",model.snapping) { model.snapping.toggle() }
            toggle("主轨联动","link",model.followMain) { model.followMain.toggle() }
            Menu {
                ForEach(MainFollowCategory.allCases, id: \.self) { category in
                    Toggle(category.rawValue, isOn: Binding(get: { model.followCategories.contains(category) }, set: { enabled in
                        if enabled { model.followCategories.insert(category) } else { model.followCategories.remove(category) }
                    }))
                }
                Divider()
                Toggle("相邻片段边缘联动",isOn:$model.sticky)
                Toggle("显示缩略图",isOn:$model.thumbnails)
                Toggle("悬停预览",isOn:$model.skimming)
                Toggle("拖动时试听",isOn:$model.audioScrub)
            } label: { EditorToolSymbol(name: "slider.horizontal.3") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("时间线设置").editorToolHint("时间线设置")
            toggle("预览轴","play.rectangle",model.skimming) { model.skimming.toggle() }
            TimelineZoomTools(model: model, view: model.view)
        }
    }

    private var modeMenu: some View {
        Menu {
            ForEach(ToolChoice.allCases,id: \.self) { option in
                Button { model.tool=option.tool } label: {
                    if model.tool == option.tool { Label(option.rawValue,systemImage:"checkmark") }
                    else { Text(option.rawValue) }
                }
            }
        } label: { EditorToolSymbol(name: ToolChoice.allCases.first { $0.tool == model.tool }?.icon ?? "cursorarrow") }
        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("选择工具").editorToolHint("选择工具")
    }

    private func button(_ label:String,_ icon:String,_ enabled:Bool=true,_ action:@escaping () -> Void) -> some View {
        EditorToolIconButton(label: label, symbol: icon, action: action).disabled(!enabled)
    }

    private func toggle(_ label:String,_ icon:String,_ on:Bool,_ action:@escaping () -> Void) -> some View {
        EditorToolIconButton(label: label, symbol: icon, active: on, action: action)
            .accessibilityValue(on ? "开启" : "关闭")
    }
}

enum EditorToolIconMetrics {
    static let glyph: CGFloat = 20
    static let target: CGFloat = 34
}

struct EditorToolSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .resizable().scaledToFit()
            .fontWeight(.light)
            .frame(width: EditorToolIconMetrics.glyph, height: EditorToolIconMetrics.glyph)
    }
}

struct EditorToolIconButton: View {
    let label: String
    let symbol: String
    var active = false
    var trailingHint = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            EditorToolSymbol(name: symbol)
                .foregroundStyle(active ? Theme.accent : Theme.text.opacity(hovering ? 1 : 0.86))
                .frame(width: EditorToolIconMetrics.target, height: EditorToolIconMetrics.target)
                .background(active || hovering ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .editorToolHint(label, trailing: trailingHint)
    }
}

private enum ToolChoice:String, CaseIterable {
    case select="选择",cut="分割工具",before="向左全选",after="向右全选"
    var tool: Tool { switch self { case .select: .move; case .cut: .cut; case .before: .selectBefore; case .after: .selectAfter } }
    var icon:String { switch self { case .select:"cursorarrow";case .cut:"scissors";case .before:"arrow.left.to.line";case .after:"arrow.right.to.line" } }
}
private enum CutControl:String { case split="分割", left="向左裁剪", right="向右裁剪" }
private struct CutControlGroup: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var clock: Clock

    var body: some View {
        HStack(spacing: 3) {
            ForEach([CutControl.split, .left, .right], id: \.self) { operation in
                Button {
                    if operation == .split { model.splitAtPlayhead() }
                    else { model.toolbarTrim(head: operation == .left) }
                } label: {
                    CutGlyph(operation: operation)
                        .frame(width: EditorToolIconMetrics.glyph, height: EditorToolIconMetrics.glyph)
                        .frame(width: EditorToolIconMetrics.target, height: EditorToolIconMetrics.target)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.text.opacity(0.86))
                .accessibilityLabel(operation.rawValue)
                .editorToolHint(operation == .split && !model.canSplitAtPlayhead ? "分割（请先点选片段或字幕）" : operation.rawValue)
                .disabled(operation == .split ? !model.canSplitAtPlayhead : !model.canToolbarTrim(head: operation == .left))
            }
        }
    }
}

private struct CutGlyph: View {
    let operation: CutControl

    var body: some View {
        Canvas { context, size in
            // Opposed trim edges follow the original editor. Dots mark the discarded side.
            let unit = min(size.width, size.height) / 22
            context.scaleBy(x: unit, y: unit)
            let stroke = StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
            for left in [true, false] {
                let edge: CGFloat = left ? 8 : 14
                let lip: CGFloat = left ? 3.5 : 18.5
                if (left && operation == .left) || (!left && operation == .right) {
                    for y in [3, 7, 11, 15, 19] {
                        let dot = CGRect(x: edge - 0.8, y: CGFloat(y) - 0.8, width: 1.6, height: 1.6)
                        context.fill(Path(ellipseIn: dot), with: .foreground)
                    }
                } else {
                    var bracket = Path()
                    bracket.move(to: CGPoint(x: lip, y: 2))
                    bracket.addLine(to: CGPoint(x: edge, y: 2))
                    bracket.addLine(to: CGPoint(x: edge, y: 20))
                    bracket.addLine(to: CGPoint(x: lip, y: 20))
                    context.stroke(bracket, with: .foreground, style: stroke)
                }
            }
        }
    }
}

private enum ToolbarSheet:Identifiable {
    case crop(Clip),slip(Clip),speech,record
    var id:String { switch self { case .crop(let c):"crop"+c.id.uuidString;case .slip(let c):"slip"+c.id.uuidString;case .speech:"speech";case .record:"record" } }
}

private struct TimelineZoomTools:View {
    @ObservedObject var model:EditorModel
    @ObservedObject var view:TimelineViewState
    var body:some View {
        HStack(spacing:2) {
            control("适应时间线","arrow.left.and.right") { model.zoomToFit() }
            control("缩小时间线","minus.magnifyingglass") { model.zoom(by:1/1.3) }
            Slider(value:Binding(get:{log2(max(model.minPPS,view.pps))},set:{model.setZoom(pow(2,$0))}),
                   in:log2(model.minPPS)...log2(max(model.minPPS,TimelineViewState.maxPPS))).frame(width:70).accessibilityLabel("时间线缩放比例").editorToolHint("时间线缩放比例")
            EditorToolIconButton(label: "放大时间线", symbol: "plus.magnifyingglass", trailingHint: true) { model.zoom(by:1.3) }
        }
    }
    func control(_ label:String,_ icon:String,_ action:@escaping ()->Void)->some View {
        EditorToolIconButton(label: label, symbol: icon, action: action)
    }
}

private struct TimelineRangeEditor: View {
    @ObservedObject var model:EditorModel
    let clip:Clip
    let crop:Bool
    @Environment(\.dismiss) var dismiss
    @State private var framing:SourceFraming
    @State private var start:Double
    init(model:EditorModel,clip:Clip,crop:Bool) {
        self.model=model;self.clip=clip;self.crop=crop
        _framing=State(initialValue:clip.framing ?? SourceFraming())
        _start=State(initialValue:clip.sourceStart)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(crop ? "裁剪画面" : "重选时段").font(EditorTypeface.ui(size:17,weight:.semibold))
            if crop {
                edge("左侧",$framing.left,1-framing.right)
                edge("右侧",$framing.right,1-framing.left)
                edge("顶部",$framing.top,1-framing.bottom)
                edge("底部",$framing.bottom,1-framing.top)
            } else {
                let bounds=model.sourceRange(clip)
                Text(String(format:"素材入点　%.2f 秒",start))
                if bounds.upperBound>bounds.lowerBound { Slider(value:$start,in:bounds) }
                else { Text("当前片段已使用完整素材。") }
            }
            HStack { Spacer();Button("取消"){dismiss()};Button("应用"){
                if crop { model.setFraming(clip.id) { $0=framing } }
                else { model.slip(clip,to:start) };dismiss()
            }.keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width:350)
    }
    func edge(_ name:String,_ value:Binding<Double>,_ room:Double)->some View {
        HStack { Text(name);Slider(value:value,in:0...max(0.01,room-0.02));Text(String(format:"%.0f%%",value.wrappedValue*100)).frame(width:45) }
    }
}

private struct TimelineRecording:View {
    @ObservedObject var model:EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var recorder:AVAudioRecorder?
    @State private var asking=false
    @State private var cancelled=false
    @State private var problem:String?
    @State private var anchor=0.0
    var body:some View {
        VStack(spacing:15) {
            Text(recorder == nil ? "时间线录音" : "正在录音").font(EditorTypeface.ui(size:17,weight:.semibold))
            if let problem { Text(problem) }
            HStack {
                Button("取消"){ cancel();dismiss() }
                if let running=recorder {
                    Button("完成并加入时间线"){
                        running.stop()
                        let url=running.url,time=anchor
                        recorder=nil
                        model.importFiles([url],offerMatch:false) { assets in
                            guard let a=assets.first else { return }
                            let track=model.project.freeTrack(.audio,start:time,duration:a.duration) ?? TrackToken.newAudio
                            model.insert([Clip(trackID:track,kind:.audio,assetID:a.id,start:time,duration:a.duration)])
                        }
                        dismiss()
                    }
                } else { Button("开始录音"){ Task { await begin() } }.disabled(asking) }
            }
        }.padding(24).onDisappear { cancel() }
    }
    private func cancel() { cancelled=true;recorder?.stop();recorder?.deleteRecording();recorder=nil }
    @MainActor private func begin() async {
        asking=true;defer { asking=false }
        guard await AVCaptureDevice.requestAccess(for:.audio) else { problem="请在系统设置的麦克风权限中允许录音。";return }
        guard !cancelled else { return }
        do {
            let dir=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("AIJianpianMac/录音")
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let file=dir.appendingPathComponent("录音-"+UUID().uuidString+".m4a")
            let r=try AVAudioRecorder(url:file,settings:[AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:44100,AVNumberOfChannelsKey:1])
            anchor=model.playhead
            guard r.record() else { throw CocoaError(.fileWriteUnknown) }
            recorder=r
        } catch { problem="无法开始录音。"+error.localizedDescription }
    }
}
