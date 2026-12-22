import SwiftUI
import AppKit
import Combine

/// The projects open in the window, one to a tab. Only the tab in front plays, rebuilds and talks to the
/// AI apps; the others are paused with their player let go, so a tab behind costs next to nothing.
@MainActor
final class Workspace: ObservableObject {
    static let shared = Workspace()

    @Published private(set) var tabs: [EditorModel]
    @Published private(set) var active: EditorModel
    /// The tab in front's changes are passed on, so the menus (which read it) stay current.
    private var activeWatch: AnyCancellable?

    private static let tabsKey = "tabSlots"
    private static let activeKey = "activeTab"
    /// Test launches (`--open`, `--selftest`) open one tab and leave the saved tabs alone.
    private let persists: Bool

    private init() {
        let args = CommandLine.arguments
        persists = !args.contains("--open") && !args.contains("--selftest")
        var slots = persists ? (UserDefaults.standard.stringArray(forKey: Self.tabsKey) ?? [""]) : [""]
        if slots.isEmpty { slots = [""] }
        let front = slots.firstIndex(of: UserDefaults.standard.string(forKey: Self.activeKey) ?? "") ?? 0
        let models = slots.enumerated().map { EditorModel(slot: $0.element, background: $0.offset != front, atLaunch: true) }
        tabs = models
        active = models[front]
        watchActive()
    }

    /// While Magic works on the tab in front, it stays in front.
    private var locked: Bool { MagicState.shared.stage != nil || MagicShow.isRunning }

