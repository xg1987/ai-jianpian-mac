import AppKit
import SwiftUI

/// Editroom > Settings… (⌘,): keyboard shortcuts, and Magic (on or off, and the AI apps it can use).
struct SettingsView: View {
    @ObservedObject var model: EditorModel

    enum Tab: String, CaseIterable, Identifiable {
        case general = "General", shortcuts = "Shortcuts", magic = "Magic", updates = "版本"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .shortcuts: "keyboard"
            case .magic: "wand.and.sparkles"
            case .updates: "arrow.down.circle"
            }
        }
        /// The tab's name kept in UserDefaults ("general", "shortcuts", "magic", "updates").
        var key: String { rawValue.lowercased() }
    }

    @AppStorage("settingsTab") private var tabKey = "shortcuts"
    @State private var hovered: Tab?
    /// A new theme rebuilds these views, so every colour is read again.
    @ObservedObject private var themes = ThemeStore.shared
    /// General was called Appearance, and may still be the tab kept from then.
    private var tab: Tab { tabKey == "appearance" ? .general : Tab.allCases.first { $0.key == tabKey } ?? .shortcuts }

    var body: some View {
        VStack(spacing: 0) {
            // Our own tab row, like a Mac app's Settings toolbar: icon over name, a soft backing on the
            // chosen one (the native toolbar would draw it in the system accent colour).
            HStack(spacing: 2) {
                ForEach(Tab.allCases) { tabButton($0) }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) {
                Text(verbatim: "版本 " + EditorBrand.version)
                    .font(EditorTypeface.ui(size: 12)).foregroundStyle(Theme.text)
                    .padding(.trailing, 14).padding(.top, 10)
            }
            Divider().overlay(Theme.stroke)

            // Each tab is a page: its title is the first thing in it and scrolls away with the rest.
            VStack(alignment: .leading, spacing: 0) {
                switch tab {
                case .general: GeneralSettings()
                case .shortcuts: ShortcutSettings()
                case .magic: MagicSettings(model: model)
                case .updates: UpdateSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .id(themes.look)
        .frame(width: 600, height: 640)
        .background(Theme.panel)
        .navigationTitle("Settings")
        .preferredColorScheme(Theme.scheme)
    }

    private func tabButton(_ item: Tab) -> some View {
        let selected = tab == item
        return Button { tabKey = item.key } label: {
            VStack(spacing: 3) {
                Image(systemName: item.symbol).font(.system(size: 20)).frame(width: 28, height: 26)
                Text(NSLocalizedString(item.rawValue, comment: "")).font(EditorTypeface.ui(size: 13))
            }
            .foregroundStyle(selected ? Theme.text : Theme.textDim)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.ink.opacity(selected ? 0.1 : hovered == item ? 0.05 : 0),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A settings page's name, at the top of what scrolls (the tab above already says where you are).
private struct PageTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(NSLocalizedString(text, comment: ""))
            .font(EditorTypeface.ui(size: 20, weight: .semibold))
            .foregroundStyle(Theme.text)
            .padding(.top, 4)
            .padding(.bottom, 16)
    }
}

private struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(NSLocalizedString(text, comment: "")).font(Theme.label()).kerning(1.4).foregroundStyle(Theme.textFaint)
    }
}

// MARK: General

/// The themes, each shown as a small picture of the editor in its colours; how media and times are shown;
/// and whether projects save themselves.
private struct GeneralSettings: View {
    @ObservedObject var themes = ThemeStore.shared
    @AppStorage(MediaLayout.key) private var mediaLayout = MediaLayout.thumbnails
    @AppStorage(EditorModel.autosaveKey) private var autosave = true
    @AppStorage(FCPXMLExporter.enabledKey) private var fcpxmlExport = false
    @AppStorage(ClassroomDefaults.enabledKey) private var learnExports = false
    @AppStorage(MediaAssistant.enabled) private var reviewVideo = false
    @State private var cacheBytes: Int64 = CacheMaintenance.cacheSizeBytes()
    @State private var previewBytes: Int64 = CacheMaintenance.previewSizeBytes()

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 0) {
        PageTitle("General")
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection("Theme") {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(AppTheme.allCases) { theme in
                        ThemeChoice(theme: theme, selected: themes.theme == theme) { themes.theme = theme }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 12)
                .padding(.bottom, 10)
            }
            SettingsSection("View") {
                SettingsRow("Media") {
                    SegmentedChoice(options: MediaLayout.allCases.map { ($0, $0.name) }, selection: $mediaLayout)
                }
                Divider().overlay(Theme.stroke)
                SettingsRow("Show time as") {
                    SegmentedChoice(options: [(TimeStyle.timecode, "00:00:05:15"), (TimeStyle.simple, "0:05.50")],
                                    selection: $themes.timeStyle, mono: true)
                }
            }
            SettingsSection("Saving") {
                SettingsRow("Auto-save", detail: autosave ? "Saved projects save themselves as you edit."
                                                          : "Projects change only when you save (⌘S).") {
                    Toggle("", isOn: $autosave)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .tint(Theme.accent)
                }
            }
            SettingsSection("Transcription") {
                SpeechLanguageRow()
                Divider().overlay(Theme.stroke)
                ChineseRecognitionRow()
                Divider().overlay(Theme.stroke)
                SettingsRow("持续学习课堂剪辑偏好",detail:"已有作品仅参考导出选题。按最近 60 个不同选段的成功导出学习字幕、配乐、时长、选题和标题类型。仅本机，关闭清除学习记录。") {
                    Toggle("",isOn:$learnExports).labelsHidden().toggleStyle(.switch)
                        .onChange(of:learnExports) { _,enabled in
                            if !enabled {
                                ClassroomCut.clearRotation()
                                UserDefaults.standard.removeObject(forKey:SoundLibrary.preferences)
                                // Retain an empty marker so that a later launch cannot repopulate cleared preferences.
                                UserDefaults.standard.set(Data(),forKey:ChannelReports.priorAnglesKey)
                                UserDefaults.standard.removeObject(forKey:ClassroomDefaults.storageKey)
                                UserDefaults.standard.removeObject(forKey:ClassroomDefaults.samplesKey)
                            }
                        }
                }
                SettingsRow("联网理解选段与成片复审",detail:"通过 Codex 视频理解插件发送所选片段和剪后预览（含声音），最多 5 分钟。可能消耗额度，关闭后仍在本机检查剪口与混音。") {
                    Toggle("",isOn:$reviewVideo).labelsHidden().toggleStyle(.switch)
                }
                SettingsRow("整课选题模型", detail: "ChatGPT 使用 Codex 登录，负责课程选题、剪辑策划、拟题和字幕复审。连接失败会提示，不自动切换到本机。选择本机可用 Apple 或千问，云端 API 使用已配置的密钥。") {
                    CourseModelMenu()
                }
            }
            SettingsSection("Export") {
                SettingsRow("FCPXML timeline", detail: "Adds FCPXML (.fcpxml) to the Export format list for Final Cut Pro and DaVinci Resolve.") {
                    Toggle("", isOn: $fcpxmlExport)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .tint(Theme.accent)
                }
            }
            SettingsSection("缓存管理") {
                SettingsRow("视频预览缓存", detail: "已占用 \(ByteCountFormatter.string(fromByteCount: previewBytes, countStyle: .file))；上限 2 GB，自动回收废弃文件和 7 天未使用的预览。磁盘空间不足 5 GB 时暂停生成。保留正在使用或生成的预览，清理不会删除原素材、工程和字幕。") {
                    Button("清理预览缓存") {
                        CacheMaintenance.clearPreviews()
                        previewBytes = CacheMaintenance.previewSizeBytes()
                        cacheBytes = CacheMaintenance.cacheSizeBytes()
                    }
                    .controlSize(.small)
                }
                Divider().overlay(Theme.stroke)
                SettingsRow("本地临时缓存", detail: "包含云端试听缓存、视频预览、转写缓存、音频波形、倒放片段和旧版安装包（合计 \(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))）。") {
                    Button("清理缓存") {
                        CacheMaintenance.clearCaches()
                        previewBytes = CacheMaintenance.previewSizeBytes()
                        cacheBytes = CacheMaintenance.cacheSizeBytes()
                    }
                    .controlSize(.small)
                }
            }
        }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .onAppear {
            previewBytes = CacheMaintenance.previewSizeBytes()
            cacheBytes = CacheMaintenance.cacheSizeBytes()
        }
        }
    }
}

