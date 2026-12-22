#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{
echo 'import SwiftUI
typealias CaptionStyle = String
let suite = "test.channel."+UUID().uuidString
let testDefaults = UserDefaults(suiteName:suite)!'
sed -n '/^struct CoursePreferenceScore {/,/^}/p' Editroom/UI/CourseTranscriptReader.swift
sed -n '/^struct SelectionFeedback: Codable {/,/^}/p' Editroom/UI/CourseTranscriptReader.swift
sed -n '/^struct ClassroomDefaults: Codable {/,/static func remember(/p' Editroom/Engine/CourseTopics.swift | sed '$d'
echo '}'
sed -n '1,/^struct ChannelReportPanel:/p' Editroom/UI/ChannelReports.swift | sed '$d;s/UserDefaults.standard/testDefaults/g'
sed -n '/^struct CourseExpression {/,/^    static func analyze(/p' Editroom/Engine/CourseExpression.swift | sed '$d'
echo '}'
sed -n '/static func emotionalWords(/,/^    }/p' Editroom/Engine/CourseExpression.swift | sed 's/static func emotionalWords/func emotionalWords/'
sed -n '/static func frequency(/,/^    }/p' Editroom/Engine/CourseExpression.swift | sed 's/static func frequency/func frequency/'
cat <<'SWIFT'
@main struct Suite {
    @MainActor static func main() throws {
        defer { testDefaults.removePersistentDomain(forName:suite) }
        let watcher = ChannelReports.shared
        let token = "topic"
        let feedbackKey = "courseSelectionFeedbackV1"
        func history() throws -> SelectionFeedback {
            try JSONDecoder().decode([String:SelectionFeedback].self,from:testDefaults.data(forKey:feedbackKey)!)[token]!
        }
        watcher.register(token,title:"初始封面",angle:"方法")
        watcher.register(token,title:"用户手工绑定",angle:"方法",manual:true)
        let vote = SelectionFeedback(angle:"方法",vote:1,views:3000,likes:280,completion:78)
        testDefaults.set(try JSONEncoder().encode([token:vote]),forKey:feedbackKey)
        watcher.register(token,title:"重新导出",angle:"提问")
        let preserved = try history()
        precondition(watcher.title(token) == "用户手工绑定" && preserved.views == 3000 && preserved.angle == "提问")
        watcher.register(token,title:"另一件作品",angle:"观点",manual:true,account:"甲",workID:"001")
        let cleared = try history()
        precondition(cleared.vote == 1 && cleared.views == 0 && cleared.likes == 0 && cleared.completion == nil && cleared.angle == "观点")
        let accountRows = ChannelRow.parse("账号,作品ID,作品标题,播放量,点赞数,完播率\n甲,001,改名,1500,10,1\n乙,001,另一件作品,200,20,1%\n甲,002,另一件作品,250,5,0.99")
        precondition(accountRows.compactMap(\.completion) == [100,1,99])
        var accountHistory = [token:vote]
        let summary = ChannelReports.reconcile(accountRows,works:[token:watcher.work(token)!],history:&accountHistory)
        precondition(summary.matched == 1 && summary.unlinked == 2 && accountHistory[token]?.angle == "观点")
        precondition(accountHistory[token]?.views == 1500 && accountHistory[token]?.vote == 1)
        let rates = ChannelRow.parse("标题,播放量,点赞,完播率（％）\n甲,3,2,1\n乙,4,1,0.35\n丙,5,0,65％\n丁,5,1,120%")
        precondition(rates.compactMap(\.completion) == [1,0.35,65] && rates.last?.completion == nil)
        let expanded = ChannelRow.parse("标题,播放量,点赞,3秒留存率,完播率,评论数,分享次数,收藏数\n甲,1000,50,0.9,83%,4,15,17\n乙,1000,50,20%,15%,0,0,0\n缺失,12,0,,,,,")
        precondition(expanded.count == 3 && expanded[0].retention3 == 90 && expanded[1].retention3 == 20)
        precondition(expanded[0].shares == 15 && expanded[0].comments == 4 && expanded[0].saves == 17)
        precondition(expanded[2].retention3 == nil && expanded[2].shares == nil && expanded[1].shares == 0)
        var trial = ["a":SelectionFeedback(angle:"案例",vote:1)]
        let links = ["a":ChannelReports.Work(title:"甲",angle:"案例"),"b":ChannelReports.Work(title:"乙",angle:"问题")]
        precondition(ChannelReports.merge(expanded,works:links,history:&trial) == 2)
        let relative = SelectionFeedback.performance(trial)
        precondition(relative["案例"]! > 0 && relative["问题"]! < 0 && trial["a"]?.vote == 1)
        precondition(SelectionFeedback.recap(trial).contains("2 条含 3 秒留存"))
        precondition(SelectionFeedback.performance(["a":.init(angle:"案例",views:2,likes:2,completion:100,retention3:100)])["案例"] == 0)
        var compared = [String:SelectionFeedback]()
        for i in 0..<4 {
            compared[String(i)] = SelectionFeedback(angle:i<2 ? "方法" : "观点",views:1000,completion:43,retention3:i<2 ? 40 : 75,account:"甲")
        }
        precondition(SelectionFeedback.recap(compared).contains("低 35 个百分点"))
        compared["0"]?.account = "乙"
        precondition(!SelectionFeedback.recap(compared).contains("个百分点"))
        let legacy = try JSONDecoder().decode(SelectionFeedback.self,from:Data(#"{"angle":"提问","vote":0,"views":42,"likes":2}"#.utf8))
        precondition(legacy.retention3 == nil && legacy.comments == nil && legacy.saves == nil && legacy.shares == nil)
        print("PASS: extra metrics, account-relative ranking, old feedback, zero and missing, no boost for tiny samples")
        let priorKey = ChannelReports.priorAnglesKey
        for i in 0..<20 { watcher.register("old"+String(i),title:"作品"+String(i),angle:i < 8 ? "方法" : "案例") }
        watcher.primeExportAngles(enabled:true)
        let prior = try JSONDecoder().decode([String:String].self,from:testDefaults.data(forKey:priorKey)!)
        precondition(prior.count == 20 && prior[token] == nil)
        let dedup = CoursePreferenceScore.earlierCounts(prior,excluding:["old1"])
        precondition(dedup["方法"] == 7 && dedup["案例"] == 12)
        var earlyRank = CoursePreferenceScore(rule:80,review:nil,vote:0,delivery:0,feedback:0,
            length:61,median:nil,similar:0,sampleCount:0,earlier:20,earlierSimilar:8)
        precondition(earlyRank.total == 82 && earlyRank.detail.contains("8/20"))
        earlyRank.earlierSimilar = 1
        precondition(earlyRank.total == 80)
        let matureRank = CoursePreferenceScore(rule:80,review:nil,vote:0,delivery:0,feedback:0,
            length:61,median:nil,similar:0,sampleCount:20,earlier:20,earlierSimilar:18)
        precondition(matureRank.total == 80)
        testDefaults.set(Data(),forKey:priorKey)
        watcher.primeExportAngles(enabled:true)
        precondition(testDefaults.data(forKey:priorKey) == Data())
        print("PASS: 20 earlier exports, manual exclusion, overlap, bounded bonus, phase-out and opt-out")
        var subjects = trial
        subjects["a"]?.theme = "亲子教育"
        subjects["b"]?.theme = "婚姻关系"
        subjects["a"]?.angle = "提问"
        subjects["b"]?.angle = "提问"
        let byTheme = SelectionFeedback.themePerformance(subjects)
        let byAngle = SelectionFeedback.performance(subjects)
        let first = SelectionFeedback.measured(angle:"提问",theme:"亲子教育",angles:byAngle,themes:byTheme)
        let second = SelectionFeedback.measured(angle:"提问",theme:"婚姻关系",angles:byAngle,themes:byTheme)
        precondition(first > second && first <= 10 && second >= -10)
        precondition(SelectionFeedback.measured(angle:"提问",theme:nil,angles:byAngle,themes:byTheme) == byAngle["提问"])
        precondition(SelectionFeedback.measured(angle:"提问",theme:"婚姻关系",angles:[:],themes:[:]) == 0)
        precondition(SelectionFeedback.recap(subjects).contains("话题调整"))
        let tagged = ["a":ChannelReports.Work(title:"甲",angle:"提问",theme:"亲子教育")]
        var fresh = [String:SelectionFeedback]()
        precondition(ChannelReports.merge(expanded,works:tagged,history:&fresh) == 1)
        precondition(fresh["a"]?.theme == "亲子教育" && fresh["a"]?.retention3 == 90)
        print("PASS semantic topic ranking, same hook, legacy reports, no data and newly linked reports")
        let rank = CoursePreferenceScore(rule:80,review:90,vote:-1,delivery:3,feedback:2,length:61,median:60,similar:8,sampleCount:32)
        precondition(rank.base == 88 && rank.total == 92 && rank.detail.contains("32 条"))
        for length in [0.5,3,15,60,120] {
            let windows = CourseExpression.windows(10...(10+length))
            precondition(windows.first?.lowerBound == 10 && windows.last?.upperBound == 10+length)
            precondition(zip(windows,windows.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound+0.00001 })
            if length == 120 { precondition(windows.count == 9) }
        }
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
