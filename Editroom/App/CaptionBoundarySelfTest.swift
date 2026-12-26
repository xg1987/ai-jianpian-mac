import Foundation

/// Uses the same subtitle model, editing commands and review pass as the timeline and exporter.
@MainActor
enum CaptionBoundarySelfTest {
    private static func pagination() throws {
        let canvas = ClassroomLayout.window(CGSize(width:720,height:1280)).size
        var style = CaptionStyle.classroomDefault
        style.fontName = "STSongti-SC-Regular"
        func render(_ text:String, pause:Int? = nil, merged:Bool = false,
                    output:CGSize? = nil, highlight:Bool = false) -> [CaptionLayer] {
            var style = style
            style.highlight = highlight
            var words = text.enumerated().map { i,c -> CaptionBlock.Word in
                let t = Double(i)*0.15 + (i >= (pause ?? Int.max) ? 0.8 : 0)
                return .init(start:t,end:t+0.15,text:String(c),source:t,covers:[t])
            }
            let end = words.last!.end
            if merged {
                words = [.init(start:0,end:end,text:text,source:0,covers:words.map(\.source),
                               hanTimes:text.allSatisfy(ChineseCaptions.isHan) ? words.map { $0.start..<$0.end } : nil)]
            }
            let block = CaptionBlock(clipID:UUID(),assetID:UUID(),start:0,end:end,words:words,translation:nil)
            return CaptionRenderer.layers([block],style:style,output:output ?? canvas)
        }
        for text in ["这种压力一直让他处于高压状态","每个家庭都需要学会认真倾听","人与人之间最重要的是互相尊重",
                     "我们先把这件事情讲清楚然后再讨论下一步应该怎么安排"] {
            let layers = render(text)
            let pages = layers.map { $0.words.joined() }
            let lit = render(text,highlight:true)
            let highlighted = lit.compactMap { layer in layer.lit.map { layer.words[$0] } }.joined()
            guard pages.count >= 2, pages.joined() == text, pages.allSatisfy({ $0.count > 2 }),
                  !text.contains("高压状态") || pages.last?.contains("高压状态") == true,
                  highlighted == text, zip(layers,layers.dropFirst()).allSatisfy({ $0.end == $1.start }),
                  render(text,output:ClassroomLayout.window(CGSize(width:1080,height:1920)).size).map({ $0.words.joined() }) == pages
            else { throw ProjectFileIssue("Unbalanced or missing subtitle: " + pages.joined(separator:" / ")) }
        }
        for merged in [false,true] {
            let split = render("大家先停一下再看",pause:6,merged:merged)
            guard split.map({ $0.words.joined() }) == ["大家先停一下","再看"],
                  split[1].start - split[0].end > 0.79 else { throw ProjectFileIssue("Caption bridged a pause") }
        }
        guard render("这是第一句。是的").map({ $0.words.joined() }) == ["这是第一句","是的"],
              render("状态").map({ $0.words.joined() }) == ["状态"],
              render("增长了3.5倍").map({ $0.words.joined() }) == ["增长了3.5倍"] else {
            throw ProjectFileIssue("Independent answer or numeric expression lost")
        }
        // Recognition may return a clock as one word or as separate tokens.
        for clock in ["11:00","０９：４５","1:23:45","3:2"] {
            let text = "这趟列车将在"+clock+"之前开出"
            for merged in [false,true] {
                let pages = render(text,merged:merged).map { $0.words.joined() }
                let lit = render(text,merged:merged,highlight:true)
                guard pages.joined() == text, pages.contains(where: { $0.contains(clock) }),
                      lit.compactMap({ layer in layer.lit.map { layer.words[$0] } }).joined() == text else {
                    throw ProjectFileIssue("Numeric separator lost or split: " + pages.joined(separator:" / "))
                }
            }
        }
        for line in ["第一：一个人","提醒:11点","第2题：怎么回答"] {
            guard render(line).map({ $0.words.joined() }) == line.split(whereSeparator:{ ":：".contains($0) }).map(String.init)
            else { throw ProjectFileIssue("Clause colon merged: "+line) }
        }
        let paused = render("现在11:00之前",pause:5)
        guard paused.map({ $0.words.joined() }) == ["现在11","00之前"],
              paused[1].start-paused[0].end >= CaptionLayout.chinesePause
        else { throw ProjectFileIssue("Numeric colon crossed a pause") }
        print("PASS balanced screens, intact phrases, highlights, punctuation, pauses and retimed words")
    }

