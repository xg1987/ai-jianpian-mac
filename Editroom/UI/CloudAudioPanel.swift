import SwiftUI
import UniformTypeIdentifiers

struct CloudAudioPanel: View {
    @ObservedObject var model:EditorModel
    let music:Bool
    var favoritesOnly = false
    @State private var managing = false
    @State private var loading:Task<Void,Never>?
    @ObservedObject private var cloud = SoundLibrary.shared
    @ObservedObject private var library = PersonalLibrary.shared
    @State private var address = "https://yichen-editroom-sounds-9ac72.marsxiong19.workers.dev"
    @State private var token = ""
    @State private var style = ""
    @State private var filter = "全部"
    @State private var query = ""
    @State private var seconds = 60.0
    @State private var selection = Set<String>()
    @State private var removal = Set<String>()
    @State private var renaming:CloudTrack?
    @State private var newName = ""
    @State private var actionError = ""
    @State private var working = false
    @State private var generation: Task<Void,Never>?
    @AppStorage(SoundLibrary.autoMusic) private var autoMusic = false
    @AppStorage(SoundLibrary.autoEffects) private var autoEffects = false
    private var styles:[String] { music ? CloudTrack.styles : CloudTrack.cues }
    private var tag:String { styles.contains(style) ? style : styles[0] }
    private var rows:[CloudTrack] {
        let items = managing && filter == "最近使用" ? cloud.recent : cloud.items
        return items.filter { $0.music == music && (!favoritesOnly || $0.favorite == 1)
            && (!managing || ((filter != "收藏" || $0.favorite == 1)
            && (filter != "AI 原创" || $0.original == 1)
            && (query.isEmpty || ($0.name + $0.style).localizedCaseInsensitiveContains(query)))) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:6) {
                Button {
                    managing.toggle()
                    selection = []
                    actionError = ""
                } label: {
                    Label(managing ? "收起管理" : cloud.configured ? "云端管理" : "连接云端声音库",
                          systemImage:"icloud")
                }.fixedSize()
                if cloud.busy || working { ProgressView().controlSize(.small) }
                Spacer(minLength:0)
                if generation != nil { Button("停止") { generation?.cancel() } }
                else if cloud.configured && !cloud.connected {
                    Button(cloud.canRetryConnection ? "重试连接" : "启用云端") {
                        Task { await cloud.restoreSavedConnection() }
                    }.disabled(cloud.busy || working)
                    .help("使用钥匙串中已保存的连接，本次打开期间有效")
                }
                else if !cloud.retryIDs.isEmpty {
                    Button("重试删除 · \(cloud.retryIDs.count)") { removal = cloud.retryIDs }.disabled(cloud.busy)
                } else if !cloud.pending.isEmpty {
                    Button("待上传 · \(cloud.pending.count)") { managing = true }
                } else if cloud.connected {
                    Button { Task { await cloud.sync(force:true) } } label: { Image(systemName:"arrow.clockwise") }
                        .buttonStyle(.borderless).help("刷新声音库").disabled(cloud.busy || working)
                }
            }
            if cloud.configured && !cloud.connected {
                Text("当前使用本地声音。启用云端时，系统可能要求钥匙串授权。")
                    .foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true)
            }
            if !cloud.failure.isEmpty { Text(cloud.failure).foregroundStyle(.orange).textSelection(.enabled) }
            if !actionError.isEmpty { Text(actionError).foregroundStyle(.orange) }
            if managing {
                if cloud.configured {
                    HStack {
                        Text(cloud.connected ? "云端 · " + cloud.account : "已保存连接").lineLimit(1).help(cloud.account)
                        Spacer()
                        Button("断开") { Task { await cloud.disconnect() } }.disabled(cloud.busy || working)
                    }
                }
                if cloud.connected { controls.disabled(cloud.busy || working) }
                else if cloud.configured {
                    DisclosureGroup("更换连接") { connection }
                } else { connection }
            }
            LazyVStack(alignment:.leading,spacing:12) {
                ForEach(rows) { row in
                    track(row).disabled(cloud.busy || working || cloud.retryIDs.contains(row.id))
                }
            }
            if managing && cloud.connected && rows.isEmpty { Text("暂无匹配的云端声音").foregroundStyle(Theme.textDim) }
        }
        .onDisappear { loading?.cancel() }
        .task(id:cloud.connected) {
            guard cloud.connected else { return }
            while !Task.isCancelled {
                await cloud.sync()
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
        .onChange(of:cloud.items) { _,items in selection.formIntersection(items.map(\.id)) }
        .alert("从云端删除选中的 \(removal.count) 条声音？",isPresented:Binding(get:{ !removal.isEmpty },set:{ if !$0 { removal = [] } })) {
            Button("取消",role:.cancel) {}
            Button("从云端删除",role:.destructive) {
                let ids = removal
                Task { await cloud.remove(ids) }
            }
        } message: { Text("云端文件和素材记录将永久删除，同账号设备同步移除。已剪工程的音频副本和另存的文件不受影响。") }
        .alert("修改云端名称",isPresented:Binding(get:{ renaming != nil },set:{ if !$0 { renaming = nil } })) {
            TextField("声音名称",text:$newName)
            Button("取消",role:.cancel) {}
            Button("保存") {
                if let row = renaming { let name = newName; Task { await cloud.edit(row,fields:["name":name]) } }
            }.disabled(newName.isEmpty || newName.count > 64)
        }
    }
    @ViewBuilder private var connection: some View {
        Text("输入 App 声音服务地址和个人访问令牌。凭证保存在本机钥匙串。").foregroundStyle(Theme.textDim)
        TextField("https://声音服务域名",text:$address)
        SecureField("声音库访问令牌",text:$token)
        Button("连接声音库") {
            Task {
                await cloud.connect(address:address.trimmingCharacters(in:.whitespacesAndNewlines),
                                    token:token.trimmingCharacters(in:.whitespacesAndNewlines))
                token = ""
                if cloud.connected { managing = false }
            }
        }.disabled(token.isEmpty || address.isEmpty || cloud.busy)
    }
    @ViewBuilder private var controls: some View {
        ForEach(cloud.pending,id:\.self) { meta in
            VStack(alignment:.leading,spacing:4) {
                Text("待上传 · " + cloud.pendingName(meta)).lineLimit(1)
                HStack {
                    Button("重新上传") { Task { await cloud.retry(meta) } }
                    Menu("更多") {
                        Button("删除待上传副本",role:.destructive) { cloud.discard(meta) }
                    }.fixedSize()
                }
            }
        }
        ViewThatFits(in:.horizontal) {
            HStack { sourceControls }.fixedSize()
            VStack(alignment:.leading) { sourceControls }
        }
        ViewThatFits(in:.horizontal) {
            HStack { creationButtons }.fixedSize()
            VStack(alignment:.leading) { creationButtons }
        }
        Toggle("缺少合适的\(music ? "配乐" : "音效")时自动生成并上传",isOn:music ? $autoMusic:$autoEffects)
            .fixedSize(horizontal:false,vertical:true)
        Text("通过 Codex 调用 Sound，生成会消耗额度。仅上传声音，不发送课程。").foregroundStyle(Theme.textDim)
            .fixedSize(horizontal:false,vertical:true)
        HStack {
            Menu(filter) {
                ForEach(["全部","AI 原创","收藏","最近使用"],id:\.self) { choice in
                    Button(choice) { filter = choice }
                }
            }.fixedSize()
            TextField("搜索云端声音",text:$query)
        }
        .onChange(of:query) { _,_ in selection = [] }
        .onChange(of:filter) { _,_ in selection = [] }
        if !selection.isEmpty {
            Button("删除所选 (\(selection.count))") { removal = selection }
        }
    }
    @ViewBuilder private var sourceControls: some View {
        Picker("分类",selection:Binding(get:{tag},set:{style = $0})) {
            ForEach(styles,id:\.self) { Text($0).tag($0) }
        }.pickerStyle(.menu).fixedSize()
        if music { Stepper("\(Int(seconds)) 秒",value:$seconds,in:10...180,step:10).fixedSize() }
    }
    @ViewBuilder private var creationButtons: some View {
        Button("Sound 原创") { generate(tag,seconds:music ? seconds:1) }
        Button("上传授权音频") {
            let picker = NSOpenPanel()
            picker.allowedContentTypes = CloudTrack.formats.compactMap { UTType(filenameExtension:$0) }
            if picker.runModal() == .OK, let url = picker.url {
                Task { await cloud.upload(url,name:url.deletingPathExtension().lastPathComponent,music:music,style:tag) }
            }
        }
    }
    private func generate(_ style:String,seconds:Double) {
        generation = Task {
            defer { generation = nil }
            await cloud.generate(music:music,style:style,seconds:seconds)
        }
    }
    private func track(_ row:CloudTrack) -> some View {
        let playing = library.playing == row.key
        return HStack(spacing:6) {
            if managing {
                Toggle("",isOn:Binding(get:{selection.contains(row.id)},set:{
                    if $0 { selection.insert(row.id) } else { selection.remove(row.id) }
                })).labelsHidden().toggleStyle(.checkbox)
            }
            Button {
                if playing { library.stop() } else { load(row) { library.preview($0) } }
            } label: {
                ZStack {
                    Circle().fill(LinearGradient(colors:[Theme.accent.opacity(0.8),Color.indigo.opacity(0.7)],
                                                 startPoint:.topLeading,endPoint:.bottomTrailing))
                    Image(systemName:"waveform").font(.system(size:24)).foregroundStyle(.white.opacity(0.45))
                    Image(systemName:playing ? "pause.fill":"play.fill").font(.system(size:10,weight:.semibold))
                        .foregroundStyle(.white).frame(width:20,height:20).background(.black.opacity(0.58),in:Circle())
                }.frame(width:40,height:40).contentShape(Circle())
            }.buttonStyle(.plain).accessibilityLabel((playing ? "停止 " : "试听 ") + row.name)
            VStack(alignment:music ? .center:.leading,spacing:3) {
                Text(row.name).lineLimit(2).help(row.name)
                HStack(spacing:4) {
                    Image(systemName:"icloud").font(.system(size:10))
                    Text(music && row.seconds >= 1 ? String(format:"%d:%02d",Int(row.seconds)/60,Int(row.seconds)%60)
                               : String(format:"%.1f 秒",row.seconds))
                    if managing { Text(row.style).lineLimit(1) }
                }.foregroundStyle(Theme.textDim).help(row.original == 1 ? "Sound 原创" : "云端音频")
            }.frame(maxWidth:.infinity,alignment:music ? .center:.leading)
            Menu {
                Button("重命名") { newName = row.name; renaming = row }
                Button("下载到本机") {
                    load(row) { recording in
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = row.name.replacingOccurrences(of:"/",with:"-") + "." + row.ext
                        if panel.runModal() == .OK, let dest = panel.url, let url = recording.localURL {
                            try FileManager.default.copyItem(at:url,to:dest)
                        }
                    }
                }
                Button("用 Sound 生成新版本") { generate(row.style,seconds:row.seconds) }
                Button("从云端删除",role:.destructive) { removal = [row.id] }
            } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            Button { Task { await cloud.edit(row,fields:["favorite":row.favorite == 0]) } } label: {
                Image(systemName:row.favorite == 1 ? "star.fill":"star")
            }.accessibilityLabel((row.favorite == 1 ? "取消收藏 " : "收藏 ") + row.name)
            Button { load(row) { library.add($0,to:model) } } label: { Image(systemName:"plus") }
                .accessibilityLabel("添加 " + row.name)
        }.buttonStyle(.borderless).padding(8).background(Theme.raised,in:RoundedRectangle(cornerRadius:6))
        .contextMenu { Button("从云端删除",role:.destructive) { removal = [row.id] } }
    }
    private func load(_ row:CloudTrack, action:@escaping(PersonalLibrary.Recording)throws -> Void) {
        working = true
        actionError = ""
        let project = model.fileURL
        loading = Task {
            defer { working = false }
            do {
                let recording = try await cloud.recording(row)
                try Task.checkCancellation()
                guard model.fileURL == project, Workspace.shared.active === model else { throw SoundFailure("工程已切换，请重新选择") }
                try action(recording)
            } catch { actionError = error.localizedDescription }
        }
    }
}
