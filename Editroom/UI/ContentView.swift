import SwiftUI
import AppKit

struct ContentView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var layout = PanelLayout.shared
    @State private var dropTargeted = false
    @State private var section = EditingSection.media
    /// While Magic works the editor is locked: nothing under the mouse reacts (hover, scrubbing).
    @ObservedObject private var magic = MagicState.shared
    private var locked: Bool { magic.stage != nil }
    @Environment(\.openSettings) private var openSettings
    /// A new theme rebuilds the editor's views, so every colour is read again.
    @ObservedObject private var themes = ThemeStore.shared

    var body: some View {
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            // Leave space for the viewer and for the cards beside the directory.
            let maxLibraryWidth = max(320, min(620, geo.size.width - 480))
            let libraryWidth = min(layout.libraryWidth, maxLibraryWidth)
            let maxDirectoryWidth = min(300, libraryWidth - 180)
            let maxInspectorWidth = max(260, min(640, geo.size.width - libraryWidth - 220))
            if model.viewerOnly {
                PreviewView(model: model)
            } else {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    ForEach(EditingSection.allCases, id: \.self) { item in sectionTab(item) }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 56)
                .background(Theme.panel)
                Hairline()
                HStack(spacing: 0) {
                    EditingLibrary(model: model, section: section,
                                   directoryWidth: min(layout.directoryWidth, maxDirectoryWidth)) { x in
                        layout.directoryWidth = min(maxDirectoryWidth, max(80, x - frame.minX))
                    }
                        .id(section)
                        .frame(width: libraryWidth)
                        // `--library-width N` (testing): the Media panel that wide.
                        .onAppear {
                            let args = CommandLine.arguments
                            if let k = args.firstIndex(of: "--library-width"), args.count > k + 1, let w = Double(args[k + 1]) {
                                layout.libraryWidth = min(620, max(320, w))
                            }
                        }
                        .background(MagicAnchor(key: "library"))
                    Splitter(vertical: true) { x in
                        layout.libraryWidth = min(maxLibraryWidth, max(320, x - frame.minX))
                    }
                    PreviewView(model: model)
                    Splitter(vertical: true) { x in
                        layout.inspectorWidth = min(maxInspectorWidth, max(260, frame.maxX - x))
                    }
                    InspectorView(model: model)
                        .frame(width: min(layout.inspectorWidth, maxInspectorWidth))
                        .background(MagicAnchor(key: "inspector"))
                }
                .allowsHitTesting(!locked)
                Splitter(vertical: false) { y in
                    layout.timelineHeight = min(max(200, geo.size.height - 240), max(170, frame.maxY - y))
                }
                TimelinePanel(model: model)
                    .frame(height: min(layout.timelineHeight, max(170, geo.size.height - 240)))
                    .allowsHitTesting(!locked)
            }
            .onChange(of: model.mediaReveal) { _, reveal in if reveal != nil { section = .media } }
            // A Media item being scrubbed when Magic starts lets the viewer go back.
            .onChange(of: locked) { _, now in if now { model.sourcePreview.clear() } }
            // A hairline under the title bar.
            .overlay(alignment: .top) { Hairline(solid: true) }
            }
        }
        .id(themes.look)
        .background(Theme.bg)
        // Files dropped anywhere the timeline or library doesn't handle them are imported.
        // It lights up the Media panel, where they go, rather than the whole window.
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadURLs(providers) { model.handleOpen($0) }
            return true
        }
        .onChange(of: dropTargeted) { _, on in model.importDropHover = on }
        // Files from other apps are caught here first, so they vanish into Media as they're dropped
        // (the drop above stays as a fallback).
        .overlay { WindowDropCatcher(model: model) }
        .preferredColorScheme(Theme.scheme)
        .sheet(isPresented: $model.showExport) {
            ExportSheet(model: model)
        }
        // "Manage AI Agents" (and `--show-agents`): Settings, on its Magic tab.
        .onChange(of: model.showAgents) { _, show in
            guard show else { return }
            // (`--settings-tab shortcuts|magic|updates`, testing: that tab instead.)
            let args = CommandLine.arguments
            let tab = args.firstIndex(of: "--settings-tab").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "magic"
            UserDefaults.standard.set(tab, forKey: "settingsTab")
            openSettings()
            model.showAgents = false
        }
        .alert("Import", isPresented: Binding(get: { model.importError != nil }, set: { if !$0 { model.importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.importError ?? "")
        }
        .onAppear {
            KeyCommands.install()
            AppDelegate.shared?.model = model
        }
    }
    private func sectionTab(_ item: EditingSection) -> some View {
        Button { section = item } label: {
            VStack(spacing: 3) {
                Image(systemName: item.symbol).font(.system(size: 17, weight: .medium))
                Text(item.rawValue).font(EditorTypeface.ui(size: 12, weight: .medium))
            }
            .frame(width: 55, height: 46)
            .contentShape(Rectangle())
            .foregroundStyle(section == item ? (item == .captions ? SpeechToolsPanel.accent : Theme.accent) : Theme.textDim)
            .background(RoundedRectangle(cornerRadius: 7).fill(section == item ? Theme.raised : .clear))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.rawValue)
        .accessibilityAddTraits(section == item ? .isSelected : [])
    }
}