    static func run(_ file: URL?) throws {
        try pagination()
        func check(_ condition:Bool, _ message:String) throws {
            if !condition { throw ProjectFileIssue(message) }
        }
        func layout(_ p:Project) -> [CaptionBlock] { CaptionLayout.allRows(p) { _ in nil } }
        var p = Project()
        p.fps = 30
        let a = MediaAsset(path:"fixture.mov",name:"Lesson",kind:.video,duration:12,width:1920,height:1080,fps:30,hasAudio:true)
        p.assets = [a]
        let track = p.audioTracks[0].id
        func sound(_ start:Double, _ source:Double, _ duration:Double) -> Clip {
            var clip = Clip(trackID:track,kind:.audio,assetID:a.id,start:start,duration:duration,sourceStart:source)
            clip.captioned = true
            return clip
        }
        for separator in ["：",":"] {
            var timed = p
            timed.clips = [sound(0,0,1.5)]
            let parts = ["这","趟","车","将","在","11",separator,"00","开","出","了"]
            let speech = parts.enumerated().map { i,token -> Transcript.Word in
                let t = Double(i)*0.12
                return .init(start:t,end:t+0.12,text:token)
            }
            var track = CaptionTrack()
            track.recognition = [a.id:Transcript(words:speech,language:"zh")]
            timed.captions = track
            let blocks = layout(timed)
            try check(blocks.contains { $0.words.map(\.text).joined().contains("11"+separator+"00") },
                      "Timed number divided at the punctuation token")
        }
        let words = Array("拿不到结果光有梦想").enumerated().map { i,c -> Transcript.Word in
            let start = 1 + Double(i) * 0.2
            return Transcript.Word(start:start,end:start+0.2,text:String(c))
        }
        let script = Transcript(words:words,language:"zh")
        var captions = CaptionTrack()
        captions.recognition = [a.id:script]
        p.captions = captions
        let complete = sound(4,1,1.8)
        p.clips = [complete]
        let original = layout(p)
        try check(original.count == 1,"Expected one phrase")
        p.setCaptionText(original[0],to:"拿不到结果。光有梦想，")
        let corrected = layout(p)
        try check(corrected.first?.text == "拿不到结果。光有梦想，","Whole correction lost")
        let hook = sound(0,2,0.8)
        p.clips.append(hook)
        let result = layout(p)
        guard let first = result.first else { throw ProjectFileIssue("No hook") }
        try check(result.count == 2 && first.text == "光有梦想" && first.start == 0 &&
                  first.covered == Array(words.suffix(4)).map(\.start) && result.last == corrected.first,
                  "Partial and full occurrences did not coexist")
        let audit = CutReview()
        audit.inspect(p, Array(result.dropFirst()))
        try check(audit.notes.contains { $0.role == .proof && $0.time == 0 && $0.message.contains("光有梦想") },
                  "Review missed a sub-three-second opening gap")
        let gaps = CaptionSpeechAudit.check(p,lines:result) { _ in nil }
        try check(gaps.gaps.isEmpty && gaps.checked == 13,"A covered phrase was reported missing")
        var edited = p
        edited.setCaptionText(first,to:"只改开头")
        let roundTrip = try JSONDecoder().decode(Project.self,from:JSONEncoder().encode(edited))
        try check(layout(roundTrip).map(\.text) == ["只改开头","拿不到结果。光有梦想，"],"Hook edit changed another use")
        edited.setCaptionText(first,to:"")
        try check(layout(edited) == corrected,"Explicit hook deletion came back or affected the outro")
        edited.restoreDeletedCaptionWords(for:[hook.id],transcripts:[a.id:script])
        try check(layout(edited) == result,"Re-recognition did not restore locally deleted words")
        var paused = p
        paused.captions?.recognition = [a.id:Transcript(words:words + [
            Transcript.Word(start:2.8,end:4.64,text:"，"),
            Transcript.Word(start:4.64,end:4.84,text:"但"),
            Transcript.Word(start:4.84,end:5.04,text:"是")
        ],language:"zh")]
        paused.clips = [sound(0,2,3.1)]
        let withPause = layout(paused)
        try check(withPause.map(\.text) == ["光有梦想，","但是"] && abs(withPause[1].start - 2.64) < 0.001,
                  "A punctuation pause split the opening or displaced the next line")
        var whole = paused
        whole.clips = [sound(0,1,4.1)]
        whole.captionFixes?[a.id]?.append(CaptionFix(start:2.8,text:"",merged:true))
        let rendered = CaptionRenderer.layers(layout(whole),style:captions.style,output:CGSize(width:1080,height:1920))
        let secondClause = rendered.first { $0.words.joined() == "光有梦想" }
        try check(abs((secondClause?.start ?? -1) - 1) < 0.001,"Retyped clause did not follow the original speech")
        guard let firstWhole = layout(whole).first else { throw ProjectFileIssue("No whole correction") }
        whole.captions?.divisions = [firstWhole.localKey:0.5]
        let split = layout(whole)
        try check(split.count >= 2 && split.prefix(2).allSatisfy { $0.words.first?.hanTimes == nil },
                  "Manual split inherited the unsplit timing map")
        var muted = p
        muted.audioTracks[0].muted = true
        try check(CaptionSpeechAudit.check(muted,lines:[]) { _ in nil }.gaps.isEmpty,"Muted track produced a warning")
        var saved = p
        saved.retainCaptionPass()
        try check(layout(saved).map(\.text) == result.map(\.text),"Saved pass changed subtitle coverage")
        saved.savedCaptionTracks?[0].track.hidden = true
        try check(CaptionSpeechAudit.check(saved,lines:[]) { _ in nil }.gaps.isEmpty,"Hidden pass produced a warning")
        var trim = p
        trim.clips = [sound(0,1,1), sound(2,1.6,0.8)]
        try check(layout(trim).map(\.text) == ["拿不到结果","结果光有"],"Tail or both-edge trim leaked outside words")
        trim.captionFixes?[a.id]?[0].text = "另一个说法"
        try check(layout(trim).map(\.text) == ["拿不到结果","结果光有"],"Unalignable correction lost the source")
        trim.captionFixes = [a.id:[CaptionFix(start:1,text:"")]]
        try check(layout(trim).first?.text == "不到结果","Deliberate source deletion was reversed")
        var retimed = p
        retimed.clips = [sound(1,2,0.4)]
        retimed.clips[0].speed = 2
        try check(layout(retimed).first?.text == "光有梦想" && abs((layout(retimed).first?.end ?? 0)-1.4)<0.001,
                  "Speed change broke word mapping")
        print("PASS clipped head, tail, middle, full reuse, edit, deletion, reload, retained pass, review and speed")
        guard let file else { return }
        let real = try PortableProject.read(file)
        let lines = layout(real)
        let heard = CaptionSpeechAudit.check(real,lines:lines) { _ in nil }
        for line in lines.prefix(3) + lines.suffix(3) { print(String(format:"%.3f–%.3f",line.start,line.end),line.text) }
        if let style = real.captions?.style {
            let output = CGSize(width:real.width,height:real.height)
            let classroom = real.firstFrameCover.map { $0.classroomPlate != nil } ?? (real.classroomBackground == true)
            let rendered = CaptionRenderer.layers(lines,style:style,output:classroom ? ClassroomLayout.window(output).size : output)
            var previous = ""
            for layer in rendered {
                let text = layer.words.joined()
                if previous != text && (layer.start < 4 || layer.start > real.duration - 6) {
                    print("Rendered",String(format:"%.3f",layer.start),text)
                }
                previous = text
            }
        }
        print("Checked",heard.checked,"words in",lines.count,"lines. Gaps",heard.gaps.count)
        for gap in heard.gaps.prefix(5) { print(gap.start,gap.text) }
        try check(heard.checked > 0 && heard.gaps.isEmpty,"Uncovered spoken words in fixture")
        let reopened = try JSONDecoder().decode(Project.self,from:JSONEncoder().encode(real))
        try check(layout(reopened) == lines,"Saved caption map changed")
    }
}
