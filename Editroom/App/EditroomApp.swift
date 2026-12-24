import SwiftUI

/// Receives files dropped on the Dock icon or opened with the app from Finder. They can arrive
/// before the editor exists, so they wait until it does.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var pending: [URL] = []
    private var previewMaintenance: Timer?
    /// Files dropped on the icon or opened from Finder while Editroom was quit: it starts on a new
    /// project with them, instead of reopening the last one.
    private(set) var openedAtLaunch = false
    private(set) var launching = true

    @MainActor weak var model: EditorModel? {
        didSet {
            flush()
            if let model { MCPServer.shared.attach(model) }
        }
    }

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    /// The very first time Editroom opens, its window fills the screen (less the menu bar and Dock).
    /// After that macOS remembers whatever size the person leaves it at.
    private func fillScreenOnFirstLaunch() {
        let key = "filledScreenOnFirstLaunch"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        var token: NSObjectProtocol?
        let fill: (NSWindow) -> Void = { window in
            guard !UserDefaults.standard.bool(forKey: key),
                  window.identifier?.rawValue.hasPrefix("main") == true,
                  let screen = window.screen ?? NSScreen.main else { return }
            window.setFrame(screen.visibleFrame, display: true, animate: false)
            UserDefaults.standard.set(true, forKey: key)
            if let token { NotificationCenter.default.removeObserver(token) }
        }
        token = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { if let w = note.object as? NSWindow { fill(w) } }
        }
        DispatchQueue.main.async { NSApp.windows.forEach(fill) }
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        var urls: [URL] = []
        let count = list.numberOfItems
        // A single file can come as the item itself rather than a list of one.
        for i in 0..<max(count, 1) {
            let item = count > 0 ? list.atIndex(i + 1) : list
            if let url = item?.fileURLValue { urls.append(url) }
        }
        guard !urls.isEmpty else { return }
        application(NSApp, open: urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Files dropped on the Dock icon or opened from Finder once Editroom is running come here directly. Left to
        // SwiftUI, each one presented the window again, fading it out and back in. (Set after SwiftUI's own handler,
        // which replaces one set any earlier; files that open the app still arrive through it, as the window opens.)
        DispatchQueue.main.async {
            NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(self.openDocuments(_:withReply:)),
                                                         forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
        }
        // Files that open the app arrive just before this; any after it are dropped on a running Editroom.
        DispatchQueue.main.async { self.launching = false }
        fillScreenOnFirstLaunch()
        Updates.shared.start()
        ChannelReports.shared.primeExportAngles(enabled:UserDefaults.standard.bool(forKey:ClassroomDefaults.enabledKey))
        ChannelReports.shared.start()
        MediaAssistant.cleanup()
        // macOS adds Services to the app menu, and Writing Tools, AutoFill, Start Dictation and Emoji &
        // Symbols to the Edit menu. None of them help with editing video, so they come out once the menus
        // exist, and again whenever they're put back (SwiftUI rebuilds menus as commands change).
        DispatchQueue.main.async { MenuCleanup.removeExtras() }
        DispatchQueue.global(qos: .utility).async {
            CacheMaintenance.pruneOldUpdateArchives()
            CacheMaintenance.maintainPreviews()
        }
        previewMaintenance = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { _ in
            DispatchQueue.global(qos: .utility).async { CacheMaintenance.maintainPreviews() }
        }
        if CommandLine.arguments.contains("--dump-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                for top in NSApp.mainMenu?.items ?? [] {
                    NSLog("MENU %@", top.title)
                    for i in top.submenu?.items ?? [] {
                        NSLog("MENU    %@ [%@ %lu] %@%@", i.title, i.keyEquivalent, i.keyEquivalentModifierMask.rawValue, i.action.map { NSStringFromSelector($0) } ?? "-", i.isEnabled ? "" : " (off)")
                    }
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { note in
            // Tidied once SwiftUI has finished updating the menus, never in the middle of it.
            MainActor.assumeIsolated { MenuCleanup.scheduleTidy() }
        }
    }

    /// Confirm the final writes while termination can still be cancelled.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { Workspace.shared.confirmQuit() } ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        previewMaintenance?.invalidate()
        model?.magicVoice.cancel()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            if launching { openedAtLaunch = true }
            pending += urls
            flush()
        }
    }

    @MainActor private func flush() {
        guard model != nil, !pending.isEmpty else { return }
        let urls = pending
        pending = []
        Workspace.shared.openFromOutside(urls, atLaunch: openedAtLaunch && !flushedOnce)
        flushedOnce = true
    }
    private var flushedOnce = false
}