enum EditingSection: String, CaseIterable {
    case media = "素材", audio = "音频", text = "文本", captions = "字幕", effects = "特效", transitions = "转场"

    var symbol: String {
        switch self {
        case .media: "rectangle.stack"
        case .audio: "music.note"
        case .text: "textformat"
        case .captions: "captions.bubble"
        case .effects: "sparkles"
        case .transitions: "rectangle.2.swap"
        }
    }
}

struct SectionToolsPanel: View {
    @ObservedObject var model: EditorModel
    let section: EditingSection

    private var pictures: Set<UUID> {
        model.project.unlocked(Set(model.project.clips.filter {
            model.selection.contains($0.id) && ($0.kind == .video || $0.kind == .image)
        }.map(\.id)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch section {
                case .audio:
                    Button("导入音频") { model.showImportPanel(audioOnly: true) }
                    ForEach(model.project.assets.filter { $0.kind == .audio }) { asset in
                        Button { model.addAtPlayhead(.asset(asset.id)) } label: {
                            Label(asset.name, systemImage: "plus.circle").lineLimit(2)
                        }.help("添加到播放头所在位置")
                    }
                case .text:
                    Button("新建标题") { model.addAtPlayhead(.text) }
                    ForEach(model.project.clips.filter { $0.kind == .text }.sorted { $0.start < $1.start }) { clip in
                        Button(clip.text.string) { model.selection = [clip.id]; model.seek(to: clip.start) }
                    }
                case .effects:
                    if pictures.isEmpty { Text("先在时间线选择视频或图片").foregroundStyle(Theme.textDim) }
                    ForEach(BuiltInLook.all.map(\.name), id: \.self) { look in
                        Button(NSLocalizedString(look, comment: "")) {
                            let ids = pictures
                            model.mutate { project in
                                for i in project.clips.indices where ids.contains(project.clips[i].id) {
                                    var grade = project.clips[i].grade ?? ColorGrade()
                                    grade.look = look
                                    grade.off = false
                                    project.clips[i].grade = grade
                                }
                            }
                        }.disabled(pictures.isEmpty)
                    }
                case .transitions:
                    if !model.canAddDissolve { Text("选择时间线上与另一段相接的画面片段").foregroundStyle(Theme.textDim) }
                    ForEach(TransitionKind.allCases, id: \.self) { kind in
                        Button(NSLocalizedString(kind.label, comment: "")) {
                            guard let target = model.dissolveTarget else { return }
                            var transition = target.transitionIn ?? Transition()
                            transition.kind = kind
                            model.setTransition(into: target.id, transition)
                        }.disabled(!model.canAddDissolve)
                    }
                default: EmptyView()
                }
            }
            .buttonStyle(LibraryActionButtonStyle())
            .font(EditingLibrary.directoryFont)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel)
    }
}