    private func watchActive() {
        activeWatch = active.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private func remember() {
        guard persists else { return }
        UserDefaults.standard.set(tabs.map(\.slot), forKey: Self.tabsKey)
        UserDefaults.standard.set(active.slot, forKey: Self.activeKey)
    }

    // MARK: Switching

    func select(_ model: EditorModel) {
        guard model !== active, tabs.contains(where: { $0 === model }), !locked else { return }
        if NSApp?.keyWindow?.firstResponder is NSText { NSApp?.keyWindow?.makeFirstResponder(nil) }
        active.suspend()
        active = model
        model.resume()
        watchActive()
        AppDelegate.shared?.model = model
        remember()
    }

    func selectNext() { step(1) }
    func selectPrevious() { step(-1) }

    private func step(_ by: Int) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0 === active }) else { return }
        select(tabs[(i + by + tabs.count) % tabs.count])
    }

    // MARK: Opening and closing

    /// A new, empty tab, just after the one in front.
    func newTab() {
        guard !locked else { return }
        let model = EditorModel(slot: String(UUID().uuidString.prefix(8)), background: true)
        let at = (tabs.firstIndex { $0 === active } ?? tabs.count - 1) + 1
        tabs.insert(model, at: at)
        select(model)
    }

    /// A reader has an independent timeline. Only source-bound word corrections
    /// travel with the selected asset, never the previous cover or clip layout.
    static func readingProject(for asset: MediaAsset, from parent: Project) -> Project {
        var reader = Project()
        reader.assets = [asset]
        reader.courseSourceID = asset.id
        if let original = parent.asset(asset.id), original.path == asset.path,
           let fixes = parent.captionFixes?[asset.id], !fixes.isEmpty {
            reader.captionFixes = [asset.id:fixes]
        }
        return reader
    }

    /// Opens a separate reading project for this source, reusing its tab until it contains an edit.
    func openCourseReader(_ asset: MediaAsset) {
        guard !locked else { return }
        let source = URL(fileURLWithPath: asset.path).standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        // Test windows keep their real documents beside the isolated launch project.
        let root: URL
        if !persists, let i = CommandLine.arguments.firstIndex(of: "--open"), i + 1 < CommandLine.arguments.count {
            root = URL(fileURLWithPath: CommandLine.arguments[i + 1]).deletingLastPathComponent()
        } else {
            root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AIJianpianMac")
        }
        let key = ReverseAudio.cacheName(for: source).split(separator: "-").last.map(String.init) ?? asset.id.uuidString
        let folder = root.appendingPathComponent("讲稿工程").appendingPathComponent(key)
        var project = Self.readingProject(for:asset,from:active.project)
        for tab in tabs {
            if tab.needsRestore {
                guard let path = tab.openPath,
                      URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { continue }
                tab.restoreIfNeeded()
            }
            guard let other = tab.project.readingSource,
                  URL(fileURLWithPath: other.path).standardizedFileURL.resolvingSymlinksInPath() == source else { continue }
            // Do not overwrite another tab's edits or reuse a stale uncorrected reader.
            if let fixes = project.captionFixes?[asset.id], tab.project.captionFixes?[other.id] != fixes { continue }
            select(tab)
            tab.openReadingPanel()
            return
        }
        do {
            let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let stem = String(Project.exportFileStem(asset.name).prefix(48))
            let file = directory.appendingPathComponent("原课讲稿 · " + stem).appendingPathExtension("room")
            project.stampRelativePaths(projectDir: directory)
            try JSONEncoder().encode(SavedDocument(project: project)).write(to: file, options: .atomic)
            open(file)
        } catch {
            active.importError = "无法创建原课讲稿工程。" + error.localizedDescription
        }
    }

    /// Opens a saved project, reusing its tab if it is already open.
    func open(_ url: URL) {
        if let open = tab(holding: url) { select(open); return }
        guard !locked else { return }
        do {
            let loaded = try PortableProject.read(url)
            try emptyTab().open(loaded, from: url)
        } catch { active.importError = ProjectFileIssue.opening(url, error: error) }
    }

    // MARK: For AI apps

    /// Why the tab in front can't be changed right now, if it can't: work playing in it, or a dialog waiting for the person.
    private var busy: String? {
        if locked || MagicState.shared.busy { return "Editroom is in the middle of an edit. Try again once it's done." }
        if NSApp?.modalWindow != nil || active.showExport { return "A dialog is open in Editroom. Ask the person to close it, then try again." }
        return nil
    }

    /// Waits for what was open last time to be reopened, then checks that another project can come to the front.
    func readyToSwitch() async throws {
        let original = active
        for _ in 0..<150 {
            if !active.needsRestore { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard active === original else { throw MCPToolError("The active project changed. Check get_project first.") }
        if active.needsRestore { throw MCPToolError("Editroom is still starting. Try again in a moment.") }
        try checkReady()
    }

    func checkReady() throws {
        if let busy { throw MCPToolError(busy) }
    }

    /// An empty tab in front: the one there if nothing's in it, else a new one. What was in front stays open in its tab.
    func emptyTab() throws -> EditorModel {
        if !active.isBlank || active.isDirty || active.loadingProject { newTab() }
        guard active.isBlank, !active.isDirty, !active.loadingProject else { throw MCPToolError(busy ?? "Couldn't open a new tab.") }
        return active
    }

    /// The tab a project file is open in, however its path is written.
    func tab(holding url: URL) -> EditorModel? {
        tabs.first { tab in tab.openPath.map { ExportSafety.sameFile(URL(fileURLWithPath: $0), url) } == true }
    }

    /// Files opened from Finder or dropped on the Dock icon. Projects open in tabs; media goes into the tab in
    /// front, or, for files that opened Editroom, into a new tab unless the one in front is empty.
    func openFromOutside(_ urls: [URL], atLaunch: Bool) {
        Task {
            // What the tab in front had open is reopened first, so it's known whether it's empty.
            for _ in 0..<150 where active.needsRestore { try? await Task.sleep(nanoseconds: 20_000_000) }
            for url in urls where EditorModel.isProjectFile(url) { open(url) }
            let media = urls.filter { !EditorModel.isProjectFile($0) }
            if !media.isEmpty {
                if atLaunch, !active.isBlank { newTab() }
                active.importFiles(media)
            }
            NSApp.activate()
        }
    }

    /// Closes a tab, asking first about unsaved work as closing the project would. The last tab stays, with its
    /// project closed and an empty Untitled one in its place.
    func close(_ model: EditorModel) {
        if tabs.count == 1 {
            guard !locked else { return }
            model.closeProject()
            return
        }
        guard let i = tabs.firstIndex(where: { $0 === model }), !(locked && model === active) else { return }
        // Unsaved work in it is put in front before asking about it.
        model.restoreIfNeeded()
        if model.isDirty || model.importCount > 0 { select(model) }
        guard model.confirmDiscard() else { return }
        let wasActive = model === active
        model.suspend()
        model.cutReview.invalidate()
        model.forgetSlot()
        tabs.remove(at: i)
        if wasActive {
            let next = tabs[min(i, tabs.count - 1)]
            active = next
            next.resume()
            watchActive()
            AppDelegate.shared?.model = next
        }
        remember()
    }

    /// ⌘W: closes the window in front (Settings, About), or with the editor in front, its tab.
    func closeActive() {
        if let window = NSApp?.keyWindow, window.identifier?.rawValue.hasPrefix("main") != true {
            // A sheet on the editor (Export) isn't closed this way; anything else in front is.
            if window.sheetParent == nil, window.styleMask.contains(.closable) { window.performClose(nil) }
            return
        }
        close(active)
    }

    /// Close Tab does something: there's another tab, or a project in this one.
    var canClose: Bool { tabs.count > 1 || !active.isBlank }

    func closeOthers(than model: EditorModel) {
        for other in tabs where other !== model { close(other) }
    }

    // MARK: Quitting

    /// Each tab with unsaved changes that need saving asks, in front, before Editroom quits.
    func confirmQuit() -> Bool {
        let order = [active] + tabs.filter { $0 !== active }
        return Self.confirmQuit(order, automatic: EditorModel.autosaves, reveal: { model in
            self.select(model)
            if self.active !== model, let error = model.importError { self.active.importError = error }
        }, sameTabs: { self.tabs.count == order.count && order.allSatisfy { tab in self.tabs.contains { $0 === tab } } })
    }

    static func confirmQuit(_ models: [EditorModel], automatic: Bool,
                            reveal: (EditorModel) -> Void = { _ in },
                            sameTabs: () -> Bool = { true },
                            prompt: ((EditroomAlert) -> NSApplication.ModalResponse)? = nil) -> Bool {
        var checked: [(EditorModel, Project, URL?, Bool)] = []
        for model in models {
            if !automatic, model.isDirty { reveal(model) }
            guard model.confirmDiscard(quitting: true, automatic: automatic, prompt: prompt) else {
                reveal(model)
                return false
            }
            checked.append((model, model.project, model.fileURL, model.isDirty))
        }
        // Modal prompts spin the run loop. Another tab can change while we ask.
        guard sameTabs() else { return false }
        for (model, snapshot, file, dirty) in checked {
            guard model.project == snapshot, model.fileURL == file, model.isDirty == dirty, model.importCount == 0 else {
                reveal(model)
                return false
            }
        }
        if !automatic {
            for (model, _, _, dirty) in checked where dirty { model.dropUnsaved() }
        }
        return true
    }

}

/// The panels' sizes, the same in every tab.
@MainActor
final class PanelLayout: ObservableObject {
    static let shared = PanelLayout()
    @Published var libraryWidth: CGFloat = 420
    @Published var directoryWidth: CGFloat = 96
    @Published var inspectorWidth: CGFloat = 320
    @Published var timelineHeight: CGFloat = 360
}