/// Takes macOS's extra menu items back out, found by what they do rather than their titles so it holds in
/// any language, then tidies the separators they leave behind.
@MainActor
enum MenuCleanup {
    private static var tidyPending = false

    /// One tidy of the whole menu bar after the current round of menu changes.
    static func scheduleTidy() {
        guard !tidyPending else { return }
        tidyPending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                tidyPending = false
                removeExtras()
            }
        }
    }

    static func removeExtras() {
        for top in NSApp.mainMenu?.items ?? [] {
            if let menu = top.submenu { removeExtras(in: menu) }
        }
    }

    static func removeExtras(in menu: NSMenu) {
        menu.items.filter(isExtra).forEach(menu.removeItem)
        // macOS adds Enter Full Screen to the end of View; it gets a line of its own above it.
        if let i = menu.items.firstIndex(where: { $0.action == #selector(NSWindow.toggleFullScreen(_:)) }),
           i > 0, !menu.items[i - 1].isSeparatorItem {
            menu.insertItem(.separator(), at: i)
        }
        // No separator at either end of a menu, or two in a row.
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        for i in stride(from: menu.items.count - 1, to: 0, by: -1) where menu.items[i].isSeparatorItem && menu.items[i - 1].isSeparatorItem {
            menu.removeItem(at: i)
        }
    }

    private static func isExtra(_ item: NSMenuItem) -> Bool {
        // Close and ⌘W are gone: there's one editor window, and ⌘Q quits.
        let actions: Set<String> = ["startDictation:", "orderFrontCharacterPalette:", "performClose:", "closeAll:"]
        let identifiers: Set<String> = ["__NSTextViewContextSubmenuIdentifierWritingTools", "_NSMenuItemAutoFillIdentifier",
                                        "_NSMenuItemLegacyWritingToolsSeparatorIdentifier"]
        if let services = NSApp.servicesMenu, item.submenu === services { return true }
        return item.identifier.map { identifiers.contains($0.rawValue) } == true
            || item.action.map { actions.contains(NSStringFromSelector($0)) } == true
    }
}

/// Editroom › About Editroom: the standard panel, with one quiet line of credits under the version.
enum EditorBrand {
    static var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "一宸国学文化" }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版" }
}

enum AboutPanel {
    @MainActor static func show() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: EditorTypeface.font(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        ]
        let credits = NSMutableAttributedString()
        func add(_ text: String, link: String? = nil) {
            var attributes = base
            if let link { attributes[.link] = URL(string: link) }
            credits.append(NSAttributedString(string: text, attributes: attributes))
        }
        add("基于 ")
        add("Editroom", link: "https://github.com/robbietilton/Editroom")
        add("（MIT）\n使用 ")
        add("FFmpeg", link: "https://ffmpeg.org")
        add(", licensed under the ")
        add("LGPL 2.1", link: "https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html")
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: EditorBrand.name, .credits: credits])
        NSApp.activate()
        // Links in the text's own colour (white in Dark, black in Light), underlined, not the system blue.
        func textViews(_ view: NSView) -> [NSTextView] { view.subviews.flatMap { ($0 as? NSTextView).map { [$0] } ?? textViews($0) } }
        for window in NSApp.windows {
            for text in textViews(window.contentView ?? NSView()) where text.string == credits.string {
                text.linkTextAttributes = [.foregroundColor: NSColor.labelColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                           .cursor: NSCursor.pointingHand]
            }
        }
    }
}

