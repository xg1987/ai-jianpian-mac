#!/bin/bash
# Pure decisions from the main target. No network, model downloads, user project or audio device.
set -euo pipefail
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
{
echo 'import AVFoundation
struct CaptionBlock { let text:String }
struct Clip { var start, duration:Double; var end:Double { start+duration } }
enum RenderLayer {'
sed -n '/^    static let cutTolerance = /p' Editroom/Engine/TimelineCompositor.swift
echo '}'
sed -n '/^enum CompositionBuilder {/,/^    static func previewSize/p' Editroom/Engine/CompositionBuilder.swift | sed '$d'
cat <<'SWIFT'
    static func verifyCuts() {
        for rate in [23.976,24,25,29.97,30,59.94,119.88] {
            let grid = VideoGrid(fps:rate)
            for i in [1,17,1111,67001,111123] {
                let cut = Double(i)/rate
                let outgoing = grid.aligned(Clip(start:0,duration:cut))
                let incoming = grid.aligned(Clip(start:cut,duration:1/rate))
                let output = CMTimeMultiply(grid.frame,multiplier:Int32(i))
                precondition(videoTime(outgoing.end) == videoTime(incoming.start))
                precondition(videoTime(incoming.start) == output)
                precondition(videoTime(incoming.end) == output + grid.frame)
            }
            precondition(grid.boundary(1.002) == 1.002)
        }
        print("PASS 35 fractional and whole frame boundaries, adjacent clips and subframe cuts")
    }
}
enum Reminder {
SWIFT
sed -n '/^    static func shouldAutoPrompt(/,/^    }/p' Editroom/App/Updates.swift
echo '}'
cat <<'SWIFT'
struct EditorModel { var loadedProjectID = UUID() }
class Connection {
    struct Client { var id:String; var projectID:UUID? }
    var clients = [String:Client]()
SWIFT
sed -n '/^    func accepts(_ tool:/,/^    }/p' Editroom/MCP/MCPServer.swift
cat <<'SWIFT'
}
let connection = Connection()
let caller = Connection.Client(id:"agent")
connection.clients[caller.id] = caller
var tab = EditorModel()
let another = EditorModel()
precondition(connection.accepts("get_project",from:caller,in:tab))
precondition(connection.accepts("add_clip",from:caller,in:tab))
precondition(!connection.accepts("add_clip",from:caller,in:another))
precondition(connection.accepts("new_project",from:caller,in:another))
precondition(connection.accepts("open_project",from:caller,in:another))
// An attempted open is not a successful switch. The original project stays bound on failure.
precondition(!connection.accepts("save_project",from:caller,in:another))
precondition(!connection.accepts("remove_range",from:caller,in:another))
precondition(connection.accepts("remove_range",from:caller,in:tab))
precondition(connection.accepts("list_looks",from:caller,in:another))
precondition(!connection.accepts("set_audio",from:caller,in:another))
tab.loadedProjectID = UUID()
precondition(!connection.accepts("add_clip",from:caller,in:tab))
precondition(connection.accepts("get_project",from:caller,in:tab))
precondition(connection.accepts("add_clip",from:caller,in:tab))
print("PASS stale project and tab guards, explicit recheck")
SWIFT
sed '/^extension CourseTopics {/,$d' Editroom/Engine/CourseRecommendations.swift
sed '/@MainActor static func generate/,$d' Editroom/Magic/HeadlinePlanner.swift
echo '}'
cat Editroom/Engine/ClassroomSound.swift
cat <<'SWIFT'
CompositionBuilder.verifyCuts()
let now = Date(timeIntervalSince1970:100)
func reminder(_ remote:Int,skip:Int? = nil,spark:String? = nil,snooze:Int? = nil,until:Double = 120) -> Bool {
    Reminder.shouldAutoPrompt(remoteBuild:remote,currentBuild:93,skippedBuild:skip,sparkSkipped:spark,
                              snoozedBuild:snooze,snoozedUntil:Date(timeIntervalSince1970:until),now:now)
}
precondition(!reminder(93) && !reminder(94,skip:94) && !reminder(94,spark:"94"))
precondition(!reminder(94,snooze:94) && reminder(94,snooze:94,until:100))
precondition(reminder(95,skip:94,spark:"94",snooze:94))
print("PASS skip, postpone, expiry and newer update")
typealias Sentence = CourseReviewSentence
let sample = CourseRecommendation(paragraph:0,first:0,last:0,title:"开头",reason:"测试")
let timed = Sentence(paragraph:0,start:25,end:31,text:"孩子🙂为什么不听话",wordEnds:[
    .init(offset:2,time:26),.init(offset:4,time:28),.init(offset:7,time:28.01)])
precondition(CourseSelectionScore.opening(sample,in:[timed]) == "孩子🙂")
let untimed = Sentence(paragraph:0,start:25,end:31,text:"先听孩子的想法再回答")
precondition(CourseSelectionScore.opening(sample,in:[untimed]) == "先听孩子的")
func opener(_ first:String,_ next:String) -> Int {
    CourseSelectionScore.startAfterGreetings(0,evidence:1,last:1,in:[
        Sentence(paragraph:0,start:0,end:2,text:first), Sentence(paragraph:0,start:2,end:11,text:next)])
}
precondition(opener("大家好！","为什么孩子不愿意开口？")==1)
precondition(opener("大家好！","所以先听他说完")==0)
precondition(opener("大家好，他不想说话。","为什么孩子不愿意开口？")==0)
let postponed = Sentence(paragraph:0,start:0,end:9,text:"怎么解决呢？下一节课再讲。")
precondition(CourseSelectionScore.evaluate(sample,in:[postponed])?.total == 0)
print("PASS three-second transcript, legacy timing, protected context and missing answer")
let root = URL(fileURLWithPath:"Editroom/Resources/AudioLibrary")
let catalogue = try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("catalog.json"))) as! [[String:Any]]
let names = catalogue.filter { ($0["theme"] as? String) == "口播配乐" }.compactMap { $0["name"] as? String }
let effects = catalogue.filter { $0["group"] as? String == "特效音" }.compactMap { $0["id"] as? String }
typealias Sound = ClassroomSound
precondition(names.count >= 15 && ["click","bell","sweep","impact"].allSatisfy(effects.contains))
for item in catalogue {
    let path = (item["resource"] as? String) ?? ((item["id"] as! String) + ".mp3")
    precondition(FileManager.default.fileExists(atPath:root.appendingPathComponent(path).path),path)
}
precondition(Sound.mood("家人陪伴孩子和父母")=="温暖" && Sound.mood("创业改变事业")=="坚定")
precondition(Sound.mood("遭遇负债亏损危机")=="紧张" && Sound.mood("天地时代趋势")=="开阔")
let favorite = names.first { $0.contains("良宵引") }!
let awakening = names.first { $0.contains("觉醒") }!
precondition(Sound.beds(names,request:"标题为《人生的觉醒》",mood:"沉静",seed:"",recent:[awakening],favorite:favorite).first == favorite)
precondition(Sound.omitted(["配乐"],in:"请剪成短片，不要动配乐"))
precondition(Sound.omitted(["特效音","音效"],in:"特效音 不变"))
precondition(Sound.omitted(["BGM"],in:"不要加 Bgm"))
precondition(!Sound.omitted(["音乐"],in:"音乐用《良宵引》"))
precondition(!Sound.beds(names,request:"不用《良宵引》",mood:"沉静",seed:"",recent:[],favorite:favorite).contains(favorite))
for veto in ["不要生成音乐","不想用音乐","不要用这首音乐","不要配乐","不需要背景音乐","只保留原声","禁止自动生成","不用 Sound"] {
    precondition(!Sound.Intent(veto).canGenerate(true), veto)
}
precondition(Sound.Intent("不要生成音乐").allows(true))
precondition(Sound.Intent("不要生成音乐").canGenerate(false))
precondition(!Sound.Intent("不要生成音效").canGenerate(false))
precondition(!Sound.Intent("不要音乐和音效").allows(false))
precondition(Sound.Intent("标题用《不要音乐》").allows(true))
let levels = Sound.envelope([.init(start:5,end:7,text:"记住这个关键")],duration:20)
precondition(Sound.attenuation(levels,at:6) == -6 && Sound.attenuation(levels,at:9) == 0)
precondition(Sound.attenuation(levels,at:0) == -18 && Sound.attenuation(levels,at:20) == -18)
print("PASS vetoes, separate generation permissions and phrase attenuation")
var recent = [String]()
for _ in 0..<20 {
    let next = Sound.beds(names,request:"",mood:"沉静",seed:"同一段字幕",recent:recent,favorite:favorite)[0]
    precondition(!recent.suffix(5).contains(next))
    recent.append(next)
}
precondition(Sound.beds(names,request:"音乐请用《良宵引》",mood:"紧张",seed:"",recent:[favorite],favorite:nil)==[favorite])
precondition(Sound.beds(["A","B"],request:"",mood:"",seed:"",recent:["A","B"],favorite:"B").first == "A")
precondition(Sound.beds([],request:"",mood:"",seed:"",recent:[],favorite:nil).isEmpty)
print("PASS bundled files, content, 20 rotations, last five, requested song and small libraries")
let lines = [Sound.Line(start:0,end:3,text:"为什么？"),.init(start:2,end:5,text:"其实很简单"),
             .init(start:14,end:18,text:"第一步从这里开始"),.init(start:25,end:28,text:"没想到却错了"),
             .init(start:38,end:44,text:"记住这句话")]