/// The window: the tab in front's editor under a title bar of tabs. A new tab in front builds the
/// editor again for its project; the title bar stays.
struct WindowRoot: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var themes = ThemeStore.shared
    @AppStorage("magicEnabled") private var magicEnabled = true
    @State private var width: CGFloat = 1480

    var body: some View {
        let model = workspace.active
        ContentView(model: model)
            .font(EditorTypeface.ui(size: NSFont.systemFontSize))
            .id(ObjectIdentifier(model))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            // The title bar in the panel black, not macOS's lighter default.
            .toolbarBackground(Theme.panel, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            .toolbar {
                // One item across the title bar from the traffic lights: the tabs, then Magic and Export.
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 0) {
                        TabStrip(workspace: workspace)
                            .padding(.trailing, 14)
                        ExportProgressPill(queue: model.exports)
                        if magicEnabled {
                            MagicButton(model: model)
                                .padding(.trailing, 8)
                        }
                        PillButton(title: "导出", prominent: true) { model.showExport = true }
                            .help("导出（\(ShortcutStore.shared.combos(.export).first?.display ?? "⌘E")）")
                    }
                    .frame(width: max(560, width - 104))
                    .id(themes.look)
                }
                .withoutGlass()
            }
    }
}

/// Bare-key shortcuts (space, V, C, arrows…) that should work anywhere except while typing.
@MainActor
enum KeyCommands {
    private static var installed = false
    /// The editor window, where the bare-key shortcuts work.
    private static weak var editor: NSWindow?