@main
struct EditroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var workspace = Workspace.shared
    /// The project in the tab in front: the menus act on it.
    private var model: EditorModel { workspace.active }
    @StateObject private var keys = ShortcutStore.shared

    init() {
        // `--mcp`: a go-between for an AI agent, with no window. Never returns.
        MCPBridge.runIfRequested()
        UserDefaults.standard.register(defaults: ["speechLanguage": "zh_CN", ClassroomDefaults.enabledKey: true])
        SelfTest.runIfRequested()
        FormatCheck.runIfRequested()
    }

    var body: some Scene {
        Window(Text(verbatim: EditorBrand.name), id: "main") {
            WindowRoot(workspace: workspace)
                .frame(minWidth: 1080, minHeight: 680)
        }
        .defaultSize(width: 1480, height: 940)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 " + EditorBrand.name) { AboutPanel.show() }
                Button("检查更新…") { Updates.shared.check() }
            }
            CommandGroup(replacing: .newItem) {
                Button("新建工程") { model.newProject() }.keyboardShortcut(keys.menu(.new))
                Button("打开工程…") { model.openProject() }.keyboardShortcut(keys.menu(.open))
                Button("恢复撤销的智能剪辑作品…") { SmartEditRecovery.restore(in: workspace) }
                Menu("Open Recent") {
                    ForEach(model.recentProjects, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { model.openRecent(url) }
                    }
                    if !model.recentProjects.isEmpty { Divider() }
                    Button("Clear Menu") { model.clearRecents() }
                        .disabled(model.recentProjects.isEmpty)
                }
                Divider()
                Button("保存") { model.save() }.keyboardShortcut(keys.menu(.save))
                Button("另存为…") { model.saveAs() }.keyboardShortcut(keys.menu(.saveAs))
                Divider()
                Button(model.isPackagingProject ? "正在打包工程…" : "打包工程…") { model.packageProject() }
                    .disabled(model.isPackagingProject || model.isBlank)
                Button("导入素材…") { model.showImportPanel() }.keyboardShortcut(keys.menu(.importMedia))
                Button("导出…") { model.showExport = true }.keyboardShortcut(keys.menu(.export))
                Divider()
                // Always on: with Settings in front it closes Settings.
                Button("Close") { workspace.closeActive() }.keyboardShortcut(keys.menu(.closeTab))
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { Self.editHistory(model: model, redo: false, responder: NSApp.keyWindow?.firstResponder) }.keyboardShortcut(keys.menu(.undo))
                Button("Redo") { Self.editHistory(model: model, redo: true, responder: NSApp.keyWindow?.firstResponder) }.keyboardShortcut(keys.menu(.redo))
            }
            CommandMenu("剪辑") {
                Button("在播放头处分割") { model.splitAtPlayhead() }.keyboardShortcut(keys.menu(.split))
                Button("Add Dissolve") { model.addTransitionAtPlayhead() }.keyboardShortcut(keys.menu(.addDissolve))
                    .disabled(!model.canAddDissolve)
                Button("均衡音量") { model.evenOutLevels() }
                Button("Detach Audio") { model.detachAudio() }.keyboardShortcut(keys.menu(.detachAudio))
                    .disabled(!model.selectionIsLinked)
                Button("Duplicate") { model.duplicateSelection() }.keyboardShortcut(keys.menu(.duplicate))
                    .disabled(!model.canDuplicate)
                Button("Freeze Frame") { model.freezeFrame() }.keyboardShortcut(keys.menu(.freezeFrame))
                    .disabled(!model.canFreezeFrame)
                Button("Reverse") { model.reverseSelection() }.keyboardShortcut(keys.menu(.reverse))
                    .disabled(!model.canReverse)
                Divider()
                Button("Copy Properties") { model.copyProperties() }
                    .keyboardShortcut(keys.menu(.copyProperties))
                    .disabled(!model.canCopyProperties)
                Button("Paste Properties") { model.pasteProperties() }
                    .keyboardShortcut(keys.menu(.pasteProperties))
                    .disabled(!model.canPasteProperties)
                Button("Copy Grade") { model.copyGrade() }
                    .keyboardShortcut(keys.menu(.copyGrade))
                    .disabled(!model.canCopyGrade)
                Button("Paste Grade") { model.pasteGrade() }
                    .keyboardShortcut(keys.menu(.pasteGrade))
                    .disabled(!model.canPasteGrade)
                Divider()
                Button("Match Sequence to Clip") { if let a = model.matchableAsset { model.matchSequence(to: a) } }
                    .disabled(model.matchableAsset.map { model.sequenceMatches($0) } ?? true)
                Button("Reveal in Media") { model.revealInMedia() }.keyboardShortcut(keys.menu(.revealInMedia))
                    .disabled(model.revealableAsset == nil)
                Divider()
                Button("Delete") { model.deleteSelected() }.keyboardShortcut(keys.menu(.delete))
                    .disabled(!model.canDeleteSelected)
                Button("Ripple Delete") { model.deleteSelected(ripple: true) }.keyboardShortcut(keys.menu(.rippleDelete))
                    .disabled(!model.canDeleteSelected)
                Button("Ripple Trim Start to Playhead") { model.rippleTrim(head: true) }.keyboardShortcut(keys.menu(.rippleTrimStart))
                    .disabled(!model.canRippleTrim)
                Button("Ripple Trim End to Playhead") { model.rippleTrim(head: false) }.keyboardShortcut(keys.menu(.rippleTrimEnd))
                    .disabled(!model.canRippleTrim)
                Button("Close All Gaps") { model.closeAllGaps() }
                Divider()
                Button("添加标题") { model.addAtPlayhead(.text) }.keyboardShortcut(keys.menu(.addText))
                Button("Add Solid") { model.addAtPlayhead(.solid) }
                Button("自动剪停顿") { LocalMagic.run("去停顿", model: model) }
                    .disabled(!Transcripts.available || !model.project.clips.contains { $0.kind == .video })
                Button(model.captionsMenuTitle) { model.captionsFromMenu() }
                    .disabled(!model.canCaption)
                Divider()
                Button("添加视频轨") { model.addTrack(.video) }
                Button("添加音轨") { model.addTrack(.audio) }
            }
            // Plain-key shortcuts (M, I, O, ⇧X) are run by the editor window first (KeyCommands), and
            // typed as text in a text field.
            CommandMenu("Mark") {
                Button("Add Marker") { model.addMarker() }.keyboardShortcut(keys.menu(.addMarker))
                Button("Clear All Markers") { model.clearMarkers() }
                    .disabled((model.project.markers ?? []).isEmpty)
                Divider()
                Button("Set In") { model.setInPoint() }.keyboardShortcut(keys.menu(.setIn))
                Button("Set Out") { model.setOutPoint() }.keyboardShortcut(keys.menu(.setOut))
                Button("Clear In and Out") { model.clearRange() }.keyboardShortcut(keys.menu(.clearInOut))
                    .disabled(model.project.inPoint == nil && model.project.outPoint == nil)
            }
            CommandGroup(after: .toolbar) {
                Button("Zoom In") { model.zoom(by: 1.4) }.keyboardShortcut(keys.menu(.zoomIn))
                Button("Zoom Out") { model.zoom(by: 1 / 1.4) }.keyboardShortcut(keys.menu(.zoomOut))
                Button("Zoom to Fit") { model.zoomToFit() }.keyboardShortcut(keys.menu(.zoomToFit))
                Divider()
                // The timeline toolbar's toggles, in the same order, ticked when on. Typing in a text
                // field keeps these single keys (see KeyCommands); macOS puts Enter Full Screen after
                // them, and MenuCleanup keeps a line above it.
                Toggle("Filmstrips", isOn: bind(\.thumbnails))
                Toggle("Snapping", isOn: bind(\.snapping)).keyboardShortcut(keys.menu(.snapping))
                Toggle("Sticky Edges", isOn: bind(\.sticky)).keyboardShortcut(keys.menu(.sticky))
                Toggle("Skimming", isOn: bind(\.skimming)).keyboardShortcut(keys.menu(.skimming))
                Toggle("Audio Scrubbing", isOn: bind(\.audioScrub)).keyboardShortcut(keys.menu(.audioScrubbing))
            }
            CommandGroup(before: .windowArrangement) {
                Button("Show Previous Tab") { workspace.selectPrevious() }.keyboardShortcut(keys.menu(.previousTab))
                    .disabled(workspace.tabs.count < 2)
                Button("Show Next Tab") { workspace.selectNext() }.keyboardShortcut(keys.menu(.nextTab))
                    .disabled(workspace.tabs.count < 2)
                Divider()
            }
        }
        Settings {
            SettingsView(model: model)
                .font(EditorTypeface.ui(size: NSFont.systemFontSize))
        }
    }

    static func editHistory(model: EditorModel, redo: Bool, responder: NSResponder?) {
        if let text = responder as? NSTextView, text.isEditable {
            guard let manager = text.undoManager else { return }
            if redo {
                if manager.canRedo { manager.redo() }
            } else if manager.canUndo {
                manager.undo()
            }
            return
        }
        if redo { model.redo() } else { model.requestUndo() }
    }

    private func bind(_ key: ReferenceWritableKeyPath<EditorModel, Bool>) -> Binding<Bool> {
        let model = model
        return Binding(get: { model[keyPath: key] }, set: { model[keyPath: key] = $0 })
    }
}
