import SwiftUI

struct ChannelRow {
    let title:String
    let views:Int
    let likes:Int
    let completion:Double?

    static func key(_ title:String) -> String {
        title.precomposedStringWithCanonicalMapping.filter { !$0.isWhitespace }
    }
    static func parse(_ text:String) -> [Self] {
        let delimiter:Character = text.prefix(500).contains("\t") ? "\t" : ","
        var rows = [[String]](), row = [String](), field = "", quoted = false
        var stream = text.replacingOccurrences(of:"\r\n",with:"\n").makeIterator()
        var next = stream.next()
        while let c = next {
            next = stream.next()
            if c == "\"" {
                if quoted && next == "\"" { field.append(c); next = stream.next() }
                else { quoted.toggle() }
            } else if !quoted && (c == delimiter || c.isNewline) {
                row.append(field); field = ""
                if c.isNewline { rows.append(row); row = [] }
            } else { field.append(c) }
        }
        guard !quoted else { return [] }
        rows.append(row+[field])
        return parseRows(rows)
    }
    static func parseRows(_ rows:[[String]]) -> [Self] {
        for (i,head) in rows.prefix(15).enumerated() {
            func column(_ names:[String]) -> Int? {
                head.firstIndex { names.contains(key($0.replacingOccurrences(of:"\u{feff}",with:""))) }
            }
            guard let t = column(["标题","作品标题","作品名称","视频标题","视频内容","内容描述","短标题","视频描述","作品描述","视频名称","内容标题"]),
                  let v = column(["播放量","播放次数","播放数","播放","视频播放量"]),
                  let l = column(["点赞量","点赞次数","点赞","点赞数","喜欢数","喜欢","爱心数"]) else { continue }
            let c = column(["完播率","完播率(%)","完播率（%）","视频完播率"])
            func count(_ value:String) -> Int? {
                let s = key(value).replacingOccurrences(of:",",with:"")
                guard let n = Double(s.hasSuffix("万") ? String(s.dropLast()) : s) else { return nil }
                let x = n * (s.hasSuffix("万") ? 10000 : 1)
                return (0...1e12).contains(x) ? Int(x.rounded()) : nil
            }
            return rows.dropFirst(i+1).compactMap { r in
                guard r.count > max(t,v,l), !key(r[t]).isEmpty,let views = count(r[v]),let likes = count(r[l]),likes <= views else { return nil }
                var completion:Double?
                if let c, c < r.count {
                    let s = key(r[c]).replacingOccurrences(of:"％",with:"%")
                    if let x = Double(s.trimmingCharacters(in:CharacterSet(charactersIn:"%"))), (0...100).contains(x) {
                        completion = !s.contains("%") && x < 1 && !head[c].contains("%") ? x*100 : x
                    }
                }
                return Self(title:r[t],views:views,likes:likes,completion:completion)
            }
        }
        return []
    }
}

