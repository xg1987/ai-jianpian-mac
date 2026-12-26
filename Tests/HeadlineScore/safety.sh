#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{
    sed -n '/^struct ReviewedQuestion: /,/^    func matches(/{ /^    func matches(/!p; }' Editroom/Magic/CourseAssembly.swift
    echo '}'
    sed '/^@MainActor/,$d' Editroom/Model/CourseExcerpt.swift
    sed '/^extension CourseTopics {/,$d' Editroom/Engine/CourseRecommendations.swift
    echo 'enum ClassroomCut {'
    sed -n '/    private static func withoutProtectedItems/,/    \/\/\/ An explicit title edit/{ /    \/\/\/ An explicit title edit/!p; }' Editroom/Magic/ClassroomCut.swift
    sed -n '/    static func assessmentOnly/,/    static func applies(/{ /    static func applies(/!p; }' Editroom/Magic/ClassroomCut.swift
    sed -n '/    static func specifiedHeading/,/^    }/p' Editroom/Magic/ClassroomCut.swift
    echo '}'
    cat <<'SWIFT'
for command in ["只分析这段，别动时间线","只分析，不要剪","只分析选段，暂不修改","先看看，别剪","不要剪辑",
                "仅分析","只列选题，先不剪成片","不要把标题改成《只要努力就能成功》","别把标题换成《都能做对》",
                "考虑把标题改成《不要这样做》怎么样？","先别改，只列几个标题备选","不要剪掉停顿"] {
    precondition(ClassroomCut.assessmentOnly(command), command)
    precondition(!ClassroomCut.isHeadingRequest(command), command)
    precondition(ClassroomCut.specifiedHeading(in:command) == nil,command)
}
for command in ["请帮我剪 00:20 到 01:30 的视频","1. 请帮我剪 00:20 到 01:30","剪掉停顿","只刷新封面标题，不要动视频和配乐","把标题换成《不要剪掉停顿》"] {
    precondition(!ClassroomCut.assessmentOnly(command),command)
}
precondition(ClassroomCut.isHeadingRequest("只刷新封面标题，不要动视频和配乐"))
precondition(ClassroomCut.specifiedHeading(in:"把标题换成《不要剪掉停顿》") == "不要剪掉停顿")
precondition(ClassroomCut.specifiedHeading(in:"请帮我剪 00:20 到 01:30 的视频") == nil)
precondition(ClassroomCut.specifiedHeading(in:"1. 请帮我剪 00:20 到 01:30") == nil)
precondition(ClassroomCut.specifiedHeading(in:"1. 餐饮五行 00:20 到 01:30") == "餐饮五行")
print("PASS: read-only, negated title, literal title, timed command and numbered topic")
let pick = CourseRecommendation(paragraph:0,first:0,last:0,title:"家庭压力",reason:"例子")
func score(_ text:String) -> Int {
    let sentence = CourseReviewSentence(paragraph:0,start:0,end:26,text:text)
    return CourseSelectionScore.evaluate(pick,in:[sentence])!.total
}
let prefix = "你为什么担心孩子，怕自己有压力？其实不是，反而是"
for tail in ["，第一……第二……先……再……这个方法下节课再说。","大家听错了，第一组先签名，第二组再签名。"] {
    precondition(score(prefix+tail) < 50)
}
precondition(score(prefix+"孩子不知道怎么开口，先听他说完，再让他自己选一个能做到的目标。") > 60)
print("PASS: deferred answers and group sign-in rank below a concrete action")
enum Kind { case audio,video }
struct Asset { let kind = Kind.video }
struct Track {
    let id = UUID()
    var solo = false, muted = false, hidden = false
    var gainDB = 0.0
}
struct Clip {
    let trackID:UUID, assetID:UUID, kind:Kind
    var start:Double, duration:Double, sourceStart:Double
    var gainDB = 0.0
    var playsSource = true, isReversed = false
    var end:Double { start + duration }
    var sourceLength:Double { duration }
    func sourceTime(at t:Double) -> Double { sourceStart+t-start }
}
struct Project {
    var tracks:[Track]
    var clips:[Clip]
    var fps = 30.0
    var courseSelection:CourseExcerpt?
    var firstFrameCover:String? = "旧封面"
    var pendingHeadline:String? = "旧候选"
    var manual = ["旧手打字幕"], saved = ["旧字幕行"]
    mutating func removeCaptionTrack(preservingCorrectionsFor source:UUID? = nil){ manual=[]; saved=[] }
    func asset(_ id:UUID) -> Asset? { Asset() }
    func track(_ id:UUID) -> Track? { tracks.first { $0.id == id } }
    func isAudible(_ t:Track) -> Bool { !t.muted && (t.solo || !tracks.contains { $0.solo }) }
}
let asset=UUID(), v=Track(), a=Track(), bed=Track()
let scope=CourseExcerpt(assetID:asset,time:10...50,text:"新选段")
let video=Clip(trackID:v.id,assetID:asset,kind:.video,start:0,duration:4,sourceStart:12)
let audio=Clip(trackID:a.id,assetID:asset,kind:.audio,start:0,duration:4,sourceStart:12)
let old = Project(tracks:[v,a,bed],clips:[],courseSelection:CourseExcerpt(assetID:asset,time:1...9,text:"旧选段"))
var clean = old
scope.install([video,audio],in:&clean)
precondition(old.firstFrameCover != nil && old.manual.count == 1 && old.saved.count == 1)
precondition(clean.firstFrameCover == nil && clean.pendingHeadline == nil && clean.manual.isEmpty && clean.saved.isEmpty)
precondition(scope.containsSpeech(in:clean))
for i in 0..<6 {
    var draft = clean
    switch i {
    case 0: draft.tracks[1].muted = true
    case 1: draft.tracks[2].solo = true
    case 2: draft.clips[1].duration = 1
    case 3: draft.clips[1].sourceStart += 1
    case 4: draft.clips[1].gainDB = -60
    default: draft.clips[1].start = 1
    }
    precondition(!scope.containsSpeech(in:draft))
}
var split = clean
split.clips[1].duration = 2
split.clips.append(Clip(trackID:a.id,assetID:asset,kind:.audio,start:2,duration:2,sourceStart:14))
precondition(scope.containsSpeech(in:split))
split.clips[1].duration = 2.1
precondition(scope.containsSpeech(in:split))
split.clips[1].duration = 1.5
precondition(!scope.containsSpeech(in:split))
print("PASS: clean replacement, preserved original, muted, solo, missing tail, source offset, split and crossfade")
SWIFT
} > "$d/main.swift"
swift "$d/main.swift"
