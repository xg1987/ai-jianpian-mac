import SwiftUI

struct ChannelRow {
    let title:String
    let views:Int
    let likes:Int
    let completion:Double?
    var account: String? = nil
    var workID: String? = nil
    var retention3: Double? = nil
    var comments: Int? = nil
    var shares: Int? = nil
    var saves: Int? = nil

    static func percent(_ value: String, header: String) -> Double? {
        let s = key(value).replacingOccurrences(of:"％",with:"%")
        let explicit = s.hasSuffix("%")
        let number = explicit ? String(s.dropLast()) : s
        guard let x = Double(number), (0...100).contains(x) else { return nil }
        // Unitless rates include the upper bound. A percent column already uses percentage points.
        return !explicit && !header.contains("%") && !header.contains("％") && x <= 1 ? x * 100 : x
    }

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
                head.firstIndex { names.contains(key($0.replacingOccurrences(of:"％",with:"%").replacingOccurrences(of:"\u{feff}",with:""))) }
            }
            guard let t = column(["标题","作品标题","作品名称","视频标题","视频内容","内容描述","短标题","视频描述","作品描述","视频名称","内容标题"]),
                  let v = column(["播放量","播放次数","播放数","播放","视频播放量"]),
                  let l = column(["点赞量","点赞次数","点赞","点赞数","喜欢数","喜欢","爱心数"]) else { continue }
            let c = column(["完播率","完播率(%)","完播率（%）","视频完播率","视频完播率(%)","视频完播率（%）"])
            let retention = column(["3秒留存率","3s留存率","3秒留存","3秒播放率","3秒完播率","3秒留存率(%)","3秒留存率（%）","3s留存率(%)","3秒播放率(%)","3秒播放率（%）"])
            let comments = column(["评论","评论数","评论量","评论次数"])
            let shares = column(["转发","转发量","转发数","转发次数","分享","分享量","分享数","分享次数"])
            let saves = column(["收藏","收藏量","收藏数","收藏次数"])
            let account = column(["视频号ID","账号ID","视频号账号","账号","视频号名称"])
            let workID = column(["作品ID","视频ID","作品id","视频id","作品编号"])
            func count(_ value:String) -> Int? {
                let s = key(value).replacingOccurrences(of:",",with:"")
                guard let n = Double(s.hasSuffix("万") ? String(s.dropLast()) : s) else { return nil }
                let x = n * (s.hasSuffix("万") ? 10000 : 1)
                return (0...1e12).contains(x) ? Int(x.rounded()) : nil
            }
            return rows.dropFirst(i+1).compactMap { r in
                guard r.count > max(t,v,l), !key(r[t]).isEmpty,let views = count(r[v]),let likes = count(r[l]),likes <= views else { return nil }
                func field(_ column: Int?) -> String? {
                    guard let column, r.indices.contains(column) else { return nil }
                    let value = r[column].trimmingCharacters(in:.whitespacesAndNewlines)
                    return value.isEmpty ? nil : value
                }
                let rate = c.flatMap { col in field(col).flatMap { percent($0,header:head[col]) } }
                let early = retention.flatMap { col in field(col).flatMap { percent($0,header:head[col]) } }
                return Self(title:r[t],views:views,likes:likes,completion:rate,account:field(account),workID:field(workID),
                            retention3:early,comments:field(comments).flatMap(count),shares:field(shares).flatMap(count),
                            saves:field(saves).flatMap(count))
            }
        }
        return []
    }
}

@MainActor final class ChannelReports: ObservableObject {
    static let shared = ChannelReports()
    struct Work: Codable {
        var title: String
        var angle: String?
        var theme: String? = nil
        // Registrations made before this flag existed may be manual. Preserve them on re-export.
        var manual: Bool? = nil
        var account: String? = nil
        var workID: String? = nil
        func matches(_ row: ChannelRow) -> Bool {
            if let account, row.account != account { return false }
            if let workID { return row.workID == workID }
            return ChannelRow.key(row.title) == ChannelRow.key(title)
        }
    }
    static let priorAnglesKey = "course.priorExportAngles.v1"