    static func install() {
        guard !installed else { return }
        installed = true
        // Hand the Dock the icon directly rather than relying on its cache of this bundle path.
        if let icon = NSImage(named: "AppIcon") { NSApp.applicationIconImage = icon }
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain {
                window.backgroundColor = Theme.NS.panel
                window.titlebarAppearsTransparent = true
            }
            ThemeStore.shared.apply()
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event, Workspace.shared.active) ? nil : event }
        }
    }

    private static func handle(_ e: NSEvent, _ model: EditorModel) -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        let keys = ShortcutStore.shared
        // Settings is recording a shortcut: the key is for it.
        if keys.recording != nil { return false }
        // While the magic show runs, keys are handled by the show (any key skips to the end).
        if MagicShow.isRunning { return false }
        let combo = KeyCombo(event: e)
        if let responder = window.firstResponder, responder is NSText {
            // Plain keys that are also menu shortcuts (S, R, K, ⌫…) would be taken by the menu before the
            // text field sees them, so hand them straight to the window to be typed.
            if let combo, keys.isTypedMenuKey(combo) {
                window.sendEvent(e)
                return true
            }
            return false
        }
        // Only the editor window gets these; sheets, panels and Settings keep their keys. It's remembered from
        // the timeline, which the full-screen viewer takes out of the window.
        if let w = TimelineCanvas.current?.window { editor = w }
        guard editor === window, window.attachedSheet == nil, window.sheetParent == nil,
              !(window is NSPanel) else {
            // A plain key that's a menu shortcut (⌫, S, K…) would be taken by the menu and act on the timeline behind:
            // it goes to the window in front instead.
            if let combo, keys.isTypedMenuKey(combo) {
                window.sendEvent(e)
                return true
            }
            return false
        }

        if e.keyCode == 53, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if model.viewerOnly { model.toggleViewerFullScreen(); return true }
            model.selection = []
            model.mediaSelection = []
            model.folderSelection = []
            model.incomingSelection = []
            model.tool = .move
            return true
        }
        guard let combo, let action = keys.action(for: combo) else { return false }
        // A menu item's own ⌘ shortcut goes to the menu, so it flashes; its others (New's ⌘T) are taken here.
        if action.inMenu, combo.command, combo == keys.combos(action).first { return false }
        perform(action, model)
        return true
    }

    static func perform(_ a: ShortcutAction, _ model: EditorModel) {
        switch a {
        case .new: model.newProject()
        case .open: model.openProject()
        case .save: model.save()
        case .saveAs: model.saveAs()
        case .importMedia: model.showImportPanel()
        case .export: model.showExport = true
        case .closeTab: Workspace.shared.closeActive()
        case .previousTab: Workspace.shared.selectPrevious()
        case .nextTab: Workspace.shared.selectNext()
        case .undo: model.undo()
        case .redo: model.redo()
        case .playPause: model.togglePlay()
        case .stepBack: model.step(frames: -1)
        case .stepForward: model.step(frames: 1)
        case .previousEdit: model.jumpToEdit(forward: false)
        case .nextEdit: model.jumpToEdit(forward: true)
        case .goToStart: model.seek(to: 0)
        case .goToEnd: model.seek(to: model.project.duration)
        case .loop: model.loop.toggle()
        case .fullScreenViewer: model.toggleViewerFullScreen()
        case .selectTool: model.tool = .move
        case .cutTool: model.tool = .cut
        case .split: model.splitAtPlayhead()
        case .addDissolve: model.addTransitionAtPlayhead()
        case .detachAudio: model.detachAudio()
        case .duplicate: model.duplicateSelection()
        case .freezeFrame: model.freezeFrame()
        case .reverse: model.reverseSelection()
        case .copyProperties: model.copyProperties()
        case .pasteProperties: model.pasteProperties()
        case .copyGrade: model.copyGrade()
        case .pasteGrade: model.pasteGrade()
        case .delete: model.deleteSelected()
        case .rippleDelete: model.deleteSelected(ripple: true)
        case .rippleTrimStart: model.rippleTrim(head: true)
        case .rippleTrimEnd: model.rippleTrim(head: false)
        case .revealInMedia: model.revealInMedia()
        case .addText: model.addAtPlayhead(.text)
        case .addMarker: model.addMarker()
        case .setIn: model.setInPoint()
        case .setOut: model.setOutPoint()
        case .clearInOut: model.clearRange()
        case .zoomIn: model.zoom(by: 1.4)
        case .zoomOut: model.zoom(by: 1 / 1.4)
        case .zoomToFit: model.zoomToFit()
        case .snapping: model.snapping.toggle()
        case .sticky: model.sticky.toggle()
        case .skimming: model.skimming.toggle()
        case .audioScrubbing: model.audioScrub.toggle()
        }
    }
}

extension ToolbarContent {
    /// Opts a toolbar item out of the system's shared glass background where that exists.
    @ToolbarContentBuilder
    func withoutGlass() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}


