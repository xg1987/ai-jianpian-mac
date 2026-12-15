import SwiftUI

@MainActor
enum AudienceUITest {
    static func check(_ model:EditorModel, report: AudienceReview) async throws {
        guard let path = ProcessInfo.processInfo.environment["REVIEW_OUTPUT"] else { throw ProjectFileIssue("Missing REVIEW_OUTPUT") }
        let out = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        var closed = false
        let view = NSHostingView(rootView:CutReviewPanel(model:model, review:model.cutReview) { closed = true }.background(Color(nsColor:.windowBackgroundColor)))
        let window = NSWindow(contentRect:NSRect(origin:.zero,size:view.fittingSize),styleMask:.borderless,backing:.buffered,defer:false)
        window.appearance = NSAppearance(named:.darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x:-12000,y:-12000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func render(_ name:String) async throws {
            try await Task.sleep(for:.milliseconds(220))
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw ProjectFileIssue("Snapshot unavailable") }
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png, properties:[:])?.write(to:out.appendingPathComponent(name + ".png"))
        }
        func select(_ index:Int, count:Int) throws {
            func segment(_ parent:NSView) -> NSSegmentedControl? {
                if let control = parent as? NSSegmentedControl, control.segmentCount == count { return control }
                for child in parent.subviews {
                    if let found = segment(child) { return found }
                }
                return nil
            }
            guard let control = segment(view) else {
                print(view.subviews, view.bounds)
                throw ProjectFileIssue("Missing segmented picker")
            }
            control.selectedSegment = index
            guard control.sendAction(control.action, to:control.target) else { throw ProjectFileIssue("Could not change selection") }
        }
        func clickFinding() {
            let point = NSPoint(x:134, y:view.bounds.height - 208)
            func event(_ type:NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with:type, location:point, modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                    context:nil, eventNumber:1, clickCount:1, pressure:1)!
            }
            // Dispatch inside this test process only. No foreground window or global cursor.
            NSApp.postEvent(event(.leftMouseUp), atStart:true)
            window.sendEvent(event(.leftMouseDown))
        }
        try await render("roles")
        try select(1, count:2)
        try await render("owner")
        for (i,name) in ["woman","parent","beginner","owner-again"].enumerated() {
            try select([1,2,3,0][i], count:4)
            try await render(name)
        }
        let files = try ["owner","woman","parent","beginner","owner-again"].map {
            try Data(contentsOf: out.appendingPathComponent($0 + ".png"))
        }
        guard Set(files.prefix(4)).count == 4, files.first == files.last else {
            throw ProjectFileIssue("Viewer switching failed")
        }
        if let time = report.responses[.owner]?.leaving?.line.time {
            clickFinding()
            try await Task.sleep(for:.milliseconds(140))
            guard closed, abs(model.playhead-time) <= 1/model.project.fps else {
                throw ProjectFileIssue("Jump failed: \(closed) \(model.playhead) expected \(time)")
            }
            print("PASS jump",model.playhead)
        }
    }
}
