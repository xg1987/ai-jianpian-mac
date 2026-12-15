import AppKit

/// --selftest --save-safety <folder>. No user files, live windows or persistent preference changes.
@MainActor
enum SaveSafetySelfTest {
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "SaveSafety", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func run(folder: URL) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fm = FileManager.default
        let root = folder.appendingPathComponent("save-safety-" + UUID().uuidString, isDirectory: true)
        let held = root.appendingPathComponent("Staging/From Photos", isDirectory: true)
        let incoming = held.appendingPathComponent(".incoming/active/photo.jpg")
        let source = held.appendingPathComponent("photo.jpg").standardizedFileURL
        try fm.createDirectory(at: incoming.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("pending".utf8).write(to: incoming)
        try Data("photo".utf8).write(to: source)
        EditorModel.heldMediaFolderForTests = held
        defer { EditorModel.heldMediaFolderForTests = nil }

        func model() -> EditorModel { EditorModel(slot: "save-" + UUID().uuidString, background: true) }
        func read(_ url: URL) throws -> Project {
            try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: url)).project
        }
        let untitled = model()
        let other = model()
        defer {
            try? fm.removeItem(at: untitled.recoveryURL)
            try? fm.removeItem(at: other.recoveryURL)
        }
        try require(EditorModel.autosaves, "Run this test with -autosave YES.")
        let asset = MediaAsset(path: source.path, name: "Photo", kind: .image, duration: 1, width: 2, height: 2, fps: 1, hasAudio: false)
        untitled.mutate { $0.assets = [asset] }
        var asked = false
        let discarded = untitled.confirmDiscard { _ in asked = true; return .alertSecondButtonReturn }
        try require(asked && !discarded && untitled.isDirty, "Asset-only tab closed without confirmation.")
        other.clearUnusedHeldMedia()
        try require(fm.fileExists(atPath: source.path) && fm.fileExists(atPath: incoming.path), "A second tab deleted a photo or an incoming file.")
        let inTransit = held.appendingPathComponent("importing.jpg")
        try Data("pending".utf8).write(to: inTransit)
        untitled.beginWaitingForFiles()
        other.clearUnusedHeldMedia()
        try require(fm.fileExists(atPath: inTransit.path) && !untitled.closeProject(), "Import still in progress was discarded.")
        untitled.endWaitingForFiles()
        try fm.createDirectory(at: untitled.recoveryURL, withIntermediateDirectories: false)
        try require(!untitled.confirmDiscard(quitting: true) && untitled.isDirty, "Failed recovery allowed quit.")
        try fm.removeItem(at: untitled.recoveryURL)
        try require(untitled.confirmDiscard(quitting: true), "Recovery retry failed.")
        try require(try read(untitled.recoveryURL).assets == [asset], "Assets-only recovery is incomplete.")
        let blocked = root.appendingPathComponent("not-a-folder")
        try Data().write(to: blocked)
        let bad = blocked.appendingPathComponent("Broken.room")
        try require(!untitled.saveForTest(to: bad) && untitled.fileURL == nil && untitled.isDirty &&
                    fm.fileExists(atPath: source.path) && fm.fileExists(atPath: untitled.recoveryURL.path),
                    "Failed Save As lost the only held file or its recovery.")
        other.mutate { $0.assets = [asset] }
        let photoProject = root.appendingPathComponent("Photo.room")
        try require(untitled.saveForTest(to: photoProject), "Photo Save As did not succeed.")
        let saved = try read(photoProject)
        try require(saved.assets.first?.path != source.path && fm.fileExists(atPath: source.path) &&
                    saved.assets.first.map { fm.fileExists(atPath: $0.path) } == true, "Adoption broke a shared photo.")
        print("PASS asset-only close, recovery failure/retry, overlapping imports, shared photos and Save As")

        let m = model()
        defer { try? fm.removeItem(at: m.recoveryURL) }
        m.load(Project(), url: bad)
        m.mutate { $0.exportName = "keep me" }
        try require(!m.save() && !m.closeProject() && !m.confirmDiscard(quitting: true) && m.isDirty &&
                    m.project.exportName == "keep me" && m.importError != nil, "Failed save allowed close or quit.")
        do {
            _ = try await MCPTools.call("save_project", [:], model: m, client: nil)
            try require(false, "MCP reported success after a failed save.")
        } catch is MCPToolError {}
        let file = root.appendingPathComponent("Valid.room")
        try require(m.saveForTest(to: file), "Save retry failed.")
        print("PASS failed write blocks close, quit and MCP success")
        let alias = root.appendingPathComponent("Alias.room")
        try fm.createSymbolicLink(at:alias, withDestinationURL:file)
        let duplicate = model()
        duplicate.mutate { $0.exportName = "do not overwrite" }
        try require(!duplicate.saveForTest(to:file) && !duplicate.saveForTest(to:alias) && duplicate.isDirty,
                    "Save As was able to overwrite another tab.")
        try require(try read(file).exportName == "keep me", "Other tab lost its project.")
        duplicate.dropUnsaved()
        print("PASS open document and symbolic link protected from another tab")

        for closing in [false, true] {
            m.mutate { $0.exportName = "outdated" }
            m.autosaveQueue.suspend()
            m.autosaveIfIdle(now: .distantFuture)
            m.mutate { $0.exportName = "latest" }
            let success = closing ? m.closeProject() : m.save()
            m.autosaveQueue.resume()
            m.autosaveQueue.sync {}
            await Task.yield()
            try require(success && !m.isDirty && (closing ? m.isBlank : m.fileURL == file), "A late callback changed the model.")
            try require(try read(file).exportName == "latest", "A queued autosave overwrote newer work.")
        }
        other.autosaveQueue.suspend()
        other.autosaveIfIdle(now: .distantFuture)
        other.dropUnsaved()
        other.autosaveQueue.resume()
        other.autosaveQueue.sync {}
        await Task.yield()
        try require(!fm.fileExists(atPath: other.recoveryURL.path), "Discarded recovery was resurrected.")
        print("PASS queued autosave vs manual save, close and discard")

        // Multiple modal decisions are one quit operation.
        let first = model(), second = model()
        defer {
            try? fm.removeItem(at: first.recoveryURL)
            try? fm.removeItem(at: second.recoveryURL)
        }
        first.mutate { $0.assets = [asset] }
        second.mutate { $0.assets = [asset] }
        try require(first.autosaveNow(), "Could not prepare recovery.")
        var count = 0
        let cancelled = Workspace.confirmQuit([first, second], automatic: false, prompt: { _ in
            count += 1
            return count == 1 ? .alertThirdButtonReturn : .alertSecondButtonReturn
        })
        try require(!cancelled && first.isDirty && fm.fileExists(atPath: first.recoveryURL.path),
                    "A later cancellation discarded a previous tab.")
        count = 0
        let raced = Workspace.confirmQuit([first, second], automatic: false, prompt: { _ in
            count += 1
            if count == 2 { first.mutate { $0.exportName = "edited during quit" } }
            return .alertThirdButtonReturn
        })
        try require(!raced && first.isDirty && second.isDirty, "A late edit was discarded.")
        let offline = root.appendingPathComponent("unmounted/Some Project.room")
        let restored = first.restoreRecovery(for: offline)
        try require(restored && first.fileURL == nil && first.isDirty && first.project.assets.first?.id == asset.id &&
                    !first.isBlank && fm.fileExists(atPath: first.recoveryURL.path), "Disconnected drive hid the recovery.")
        let discardedBoth = Workspace.confirmQuit([first, second], automatic: false, prompt: { _ in .alertThirdButtonReturn })
        try require(discardedBoth && !first.isDirty && !second.isDirty && !fm.fileExists(atPath: first.recoveryURL.path),
                    "Successful quit did not apply confirmed discards.")
        print("PASS multi-tab cancel, intervening edits, offline project recovery and final discard")

        let course = model()
        let original = root.appendingPathComponent("original.room")
        var lesson = Project()
        lesson.courseSourceID = UUID()
        course.load(lesson, url: original)
        let archive = Data("new archive".utf8), prior = Data("prior archive".utf8)
        try archive.write(to: CourseReadingArchive.companion(to: original))
        let target = root.appendingPathComponent("blocked.room")
        let archiveTarget = CourseReadingArchive.companion(to: target)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try prior.write(to: archiveTarget)
        try require(!course.saveForTest(to: target), "Expected a failed project replacement.")
        try require(try Data(contentsOf: archiveTarget) == prior, "Save failure destroyed the prior archive.")
        try fm.removeItem(at: target)
        try require(course.saveForTest(to: target), "Save As retry failed.")
        try require(try Data(contentsOf: archiveTarget) == archive, "Save As retry did not install the archive.")

        let shelf = root.appendingPathComponent("test-snapshots")
        try fm.createDirectory(at: shelf, withIntermediateDirectories: true)
        let unique = held.appendingPathComponent("snapshot-only.jpg")
        let unused = held.appendingPathComponent("unused.jpg")
        try prior.write(to: unique)
        try prior.write(to: unused)
        var item = asset
        item.path = unique.standardizedFileURL.path
        var sample = Project()
        sample.assets = [item]
        let backup = shelf.appendingPathComponent("snapshot.room")
        try JSONEncoder().encode(SavedDocument(project: sample)).write(to: backup)
        other.clearUnusedHeldMedia(snapshotsIn: shelf)
        try require(fm.fileExists(atPath: unique.path) && !fm.fileExists(atPath: unused.path),
                    "Snapshot media was lost or all garbage was retained.")
        try fm.removeItem(at: backup)
        other.clearUnusedHeldMedia(snapshotsIn: shelf)
        try require(!fm.fileExists(atPath: unique.path), "Rotated backups kept stale media.")
        print("PASS sidecar rollback and retry, smart-edit media retention and rotation")

    }
}
