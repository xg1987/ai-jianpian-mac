#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
python3 Tests/CourseSelection/workbook.py "$d/data"
{
echo 'import SwiftUI
let suite = "test.channelwatch."+UUID().uuidString
let testDefaults = UserDefaults(suiteName:suite)!'
sed -n '/^struct SelectionFeedback: Codable {/,/^}/p' Editroom/UI/CourseTranscriptReader.swift
sed -n '1,/^struct ChannelReportPanel:/p' Editroom/UI/ChannelReports.swift | sed '$d;s/UserDefaults.standard/testDefaults/g'
cat <<'SWIFT'
@main struct Check {
    @MainActor static func main() throws {
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let watcher = ChannelReports.shared
        defer {
            watcher.choose(nil)
            testDefaults.removePersistentDomain(forName:suite)
        }
        let key = "courseSelectionFeedbackV1"
        let entry = SelectionFeedback(angle:"方法",vote:1)
        testDefaults.set(try JSONEncoder().encode(["topic":entry]),forKey:key)
        watcher.register("topic", title:"测试作品甲",angle:"方法")
        watcher.choose(dir)
        func waitFor(_ count:Int,seconds:Double) throws -> SelectionFeedback {
            let until = Date().addingTimeInterval(seconds)
            repeat {
                RunLoop.main.run(until:Date().addingTimeInterval(0.1))
                let feedback = try JSONDecoder().decode([String:SelectionFeedback].self,from:testDefaults.data(forKey:key)!)
                if let result = feedback["topic"],result.views == count { return result }
            } while Date() < until
            fatalError(watcher.status)
        }
        let before = try waitFor(1987,seconds:8)
        precondition(before.vote == 1 && before.likes == 106 && before.completion == 72)
        try "作品标题,播放量,点赞数,完播率\n测试作品甲,2550,178,73%".write(to:dir.appendingPathComponent("next.csv"),atomically:true,encoding:.utf8)
        let after = try waitFor(2550,seconds:72)
        precondition(after.vote == 1 && after.likes == 178 && after.completion == 73)
        print("PASS: XLSX 1987/106/72% -> automatic CSV refresh 2550/178/73%, vote +1 retained")
    }
}
SWIFT
} > "$d/Check.swift"
swiftc -parse-as-library Editroom/Engine/ChannelWorkbook.swift "$d/Check.swift" -o "$d/test"
"$d/test" "$d/data"
