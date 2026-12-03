import AppKit
import UniformTypeIdentifiers

/// Completed timelines retained before a confirmed undo that would empty the project.
enum SmartEditRecovery {
    static var directory: URL {
        let args = CommandLine.arguments
        let testing = args.contains("--open") || args.contains("--selftest")
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIJianpianMac/Recovery")
            .appendingPathComponent(testing ? "SmartEdits-Test" : "SmartEdits", isDirectory: true)
    }

    static func snapshots(in directory: URL) throws -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        let dated = try files.filter { $0.pathExtension == "room" }.compactMap { url -> (URL, Date)? in
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { return nil }
            return (url, values.creationDate ?? .distantPast)
        }
        return dated.sorted { $0.1 == $1.1 ? $0.0.lastPathComponent > $1.0.lastPathComponent : $0.1 > $1.1 }.map { $0.0 }
    }

    @MainActor
    static func preserve(project: Project, documentURL: URL?) throws {
        let fm = FileManager.default
        let folder = directory
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let fallback = documentURL?.deletingPathExtension().lastPathComponent ?? "智能剪辑作品"
        let title = Project.exportFileStem(project.displayTitle(fallback: fallback))
        var stem = String(title.prefix(80))
        while stem.utf8.count > 140 { stem.removeLast() }
        let name = format.string(from: Date()) + " " + stem
        let target = EditorModel.unused(folder.appendingPathComponent(name).appendingPathExtension("room"))
        try write(project, source: documentURL, destination: target)

        // Only completed snapshots in this private folder rotate. Restored user documents live elsewhere.
        for stale in try snapshots(in: folder).filter({ $0.lastPathComponent != target.lastPathComponent }).dropFirst(9) {
            try fm.removeItem(at: stale)
            let companion = CourseReadingArchive.companion(to: stale)
            if fm.fileExists(atPath: companion.path) { try fm.removeItem(at: companion) }
        }
    }

    static func restore(snapshot: URL, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let shelf = snapshot.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard parent.path != shelf.path, !parent.path.hasPrefix(shelf.path + "/") else {
            throw ProjectFileIssue("请选择备份文件夹之外的位置保存恢复的作品。")
        }
        try write(PortableProject.read(snapshot), source: snapshot, destination: destination)
    }

    private static func write(_ project: Project, source: URL?, destination: URL) throws {
        let fm = FileManager.default
        let folder = destination.deletingLastPathComponent()
        let companion = CourseReadingArchive.companion(to: destination)
        guard !fm.fileExists(atPath: destination.path), !fm.fileExists(atPath: companion.path) else {
            throw ProjectFileIssue("目标位置已有同名工程或讲稿，请为恢复的作品选择一个新名称。")
        }
        let stage = folder.appendingPathComponent(".恢复-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        var copy = project
        copy.stampRelativePaths(projectDir: folder)
        let staged = stage.appendingPathComponent("作品.room")
        try JSONEncoder().encode(SavedDocument(project: copy)).write(to: staged)
        var installedCompanion = false
        if project.courseSourceID != nil, let source {
            let original = CourseReadingArchive.companion(to: source)
            if fm.fileExists(atPath: original.path) {
                let stagedCompanion = CourseReadingArchive.companion(to: staged)
                try fm.copyItem(at: original, to: stagedCompanion)
                try fm.moveItem(at: stagedCompanion, to: companion)
                installedCompanion = true
            }
        }
        do { try fm.moveItem(at: staged, to: destination) }
        catch {
            if installedCompanion { try? fm.removeItem(at: companion) }
            throw error
        }
    }

    @MainActor
    static func restore(in workspace: Workspace) {
        do {
            let available = try snapshots(in: directory)
            guard var selected = available.first else {
                throw ProjectFileIssue("这里还没有撤销前保存的智能剪辑作品。")
            }
            if available.count > 1 {
                let panel = NSAlert()
                panel.messageText = "恢复哪一份智能剪辑作品？"
                let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
                picker.addItems(withTitles: available.map { $0.deletingPathExtension().lastPathComponent })
                panel.accessoryView = picker
                panel.addButton(withTitle: "选择")
                panel.addButton(withTitle: "取消")
                guard panel.runModal() == .alertFirstButtonReturn else { return }
                selected = available[picker.indexOfSelectedItem]
            }
            let panel = NSSavePanel()
            panel.title = "恢复智能剪辑作品"
            panel.prompt = "恢复"
            panel.message = "选择一个新位置，保存后将打开恢复的作品。"
            panel.allowedContentTypes = [UTType(filenameExtension: "room") ?? .json]
            panel.canCreateDirectories = true
            let project = try PortableProject.read(selected)
            let title = Project.exportFileStem(project.displayTitle(fallback: "智能剪辑作品"))
            panel.nameFieldStringValue = title + "（已恢复）.room"
            guard panel.runModal() == .OK, let target = panel.url else { return }
            try restore(snapshot: selected, to: target)
            workspace.open(target)
        } catch {
            workspace.active.importError = "无法恢复智能剪辑作品。" + error.localizedDescription
        }
    }
}
