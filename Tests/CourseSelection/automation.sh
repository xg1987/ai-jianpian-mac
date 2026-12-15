#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{
echo 'import SwiftUI
typealias CaptionStyle = String'
sed -n '/^struct SelectionFeedback: Codable {/,/^}/p' Editroom/UI/CourseTranscriptReader.swift
sed -n '/^struct ClassroomDefaults: Codable {/,/static func remember(/p' Editroom/Engine/CourseTopics.swift | sed '$d'
echo '}'
sed -n '1,/^struct ChannelReportPanel:/p' Editroom/UI/ChannelReports.swift | sed '$d'
sed -n '/^struct CourseExpression {/,/^    static func analyze(/p' Editroom/Engine/CourseExpression.swift | sed '$d'
echo '}'
sed -n '/static func emotionalWords(/,/^    }/p' Editroom/Engine/CourseExpression.swift | sed 's/static func emotionalWords/func emotionalWords/'
sed -n '/static func frequency(/,/^    }/p' Editroom/Engine/CourseExpression.swift | sed 's/static func frequency/func frequency/'
cat <<'SWIFT'
@main struct Suite {
    @MainActor static func main() throws {
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let (_,sheet) = try ChannelReports.read(dir.appendingPathComponent("xlsx"),previous:"")!
        precondition(sheet.count == 2 && sheet[0].title == "测试作品甲" && sheet[0].views == 1987 && sheet[0].completion == 72)
        precondition(sheet[1].likes == 8 && sheet[1].completion == 30)
        let csv = "标题,播放量,点赞数,完播率\r\n\"孩子,\n人生\",1.2万,\"1,001\",68%\r\n未发布,20,3,0.3"
        try csv.write(to:dir.appendingPathComponent("input.csv"),atomically:true,encoding:.utf8)
        let (revision,rows) = try ChannelReports.read(dir,previous:"")!
        let unchanged = try ChannelReports.read(dir,previous:revision)
        precondition(unchanged == nil && rows.count == 2)
        precondition(rows[1].completion == 30 && rows[0].likes == 1001)
        var history = ["a":SelectionFeedback(angle:"反差",vote:-1)]
        let work = ChannelReports.Work(title:"孩子,人生",angle:"反差")
        precondition(ChannelReports.merge(rows,works:["a":work],history:&history) == 1)
        precondition(history["a"]?.vote == -1 && history["a"]?.views == 12000 && history["a"]?.completion == 68)
        precondition(ChannelReports.merge(rows+rows,works:["a":work],history:&history) == 0)
        precondition(ChannelReports.merge(rows,works:["a":work,"b":work],history:&history) == 0)
        precondition(ChannelRow.parse("标题\t播放量\t点赞\n测试\t100\t5").count == 1)
        precondition(ChannelRow.parse("标题,播放量,点赞\n错,1,9").isEmpty)
        let entries = [50,60,300].enumerated().map { i,x in
            ClassroomDefaults.Sample(token:String(i),settings:ClassroomDefaults(style:nil,bed:i==2 ? "B":"A",angle:nil,seconds:Double(x)),selection:nil)
        }
        let profile = ClassroomDefaults.aggregate(entries)
        precondition(profile?.seconds == 60 && profile?.bed == "A")
        precondition(emotionalWords("我很担心孩子")?.label == "担忧")
        precondition(emotionalWords("你不用担心") == nil)
        func delivery(_ v: Double) -> CourseExpression {
            CourseExpression(tone:"提问",detail:"",pitch:6,volume:v,emphasisWeight:3)
        }
        let flat = Dictionary(uniqueKeysWithValues:(0..<6).map { (String($0),delivery(24)) })
        precondition(CourseExpression.calibrated(flat).values.allSatisfy { $0.bonus == 0 })
        var samples = flat
        samples["0"] = delivery(15)
        samples["1"] = delivery(34)
        let result = CourseExpression.calibrated(samples)
        precondition(result["0"]?.relative == -1 && result["1"]?.bonus == 3)
        let tone = (0..<320).map { Float(sin(Double($0)*Double.pi/20)) }
        precondition(abs((frequency(tone) ?? 0)-200)<8)
        precondition(frequency(Array(repeating:0,count:320)) == nil)
        print("PASS: report parsing, duplicate guards, vote preservation, median, mode, pitch and silence")
    }
}
SWIFT
} > "$d/Suite.swift"
python3 Tests/CourseSelection/workbook.py "$d/xlsx"
swiftc -parse-as-library Editroom/Engine/ChannelWorkbook.swift "$d/Suite.swift" -o "$d/test"
"$d/test" "$d"
