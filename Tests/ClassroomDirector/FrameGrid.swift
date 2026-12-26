import Foundation

@MainActor
enum FrameGridTests {
    static func run() throws {
        let check = WorkTests.check
        let spans = [8441.28...8445.0, 8436.84...8441.28, 312.90...321.24]
        let phrases = ["田里的水还没退。","不能抢着播种。","要等土壤干一点。"]
        var words = [Transcript.Word]()
        for i in [2,1,0] {
            let s = spans[i], count = phrases[i].count
            func at(_ n:Int) -> Double {
                n == count ? s.upperBound : s.lowerBound + (s.upperBound-s.lowerBound)*Double(n)/Double(count)
            }
            for (n,c) in phrases[i].enumerated() {
                words.append(.init(start:at(n),end:at(n+1),text:String(c)))
            }
        }
        try verify(Transcript(words:words,language:"zh_CN"),spans:spans,text:phrases)
        let windows = CourseAssembly.mediaWindows
        for fps in [23.976,29.97,30,60] {
            let frame = try unwrap(windows(spans,fps,9000,nil,true))
            try check(frame[0].lowerBound == spans[0].lowerBound && frame[1].upperBound == spans[1].upperBound,
                      "rounding changed a timed word")
        }
        let gap = try unwrap(windows([2.02...4.0,1.0...2.01],30,10,nil,true))
        try check(gap[0].lowerBound == 2.02 && gap[1].upperBound == 2.01,"subframe gap was filled")
        let chain = [2.01...3.02,3.02...4.0,1.0...2.01]
        try check(windows(chain,30,10,nil,true) == chain,"overlapping rounding on both sides of the middle excerpt")
        try check(windows([1.0...2.01,2.01...2.02,2.02...3.0],30,10,nil,true) == nil,"subframe sliver")
        try check(windows(spans,Double.greatestFiniteMagnitude,9000,nil,true) == nil,"non-finite frame count")
        try check(windows([1.0...2.1,2.09...3.0],30,10,nil,true) == nil,"true speech overlap was accepted")
        try check(windows(spans,30,9000,[1,0,0],true) == nil,"lead into prior words was silently shortened")
        try check(windows(spans,30,9000,nil,false) == nil,"changed legacy policy")
        let padded = try unwrap(windows(spans,30,9000,[0,0,2],true))
        try check(abs(padded[2].lowerBound - (floor(312.90*30)-2)/30) < 0.00001,"unrelated lead changed")
        print("PASS reverse order, fractional frames, exact words, linked captions, real overlap and lead veto")
    }

    private static func unwrap<T>(_ value:T?) throws -> T {
        guard let value else { throw MCPToolError("unexpected missing media window or frame assembly") }
        return value
    }

    static func verify(_ script:Transcript, spans:[ClosedRange<Double>], text:[String]) throws {
        let check = WorkTests.check
        let asset = MediaAsset(path:"frame-grid.mov",name:"fixture",kind:.video,duration:12000,
                               width:1920,height:1080,fps:30,hasAudio:true)
        var base = Project()
        base.fps = 30
        base.assets = [asset]
        let parts = spans.indices.map { CourseExcerpt(assetID:asset.id,time:spans[$0],text:text[$0]) }
        let project = try unwrap(CourseAssembly.assemble(base:base,anchor:parts[0],parts:parts,script:script,gpt:true))
        let lines = ClassroomDirector.lines(project,script:script,source:asset.id)
        let audit = CaptionSpeechAudit.check(project,lines:lines) { _ in script }
        try check(base.clips.isEmpty && project.courseSelection?.containsSpeech(in:project) == true &&
                  audit.checked > 0 && audit.gaps.isEmpty,"lost coverage or speech")
        try check(CourseClaim.normalized(HeadlinePlan.transcript(lines)) == CourseClaim.normalized(text.joined()),
                  "lost, repeated or reordered text")
        for kind in [ClipKind.audio, .video] {
            let clips = project.clips.filter { $0.kind == kind }.sorted { $0.start < $1.start }
            try check(clips.count == spans.count && clips[0].sourceStart == spans[0].lowerBound &&
                      abs(clips[1].sourceStart + clips[1].duration - spans[1].upperBound) < 0.00001 &&
                      zip(clips,clips.dropFirst()).allSatisfy { abs($0.end-$1.start) < 0.00001 },
                      "playback order or linked source boundary changed")
        }
        // Check only timeline identity. These fixtures have no editorial approval.
        let audience = CourseAudienceReview(theme:"校验",audience:"",motive:"",opening:"",risk:"",takeaway:"",
            line:0,riskLine:0,hook:0,empathy:0,insight:0,value:0,coherence:0)
        let refs = spans.indices.map { CourseWorkPlan.Part(first:$0,last:$0,start:spans[$0].lowerBound,
                                                           end:spans[$0].upperBound,text:text[$0]) }
        let work = CourseWorkPlan(parts:refs,body:0,closing:2,title:"",sourceStamp:CourseTopics.sourceStamp(asset.url),
            transcriptKey:try CourseWorkPlan.key(script),fps:30,captions:lines.map(\.text),audience:audience,
            headline:Data(),joins:["a","b"],jointReview:true)
        try check(work.matchesTimeline(project,lines:lines,script:script),"replayed grid differs from assembled grid")
        var shifted = project
        shifted.clips[0].sourceStart = floor(shifted.clips[0].sourceStart*30)/30
        try check(!work.matchesTimeline(shifted,lines:lines,script:script),"stale shared-frame clip survived review")
    }
}
