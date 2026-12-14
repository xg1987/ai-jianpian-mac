import AppKit
import SwiftUI

/// The same editor is used in the inspector column and its optional separate window.
struct MagicPanel: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var ai = MagicAgent.shared
    @ObservedObject private var state = MagicState.shared

    @ObservedObject private var voice: MagicVoice
    init(model: EditorModel) {
        self.model = model
        self.voice = model.magicVoice
    }

    private var working: Bool { ai.running || state.busy || state.stage != nil }
    private var detached: Bool { model.magicPlacement == .window }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("智能剪辑")
                    .font(EditorTypeface.ui(size: 14, weight: .semibold))
                Spacer()
                Button {
                    if detached { MagicPanelWindow.shared.close() }
                    else { MagicPanelWindow.shared.show(model) }
                } label: {
                    Image(systemName: detached ? "sidebar.right" : "macwindow.on.rectangle")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(detached ? "返回右侧栏" : "在独立窗口打开")
                .help(detached ? "返回右侧栏" : "在独立窗口打开")
                Button {
                    model.magicPlacement = .hidden
                    MagicPanelWindow.shared.close()
                } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("收起智能剪辑")
                .help("收起智能剪辑")
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(height: 44)
            Hairline()
            AITabs(selection: $ai.tab)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .disabled(working)
                .onChange(of: ai.tab) { _, _ in voice.cancel() }
            if ai.tab == .chatgpt {
                Picker("ChatGPT 连接方式", selection: $ai.chatGPTConnection) {
                    Text("Codex 登录").tag(MagicAgent.ChatGPTConnection.codex)
                    Text("API Key").tag(MagicAgent.ChatGPTConnection.apiKey)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("ChatGPT 连接方式")
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .disabled(working)
                .onChange(of: ai.chatGPTConnection) { _, _ in voice.cancel() }
            }
            if ai.tab == .gemini {
                Picker("Gemini 连接方式", selection: $ai.geminiConnection) {
                    Text("账号登录 (CLI)").tag(MagicAgent.GeminiConnection.cli)
                    Text("API Key").tag(MagicAgent.GeminiConnection.apiKey)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Gemini 连接方式")
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .disabled(working)
                .onChange(of: ai.geminiConnection) { _, _ in voice.cancel() }
            }
            Hairline()
            if working {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(ai.running ? (ai.status ?? "正在分析素材") : (state.status ?? "正在处理剪辑"))
                        .font(EditorTypeface.ui(size: 12))
                        .foregroundStyle(Theme.text)
                    Spacer()
                    PillButton(title: "停止", prominent: false) { MagicShow.stopAll() }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            GeometryReader { area in
                VStack(spacing: 0) {
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                if let excerpt = model.courseExcerpt {
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack {
                                            Text("已选原课片段").font(EditorTypeface.ui(size: 13, weight: .semibold))
                                            Spacer()
                                            Button("重新选段") { model.openReadingPanel() }.disabled(working)
                                        }
                                        Text(excerpt.timeLabel).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.accent)
                                        Text(excerpt.text).font(EditorTypeface.ui(size: 14)).textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                                }
                                if !voice.reply.isEmpty {
                                    Hairline()
                                    VStack(alignment: .leading, spacing: 6) {
                                        Label("语音回复", systemImage: "waveform")
                                            .font(EditorTypeface.ui(size: 11)).foregroundStyle(Theme.textDim)
                                        Text(voice.reply).font(EditorTypeface.ui(size: 12.5))
                                            .foregroundStyle(Theme.text).textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                                }
                                if let note = model.magicNote {
                                    Hairline()
                                    MagicNoteView(note: note, model: model) { model.magicNote = nil }
                                        .id(note.id)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onChange(of: model.magicNote?.id) { _, id in
                            if let id { scroll.scrollTo(id, anchor: .top) }
                        }
                    }
                    Hairline()
                    ScrollView {
                        MagicRequestForm(model: model, ai: ai, voice: voice)
                            .disabled(working)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // Size the scroll viewport to the current form in the same layout pass.
                    .frame(maxHeight: max(0, area.size.height * 0.58))
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel)
        .preferredColorScheme(Theme.scheme)
    }
}

@MainActor
final class MagicPanelWindow: NSObject, NSWindowDelegate {
    static let shared = MagicPanelWindow()
    private var window: NSWindow?
    private weak var model: EditorModel?

    func show(_ model: EditorModel) {
        close()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 600),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = "智能剪辑"
        panel.minSize = NSSize(width: 340, height: 300)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        self.model = model
        window = panel
        model.magicPlacement = .window
        panel.contentView = NSHostingView(rootView: MagicPanel(model: model))
        panel.center()
        panel.setFrameAutosaveName("MagicPanelWindow")
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        if model?.magicPlacement == .window { model?.magicPlacement = .sidebar }
        window = nil
        model = nil
    }
}
