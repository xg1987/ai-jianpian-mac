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
    @State private var approved = false
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text(String(format:"补入上文 %.1f 秒",original.time.lowerBound-expanded.time.lowerBound)).bold()
                    Spacer()
                    Button("还原选段",action:restore).trialTarget("还原选段")
                }
                Text("范围已扩大。底部“整段交给助手”使用整段内容，线上助手可能联网。")
                Button("试听新增上文") {
                    model.audition(asset,from:expanded.time.lowerBound,to:original.time.lowerBound)
                }
                DisclosureGroup("查看新增转写") {
                    Text(String(expanded.text.dropLast(original.text.count))).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true)
                }
                    .foregroundStyle(Theme.textDim)
                Divider()
                Picker("策划方向",selection:$intent) {
                    Text("涨粉").tag(0)
                    Text("引流").tag(1)
                }.pickerStyle(.segmented).trialTarget("方向")
                Text(intent == 0 ? "先交代谁在做选择，用真实回应说明收获。发布后看关注转化与前十秒留存。" :
                     "核对目标人群、能提供的帮助与真实下一步。未确认承接方式，试剪不会添加联系方式或承诺。")
                if let story {
                    Text(String(format:"本机问答试剪 · %.1f 秒",story.duration)).font(.headline)
                    Text(story.title.replacingOccurrences(of:"\n",with:" ／ ")).bold()
                    Text("标题为建议。以下为原始转写，未核说话人。只会保留列出的三段原声。")
                    ForEach(story.parts.indices,id:\.self) { i in
                        let part = story.parts[i]
                        if i > 0 {
                            let from = story.parts[i-1].end
                            Button(String(format:"回听跳过的 %.1f 秒",part.start-from)) {
                                model.audition(asset,from:from,to:part.start)
                            }.foregroundStyle(Theme.accent)
                        }
                        HStack {
                            Button(["试听问题","试听回答","试听结果"][i]) {
                                model.audition(asset,from:part.start,to:part.end)
                                heard.insert(i)
                            }.trialTarget(["试听问题","试听回答","试听结果"][i])
                            Text(CourseReadingDocument.clock(part.start)+" – "+CourseReadingDocument.clock(part.end)).monospacedDigit()
                        }
                        Text(part.text).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                    }
                    if story.spellingFix != nil { Text("仅在试剪字幕中将“剑走偏峰”校正为“剑走偏锋”。") }
                    Text(story.warning).foregroundStyle(Theme.accent)
                    Text("逐段试听后可生成原声试剪，确认前不会改动时间线。").foregroundStyle(Theme.textDim)
                    Toggle("已核对原声和指代，按这三段试剪",isOn:$approved).trialTarget("已核对原声")
                    Button("本机试剪三段原声") {
                        guard model.project.readingSource?.id == asset.id,
                              let script = model.media.transcript(asset.id),
                              story == CourseStoryPlan.propose(expanded,transcript:script,fps:model.project.fps)
                        else { failed = true; return }
                        model.prepareCourseEdit(expanded)
                        ClassroomCut.startExcerpt(expanded,request:"按预览剪成短片，只保留原声",model:model,story:story)
                    }
                    .disabled(!approved || heard.count < 3 || MagicState.shared.busy || MagicAgent.shared.running)
                    .trialTarget("本机试剪三段原声")
                    .help("先逐段试听，再确认试剪。生成后可以撤销。")
                    if failed { Text("原声或选段有变化，未剪辑。请还原后重新选择。") }
                } else {
                    Text("未找到足够明确的问题、回答与同题结论。请回听上文和末句，重新选段。未自动拼接。").foregroundStyle(Theme.accent)
                }
            }
            .frame(maxWidth:.infinity,alignment:.leading).padding(14)
        }.font(.system(size:13)).foregroundStyle(Theme.text)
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
