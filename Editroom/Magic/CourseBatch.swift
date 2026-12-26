import Foundation

/// The reader remains an empty source project. Each accepted cut gets a
/// distinct editable document and (when requested) its own queued MP4.
@MainActor
enum CourseBatch {
    struct Report {
        var saved = [URL]()
        var queued = [URL]()
        var failures = [String]()
        var summary:String {
            let summary = "已保存 \(saved.count) 个独立剪辑工程，\(queued.count) 条已加入导出队列。"
            let hint = saved.isEmpty ? "" : "\n在讲稿的「已剪辑」中打开工程。导出进度见导出面板。"
            return ([summary+hint]+failures).joined(separator:"\n")
        }
    }

    static func process(_ picks:[CourseExcerpt], export:Bool,
                        validate:() throws -> Void,
                        finish:(CourseExcerpt,Int) async throws -> Project,
                        save:(Project) throws -> URL,
                        enqueue:(Project,CourseExcerpt) throws -> URL) async throws -> Report {
        var report = Report()
        var seen = Set<String>()
        guard let first = picks.first else { return report }
        for (index,pick) in picks.enumerated() {
            try Task.checkCancellation()
            try validate()
            let topic = pick.topic ?? pick.timeLabel
            guard pick.assetID == first.assetID, pick.reviewIssue == nil, pick.work?.jointReview == true,
                  seen.insert(CourseTopics.rangeKey(pick.time)).inserted else {
                report.failures.append("跳过重复或未审核选题「\(topic)」")
                continue
            }
            var saved = false
            do {
                let project = try await finish(pick,index)
                try Task.checkCancellation()
                try validate()
                guard let scope = project.courseSelection, scope.assetID == pick.assetID,
                      scope.work == pick.work, scope.time == pick.time, scope.reviewPassed == true,
                      scope.reviewMode == .transcript || scope.reviewMode == .audiovisual,
                      scope.reviewIssue == nil, scope.isEditoriallyComplete(in:project) else {
                    throw MCPToolError("成片检查未通过")
                }
                report.saved.append(try save(project))
                saved = true
                if export { report.queued.append(try enqueue(project,pick)) }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                try validate()
                let action = saved ? "剪辑已保存，未加入导出队列" : "未保存"
                report.failures.append("「\(topic)」\(action)　\(error.localizedDescription)")
            }
        }
        return report
    }

    static func save(_ project:Project, source:URL, original:URL?, root:URL, held:URL) throws -> URL {
        guard let scope = project.courseSelection, let title = project.firstFrameCover?.title,
              scope.work?.title == title, project.asset(scope.assetID)?.url == source else {
            throw MCPToolError("成片与原课或标题不对应。")
        }
        let fm = FileManager.default
        let parent = root.appendingPathComponent(CourseTopics.legacySourceKey(source),isDirectory:true)
        try fm.createDirectory(at:parent,withIntermediateDirectories:true)
        let folder = parent.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        let stem = Project.exportFileStem(title.replacingOccurrences(of:"\n",with:" "))
        let target = folder.appendingPathComponent(String(stem.prefix(48))).appendingPathExtension("room")
        do {
            _ = try EditorModel.saveWithHeldMedia(project,to:target,held:held) { saved in
                var snapshot = saved
                snapshot.stampRelativePaths(projectDir:folder)
                if let original, let reading = CourseReadingArchive.read(original,assetID:scope.assetID),
                   try CourseWorkPlan.key(reading.transcript) == scope.work?.transcriptKey {
                    try JSONEncoder().encode(reading).write(to:CourseReadingArchive.companion(to:target),options:.atomic)
                }
                try JSONEncoder().encode(SavedDocument(project:snapshot)).write(to:target,options:.atomic)
            }
            return target
        } catch {
            // Only the new UUID directory can be removed here.
            try? fm.removeItem(at:folder)
            throw error
        }
    }
}
