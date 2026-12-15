import SwiftUI

/// Run against a copy of a short with timed captions, using an isolated home.
@MainActor
enum AudienceReviewSelfTest {
    static func run(_ file:URL, requireAI:Bool) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let p = try PortableProject.read(file)
        await BaseVideo.load()
        let model = EditorModel(slot:"audience-test-" + UUID().uuidString,background:true)
        _ = await model.media.restore(p.assets)
        model.mutate { $0 = p }
        let original = model.project
        let review = model.cutReview
        review.start(model)
        for _ in 0..<1200 where !review.ready {
            try await Task.sleep(for:.milliseconds(200))
        }
        guard review.ready, let report = review.audience, !report.lines.isEmpty,
              report.responses.count == AudienceReview.Viewer.allCases.count else {
            throw ProjectFileIssue("No audience report. Check the captions and media. " + review.stage)
        }
        print("Audience review", report.lines.count, "captions", report.aiCount, "local AI", review.stage)
        for check in report.checks { print(check.line.time,check.line.text,check.reason) }
        for viewer in AudienceReview.Viewer.allCases {
            guard let response = report.responses[viewer] else { throw ProjectFileIssue("Missing perspective") }
            print(viewer.rawValue, response.wouldShare.map { $0 ? "愿意转发" : "暂不转发" } ?? "未判断转发")
            for item in [response.leaving,response.staying,response.sharing].compactMap({$0}) {
                guard model.captionBlocks.contains(where: { $0.text == item.line.text && $0.start == item.line.time }) else {
                    throw ProjectFileIssue("Finding without a matching final caption")
                }
                print(item.line.time,item.line.text,item.reason)
            }
        }
        guard review.coverage.count == CutReview.Role.allCases.count,
              report.lines.allSatisfy({ $0.text.contains(where:{ $0.isLetter || $0.isNumber }) }) else {
            throw ProjectFileIssue("Missing original roles or empty quote")
        }
        if requireAI && report.aiCount != 4 { throw ProjectFileIssue("Incomplete local AI feedback") }
        #if AUDIENCE_UI_TEST
        try await AudienceUITest.check(model,report:report)
        #endif
        guard model.project == original else { throw ProjectFileIssue("Review changed the edit") }
        model.mutate { $0.firstFrameCover?.title += "测试" }
        if original.firstFrameCover != nil && (review.audience != nil || review.active) {
            throw ProjectFileIssue("Title change kept stale viewer feedback")
        }
        review.start(model)
        review.invalidate()
        try await Task.sleep(for:.milliseconds(750))
        guard !review.active, review.audience == nil else { throw ProjectFileIssue("Cancelled report reappeared") }
    }
}
