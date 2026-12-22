import AppKit

struct ProjectFileIssue: LocalizedError {
    var errorDescription: String?

    init(_ message: String) { errorDescription = message }

    static func opening(_ url: URL, error: Error) -> String {
        let name = "“\(url.lastPathComponent)”"
        if let issue = error as? ProjectFileIssue { return issue.localizedDescription }
        if let problem = error as? DecodingError {
            let path: [CodingKey]
            switch problem {
            case .keyNotFound(let key, let context): path = context.codingPath + [key]
            case .valueNotFound(_, let context), .typeMismatch(_, let context), .dataCorrupted(let context): path = context.codingPath
            @unknown default: path = []
            }
            let part = path.contains { $0.stringValue == "captions" } ? "字幕轨" : path.last?.stringValue ?? "工程数据"
            return "无法打开\(name)。\(part)的格式不完整或与此版本不兼容。请重新复制完整工程，或从备份打开。"
        }
        switch (error as NSError).code {
        case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return "找不到\(name)。请从文件菜单重新选择工程所在位置。"
        case NSFileReadNoPermissionError: return "没有权限读取\(name)。请用“打开工程”重新选择文件，并允许访问所在文件夹。"
        default: return "无法打开\(name)。\(error.localizedDescription)"
        }
    }
}

enum PortableProject {
    static func read(_ url: URL) throws -> Project {
        let document = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: url))
        guard document.version == 1 else { throw ProjectFileIssue("“\(url.lastPathComponent)”使用此版本尚不支持的工程格式，请先检查更新。") }
        var project = document.project
        project.resolveMovedMedia(projectDir: url.deletingLastPathComponent())
        return project
    }

    /// The media, editable document and reading archive appear together after a successful copy.
    static func write(_ snapshot: Project, sourceDocument: URL?, reading: CourseReadingArchive?,
                      to destination: URL) throws -> URL {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw ProjectFileIssue("目标位置已有同名项目，请换一个名称。") }
        let paths = snapshot.assets.flatMap { [$0.path, $0.playablePath].compactMap { $0 } }
            + snapshot.clips.compactMap { clip in clip.grade?.look }.filter { BuiltInLook.named($0) == nil }
        let missing = Set(paths.filter { !fm.isReadableFile(atPath: $0) }).sorted()
        guard missing.isEmpty else {
            throw ProjectFileIssue("请先重新关联以下文件，再打包工程。\n" + missing.joined(separator: "\n"))
        }
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".打包-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        var project = snapshot
        project.packagedMedia = true
        var copied: [URL: String] = [:]
        let folders = project.folders ?? []
        func folderPath(_ folder: MediaFolder) -> String {
            let parent = folders.filter { $0.path != folder.path && MediaFolder.contains($0.path, folder.path) }.min { $0.path.count < $1.path.count } ?? folder
            return "媒体/" + parent.id.uuidString + "/" + parent.name + String(folder.path.dropFirst(parent.path.count))
        }
        func stagedURL(_ relative: String) throws -> URL {
            let result = stage.appendingPathComponent(relative).standardizedFileURL
            guard result.path.hasPrefix(stage.standardizedFileURL.path + "/"),
                  !relative.split(separator: "/").contains("..") else { throw ProjectFileIssue("工程中的素材相对路径无效。") }
            return result
        }
        func copy(_ path: String, relative: String) throws -> String {
            let original = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            if let existing = copied[original] { return existing }
            guard fm.isReadableFile(atPath: original.path), (try original.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                throw ProjectFileIssue("请先重新关联缺少的素材“\(original.lastPathComponent)”，再打包工程。")
            }
            let target = try stagedURL(relative)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: original, to: target)
            copied[original] = relative
            return relative
        }
        for i in folders.indices {
            let relative = folderPath(folders[i])
            try fm.createDirectory(at: stagedURL(relative), withIntermediateDirectories: true)
            project.folders?[i].path = relative
            project.folders?[i].relativePath = relative
            project.folders?[i].bookmark = nil
        }
        for i in project.assets.indices {
            let asset = snapshot.assets[i]
            let name = URL(fileURLWithPath: asset.path).lastPathComponent
            var relative = "媒体/素材/" + asset.id.uuidString + "/" + name
            if let owner = snapshot.linkedFolder(holding: asset.path) {
                relative = folderPath(owner) + String(asset.path.dropFirst(owner.path.count))
            }
            let original = try copy(asset.path, relative: relative)
            project.assets[i].path = original
            project.assets[i].relativePath = original
            project.assets[i].bookmark = nil
            if let playable = asset.playablePath {
                let converted = "媒体/转码/" + asset.id.uuidString + "/" + URL(fileURLWithPath: playable).lastPathComponent
                let proxy = try copy(playable, relative: converted)
                project.assets[i].playablePath = proxy
                project.assets[i].relativePlayablePath = proxy
            }
        }
        for i in project.clips.indices {
            if let path = project.clips[i].grade?.look, BuiltInLook.named(path) == nil {
                let directory = "调色/" + project.clips[i].id.uuidString
                project.clips[i].grade?.look = try copy(path, relative: directory + "/" + URL(fileURLWithPath: path).lastPathComponent)
            }
        }
        project.hiddenMedia = nil // Only included assets have been copied.
        project.exportDir = nil
        let stem = Project.exportFileStem(sourceDocument?.deletingPathExtension().lastPathComponent ?? project.displayTitle(fallback: "剪辑工程"))
        let file = stage.appendingPathComponent(stem).appendingPathExtension("room")
        let encoder = JSONEncoder()
        try encoder.encode(SavedDocument(project: project)).write(to: file, options: .atomic)
        let sidecar = CourseReadingArchive.companion(to: file)
        if let reading {
            try encoder.encode(reading).write(to: sidecar, options: .atomic)
        } else if let sourceDocument {
            let original = CourseReadingArchive.companion(to: sourceDocument)
            if fm.fileExists(atPath: original.path) { try fm.copyItem(at: original, to: sidecar) }
        }
        try fm.moveItem(at: stage, to: destination)
        return destination.appendingPathComponent(file.lastPathComponent)
    }
}