@MainActor final class ChannelReports: ObservableObject {
    static let shared = ChannelReports()
    struct Work:Codable { let title:String; let angle:String? }
    private let defaults = UserDefaults.standard
    private let registry = "course.channelWorks"
    private let feedback = "courseSelectionFeedbackV1"
    private let folder = "course.reportFolder"
    @Published var status = "选择专用报表目录，自动读取最新的 XLSX、CSV 或 TSV 报表。"
    @Published var directory = UserDefaults.standard.url(forKey:"course.reportFolder")
    private var timer:Timer?
    private var revision = ""
    private var task:Task<Void,Never>?
    private var works:[String:Work] {
        (try? JSONDecoder().decode([String:Work].self,from:defaults.data(forKey:registry) ?? Data())) ?? [:]
    }
    func title(_ token:String) -> String { works[token]?.title ?? "" }
    func register(_ token:String,title:String,angle:String?) {
        guard !ChannelRow.key(title).isEmpty else { return }
        var index = works
        index[token] = Work(title:title,angle:angle)
        defaults.set(try? JSONEncoder().encode(index),forKey:registry)
        if directory != nil { scan(force:true) }
    }
    func start() {
        guard directory != nil, timer == nil else { return }
        scan()
        timer = Timer.scheduledTimer(withTimeInterval:60,repeats:true) { _ in
            Task { @MainActor in ChannelReports.shared.scan() }
        }
    }
    func choose(_ url:URL?) {
        timer?.invalidate(); timer = nil
        task?.cancel(); task = nil
        directory = url; revision = ""
        if let url { defaults.set(url,forKey:folder) } else { defaults.removeObject(forKey:folder); status = "已停止同步" }
        start()
    }
    nonisolated static func read(_ dir:URL,previous:String) throws -> (String,[ChannelRow])? {
        let keys:Set<URLResourceKey> = [.contentModificationDateKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
        let list = try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
        let files = list.compactMap { url -> (URL,Date,Int)? in
            guard !url.lastPathComponent.hasPrefix("~$"), ["xlsx","csv","tsv"].contains(url.pathExtension.lowercased()),let info = try? url.resourceValues(forKeys:keys),
                  info.isRegularFile == true,info.isSymbolicLink == false,let date = info.contentModificationDate,let size = info.fileSize else { return nil }
            return (url,date,size)
        }
        guard let (url,date,size) = files.max(by:{ $0.1 < $1.1 }), size > 0,size <= 8_000_000 else { throw CocoaError(.fileReadUnknown) }
        let revision = url.lastPathComponent+String(date.timeIntervalSince1970)+"-"+String(size)
        guard revision != previous else { return nil }
        if url.pathExtension.lowercased() == "xlsx" { return (revision,try ChannelWorkbook.read(url)) }
        let data = try Data(contentsOf:url)
        guard data.count == size,let text = String(data:data,encoding:data.starts(with:[255,254]) ? .utf16 : .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        return (revision,ChannelRow.parse(text))
    }
    static func merge(_ rows:[ChannelRow],works:[String:Work],history:inout [String:SelectionFeedback]) -> Int {
        let titles = Dictionary(grouping:works.keys,by:{ ChannelRow.key(works[$0]!.title) })
        var count = 0
        for (title,items) in Dictionary(grouping:rows,by:{ ChannelRow.key($0.title) }) {
            guard items.count == 1,let r = items.first,let matches = titles[title],matches.count == 1,
                  let token = matches.first,let angle = history[token]?.angle ?? works[token]?.angle else { continue }
            var entry = history[token] ?? SelectionFeedback(angle:angle)
            entry.views = r.views; entry.likes = r.likes; entry.completion = r.completion
            history[token] = entry
            count += 1
        }
        return count
    }
    func scan(force:Bool = false) {
        guard let directory else { return }
        if force { task?.cancel() } else if task != nil { return }
        let previous = force ? "" : revision
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let result = try await Task.detached(priority:.utility) { try Self.read(directory,previous:previous) }.value
                guard !Task.isCancelled, let (key,rows) = result else { return }
                guard !rows.isEmpty else { status = "未识别到作品标题、播放量和点赞数，请核对表头与编码。"; return }
                var history = try JSONDecoder().decode([String:SelectionFeedback].self,from:defaults.data(forKey:feedback) ?? Data("{}".utf8))
                let matched = Self.merge(rows,works:works,history:&history)
                if matched > 0 { defaults.set(try JSONEncoder().encode(history),forKey:feedback) }
                revision = key
                status = "已匹配 \(matched)/\(rows.count) 条，同名、未关联或缺少选题类型的作品跳过。"
            } catch {
                if !Task.isCancelled { status = "未能同步，请检查目录权限及报表格式（XLSX 或 UTF-8 文本，最大 8 MB）。" }
            }
        }
    }
}

struct ChannelReportPanel:View {
    @ObservedObject private var sync = ChannelReports.shared
    @Environment(\.dismiss) var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("视频号 · 本地报表同步").font(.headline)
            Text("将作品报表存入专用目录。App 运行时每分钟检查最新一份，按导出封面标题唯一匹配，更新播放量、点赞数和完播率，保留手动评价。")
            if let dir = sync.directory { Text(dir.path).font(.caption).textSelection(.enabled) }
            Text(sync.status).foregroundStyle(.secondary)
            HStack {
                Button("选择目录") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url { sync.choose(url) }
                }
                if sync.directory != nil {
                    Button("立即同步") { sync.scan(force:true) }
                    Button("停止同步") { sync.choose(nil) }
                }
                Spacer()
                Button("完成") { dismiss() }
            }
        }.padding(24).frame(width:470)
    }
}

struct ChannelLink: View {
    let token:String
    let angle:String
    @State private var editing = false
    @State private var title = ""
    var body:some View {
        Button("关联视频号标题") {
            title = ChannelReports.shared.title(token)
            editing = true
        }.font(.caption).popover(isPresented:$editing) {
            VStack(alignment:.leading) {
                Text("旧作品或发布时改过标题，可在此填写报表里的完整标题。")
                TextField("视频号作品标题",text:$title)
                HStack {
                    Button("取消") { editing = false }
                    Button("保存并匹配") {
                        ChannelReports.shared.register(token,title:title,angle:angle)
                        editing = false
                    }.disabled(ChannelRow.key(title).isEmpty)
                }
            }.padding().frame(width:350)
        }
    }
}
