import AppKit
import WebKit
import Darwin

/// The installed ChatGPT client owns authentication and negotiates the WebRTC call.
/// The media page has no remote scripts, persistent storage, or access to project tools.
@MainActor
final class RealtimeVoice: NSObject, WKUIDelegate, WKScriptMessageHandler {
    enum Event {
        case listening, transcript(role: String, text: String), delta(role: String, text: String), unavailable
    }

    private let notify: (Event) -> Void
    private let cli: URL
    private var process: Process?
    private var stdin: FileHandle?
    private var readTask: Task<Void, Never>?
    private var threadID: String?
    private var web: WKWebView?
    private var stopped = false
    private var offer = ""
    private let staging = FileManager.default.temporaryDirectory.appendingPathComponent("AI剪片语音-" + UUID().uuidString)
    // A media file can replace microphone input for a UI test, without recording the room.
    let testAudio: URL?
    init(cli: URL, testAudio: URL?, notify: @escaping (Event) -> Void) {
        self.cli = cli
        self.testAudio = testAudio
        self.notify = notify
    }

    func start() throws {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.add(self, name: "voice")
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1, height: 1), configuration: cfg)
        view.uiDelegate = self
        web = view
        if let host = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView {
            host.addSubview(view, positioned: .below, relativeTo: nil)
        }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let page = staging.appendingPathComponent("voice.html")
        try Self.page.write(to: page, atomically: true, encoding: .utf8)
        view.loadFileURL(page, allowingReadAccessTo: staging)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(!stopped && type == .microphone && frame.isMainFrame && origin.protocol == "file" ? .grant : .deny)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !stopped, message.frameInfo.isMainFrame, let data = message.body as? [String: String] else { return }
        switch data["type"] {
        case "offer":
            guard process == nil, let sdp = data["sdp"], !sdp.isEmpty else { return }
            offer = sdp
            do { try openServer() } catch { fail() }
        case "listening": notify(.listening)
        case "testAudioPlayed":
            if testAudio != nil { FileHandle.standardError.write(Data("VOICE QA received audible remote audio\n".utf8)) }
        case "failure": fail()
        default: break
        }
    }

    private func openServer() throws {
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = cli
        child.arguments = ["app-server", "--listen", "stdio://"]
        child.currentDirectoryURL = staging
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        process = child
        stdin = input.fileHandleForWriting
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let stream = output.fileHandleForReading
        readTask = Task { [weak self] in
            do {
                for try await line in stream.bytes.lines {
                    guard !Task.isCancelled, let self, !self.stopped else { return }
                    if let value = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] {
                        self.receive(value)
                    }
                }
            } catch {}
            if !Task.isCancelled { self?.fail() }
        }
        send("initialize", ["clientInfo": ["name": "ai_jianpian_voice", "version": "1"],
                            "capabilities": ["experimentalApi": true]], id: 1)
    }

    private func send(_ method: String, _ params: [String: Any], id: Int? = nil) {
        guard let stdin else { return }
        var request: [String: Any] = ["method": method, "params": params]
        if let id { request["id"] = id }
        do {
            var bytes = try JSONSerialization.data(withJSONObject: request)
            bytes.append(10)
            try stdin.write(contentsOf: bytes)
        } catch { fail() }
    }

    private func receive(_ value: [String: Any]) {
        if value["error"] != nil { fail(); return }
        let result = value["result"] as? [String: Any]
        if let id = value["id"] as? Int, let result {
            switch id {
            case 1:
                send("initialized", [:])
                send("account/read", ["refreshToken": false], id: 2)
            case 2:
                guard let account = result["account"] as? [String: Any],
                      (account["type"] as? String)?.lowercased().hasPrefix("chatgpt") == true else { fail(); return }
                send("config/read", ["includeLayers": false], id: 3)
            case 3:
                let config = result["config"] as? [String: Any] ?? [:]
                var overrides: [String: Any] = ["features.shell_tool": false, "features.apps": false, "web_search": "disabled"]
                for name in (config["mcp_servers"] as? [String: Any] ?? [:]).keys {
                    overrides["mcp_servers." + name + ".enabled"] = false
                }
                send("thread/start", ["cwd": staging.path, "ephemeral": true, "sandbox": "read-only",
                                      "selectedCapabilityRoots": [], "environments": [], "approvalPolicy": "never",
                                      "developerInstructions": Self.instructions, "config": overrides], id: 4)
            case 4:
                guard let thread = result["thread"] as? [String: Any], let id = thread["id"] as? String else { fail(); return }
                threadID = id
                send("thread/realtime/start", ["threadId": id, "version": "v3", "outputModality": "audio",
                     "transport": ["type": "webrtc", "sdp": offer], "includeStartupContext": false,
                     "clientManagedHandoffs": true, "prompt": Self.instructions], id: 5)
            default: break
            }
        }
        guard let method = value["method"] as? String, let p = value["params"] as? [String: Any],
              let threadID, p["threadId"] as? String == threadID else { return }
        switch method {
        case "thread/realtime/sdp":
            guard let sdp = p["sdp"] as? String, let web else { fail(); return }
            Task { [weak self] in
                guard let self, !self.stopped else { return }
                do {
                    var args: [String: Any] = ["sdp": sdp, "fixture": ""]
                    if let url = self.testAudio { args["fixture"] = try Data(contentsOf: url).base64EncodedString() }
                    _ = try await web.callAsyncJavaScript("await answer(sdp,fixture);return true;", arguments: args, in: nil, contentWorld: .page)
                } catch { self.fail() }
            }
        case "thread/realtime/transcript/done":
            if let text = p["text"] as? String, !text.isEmpty, let role = p["role"] as? String {
                notify(.transcript(role: role, text: text))
            }
        case "thread/realtime/transcript/delta":
            if let role = p["role"] as? String, let text = p["delta"] as? String { notify(.delta(role: role, text: text)) }
        case "thread/realtime/error", "thread/realtime/closed": fail()
        default: break
        }
    }

    private func fail() {
        guard !stopped else { return }
        stop()
        notify(.unavailable)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if let threadID { send("thread/realtime/stop", ["threadId": threadID], id: 6) }
        readTask?.cancel()
        readTask = nil
        try? stdin?.close()
        stdin = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "voice")
        web?.uiDelegate = nil
        web?.evaluateJavaScript("hangup()")
        web?.loadHTMLString("", baseURL: nil)
        web?.removeFromSuperview()
        web = nil
        try? FileManager.default.removeItem(at: staging)
    }

    private static let instructions = "你是剪辑软件里的中文语音助手。和用户讨论剪辑要求，用简短的简体中文语音回答，可以被打断。用户说的话会记在输入框里。只有用户点击开始剪辑才执行。不要调用工具，也不要声称已经编辑或查看了素材。"

    private static let page = #"""
    <!doctype html><meta charset="utf-8"><audio id="speaker" autoplay></audio>
    <script>
    const emit=(type,extra={})=>webkit.messageHandlers.voice.postMessage({type,...extra});
    const pc=new RTCPeerConnection();
    const tx=pc.addTransceiver('audio',{direction:'sendrecv'});
    const events=pc.createDataChannel('oai-events');
    let mic,context,ready=false,ended=false;
    const speaker=document.getElementById('speaker');
    pc.ontrack=e=>{speaker.srcObject=new MediaStream([e.track]);speaker.play().catch(()=>emit('failure'));};
    function connected(){
      if(ended)return;
      if(pc.connectionState==='failed'){emit('failure');return;}
      if(ready && pc.connectionState==='connected')emit('listening');
    }
    pc.onconnectionstatechange=connected;
    async function answer(sdp,fixture){
      await pc.setRemoteDescription({type:'answer',sdp});
      if(fixture){
        context=new AudioContext();await context.resume();
        const input=context.createMediaStreamDestination();
        const bytes=Uint8Array.from(atob(fixture),c=>c.charCodeAt(0));
        const decoded=await context.decodeAudioData(bytes.buffer);
        const source=context.createBufferSource();source.buffer=decoded;source.connect(input);
        mic=input.stream;source.start(context.currentTime+1.5);
        const timer=setInterval(async()=>{
          if(ended){clearInterval(timer);return;}
          for(const r of (await pc.getStats()).values()){
            if(r.type==='inbound-rtp' && r.kind==='audio' && r.totalAudioEnergy>0 && !speaker.paused){
              clearInterval(timer);emit('testAudioPlayed');break;
            }
          }
        },250);
      }else{
        mic=await navigator.mediaDevices.getUserMedia({audio:{echoCancellation:true,noiseSuppression:true},video:false});
      }
      if(ended){mic.getTracks().forEach(t=>t.stop());return;}
      await tx.sender.replaceTrack(mic.getAudioTracks()[0]);ready=true;connected();
    }
    function hangup(){ended=true;mic?.getTracks().forEach(t=>t.stop());pc.close();context?.close();speaker.srcObject=null;}
    addEventListener('pagehide',hangup);
    (async()=>{await pc.setLocalDescription(await pc.createOffer());emit('offer',{sdp:pc.localDescription.sdp});})().catch(()=>emit('failure'));
    </script>
    """#
}