/// The language what's said in clips is heard in (captions, cutting by what's said, search, AI apps): the Mac's
/// own by default, or one picked here. Languages this Mac can't hear are said, not guessed at.
private struct SpeechLanguageRow: View {
    @AppStorage(Transcripts.languageKey) private var chosen = ""
    @State private var languages: [Locale] = []
    @State private var unavailable: [String] = []

    private static func name(_ l: Locale) -> String { Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier }
    private var macLanguage: String {
        Locale.current.localizedString(forLanguageCode: Locale.current.language.languageCode?.identifier ?? "") ?? "your Mac's"
    }

    private var detail: String {
        var lines = [chosen.isEmpty ? "自动使用 Mac 的语言（\(macLanguage)）。" : "字幕识别和语音搜索使用此语言。"]
        if !unavailable.isEmpty {
            lines.append("本机暂不支持识别以下语言：\(unavailable.joined(separator: "、"))。")
        }
        return lines.joined(separator: " ")
    }

    var body: some View {
        SettingsRow("Speech language", detail: detail) {
            Picker("", selection: $chosen) {
                Text("Automatic").tag("")
                Divider()
                ForEach(languages, id: \.identifier) { l in Text(Self.name(l)).tag(l.identifier) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
        .task {
            let supported = await Transcripts.supportedLanguages()
            languages = supported.sorted { Self.name($0).localizedCompare(Self.name($1)) == .orderedAscending }
            // The Mac's other languages that can't be heard (Vietnamese, say), so it's clear before captions are tried.
            let codes = Set(supported.compactMap { $0.language.languageCode?.identifier })
            var seen = Set<String>()
            unavailable = Locale.preferredLanguages.compactMap { id -> String? in
                guard let code = Locale(identifier: id).language.languageCode?.identifier, !codes.contains(code), seen.insert(code).inserted else { return nil }
                return Locale.current.localizedString(forLanguageCode: code)
            }
        }
        .onChange(of: chosen) { _, _ in Transcripts.shared.languageChanged() }
    }
}

private struct ChineseRecognitionRow: View {
    @AppStorage(ChineseASR.preferenceKey) private var engine = "auto"

    private var detail: String {
        let choice: String
        switch engine {
        case "tinyasr":
            choice = ChineseASR.tinyAvailable ? "仅用 TinyASR 转写。" : "缺少 TinyASR 资源，请切换引擎。"
        case "whisper":
            choice = LocalSpeechWitness.installed == nil ? "缺少 Whisper 资源，请切换引擎。" : "仅用 \(ChineseASR.preferredLabel) 转写。"
        default:
            choice = "自动模式首选 \(ChineseASR.preferredLabel)，失败时尝试另一可用引擎。"
        }
        return choice + "转写在本机完成，GPT 校字与选题另按选题设置执行。更换引擎会保留已有讲稿，可在整课讲稿中点「重新识别」。"
    }

    var body: some View {
        SettingsRow("中文语音识别", detail: detail) {
            Picker("中文语音识别", selection: $engine) {
                Text("自动").tag("auto")
                Text("仅 TinyASR").tag("tinyasr")
                Text("仅 Whisper").tag("whisper")
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
        }
    }
}

struct CourseModelMenu: View {
    @AppStorage(CourseTopicRoute.key) private var route = CourseTopicRoute.selected.rawValue
    @State private var pending: CourseTopicRoute?
    var body: some View {
        Menu {
            ForEach(CourseTopicRoute.allCases, id:\.self) { choice in
                Button(choice.rawValue) {
                    guard choice.rawValue != route else { return }
                    if choice == .local { CourseTopics.shared.cancelAnalysis(); route = choice.rawValue }
                    else { pending = choice }
                }
            }
        } label: { Text("选题 · " + route) }
        .fixedSize()
        .alert("启用整课云端选题？", isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }), presenting:pending) { choice in
            Button("取消", role:.cancel) {}
            Button("启用 " + choice.rawValue) { CourseTopics.shared.cancelAnalysis(); route = choice.rawValue }
        } message: { choice in
            let recipient = choice == .chatGPT ? "已登录的 ChatGPT（Codex）" : "配置了密钥的 API 服务商"
            Text("当前和今后打开的整课讲稿将分段发送给\(recipient)，用于选题、剪辑策划、标题和观众复评，可能消耗额度。含讲稿文字、选题依据、节奏信息，不传音视频和发布报表。切换回本机可停止后续发送。")
        }
    }
}

/// A small grey label over a rounded box of settings, like the inspector's section names.
private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(NSLocalizedString(title, comment: ""))
                .font(Theme.label())
                .kerning(1.5)
                .foregroundStyle(Theme.textFaint)
                .padding(.leading, 2)
            VStack(spacing: 0) { content }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
        }
    }
}