let hint = HeadlinePlan.Sound(mood:"沉静",line:1,effect:"反转")
let chosen = Sound.cues(lines,duration:72,hint:hint,explicit:nil,lastEffect:"sweep")
precondition(chosen.count == 3 && chosen.first?.effect == "impact" && chosen.first?.index == 1)
precondition(Set(chosen.map(\.effect)).count == chosen.count)
precondition(zip(chosen,chosen.dropFirst()).allSatisfy { lines[$1.index].start-lines[$0.index].start >= 9 })
let silence = HeadlinePlan.Sound(mood:"沉静",line:1,effect:"留白")
precondition(Sound.cues(lines,duration:72,hint:silence,explicit:nil,lastEffect:nil).isEmpty)
precondition(Sound.cues(lines,duration:3,hint:silence,explicit:"click",lastEffect:nil).first?.effect == "click")
precondition(Sound.cues([],duration:44,hint:hint,explicit:nil,lastEffect:nil).isEmpty)
let gain = Sound.bedGain(voice:-17,music:-12,peak:-1,ducked:false)
precondition(gain == -23 && Sound.bedGain(voice:-17,music:-12,peak:-1,ducked:true)-5 == gain)
precondition(Sound.bedGain(voice:-18,music:-35,peak:-1,ducked:false) <= -13)
precondition(Sound.bedGain(voice:.nan,music:-12,peak:-1,ducked:false).isFinite)
print("PASS model cue, spacing, silence, manual override, ducking compensation and peak cap")
SWIFT
} > "$dir/main.swift"
swift "$dir/main.swift"