    // One-time migration for people who enabled learning after exporting their first courses.
    // No titles, transcripts, metrics or manually linked posts become learning samples.
    func primeExportAngles(enabled:Bool) {
        guard defaults.object(forKey:Self.priorAnglesKey) == nil else { return }
        guard enabled else {
            defaults.set(Data(),forKey:Self.priorAnglesKey)
            return
        }
        guard let registered = try? JSONDecoder().decode([String:Work].self,
                from:defaults.data(forKey:registry) ?? Data("{}".utf8)) else { return }
        let prior = registered.compactMapValues { item -> String? in
            guard item.manual == false, let angle = item.angle, !angle.isEmpty else { return nil }
            return angle
        }
        if let data = try? JSONEncoder().encode(prior) { defaults.set(data,forKey:Self.priorAnglesKey) }
    }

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
    func work(_ token: String) -> Work? { works[token] }

    @discardableResult
    func register(_ token: String, title: String, angle: String?, theme: String? = nil, manual: Bool = false,
                  account: String = "", workID: String = "") -> Bool {
        guard !ChannelRow.key(title).isEmpty else { return false }
        let account = account.trimmingCharacters(in:.whitespacesAndNewlines)
        let workID = workID.trimmingCharacters(in:.whitespacesAndNewlines)
        do {
            var index = try JSONDecoder().decode([String:Work].self,from:defaults.data(forKey:registry) ?? Data("{}".utf8))
            let prior = index[token]
            var next = Work(title:title,angle:angle ?? prior?.angle,theme:theme ?? prior?.theme,manual:manual,
                            account:account.isEmpty ? nil : account,workID:workID.isEmpty ? nil : workID)
            if !manual, let prior, prior.manual != false {
                next = prior
                next.angle = angle ?? prior.angle
                next.theme = theme ?? prior.theme
            }
            var history = try JSONDecoder().decode([String:SelectionFeedback].self,from:defaults.data(forKey:feedback) ?? Data("{}".utf8))
            if var entry = history[token] {
                entry.angle = next.angle ?? entry.angle
                if let prior, prior.account != next.account || prior.workID != next.workID ||
                    (next.workID == nil && ChannelRow.key(prior.title) != ChannelRow.key(next.title)) {
                    entry = SelectionFeedback(angle:entry.angle,vote:entry.vote,account:next.account)
                }
                entry.theme = next.theme ?? entry.theme
                history[token] = entry
            }
            index[token] = next
            let updated = try JSONEncoder().encode(index)
            defaults.set(try JSONEncoder().encode(history),forKey:feedback)
            defaults.set(updated,forKey:registry)
            if directory != nil { scan(force:true) }
            return true
        } catch {
            status = "原有关联或反馈无法读取，已保留原数据。"
            return false
        }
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
    struct MatchSummary {
        var matched = 0, ambiguous = 0, missingAngle = 0, unlinked = 0
        var message: String {
            "匹配 \(matched) 条 · 同名或重复 \(ambiguous) 条 · 缺选题类型 \(missingAngle) 条 · 未关联或账号、作品 ID 不符 \(unlinked) 条"
        }
    }

    static func reconcile(_ rows:[ChannelRow],works:[String:Work],history:inout [String:SelectionFeedback]) -> MatchSummary {
        let titles = Dictionary(grouping:works.keys.filter { works[$0]?.workID == nil },by:{ ChannelRow.key(works[$0]!.title) })
        let ids = Dictionary(grouping:works.keys.filter { works[$0]?.workID != nil },by:{ works[$0]!.workID! })
        let candidates = rows.map { row -> [String] in
            let named = titles[ChannelRow.key(row.title)] ?? []
            let identified = row.workID.flatMap { ids[$0] } ?? []
            return (named + identified).filter { works[$0]?.matches(row) == true }
        }
        let occurrences = candidates.joined().reduce(into:[String:Int]()) { $0[$1,default:0] += 1 }
        var result = MatchSummary()
        for (row,matches) in zip(rows,candidates) {
            guard let token = matches.first else { result.unlinked += 1; continue }
            guard matches.count == 1, occurrences[token] == 1 else { result.ambiguous += 1; continue }
            guard let angle = works[token]?.angle ?? history[token]?.angle else { result.missingAngle += 1; continue }
            var entry = history[token] ?? SelectionFeedback(angle:angle)
            entry.angle = angle
            entry.theme = works[token]?.theme ?? entry.theme
            entry.views = row.views
            entry.likes = row.likes
            entry.completion = row.completion
            entry.retention3 = row.retention3
            entry.comments = row.comments
            entry.shares = row.shares
            entry.saves = row.saves
            entry.account = row.account ?? works[token]?.account
            history[token] = entry
            result.matched += 1
        }
        return result
    }

    static func merge(_ rows:[ChannelRow],works:[String:Work],history:inout [String:SelectionFeedback]) -> Int {
        reconcile(rows,works:works,history:&history).matched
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
                let summary = Self.reconcile(rows,works:works,history:&history)
                if summary.matched > 0 { defaults.set(try JSONEncoder().encode(history),forKey:feedback) }
                revision = key
                status = summary.message
            } catch {
                if !Task.isCancelled { status = "未能同步，请检查目录权限及报表格式（XLSX 或 UTF-8 文本，最大 8 MB）。" }
            }
        }
    }
}