/// One setting: its name (and a line on what it does) on the left, its control on the right.
private struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(NSLocalizedString(title, comment: "")).font(EditorTypeface.ui(size: 13)).foregroundStyle(Theme.text)
                if let detail { Text(NSLocalizedString(detail, comment: "")).font(EditorTypeface.ui(size: 11)).foregroundStyle(Theme.textDim) }
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// A segmented switch in Editroom's own greys (the system one is drawn in the system's colours).
private struct SegmentedChoice<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var mono = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, name in
                Button { selection = value } label: {
                    Text(NSLocalizedString(name, comment: ""))
                        .font(mono ? Theme.mono(11.5) : EditorTypeface.ui(size: 12))
                        .foregroundStyle(selection == value ? Theme.text : Theme.textDim)
                        .padding(.horizontal, 11)
                        .frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(selection == value ? Theme.ink.opacity(0.16) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(0.06)))
        .fixedSize()
    }
}

private struct ThemeChoice: View {
    let theme: AppTheme
    let selected: Bool
    let pick: () -> Void
    @State private var hovering = false

    /// Auto: Light on the left, Dark on the right.
    @ViewBuilder private var preview: some View {
        if theme == .auto {
            ZStack {
                ThemePreview(palette: AppTheme.light.palette)
                ThemePreview(palette: AppTheme.dark.palette).mask(RightHalf())
            }
        } else {
            ThemePreview(palette: theme.palette)
        }
    }

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 7) {
                preview
                    .frame(height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.ink.opacity(0.12), lineWidth: 1))
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : (hovering ? Theme.ink.opacity(0.25) : .clear), lineWidth: 2))
                Text(NSLocalizedString(theme.name, comment: ""))
                    .font(EditorTypeface.ui(size: 11.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.textDim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The right half of a box: Auto's Dark half.
private struct RightHalf: Shape {
    func path(in r: CGRect) -> Path {
        Path(CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height))
    }
}

/// The editor in miniature, in a theme's colours: Media, viewer and inspector over the timeline.
private struct ThemePreview: View {
    let palette: Palette

    private func c(_ hex: UInt32, _ a: Double = 1) -> Color { Color(hex: hex, alpha: a) }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let top = h * 0.11, split = h * 0.56
            ZStack(alignment: .topLeading) {
                c(palette.bg)
                // Title bar, with the Export pill.
                c(palette.panel).frame(width: w, height: top)
                Capsule().fill(c(palette.text)).frame(width: w * 0.12, height: top * 0.5)
                    .offset(x: w * 0.84, y: top * 0.25)
                // Media, with a few items.
                c(palette.panel).frame(width: w * 0.22, height: split - top).offset(y: top)
                ForEach(0..<3) { i in
                    RoundedRectangle(cornerRadius: 1.5).fill(c(palette.video))
                        .frame(width: w * 0.08, height: h * 0.07)
                        .offset(x: w * 0.025, y: top + h * 0.06 + CGFloat(i) * h * 0.11)
                    Capsule().fill(c(palette.textDim, 0.7)).frame(width: w * 0.08, height: 2)
                        .offset(x: w * 0.12, y: top + h * 0.085 + CGFloat(i) * h * 0.11)
                }
                // The viewer: black, in every theme.
                Color.black.frame(width: w * 0.42, height: split - top - h * 0.12)
                    .offset(x: w * 0.29, y: top + h * 0.05)
                Circle().fill(c(palette.text)).frame(width: h * 0.05, height: h * 0.05)
                    .offset(x: w * 0.5 - h * 0.025, y: split - h * 0.065)
                // Inspector.
                c(palette.panel).frame(width: w * 0.22, height: split - top).offset(x: w * 0.78, y: top)
                ForEach(0..<3) { i in
                    Capsule().fill(c(palette.ink, 0.12)).frame(width: w * 0.16, height: 2)
                        .offset(x: w * 0.81, y: top + h * 0.08 + CGFloat(i) * h * 0.09)
                }
                // Timeline: ruler, lanes and clips, and the playhead.
                c(palette.panel).frame(width: w, height: h * 0.07).offset(y: split)
                ForEach(0..<3) { i in
                    c(palette.lane).frame(width: w, height: h * 0.1).offset(y: split + h * 0.09 + CGFloat(i) * h * 0.12)
                }
                ForEach(Array([(0.04, 0.2), (0.25, 0.28), (0.54, 0.16)].enumerated()), id: \.offset) { _, clip in
                    RoundedRectangle(cornerRadius: 2).fill(c(palette.video))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                        .frame(width: w * clip.1, height: h * 0.1)
                        .offset(x: w * clip.0, y: split + h * 0.09)
                    RoundedRectangle(cornerRadius: 2).fill(c(palette.audio))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                        .frame(width: w * clip.1, height: h * 0.1)
                        .offset(x: w * clip.0, y: split + h * 0.21)
                }
                RoundedRectangle(cornerRadius: 2).fill(c(palette.audio))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                    .frame(width: w * 0.66, height: h * 0.1)
                    .offset(x: w * 0.04, y: split + h * 0.33)
                c(palette.accent).frame(width: 1.5, height: h - split).offset(x: w * 0.36, y: split)
            }
        }
    }
}