/// Starts the magic edit. With Claude or ChatGPT on this Mac, it asks what to make first, the AI works
/// it out in the background, and the swarm plays it onto the timeline. Without one, the swarm builds a
/// cut on its own. While the AI works, a click stops it.
struct MagicButton: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var state = MagicState.shared
    @ObservedObject var ai = MagicAgent.shared
    @ObservedObject var connections = AgentConnect.shared
    @State private var hovering = false

    private var hasMedia: Bool { model.project.assets.contains { $0.kind != .audio } || !model.project.clips.isEmpty }
    /// What Magic is doing, shown beside the button ("Looking at kareoke", "Analyzing 3 of 5", "Editing");
    /// the button itself names who is working.
    private var status: String? {
        if ai.running {
            if let stage = state.stage {
                // What it's doing right now, while the thinking show runs; the swarm says "Editing".
                if stage != "Editing", let doing = state.activity { return Self.sentence(doing) }
                return stage
            }
            guard let s = ai.status else { return nil }
            if let name = ai.agent?.name, s.hasPrefix("\(name) is ") { return Self.sentence(String(s.dropFirst(name.count + 4))) }
            return s
        }
        return ai.ready ?? state.status ?? state.stage
    }
    private static func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    private static func clipped(_ s: String) -> String { s.count > 40 ? String(s.prefix(39)) + "…" : s }
    /// Who's working, in the button: Claude or ChatGPT, or Local for Editroom's own cut.
    private var worker: String? {
        if ai.running { return ai.agent?.name }
        return state.busy || state.stage != nil ? "Local" : nil
    }
    /// While Magic works, hovering offers Stop in the same space.
    private var offerStop: Bool { working && hovering }
    /// Anything Magic is doing that Stop (or esc) can stop: an AI working, Local reading or studying, the
    /// thinking show, or the swarm.
    private var working: Bool { ai.running || state.busy || state.stage != nil }

    /// One of the button's faces.
    private func face(_ text: String, spinning: Bool = false, icon: String = "wand.and.sparkles") -> some View {
        HStack(spacing: 5) {
            if spinning {
                ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: 12, height: 12)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.text)
            }
            Text(text)
                .font(EditorTypeface.ui(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.text)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            // Right-aligned, so it grows to the left, away from the button.
            // Kept at its own size (long ones cut short by hand): in the toolbar, anything that can
            // shrink is shrunk, and the button must never be.
            Text(Self.clipped(status ?? ""))
                .font(EditorTypeface.ui(size: 11.5))
                .foregroundStyle(Theme.text.opacity(0.6))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .id(status ?? "")
                .transition(.opacity)
                .animation(.easeOut(duration: 0.2), value: status)
                .allowsHitTesting(false)
            button.fixedSize().layoutPriority(1)
        }
        .fixedSize()
    }

    private var button: some View {
        Button {
            if working { MagicShow.stopAll() }
            else {
                connections.refresh()
                ai.note = nil
                ai.asking = true
            }
        } label: {
            ZStack {
                // Sized for who's working (or Magic), with room for Stop: it changes size only when a run
                // starts or ends, never during one.
                face(worker ?? "智能剪辑", spinning: worker != nil).hidden()
                face("Stop", icon: "stop.fill").hidden()
                Group {
                    if let worker {
                        face(worker, spinning: true)
                    } else {
                        // Finished while away: sparkles until they're back.
                        face("智能剪辑", icon: ai.ready != nil ? "sparkles" : "wand.and.sparkles")
                    }
                }
                .opacity(offerStop ? 0 : 1)
                HStack(spacing: 5) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text("Stop")
                        .font(EditorTypeface.ui(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
                .opacity(offerStop ? 1 : 0)
            }
            .padding(.horizontal, 11)
            .frame(height: 26)
            .fixedSize()
            .background(Capsule().fill(Theme.ink.opacity(hovering ? 0.14 : 0.08)))
            .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.05)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(MagicAnchor(key: "magicButton"))
        .disabled(!working && (!hasMedia || MagicShow.isRunning))
        .opacity(hasMedia || working ? 1 : 0.4)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        // Which AIs are connected can change in AI Agents or in the apps themselves.
        .onAppear { connections.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            connections.refresh()
        }
        .help(working ? "停止智能剪辑（Esc）" : !hasMedia ? "请先导入素材"
              : "使用智能助手或快速剪辑")
        // One popover: what to make, or what the AI said when it finished.
        .popover(isPresented: Binding(get: { ai.asking || ai.note != nil },
                                      set: { if !$0 { ai.asking = false; ai.note = nil } }), arrowEdge: .bottom) {
            Group {
                if let note = ai.note {
                    MagicNoteView(note: note, model: model) { ai.note = nil }
                } else {
                    MagicPopover(model: model, ai: ai) { ai.asking = false }
                }
            }
            // The whole popover, arrow included, in the panel colour: otherwise its lighter system
            // background flickers through at the top while it resizes.
            .presentationBackground(Theme.panel)
        }
    }
}