struct ChannelReportPanel:View {
    @ObservedObject private var sync = ChannelReports.shared
    @AppStorage("courseSelectionFeedbackV1") private var records = Data()
    @AppStorage(ClassroomDefaults.enabledKey) private var learning = false
    @Environment(\.dismiss) var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("视频号 · 本地报表同步").font(.headline)
            Text("将作品报表存入专用目录。App 运行时每分钟检查最新一份，优先按手动关联的作品 ID 或标题匹配，更新播放量、点赞数和完播率，保留手动评价。")
            Text("有对应列时也读取 3 秒留存、评论、转发和收藏。").font(.caption)
            Text(SelectionFeedback.recap((try? JSONDecoder().decode([String:SelectionFeedback].self,from:records)) ?? [:]))
                .font(.callout).fixedSize(horizontal:false,vertical:true)
            Text(learning ? "学习已开启 · 按话题和表达方式调整智能与偏好排序。导出偏好仅用于偏好排序。" : "持续学习已关闭，发布数据暂不参与智能和偏好排序。").font(.caption)
            Text("无单位的 0 至 1 按比例换算，1 表示 100%。带 % 的数值或列名按百分数读取。").font(.caption)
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
    let theme:String?
    @State private var editing = false
    @State private var title = ""
    @State private var account = ""
    @State private var workID = ""
    @State private var error = ""
    var body:some View {
        Button("关联视频号标题") {
            let work = ChannelReports.shared.work(token)
            title = work?.title ?? ""
            workID = work?.workID ?? ""
            account = work?.account ?? ""
            error = ""
            editing = true
        }.font(.caption).popover(isPresented:$editing) {
            VStack(alignment:.leading) {
                Text("旧作品或发布时改过标题，可在此填写报表里的完整标题。")
                TextField("视频号作品标题",text:$title)
                TextField("报表账号（可选）",text:$account)
                TextField("作品 ID（可选，优先于标题）",text:$workID)
                Text("再次导出会保留手动关联。换绑将清除旧指标并保留你的评价。").font(.caption)
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                HStack {
                    Button("取消") { editing = false }
                    Button("保存并匹配") {
                        if ChannelReports.shared.register(token,title:title,angle:angle,theme:theme,manual:true,account:account,workID:workID) {
                            editing = false
                        } else { error = ChannelReports.shared.status }
                    }.disabled(ChannelRow.key(title).isEmpty)
                }
            }.padding().frame(width:350)
        }
    }
}