// MARK: Shortcuts

/// Listens for the next key press while a shortcut is being changed.
@MainActor
private final class ShortcutRecorder: ObservableObject {
    @Published var note: String?
    private var monitor: Any?
    private var noteTimer: Timer?

    func start(_ action: ShortcutAction) {
        stop()
        ShortcutStore.shared.recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, let action = ShortcutStore.shared.recording else { return e }
                // Escape cancels.
                if let combo = KeyCombo(event: e) {
                    if let taken = ShortcutStore.shared.set(action, to: combo) {
                        let name = NSLocalizedString(taken.title, comment: "")
                        self.show("快捷键 \(combo.display) 已从“\(name)”移至当前操作。")
                    }
                }
                self.stop()
                return nil
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        ShortcutStore.shared.recording = nil
    }

    private func show(_ s: String) {
        note = s
        noteTimer?.invalidate()
        noteTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.note = nil }
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject var keys = ShortcutStore.shared
    @StateObject private var recorder = ShortcutRecorder()
    @State private var search = ""

    /// The skimming choice under Play / Pause shows with it, and for searches about skimming.
    private var showsSkim: Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return matches(.playPause) || (!q.isEmpty && ["悬停", "播放头", "空格", "skim", "playhead", "space"].contains { $0.hasPrefix(q) || q.hasPrefix($0) })
    }

    private func matches(_ a: ShortcutAction) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        let title = NSLocalizedString(a.title, comment: "")
        return title.localizedCaseInsensitiveContains(q) || a.title.lowercased().contains(q) || keys.combos(a).contains { $0.display.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                PageTitle("Shortcuts")
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textFaint)
                    TextField("Search shortcuts", text: $search)
                        .textFieldStyle(.plain)
                        .font(EditorTypeface.ui(size: 12.5))
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
                .padding(.bottom, 16)
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(ShortcutAction.Group.allCases, id: \.self) { group in
                        let actions = ShortcutAction.allCases.filter { $0.group == group && matches($0) }
                        let skim = group == .playback && showsSkim
                        if !actions.isEmpty || skim {
                            VStack(alignment: .leading, spacing: 4) {
                                SectionLabel(text: group.rawValue).padding(.leading, 10)
                                VStack(spacing: 0) {
                                    if skim && !actions.contains(.playPause) { SkimPlayRow() }
                                    ForEach(actions) { a in
                                        ShortcutRow(action: a, keys: keys, recorder: recorder)
                                        if a == .playPause, skim { SkimPlayRow() }
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
                            }
                        }
                    }
                }
              }
              .padding(.horizontal, 24)
              .padding(.vertical, 16)
            }

            Divider().overlay(Theme.stroke)
            HStack {
                Text(recorder.note ?? (keys.recording != nil ? "按下新的快捷键，按 Esc 取消。" : "点击修改快捷键，右键查看更多选项。"))
                    .font(EditorTypeface.ui(size: 11.5))
                    .foregroundStyle(recorder.note != nil ? Theme.text : Theme.textDim)
                    .lineLimit(2)
                Spacer()
                PillButton(title: "Restore Defaults", prominent: false) {
                    recorder.stop()
                    keys.resetAll()
                }
                .disabled(keys.changed.isEmpty)
            }
            .padding(.horizontal, 24)
            .frame(height: 52)
        }
        .onDisappear { recorder.stop() }
    }
}

