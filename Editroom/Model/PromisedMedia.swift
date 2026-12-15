import AppKit

/// Files another app promises rather than hands over: Photos (whose library apps can't read), Mail attachments, some
/// browsers. Dropped on Editroom, they're written as copies into the project's "From Photos" folder, beside the
/// project file, so they travel with it. An unsaved project has no folder yet: they're held in Editroom's own folder
/// until the first save moves them beside it, and held copies no project uses are cleared away.
extension EditorModel {
    /// Self-tests point this at a throwaway folder, never the real one.
    nonisolated(unsafe) static var heldMediaFolderForTests: URL?

    /// Where copies wait while the project isn't saved.
    static var heldMediaFolder: URL {
        if let t = heldMediaFolderForTests { return t }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AIJianpianMac/From Photos", isDirectory: true)
    }

    /// Where promised files go now: beside the project once it's saved.
    var promisedMediaFolder: URL {
        fileURL.map { $0.deletingLastPathComponent().appendingPathComponent("From Photos", isDirectory: true) } ?? Self.heldMediaFolder
    }

    /// Asks the other app to write its files (Photos fetches originals from iCloud first if it must). A placeholder shows
    /// for each in Media straight away; each file is imported as soon as it's written, taking its placeholder's place.
    func importPromised(_ receivers: [NSFilePromiseReceiver]) {
        guard !receivers.isEmpty else { return }
        let fm = FileManager.default
        // Written into a folder of their own first, so a name already in use is never overwritten.
        let incoming = Self.heldMediaFolder.appendingPathComponent(".incoming/" + UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        let expected = receivers.reduce(0) { $0 + max(1, $1.fileTypes.count) }
        let placeholders = (0..<expected).map { _ in UUID() }
        let drop = UUID()
        for p in placeholders { incomingDrop[p] = drop }
        incomingFiles += placeholders
        // Shown where they'll land: the top of Media, scrolled to.
        mediaFolder = nil
        if let first = placeholders.first { mediaReveal = MediaReveal(target: .incoming(first)) }
        beginWaitingForFiles()
        var remaining = expected
        var processing = Set<UUID>()
        var failed = 0
        var arrived: [UUID] = []
        // One file has been written, or couldn't be: it's brought in, and its placeholder goes once it's in Media.
        let settle: @MainActor (URL?) -> Void = { [weak self] url in
            guard let self, remaining > 0 else { return }
            remaining -= 1
            // Cancelled while it was on its way: thrown away, and nothing is imported.
            if let n = self.incomingCancels[drop], n > 0 {
                self.incomingCancels[drop] = n - 1
                if let url { try? fm.removeItem(at: url) }
                if remaining == 0 && processing.isEmpty { self.finishDrop(drop, incoming: incoming, failed: failed) }
                return
            }
            let placeholder = placeholders.first { self.incomingFiles.contains($0) && !processing.contains($0) }
            if let placeholder { processing.insert(placeholder) }
            let done = { [weak self] in
                guard let self else { return }
                if let placeholder {
                    processing.remove(placeholder)
                    self.incomingFiles.removeAll { $0 == placeholder }
                    self.incomingSelection.remove(placeholder)
                }
                if remaining == 0 && processing.isEmpty { self.finishDrop(drop, incoming: incoming, failed: failed) }
            }
            guard let url else {
                failed += 1
                done()
                return
            }
            // The project may have been saved while Photos fetched the original.
            let final = self.promisedMediaFolder
            try? fm.createDirectory(at: final, withIntermediateDirectories: true)
            let to = Self.unused(final.appendingPathComponent(url.lastPathComponent))
            guard (try? fm.moveItem(at: url, to: to)) != nil else {
                failed += 1
                done()
                return
            }
            self.importFiles([to]) { [weak self] got in
                guard let self else { return }
                // Everything this drop has brought in so far stays picked.
                arrived += got.map(\.id)
                self.mediaSelection = Set(arrived)
                self.folderSelection = []
                done()
            }
        }
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        for r in receivers {
            r.receivePromisedFiles(atDestination: incoming, options: [:], operationQueue: queue) { url, error in
                DispatchQueue.main.async { MainActor.assumeIsolated { settle(error == nil ? url : nil) } }
            }
        }
        // A promise the other app never keeps: its placeholder doesn't stay forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, remaining > 0 else { return }
                self.incomingFiles.removeAll { placeholders.contains($0) }
                remaining = 0
                if processing.isEmpty { self.finishDrop(drop, incoming: incoming, failed: failed) }
            }
        }
    }

    /// A drop's last file has come in (or been thrown away).
    private func finishDrop(_ drop: UUID, incoming: URL, failed: Int) {
        endWaitingForFiles()
        try? FileManager.default.removeItem(at: incoming)
        incomingCancels[drop] = nil
        for (p, d) in incomingDrop where d == drop { incomingDrop[p] = nil; incomingSelection.remove(p) }
        if failed > 0 { importError = failed == 1 ? "One file couldn't be brought in." : "\(failed) files couldn't be brought in." }
    }

    /// Cancels picked imports: their placeholders go now, and as many of each drop's files are thrown away when they
    /// arrive (the other app can't be stopped writing them).
    func cancelIncoming(_ ids: Set<UUID>) {
        for id in ids where incomingFiles.contains(id) {
            if let drop = incomingDrop[id] { incomingCancels[drop, default: 0] += 1 }
        }
        incomingFiles.removeAll { ids.contains($0) }
        incomingSelection.subtract(ids)
    }

    /// Prepare a copy, keeping the current project and its recovery file usable if saving fails.
    /// Another tab may use exactly the same held file, so never move its only copy.
    nonisolated static func saveWithHeldMedia(_ project: Project, to url: URL, held: URL,
                                              write: (Project) throws -> Void) throws -> Project {
        let folder = held.standardizedFileURL.path + "/"
        let dest = url.deletingLastPathComponent().appendingPathComponent("From Photos", isDirectory: true)
        guard dest.standardizedFileURL.path != held.standardizedFileURL.path else {
            try write(project)
            return project
        }
        let fm = FileManager.default
        var saved = project
        var copies = [String: String]()
        var committed = false
        defer {
            if !committed {
                for path in copies.values { try? fm.removeItem(atPath: path) }
            }
        }
        func copy(_ path: String) throws -> String {
            if let existing = copies[path] { return existing }
            if !fm.fileExists(atPath: dest.path) {
                try fm.createDirectory(at: dest, withIntermediateDirectories: false)
            }
            let from = URL(fileURLWithPath: path)
            let to = unused(dest.appendingPathComponent(from.lastPathComponent))
            try fm.copyItem(at: from, to: to)
            copies[path] = to.standardizedFileURL.path
            return to.standardizedFileURL.path
        }
        for i in saved.assets.indices {
            let asset = project.assets[i]
            if asset.path.hasPrefix(folder) {
                let path = try copy(asset.path)
                saved.assets[i].path = path
                saved.assets[i].bookmark = Bookmark.make(path)
            }
            if let playable = asset.playablePath, playable.hasPrefix(folder) {
                saved.assets[i].playablePath = try copy(playable)
            }
        }
        try write(saved)
        committed = true
        return saved
    }

    /// Sweep only unreferenced files. A sleeping tab or an import can still own paths that
    /// aren't in any loaded project. Only finishDrop can delete its own incoming directory.
    func clearUnusedHeldMedia(snapshotsIn shelf: URL = SmartEditRecovery.directory) {
        let fm = FileManager.default
        let folder = Self.heldMediaFolder.standardizedFileURL
        let models = Self.openModels.allObjects
        guard !models.contains(where: { $0.needsRestore || $0.importCount > 0 }),
              let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: .skipsHiddenFiles), !urls.isEmpty else { return }
        var used = Set<String>()
        for model in models { model.collectHeldPaths(in: &used, folder: folder.path + "/") }
        // Include recoveries that haven't been loaded yet, even when the original volume is offline.
        let recovery = recoveryURL.deletingLastPathComponent()
        guard let recoveries = try? fm.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil),
              let snapshots = try? SmartEditRecovery.snapshots(in: shelf) else { return }
        // SmartEditRecovery rotates its own ten entries. Preserve only files still
        // referenced by those snapshots, including the original and playable copy.
        for file in recoveries + snapshots where file.pathExtension == "room" {
            guard let data = try? Data(contentsOf: file),
                  let doc = try? JSONDecoder().decode(SavedDocument.self, from: data) else { return }
            for asset in doc.project.assets {
                used.insert(asset.path)
                if let playable = asset.playablePath { used.insert(playable) }
            }
        }
        for file in urls where !used.contains(file.standardizedFileURL.path) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? fm.removeItem(at: file)
        }
    }

    /// `url`, or "name 2.ext", "name 3.ext"… if that's taken.
    nonisolated static func unused(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension, dir = url.deletingLastPathComponent()
        var n = 2
        while true {
            let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}
