import SwiftUI
import AppKit

struct TeacherFollowControl: View {
    @ObservedObject var model: EditorModel
    let clip: Clip
    @State private var open = false
    @State private var seed: TeacherTracker.Seed?
    @State private var face: CGRect?
    @State private var entire = true
    @State private var progress: Double?
    @State private var message = ""
    @State private var job: Task<Void,Never>?

    var body: some View {
        HStack {
            Button("老师居中跟随") { open = true }
            if clip.teacherFollow != nil {
                Button("取消跟随") { model.mutate { p in if let i = p.index(of:clip.id) { p.clips[i].teacherFollow = nil } } }
            }
        }.sheet(isPresented:$open) {
            VStack(alignment:.leading,spacing:12) {
                Text("选择要跟随的老师").font(.headline)
                if let seed {
                    let ratio = CGFloat(seed.image.width)/CGFloat(seed.image.height)
                    ZStack(alignment:.topLeading) {
                        Image(decorative:seed.image,scale:1).resizable()
                        ForEach(seed.faces.indices,id:\.self) { i in
                            let box = seed.faces[i]
                            Button { face = box } label: {
                                Rectangle().stroke(face == box ? Color.cyan : .white,lineWidth:3)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("选择人物\(i+1)")
                            .frame(width:box.width*420,height:box.height*420/ratio)
                            .offset(x:box.minX*420,y:(1-box.maxY)*420/ratio)
                        }
                    }.frame(width:420,height:420/ratio)
                }
                Toggle("应用到本片中同一素材的所有片段",isOn:$entire).disabled(progress != nil)
                if let progress { ProgressView(value:progress) }
                if !message.isEmpty { Text(message).fixedSize(horizontal:false,vertical:true) }
                HStack { Spacer(); Button("取消") { job?.cancel(); open=false }
                    Button("开始跟随") { start() }.disabled(face == nil || progress != nil)
                }
            }.padding(18).frame(width:456)
            .task {
                seed=nil; face=nil; progress=nil; message=""
                guard let id=clip.assetID, let url=model.media.runtimes[id]?.asset.url else { message="素材尚未就绪";return }
                let t=clip.sourceTime(at:min(max(clip.start,model.playhead),max(clip.start,clip.end-1/model.project.fps)))
                do { let initial=try await TeacherTracker.seed(url,time:t); seed=initial
                    if initial.faces.count==1 { face=initial.faces[0] }
                    if initial.faces.isEmpty { message="这一帧看不清脸，请把播放头移到老师正面再试。" }
                } catch { message=error.localizedDescription }
            }
            .onDisappear { job?.cancel() }
        }
    }
    @MainActor private func start() {
        guard let face, let seed, let id=clip.assetID, let url=model.media.runtimes[id]?.asset.url else { return }
        let selected=model.project.clips.filter { $0.kind == .video && $0.assetID == id && (entire || $0.id==clip.id) }
        guard selected.allSatisfy({ !$0.playsBackwards && !model.project.isLocked($0.trackID) }) else { message="请先解锁并选用正向播放的片段。";return }
        progress=0
        job=Task {
            do {
                var tracks=[UUID:TeacherFollow]()
                for (index,c) in selected.enumerated() {
                    tracks[c.id]=try await TeacherTracker.scan(url,from:c.sourceStart,until:c.sourceStart+c.sourceLength,seed:seed,face:face) { value in
                        await MainActor.run { progress=(Double(index)+value)/Double(selected.count) }
                    }
                }
                try Task.checkCancellation()
                guard selected.allSatisfy({model.project.clip($0.id)==$0}) else { message="片段已改变，请重新跟随。"; progress=nil;return }
                model.mutate { p in for i in p.clips.indices { if let track=tracks[p.clips[i].id] { p.clips[i].teacherFollow=track } } }
                open=false
            } catch { progress=nil; if !Task.isCancelled { message=error.localizedDescription } }
        }
    }
}