/// Under Play / Pause: where space plays from while skimming.
private struct SkimPlayRow: View {
    @AppStorage(EditorModel.playFromSkimmerKey) private var fromSkimmer = true

    var body: some View {
        HStack(spacing: 8) {
            Text("↳  While skimming, play from")
                .font(EditorTypeface.ui(size: 12))
                .foregroundStyle(Theme.textDim)
            Spacer()
            SegmentedChoice(options: [(false, "Playhead"), (true, "Skimmer")], selection: $fromSkimmer)
        }
        .padding(.leading, 24)
        .padding(.trailing, 12)
        .frame(height: 34)
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    @ObservedObject var keys: ShortcutStore
    @ObservedObject var recorder: ShortcutRecorder
    @State private var hovering = false

    private var recording: Bool { keys.recording == action }

    var body: some View {
        HStack(spacing: 8) {
            Text(NSLocalizedString(action.title, comment: ""))
                .font(EditorTypeface.ui(size: 12.5))
                .foregroundStyle(Theme.text)
            if keys.isChanged(action) {
                Circle().fill(Theme.accent).frame(width: 5, height: 5).help("Changed from the default")
            }
            Spacer()
            if recording {
                Text("Press keys…")
                    .font(EditorTypeface.ui(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(Capsule().fill(Theme.accent.opacity(0.25)))
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.8)))
            } else if keys.combos(action).isEmpty {
                Text("None").font(EditorTypeface.ui(size: 11.5)).foregroundStyle(Theme.textFaint)
            } else {
                HStack(spacing: 4) {
                    ForEach(keys.combos(action), id: \.self) { KeyCap(text: $0.display) }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(hovering || recording ? 0.05 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { recording ? recorder.stop() : recorder.start(action) }
        .contextMenu {
            Button("Change Shortcut") { recorder.start(action) }
            Button("Remove Shortcut") { keys.clear(action) }
                .disabled(keys.combos(action).isEmpty)
            Button("恢复默认快捷键（\(action.defaults.map(\.display).joined(separator: "、"))）") { keys.reset(action) }
                .disabled(!keys.isChanged(action))
        }
    }
}

private struct KeyCap: View {
    let text: String
    var body: some View {
        Text(NSLocalizedString(text, comment: ""))
            .font(EditorTypeface.ui(size: 11.5, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 7)
            .frame(minWidth: 24, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.ink.opacity(0.1)))
    }
}

// MARK: Magic

private struct MagicSettings: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var server = MCPServer.shared
    @ObservedObject var connect = AgentConnect.shared
    @AppStorage("magicEnabled") private var magicEnabled = true
    @AppStorage("magicShowWork") private var showWork = true

    /// Claude Code only when it's on this Mac.
    private var apps: [AgentApp] {
        [.chatgpt, .claude, .claudeCode].filter { $0 != .claudeCode || connect.states[$0] != .missing }
    }

    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            PageTitle("Magic")
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Magic")
                    VStack(spacing: 0) {
                        ToggleRow(title: "Enable Magic",
                                  note: "在本机快速剪辑，或向智能助手描述剪辑要求。关闭后将隐藏智能剪辑按钮。",
                                  isOn: $magicEnabled, boxed: false)
                        Divider().overlay(Theme.stroke)
                        ToggleRow(title: "Show Magic at work",
                                  note: "显示智能助手操作时间线的过程。关闭后直接显示剪辑结果，支持撤销。",
                                  isOn: $showWork, boxed: false)
                            .disabled(!magicEnabled)
                            .opacity(magicEnabled ? 1 : 0.4)
                    }
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "AI apps")
                    VStack(spacing: 0) {
                        ForEach(Array(apps.enumerated()), id: \.element) { i, app in
                            if i > 0 { Divider().overlay(Theme.stroke).padding(.leading, 58) }
                            AppRow(app: app, state: connect.states[app] ?? .ready, connect: connect)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
                    Text("Connected apps use your own Claude or ChatGPT plan; no API key needed. Disconnecting stops Editroom answering that app, for Magic and for edits you ask for in the app.")
                        .font(EditorTypeface.ui(size: 11))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Editing from other apps")
                    ToggleRow(title: "Let AI apps edit in Editroom",
                              note: server.enabled
                                ? "已连接的本机应用可以编辑当前工程。每次修改均可撤销。"
                                : "已关闭外部连接，仍可使用本机快速剪辑。",
                              isOn: $server.enabled)
                    OwnAgentRow(enabled: server.enabled)
                    if let problem = server.problem, server.enabled {
                        Text(problem).font(EditorTypeface.ui(size: 11.5)).foregroundStyle(Color(hex: 0xE5735C))
                    }
                    // Only agents that have done something in the last minute.
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        let active = server.clients.values.filter { context.date.timeIntervalSince($0.lastSeen) < 60 }
                        if !active.isEmpty {
                            HStack(spacing: 10) {
                                Text("Working now:").font(EditorTypeface.ui(size: 11.5)).foregroundStyle(Theme.textDim)
                                ForEach(active.sorted { $0.lastSeen > $1.lastSeen }) { c in
                                    HStack(spacing: 5) {
                                        Circle().fill(Color(nsColor: MCPTools.color(for: c.name))).frame(width: 7, height: 7)
                                        Text(c.name).font(EditorTypeface.ui(size: 11.5, weight: .medium)).foregroundStyle(Theme.text)
                                    }
                                }
                            }
                        }
                    }
                }
            }
          }
          .padding(.horizontal, 24)
          .padding(.vertical, 16)
        }
        .onAppear { connect.refresh() }
        // Back from Claude or ChatGPT: see what changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            connect.refresh()
        }
    }
}

