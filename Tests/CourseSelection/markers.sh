#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{
cat <<'SWIFT'
import SwiftUI
import CryptoKit
let suite = "test.course.markers."+UUID().uuidString
let isolated = UserDefaults(suiteName:suite)!
struct MediaAsset: Codable { var path:String }
struct Project: Codable {
    var courseSelection:CourseExcerpt?
    var media:MediaAsset
    func asset(_ id:Int) -> MediaAsset? { media }
    func displayTitle(fallback:String) -> String { fallback }
}
struct CourseExcerpt: Codable {
    var time:ClosedRange<Double>
    var assetID = 0
    var selectionTheme:String? = nil
    var selectionAngle:String? = "方法"
    var originalWindow:ClosedRange<Double>? = nil
    func isEditoriallyComplete(in project:Project) -> Bool { true }
}
struct SavedDocument: Codable { var project:Project }
enum ClassroomCut { static func lastEffect(in project:Project) -> String? { nil } }
enum ClassroomDefaults {
    static func moveSamples(from old:String,to key:String) {}
    static func remember(_ project:Project,token:String,accent:String?) {}
}
enum ReverseAudio {
SWIFT
sed -n '/^    static func cacheName(for source:/,/^    }/p' Editroom/Engine/Reverser.swift
echo '}'
sed -n '/^struct SelectionFeedback: Codable {/,/^}/p' Editroom/UI/CourseTranscriptReader.swift
sed -n '1,/^struct ChannelReportPanel:/p' Editroom/UI/ChannelReports.swift | sed '$d;s/UserDefaults.standard/isolated/g'
echo '@MainActor'
sed -n '/^final class CourseTopics:/,/^    @Published private(set) var titles:/p' Editroom/Engine/CourseTopics.swift | sed '$d;s/UserDefaults.standard/isolated/g'
echo '    func flush() { markerQueue.sync {} }'
echo '}'
sed '/^extension CourseTopics {/,$d' Editroom/Engine/CourseRecommendations.swift
sed '/^struct CourseReaderFilters:/,$d' Editroom/UI/CourseReaderFilters.swift
cat <<'SWIFT'
@main struct Check {
    @MainActor static func main() async throws {
        defer { isolated.removePersistentDomain(forName:suite) }
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let a = dir.appendingPathComponent("a.mov"), b = dir.appendingPathComponent("b.mov")
        let bytes = Data(repeating:42,count:1_048_580)
        try bytes.write(to:a)
        try FileManager.default.copyItem(at:a,to:b)
        let source = MediaAsset(path:a.path)
        let legacy = CourseTopics.legacySourceKey(a)
        let file = dir.appendingPathComponent("讲稿工程/"+legacy+"/test/a.room")
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        let range = CourseTopics.rangeKey(10...60)
        isolated.set([range],forKey:"courseCuts."+legacy)
        isolated.set(try JSONEncoder().encode([legacy+":"+range:"案例"]),forKey:ChannelReports.priorAnglesKey)
        let learner = CourseTopics()
        let key = await learner.loadCompleted(for:source,file:file)
        learner.flush()
        precondition(key == CourseTopics.sourceKey(b) && key != legacy)
        let movedPrior = try JSONDecoder().decode([String:String].self,from:isolated.data(forKey:ChannelReports.priorAnglesKey)!)
        precondition(movedPrior == [key+":"+range:"案例"])
        precondition(learner.completed[key] == [range])
        let sentences = [CourseReviewSentence(paragraph:0,start:10.001,end:60.02,text:"原话")]
        let picks = [CourseRecommendation(paragraph:0,first:0,last:0,title:"标题",reason:"原因")]
        let list = CoursePickList(picks,sentences:sentences,completed:[range],mode:.pending)
        precondition(list.pending.isEmpty && list.completedCount == 1)
        precondition(CourseTopics.matchingRange(10.1...59,in:[range]) == nil)
        precondition(CourseTopics.matchingRange(10.05...60,in:[range,"10060-60000"]) == nil)
        let copy = MediaAsset(path:b.path)
        isolated.removePersistentDomain(forName:suite)
        let marker = file.deletingPathExtension().appendingPathExtension("选段.json")
        var untouched = try Data(contentsOf:marker)
        untouched.append(0x0a)
        try untouched.write(to:marker)
        let moved = CourseTopics()
        let remoteKey = await moved.loadCompleted(for:copy,file:file)
        precondition(key == remoteKey && moved.completed[key] == [range])
        moved.flush()
        let reopened = try Data(contentsOf:marker)
        precondition(untouched == reopened, "Loading unchanged markers rewrote the original file")
        print("PASS unchanged marker bytes on reopen")
        moved.returnToPending(range,key:key)
        moved.flush()
        isolated.removePersistentDomain(forName:suite)
        let restored = CourseTopics()
        _ = await restored.loadCompleted(for:source,file:file)
        precondition(restored.completed[key]?.isEmpty == true)
        precondition(restored.selectionKey(10.001...60,source:key) == range)
        var changed = bytes
        changed[99] = 0
        _ = await restored.loadCompleted(for:copy,file:nil)
        let prior = try b.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate!
        try changed.write(to:b)
        try FileManager.default.setAttributes([.modificationDate:prior],ofItemAtPath:b.path)
        let changedKey = await restored.loadCompleted(for:copy,file:file)
        precondition(changedKey != key && restored.completed[changedKey]?.isEmpty == true)
        precondition(CourseTopics.sourceKey(b) == changedKey)
        print("PASS: legacy migration, copied media, portable markers, restored pending, shifted ranges, ambiguous overlap, altered bytes")
    }
}
SWIFT
} > "$d/Test.swift"
swiftc -parse-as-library Editroom/Engine/ChannelWorkbook.swift "$d/Test.swift" -o "$d/check"
"$d/check" "$d"
