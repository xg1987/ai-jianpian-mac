import SwiftUI

struct EditingLibrary: View {
    static let directoryFont = EditorTypeface.ui(size: 12, weight: .medium)
    @ObservedObject var model: EditorModel
    let section: EditingSection
    let directoryWidth: CGFloat
    let resizeDirectory: (CGFloat) -> Void
    @ObservedObject private var library = PersonalLibrary.shared
    @ObservedObject private var cloud = SoundLibrary.shared
    @State private var picked: String?
    @State private var folded: Set<String> = []
    @State private var fontChoice = ""
    @State private var cue = ""
    private typealias GroupEntry = (name: String, children: [String])
    private var groups: [GroupEntry] {
        switch section {
        case .media: return [("导入", ["素材", "子草稿"])]
        case .audio: return [("导入", ["项目音频"]), ("音乐库", ["口播配乐", "全部音乐", "已收藏音乐"]), ("音效库", ["全部音效", "已收藏音效"])]
        case .text: return [("新建文本", []), ("我的", ["我的标题", "字幕样式", "字体"])]
        case .captions: return [("智能识别", ["识别字幕"]), ("智能包装", ["重点字高亮"]), ("新建字幕", []), ("字幕模板", ["字幕样式"])]
        case .effects: return [("画面特效", [])]
        case .transitions: return [("转场效果", [])]
        }
    }
    private var active: String { picked ?? (section == .audio ? "口播配乐" : (groups.first?.children.first ?? groups.first?.name ?? "")) }
    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(groups, id: \.name) { group in
                        let selected = group.name == active || group.children.contains(active)
                        let open = picked == nil && folded.isEmpty ? selected : !folded.contains(group.name)
                        Button {
                            if group.children.isEmpty { picked = group.name }
                            else {
                                let wasOpen = open
                                if picked == nil && folded.isEmpty { folded = Set(groups.filter { !$0.children.contains(active) }.map(\.name)) }
                                if wasOpen && selected { folded.insert(group.name) }
                                else { folded.remove(group.name); picked = group.children.first }
                            }
                        } label: {
                            HStack {
                                Text(group.name)
                                Spacer(minLength: 1)
                                if !group.children.isEmpty { Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9)) }
                            }.padding(.horizontal, 8).frame(height: 32).background(Theme.raised, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                        }
                        if open {
                            ForEach(group.children, id: \.self) { child in
                                Button {
                                    if picked == nil && folded.isEmpty { folded = Set(groups.filter { !$0.children.contains(child) }.map(\.name)) }
                                    picked = child
                                } label: {
                                    Text(child).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 13)
                                        .frame(height: 28).foregroundStyle(child == active ? (section == .captions ? SpeechToolsPanel.accent : Theme.accent) : Theme.textDim)
                                        .background(child == active ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                                }
                            }
                        }
                    }
                }.buttonStyle(.plain).font(Self.directoryFont).padding(6)
            }.frame(width: directoryWidth)
            Splitter(vertical: true, onDrag: resizeDirectory)
            if section == .media && active == "素材" {
                LibraryView(model: model, media: model.media)
            } else if active == "识别字幕" {
                SpeechToolsPanel(model: model)
            } else if ["项目音频","新建文本","画面特效","转场效果"].contains(active) {
                SectionToolsPanel(model: model, section: section)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        detail
                    }.buttonStyle(LibraryActionButtonStyle()).font(Self.directoryFont).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }.frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Theme.panel)
        .onDisappear { library.stop() }
        .onChange(of: active) { _, _ in library.stop() }
        .alert("个人素材库", isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) { Button("好") {} } message: { Text(library.problem ?? "") }
    }

    private var selectedTitleIDs: Set<UUID> {
        Set(model.project.clips.filter {
            model.selection.contains($0.id) && $0.kind == .text && !model.project.isLocked($0.trackID)
        }.map(\.id))
    }

    private var captionFontTarget: Bool {
        model.project.captions != nil && (model.captionsFocused || !model.captionSelection.isEmpty)
    }

    private func applyFont(_ name: String) {
        let ids = selectedTitleIDs
        let captions = captionFontTarget
        guard captions || !ids.isEmpty else { return }
        model.mutate { project in
            for index in project.clips.indices where ids.contains(project.clips[index].id) {
                project.clips[index].text.fontName = name
            }
            if captions { project.captions?.style.fontName = name }
        }
    }

    @ViewBuilder private var detail: some View {
        switch active {
        case "子草稿":
            Button("打开剪辑工程…") { model.openProject() }
        case "我的标题":
            if section == .text, let c = model.project.clips.first(where: { model.selection.contains($0.id) && $0.kind == .text }) {
                Button("收藏选中标题") {
                    library.update { $0.titles.append(.init(id: UUID().uuidString, name: c.text.string, style: c.text, duration: c.duration)) }
                }
            }
            if library.items.titles.isEmpty { empty("还没有收藏标题") }
            ForEach(library.items.titles) { t in
                Button { library.add(t, to: model) } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(t.style.string).font(t.style.fontName.isEmpty ? EditorTypeface.ui(size: 22) : .custom(t.style.fontName, size: 22))
                        Text(t.name).font(EditorTypeface.ui(size: 12))
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Theme.raised, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).accessibilityLabel("使用标题 " + t.name)
            }
        case "字幕样式":
            ForEach(library.items.presets) { p in
                Button {
                    library.update { $0.defaultPreset = p.id }
                    if model.project.captions != nil { model.mutate { $0.captions?.style = p.style } }
                } label: {
                    HStack { Text(p.name); Spacer(); if library.items.defaultPreset == p.id { Image(systemName: "checkmark") } }
                    .padding(10).background(Theme.raised, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain)
            }
            if section == .text, let style = model.project.captions?.style {
                Button("收藏当前字幕样式") { library.update { $0.presets.append(.init(id: UUID().uuidString, name: "字幕样式 " + String($0.presets.count + 1), style: style)) } }
            }
        case "字体":
            if library.items.fonts.isEmpty { empty("还没有收藏字体") }
            ForEach(library.items.fonts, id: \.self) { name in
                Button { applyFont(name) } label: {
                    Text(name).font(.custom(name, size: 17)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel("应用字体 " + name)
                .disabled(selectedTitleIDs.isEmpty && !captionFontTarget)
            }
            if !library.items.fonts.isEmpty {
                Text(captionFontTarget ? "点击字体可应用到整条字幕轨。" : "选中时间线上的标题或字幕，再点击字体应用。")
                    .font(EditorTypeface.ui(size: 12)).foregroundStyle(Theme.textDim)
            }
            if section == .text {
                Picker("本机字体", selection: $fontChoice) {
                    Text("选择字体").tag("")
                    ForEach(NSFontManager.shared.availableFontFamilies.sorted(),id: \.self) { Text($0).tag($0) }
                }
                Button("收藏字体") { library.update { if !$0.fonts.contains(fontChoice) { $0.fonts.append(fontChoice) } } }
                    .disabled(fontChoice.isEmpty || library.items.fonts.contains(fontChoice))
            }
        case "重点字高亮":
            Toggle("跟随语音高亮当前字词", isOn: Binding(get: { model.project.captions?.style.highlight == true }, set: { v in model.mutate { $0.captions?.style.highlight = v } })).disabled(model.project.captions == nil)
        case "新建字幕":
            TextField("输入字幕内容", text: $cue)
            Button("在播放头添加字幕") {
                let text = cue.trimmingCharacters(in: .whitespacesAndNewlines)
                let start = model.playhead, end = min(model.project.duration,start+3)
                guard end > start, !text.isEmpty else { return }
                model.mutate {
                    if $0.captions == nil { $0.captions = CaptionTrack() }
                    if $0.captions?.manual == nil { $0.captions?.manual = [] }
                    $0.captions?.manual?.append(ManualCue(start:start,end:end,text:text))
                }
                cue = ""
            }.disabled(cue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.playhead >= model.project.duration)
        default:
            let sounds = active == "已收藏音效" || active == "全部音效"
            let favorites = active == "已收藏音乐" || active == "已收藏音效"
            let rows = library.recordings.filter {
                $0.group == (sounds ? "特效音" : "音乐") && (!favorites || library.items.favorites.contains($0.key)) && (active != "口播配乐" || $0.isNarrationMusic)
            }
            CloudAudioPanel(model:model,music:!sounds,favoritesOnly:favorites).id(active)
            if rows.isEmpty && !cloud.items.contains(where:{ $0.music != sounds && (!favorites || $0.favorite == 1) }) {
                empty(favorites ? (sounds ? "还没有收藏音效" : "还没有收藏音乐") : "暂无音频")
            }
            ForEach(rows) { r in
                HStack(spacing: 6) {
                    Button { library.preview(r) } label: {
                        let symbol = library.playing == r.id ? "pause.fill" : "play.fill"
                        if let cover = library.artwork(for: r) {
                            Image(nsImage: cover).resizable().scaledToFill()
                                .frame(width: 40, height: 40).clipShape(Circle())
                                .overlay {
                                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white).frame(width: 20, height: 20)
                                        .background(.black.opacity(0.58), in: Circle())
                                }
                                .contentShape(Circle())
                        } else {
                            Image(systemName: symbol)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel((library.playing == r.id ? "暂停 " : "试听 ") + r.displayName)
                    .help((library.playing == r.id ? "暂停 " : "试听 ") + r.displayName)
                    VStack(alignment: r.isNarrationMusic ? .center : .leading, spacing: 3) {
                        Text(r.displayName).lineLimit(2)
                        Text(String(format:"%d:%02d",Int(r.seconds)/60,Int(r.seconds)%60)).foregroundStyle(Theme.textDim)
                    }
                    .multilineTextAlignment(r.isNarrationMusic ? .center : .leading)
                    .frame(maxWidth: .infinity, alignment: r.isNarrationMusic ? .center : .leading)
                    Button { library.toggle(r.key) } label: { Image(systemName: library.items.favorites.contains(r.key) ? "star.fill" : "star") }
                        .accessibilityLabel((library.items.favorites.contains(r.key) ? "取消收藏 " : "收藏 ") + r.displayName)
                    Button { library.add(r,to:model) } label: { Image(systemName: "plus") }.accessibilityLabel("添加 " + r.displayName)
                }.buttonStyle(.borderless).padding(8).background(Theme.raised,in:RoundedRectangle(cornerRadius:6))
            }
            if rows.contains(where: { $0.id == "qin-duyi" || $0.id == "satie-one" }), let url = Bundle.main.resourceURL?.appendingPathComponent("AudioLibrary/CREDITS.txt") {
                Button("曲目来源与署名") { NSWorkspace.shared.open(url) }
            }
        }
    }
    private func empty(_ text: String) -> some View { Text(text).font(EditorTypeface.ui(size:12)).foregroundStyle(Theme.textDim) }
}

/// Native bordered controls override the Songti face on macOS.
struct LibraryActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EditingLibrary.directoryFont)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(configuration.isPressed ? Theme.hover : Theme.raised, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.55)
    }
}