/// For AI apps without a Connect button: one prompt to paste into them, which they follow to connect and start.
private struct OwnAgentRow: View {
    let enabled: Bool
    @State private var copied = false

    private var prompt: String {
        let launcher = Bundle.main.executablePath ?? "/Applications/一宸国学文化.app/Contents/MacOS/Editroom"
        return """
        Connect to Editroom, the video editor on my Mac, and edit only through its MCP tools (never screenshots or clicks). \
        Its MCP server runs as the command "\(launcher)" with the argument --mcp (stdio; it opens Editroom when needed), \
        or at \(MCPServer.endpoint) (Streamable HTTP) while Editroom is open. Add it to your MCP settings as "ai_jianpian_mac" \
        (or use the entry if it's already there). Until its tools appear in a new session, call the address directly. \
        Then call get_project and list_media, and follow the instructions Editroom sends when you connect.
        """
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Connect another AI app").font(EditorTypeface.ui(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Using a different AI app? Copy this prompt and paste it in, and it connects itself and can start editing.")
                    .font(EditorTypeface.ui(size: 11.5)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            } label: {
                // Always as wide as "Copy Prompt", so the note beside it doesn't rewrap when it says "Copied".
                ZStack {
                    Text("Copy Prompt").hidden()
                    Text(copied ? "Copied" : "Copy Prompt")
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

private struct ToggleRow: View {
    let title: String
    let note: String
    @Binding var isOn: Bool
    /// In its own box; false when it shares one with other rows.
    var boxed = true

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(NSLocalizedString(title, comment: "")).font(EditorTypeface.ui(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(note)
                    .font(EditorTypeface.ui(size: 11.5))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                // Small, like the rest of Editroom's controls (the standard switch looks oversized here).
                .controlSize(.small)
                .tint(Theme.accent)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(boxed ? Theme.field : .clear))
    }
}

private struct AppRow: View {
    let app: AgentApp
    let state: AgentConnect.State
    let connect: AgentConnect

    private var icon: NSImage? {
        let id: String? = switch app {
        case .claude, .claudeCode: AgentConnect.claudeBundleID
        case .chatgpt: AgentConnect.chatgptBundleIDs.first { AgentConnect.appURL($0) != nil }
        }
        guard let id, let url = AgentConnect.appURL(id) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private var note: String {
        switch (app, state) {
        case (_, .missing): "尚未安装。"
        case (_, .working): "正在连接…"
        case (_, .failed(let message)): message
        case (.claude, .ready):
            connect.claudeAppOff && connect.claudeExtensionInstalled
                ? "已断开。要移除 Claude 的扩展，请前往其设置中的扩展页面。"
                : "将本剪辑器添加为 Claude 的扩展。"
        case (.claude, .waiting): "在 Claude 中点击安装即可完成连接。"
        case (.claude, .connected): "已连接，可使用 Claude 剪辑。"
        case (.chatgpt, .ready): "将本剪辑器连接到 ChatGPT 应用中的 Codex。"
        case (.chatgpt, .connected): "已连接，可使用 ChatGPT 剪辑。"
        case (.claudeCode, .ready): "允许 Claude Code 为你的工程执行剪辑。"
        case (.claudeCode, .connected): "已连接。新的 Claude Code 会话可以剪辑当前工程。"
        default: ""
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let icon { Image(nsImage: icon).resizable() } else {
                    RoundedRectangle(cornerRadius: 7).fill(Theme.raised)
                }
            }
            .frame(width: 32, height: 32)
            .opacity(state == .missing ? 0.5 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.title).font(EditorTypeface.ui(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(note)
                    .font(EditorTypeface.ui(size: 11.5))
                    .foregroundStyle(isFailed ? Color(hex: 0xE5735C) : Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            button
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var isFailed: Bool { if case .failed = state { true } else { false } }

    @ViewBuilder private var button: some View {
        switch state {
        case .missing:
            if let url = app.download {
                PillButton(title: "下载 \(app.title)", prominent: false) { NSWorkspace.shared.open(url) }
            }
        case .working:
            ProgressView().controlSize(.small).frame(width: 60)
        case .waiting:
            HStack(spacing: 6) {
                PillButton(title: "Cancel", prominent: false) { connect.cancelWaiting() }
                PillButton(title: "Open Claude Again", prominent: false) { connect.reopenClaude() }
            }
        case .connected:
            PillButton(title: "Disconnect", prominent: false) { connect.disconnect(app) }
        case .ready:
            PillButton(title: "Connect", prominent: true) {
                // Connecting an app means letting AI apps in.
                if !MCPServer.shared.enabled { MCPServer.shared.enabled = true }
                connect.connect(app)
            }
        case .failed:
            PillButton(title: "Try Again", prominent: true) { connect.connect(app) }
        }
    }
}

// MARK: Updates

/// Which version this is, and checking for new ones (Updates).
private struct UpdateSettings: View {
    @ObservedObject private var updates = Updates.shared
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—" }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageTitle(EditorBrand.name)
            Card(title: "本机版本") {
                Row(name: "软件版本", value: "\(EditorBrand.version) (\(build))")
                Row(name: "基于", value: "Editroom 1.2.2 · MIT")
                Toggle("发现新版本时自动弹窗提醒", isOn: Binding(get: { updates.automatic }, set: { updates.automatic = $0 }))
                if let available = updates.availableVersion {
                    Text("发现新版本 \(available)，点击「立即升级…」可弹出更新窗口。").font(.caption).foregroundStyle(Theme.accent)
                }
                HStack {
                    PillButton(title: updates.contacting ? "正在联网检查…" : (updates.sessionInProgress ? "显示更新窗口" : (updates.availableVersion != nil ? "立即升级…" : "检查更新…")), prominent: true) { updates.check() }.disabled(!updates.canCheck || updates.contacting)
                    PillButton(title: "配置更新访问", prominent: false) { updates.configureAccess() }.disabled(updates.contacting)
                    PillButton(title: "查看发布页", prominent: false) { NSWorkspace.shared.open(UpdateAccess.releasePage) }
                }
                if let message = updates.problem { Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
        }
        .padding(24)
    }

    private struct Card<Content: View>: View {
        let title: String
        @ViewBuilder let content: Content
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(NSLocalizedString(title, comment: "")).font(EditorTypeface.ui(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.field))
        }
    }

    private struct Row: View {
        let name: String
        let value: String
        var body: some View {
            HStack(spacing: 8) {
                Text(NSLocalizedString(name, comment: "")).foregroundStyle(Theme.textDim)
                Text(value).foregroundStyle(Theme.text).textSelection(.enabled)
            }
            .font(EditorTypeface.ui(size: 12.5))
        }
    }
}