@MainActor
extension EditorModel {
    func packageProject() {
        guard !isPackagingProject else { return }
        let panel = NSSavePanel()
        panel.title = "打包工程"
        panel.prompt = "打包"
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        var fonts = project.clips.filter { $0.kind == .text }.map { $0.text.fontName }
        fonts.append(contentsOf: [project.captions?.style.fontName, project.firstFrameCover?.titleStyle?.fontName].compactMap { $0 })
        fonts.append(contentsOf: (project.savedCaptionTracks ?? []).compactMap { $0.track.style.fontName })
        let requiredFonts = Set(fonts.filter { !$0.isEmpty && $0 != EditorTypeface.font(ofSize: 32).fontName }).sorted()
        var message = "将可编辑工程、原片、配乐及已有讲稿复制到一个文件夹。"
        if !requiredFonts.isEmpty {
            message += "\n接手的 Mac 需要安装工程使用的字体 " + requiredFonts.joined(separator: "、")
        }
        panel.message = message
        panel.nameFieldStringValue = String(Project.exportFileStem(tabDisplayTitle).prefix(60)) + "-工程包"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        commitLive()
        var snapshot = project
        var reading: CourseReadingArchive?
        for asset in snapshot.assets {
            guard let script = media.transcript(asset.id) ?? Transcripts.shared.transcript(for: asset.url) else { continue }
            if snapshot.captions != nil, snapshot.captions?.recognition?[asset.id] == nil {
                if snapshot.captions?.recognition == nil { snapshot.captions?.recognition = [:] }
                snapshot.captions?.recognition?[asset.id] = script
            }
            for i in (snapshot.savedCaptionTracks ?? []).indices where snapshot.savedCaptionTracks?[i].track.recognition?[asset.id] == nil {
                if snapshot.savedCaptionTracks?[i].track.recognition == nil { snapshot.savedCaptionTracks?[i].track.recognition = [:] }
                snapshot.savedCaptionTracks?[i].track.recognition?[asset.id] = script
            }
            if asset.id == snapshot.courseSourceID {
                let saved = CourseReadingArchive.read(fileURL, assetID: asset.id)
                let topics = CourseTopics.shared
                reading = saved ?? CourseReadingArchive(assetID: asset.id, transcript: script, topics: [])
                if let labels = topics.titles[asset.url] { reading?.topics = labels }
                if let picks = topics.recommendations[asset.url] {
                    reading?.recommendations = picks
                    reading?.recommendationRevision = CourseRecommendation.revision
                    reading?.recommendationContext = topics.contexts[asset.url]
                }
            }
        }
        let source = fileURL
        isPackagingProject = true
        Task {
            defer { isPackagingProject = false }
            do {
                let job = Task.detached(priority: .utility) { [snapshot, reading] in
                    try PortableProject.write(snapshot, sourceDocument: source, reading: reading, to: destination)
                }
                let packed = try await job.value
                NSWorkspace.shared.activateFileViewerSelecting([packed])
            } catch { importError = "打包工程失败。\(error.localizedDescription)" }
        }
    }
}
