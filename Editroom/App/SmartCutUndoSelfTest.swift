import AppKit

/// Runs on the main thread before SwiftUI creates a window. The two phases run in different app processes.
@MainActor
enum SmartCutUndoSelfTest {
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "SmartCutUndo", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    // Planning lays down linked groups in timeline order. Compare every clip by identity and content.
    private static func sameClips(_ a: Project, _ b: Project) -> Bool {
        a.clips.sorted { $0.id.uuidString < $1.id.uuidString } == b.clips.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    static func run(fixture: URL, folder: URL, phase: String) throws {
        let home = folder.appendingPathComponent("home").resolvingSymlinksInPath().standardizedFileURL
        let testHome = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
        try require(home.path == testHome.path && folder.lastPathComponent.hasPrefix("smart-cut-undo-"),
                    "An isolated test home is required. Run Tests/SmartCutUndo/test.py.")
        NSApplication.shared.setActivationPolicy(.prohibited)
        let expected = try PortableProject.read(fixture)
        try require(!expected.clips.isEmpty && expected.captions != nil, "Fixture needs a completed edit and captions.")
        let workingFile = folder.appendingPathComponent("Working.room")

        if phase == "reopen" {
            let emptied = try PortableProject.read(workingFile)
            try require(emptied.clips.isEmpty, "Autosaved timeline should still be empty after relaunch.")
            let backups = try SmartEditRecovery.snapshots(in: SmartEditRecovery.directory)
            try require(!backups.isEmpty, "The saved cut must survive relaunch.")
            let recoveredURL = folder.appendingPathComponent("Recovered.room")
            try SmartEditRecovery.restore(snapshot: backups[0], to: recoveredURL)
            let recovered = try PortableProject.read(recoveredURL)
            try require(sameClips(recovered, expected) && recovered.captions == expected.captions &&
                        recovered.duration == expected.duration && recovered.firstFrameCover == expected.firstFrameCover,
                        "Restored edit lost cuts, captions, cover or duration.")
            print("Reopened separate project with \(recovered.clips.count) clips, \(recovered.duration) seconds.")
            return
        }
        try require(phase == "edit", "Unknown test phase.")
        var base = expected
        base.clips = []
        base.captions = nil
        base.firstFrameCover = nil
        base.courseSelection = nil
        let model = EditorModel(slot: "smart-cut-undo", background: true)
        model.load(base, url: workingFile)
        let cut = MCPDraft.resultPlan(base: model.project, edits: [.change(nil, "课堂成片") { $0 = expected }])
        MagicShow.applyAtOnce(model: model, plan: cut)
        try require(sameClips(model.project, expected), "Applied AI cut lost or modified a clip.")
        try require(model.undoRemovesSmartCut, "AI edit was not protected.")

        model.mutate { $0.captions?.style.size += 1 }
        try require(!model.undoRemovesSmartCut && model.requestUndo() && model.project.captions == expected.captions,
                    "Normal caption undo should restore only the style change.")
        try require(model.undoRemovesSmartCut, "Undoing the caption change lost the AI step.")
        let completed = model.project
        let textWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        let field = NSTextView(frame: textWindow.contentView!.bounds)
        textWindow.contentView?.addSubview(field)
        field.allowsUndo = true
        try require(textWindow.makeFirstResponder(field), "Failed to focus the edit prompt.")
        field.insertText("保留开头", replacementRange: NSRange(location: NSNotFound, length: 0))
        field.breakUndoCoalescing()
        try require(field.undoManager?.canUndo == true, "The prompt editor did not record typing.")
        EditroomApp.editHistory(model: model, redo: false, responder: textWindow.firstResponder)
        try require(field.string.isEmpty && model.project == completed, "Menu undo escaped the prompt.")
        // Empty text history must also leave the generated timeline alone.
        EditroomApp.editHistory(model: model, redo: false, responder: textWindow.firstResponder)
        EditroomApp.editHistory(model: model, redo: true, responder: textWindow.firstResponder)
        try require(field.string == "保留开头" && model.project == completed, "Menu redo escaped the prompt.")
        let shelf = SmartEditRecovery.directory
        let fm = FileManager.default
        try fm.createDirectory(at: shelf.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A regular file in place of the shelf reliably forces a write failure, including as an admin user.
        try Data().write(to: shelf, options: .withoutOverwriting)
        let dropped = try respondToUndo(model, button: "撤销整次剪辑")
        try require(!dropped && model.project == completed && model.undoRemovesSmartCut && model.importError != nil,
                    "Recovery failure lost the cut or consumed its undo step.")
        try fm.removeItem(at: shelf)
        model.importError = nil
        for choice in ["取消", "撤销整次剪辑"] {
            let changed = try respondToUndo(model, button: choice)
            if choice == "取消" {
                try require(!changed && model.project == completed && model.undoRemovesSmartCut,
                            "Cancel changed the project or consumed its undo step.")
                model.autosaveNow()
                let saved = try PortableProject.read(workingFile)
                try require(sameClips(saved, expected), "Cancel lost the cut on disk.")
            } else {
                try require(changed && model.project.clips.isEmpty && model.canRedo, "Explicit full undo failed.")
            }
        }
        model.redo()
        try require(model.project.clips == completed.clips && model.undoRemovesSmartCut, "Redo failed or lost its protection.")
        let undone = try respondToUndo(model, button: "撤销整次剪辑")
        try require(undone && model.project.clips.isEmpty, "Second confirmed undo failed.")
        model.autosaveNow()
        print("Caption undo, cancel, confirm and redo passed for \(completed.clips.count) clips.")
    }

    private static func respondToUndo(_ model: EditorModel, button title: String) throws -> Bool {
        // The production alert centres over this offscreen window. No global mouse or keyboard events are sent.
        let parent = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 640, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.alphaValue = 0
        parent.orderBack(nil)
        defer { parent.orderOut(nil) }
        var presented = false
        var safeDefault = false
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let alert = NSApp.modalWindow, let view = alert.contentView else { return }
                func buttons(in view: NSView) -> [NSButton] {
                    if let button = view as? NSButton { return [button] }
                    return view.subviews.flatMap { buttons(in: $0) }
                }
                let controls = buttons(in: view)
                guard let action = controls.first(where: { $0.title == title }) else { return }
                safeDefault = alert.defaultButtonCell?.title == "取消"
                presented = true
                action.performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        let changed = model.requestUndo {
            let alert = EditroomAlert()
            alert.window.alphaValue = 0
            return alert
        }
        try require(presented && safeDefault, "Missing confirmation or destructive default button.")
        return changed
    }
}
