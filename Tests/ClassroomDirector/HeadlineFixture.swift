#if HEADLINE_FIXTURE
import Foundation

/// Test builds only. Supply a synthetic transcript next to the video, plus
/// a recorded CLI responder. Never use a configured account in these runs.
@MainActor enum HeadlineFixture {
    static func route(for asset:MediaAsset, model:EditorModel) throws -> HeadlineRoute {
        guard let url = model.media.soundURL(asset.id),
              let i = CommandLine.arguments.firstIndex(of:"--fixture"), i + 1 < CommandLine.arguments.count
        else { throw MCPToolError("Missing synthetic media or fixture") }
        let script = try JSONDecoder().decode(Transcript.self, from:Data(contentsOf:asset.url.appendingPathExtension("json")))
        Transcripts.shared.cache(script,for:url)
        let tool = URL(fileURLWithPath:CommandLine.arguments[i+1])
        return .command(.init(kind:.chatgpt,executable:tool,model:"fixture",effort:""))
    }

    static func check(_ project:Project, model:EditorModel) async throws {
        let fixture = CommandLine.arguments[CommandLine.arguments.firstIndex(of:"--fixture")! + 1]
        guard let plan = project.headlinePlan else { throw MCPToolError("Missing review") }
        if fixture.hasSuffix("single") {
            guard plan.picks.count == 1, project.firstFrameCover?.title == plan.picks.first?.title,
                  project.pendingHeadline == nil else { throw MCPToolError("Lost single winner") }
        } else {
            guard project.firstFrameCover == nil, project.pendingHeadline != nil, plan.picks.isEmpty,
                  !project.clips.contains(where: { $0.kind == .text }) else { throw MCPToolError("Unverified title leaked") }
            if fixture.hasSuffix("low") {
                guard let pick = plan.alternatives?.first, pick.total == 75,
                      project.headlineReview?.contains("75") == true else { throw MCPToolError("Missing low score") }
                let applied = try await ClassroomCut.setCoverTitle(pick.title, in:project, model:model)
                guard applied.firstFrameCover?.title == pick.title, applied.pendingHeadline == nil,
                      applied.clips == project.clips, applied.captions == project.captions
                else { throw MCPToolError("Manual confirmation changed the timeline") }
            } else if plan.alternatives != nil {
                throw MCPToolError("Rejected title leaked")
            }
        }
    }
}
#endif
