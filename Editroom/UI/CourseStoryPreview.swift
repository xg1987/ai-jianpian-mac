import SwiftUI

struct CourseStoryPreview: View {
    @ObservedObject var model: EditorModel
    let asset: MediaAsset
    let original: CourseExcerpt
    let expanded: CourseExcerpt
    let story: CourseStoryPlan?
    let restore: () -> Void
    @State private var intent = 0
    @State private var heard = Set<Int>()
    @State private var pending: (id:UUID, index:Int)?
    @State private var edit = CourseStoryPlan.Repair()
    @State private var approved = false
    @State private var failed = false

    private func listen(_ label:String, _ key:String, index:Int, from:Double, to:Double) -> some View {
        Button(label) {
            let token = UUID()
            approved = false
            heard.remove(index)
            pending = (token,index)
            model.audition(asset,from:from,to:to,review:token)
        }.trialTarget(key)
        .overlay(alignment:.topTrailing) {
            if heard.contains(index) {
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.green).offset(x:7,y:-6)
            }
        }
    }

    @ViewBuilder private func replyEditor(_ plan: CourseStoryPlan) -> some View {
        let word = plan.answerWord
        listen("复听轻声回答","轻声",index:5,from:plan.closeUp.lowerBound,to:plan.closeUp.upperBound)
        if word.end-word.start >= 0.6 {
            Text(String(format:"“%@”首字占 %.2f 秒，可能漏字或标早。仅按听清的原声修改，留空且不延后即保留原字幕。",plan.answerLabel,word.end-word.start))
            HStack {
                TextField("补字（1–2 字）",text:$edit.prefix).frame(width:118).trialTarget("补字")
                Button("−") { edit.delay = max(0,(edit.delay*10).rounded()-1)/10 }.disabled(edit.delay == 0)
                Text(String(format:"首字延后 %.1f 秒",edit.delay)).monospacedDigit()
                Button("+") { edit.delay = ((edit.delay*10).rounded()+1)/10 }
                    .disabled(((edit.delay*10).rounded()+1)/10 > min(3,word.end-word.start-0.10)).trialTarget("延后")
                Button("重置") { edit = .init() }.trialTarget("重置")
            }
            if !plan.valid(edit) {
                Text("仅限一至两个汉字或留空，延后至少半秒，须留足首字时长。").foregroundStyle(.orange)
            } else if !edit.empty {
                Text("试剪字幕预览  " + (edit.prefix.isEmpty ? "" : edit.prefix+"。") + plan.answerLabel + "  ·  不改原声和原课讲稿")
            }
        }
    }

    @ViewBuilder private func leads(_ plan:CourseStoryPlan) -> some View {
        Text("引流方案 · 课堂案例拆解 · 未生成").font(.headline)
        Text("面向希望了解判断过程的家长。先提出选择，再展示孩子的回答、家长如何倾听，最后回到实际选择。")
        Text("建议标题  "+String(plan.title.prefix(while:{$0 != "\n"}))+"家长如何听孩子说")
        let outline = plan.parts.prefix(2) + [plan.bridge,plan.parts.last].compactMap { $0 }
        ForEach(Array(outline),id:\.start) { part in
            Button("回听 "+CourseReadingDocument.clock(part.start)+" – "+CourseReadingDocument.clock(part.end)) {
                model.audition(asset,from:part.start,to:part.end)
            }.trialTarget(part == plan.bridge ? "家长段" : "引流"+String(part.start))
            Text(part.text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
        }
        Text(plan.bridge == nil ? "缺少可核验的家长回应，请先选取原话。" : "家长段是待核原始转写。需复听专业术语、句首和指代，不能据此断言因果。")
        Text("尚未确认能提供的帮助、承接入口和授权文案。暂不拼接、不加联系方式。发布后可统计有效咨询。").foregroundStyle(Theme.accent)
    }

    private func audience(_ story:CourseStoryPlan) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(String(format:"涨粉方案 · 原声试剪 %.1f 秒",story.duration)).font(.headline)
            Text(story.title.replacingOccurrences(of:"\n",with:" ／ ")).bold()
            Text("面向有相似选择困惑的家长。用孩子的回答和实际反应回应开头。发布后观察前十秒留存和新增关注。")
            Text("以下为原始转写，未核说话人。仅保留列出的三段原声。")
            ForEach(story.parts.indices,id:\.self) { i in
                let part = story.parts[i]
                if i > 0 {
                    let from = story.parts[i-1].end
                    let gap = part.start-from
                    listen((gap >= 30 ? "长跳剪 · " : "")+String(format:"回听跳过的 %.1f 秒",gap),
                           "跳剪\(i)",index:i+2,from:from,to:part.start)
                        .foregroundStyle(Theme.accent)
                }
                if i > 0 {
                    let omitted = story.omittedText(before:i)
                    DisclosureGroup("查看省略的转写") {
                        Text(omitted.isEmpty ? "没有对应转写，仍可能有轻声回答，请听原声。" : omitted)
                            .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                    }.foregroundStyle(Theme.textDim)
                }
                HStack {
                    let label = ["试听问题","试听回答","试听结果"][i]
                    listen(label,label,index:i,from:part.start,to:part.end)
                    Text(CourseReadingDocument.clock(part.start)+" – "+CourseReadingDocument.clock(part.end)).monospacedDigit()
                }
                Text(part.text).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                if i == 1 { replyEditor(story) }
            }
            if story.spellingFix != nil { Text("仅在试剪字幕中将“剑走偏峰”校正为“剑走偏锋”。") }
            Text("原声播完 \(heard.count)/6。\(story.warning)。若换人或语义不明，请还原重选。").foregroundStyle(Theme.accent)
            Toggle("已人工复听，确认对象一致、转折完整、字幕和结论准确",isOn:$approved)
                .disabled(heard.count != 6 || !story.valid(edit)).trialTarget("已核对原声")
            if !model.project.clips.isEmpty {
                Text("当前已有剪辑，只可复听。请在空白原课副本中试剪，以保留现有时间线。").foregroundStyle(.orange)
            }
            Button("本机试剪三段原声") {
                guard model.project.readingSource?.id == asset.id,
                      let script = model.media.transcript(asset.id),
                      story == CourseStoryPlan.propose(expanded,transcript:script,fps:model.project.fps),
                      edit.empty || story.repaired(edit,in:script) != nil
                else { failed = true; return }
                model.prepareCourseEdit(expanded)
                ClassroomCut.startExcerpt(expanded,request:"按预览剪成短片，只保留原声",model:model,story:story,repair:edit)
            }
            .disabled(!model.project.clips.isEmpty || !approved || heard.count != 6 || !story.valid(edit) || MagicState.shared.busy || MagicAgent.shared.running)
            .trialTarget("本机试剪三段原声")
            if failed { Text("原声或选段有变化，未剪辑。请还原后重新选择。") }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    let extra = original.time.lowerBound-expanded.time.lowerBound
                    Text(extra > 0 ? String(format:"补入上文 %.1f 秒",extra) : "复核当前选段").bold()
                    Spacer()
                    Button("还原选段",action:restore).trialTarget("还原选段")
                }
                if expanded.time.lowerBound < original.time.lowerBound {
                    Button("试听新增上文") {
                        model.audition(asset,from:expanded.time.lowerBound,to:original.time.lowerBound)
                    }
                    DisclosureGroup("查看新增转写") {
                        Text(String(expanded.text.dropLast(original.text.count))).textSelection(.enabled)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
                Text("此处仅在本机预览。底部“整段交给助手”使用整段内容，线上助手可能联网。")
                Divider()
                Picker("策划方向",selection:$intent) {
                    Text("涨粉").tag(0)
                    Text("引流").tag(1)
                }.pickerStyle(.segmented).trialTarget("方向")
                if let story {
                    if intent == 0 { audience(story) } else { leads(story) }
                } else {
                    Text("问答、说话人或结论缺少可靠依据，未自动拼接。请回听前后句，检查换人、否定和转折后重选。").foregroundStyle(Theme.accent)
                }
            }
            .frame(maxWidth:.infinity,alignment:.leading).padding(14)
        }.font(.system(size:13)).foregroundStyle(Theme.text)
        .onChange(of:model.completedAudition) { _, token in
            guard let pending, token == pending.id else { return }
            heard.insert(pending.index)
            self.pending = nil
        }
        .onChange(of:edit) { _,_ in approved = false }
        .onChange(of:intent) { _,_ in
            approved = false
            pending = nil
            model.pause()
        }
    }
}

extension View {
    @ViewBuilder func trialTarget(_ name:String) -> some View {
        #if CONTINUITY_TEST
        background(MagicAnchor(key:name))
        #else
        self
        #endif
    }
}
