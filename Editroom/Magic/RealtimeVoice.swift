import AppKit
import AVFoundation
import WebKit
import Darwin

/// The installed ChatGPT client owns authentication and negotiates the WebRTC call.
/// The media page has no remote scripts, persistent storage, or access to project tools.
@MainActor
final class RealtimeVoice: NSObject, WKScriptMessageHandler {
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
    private var inputEngine: AVAudioEngine?
    private var inputTask: Task<Void, Never>?
    private var stopped = false
    private var offer = ""
    private let staging = FileManager.default.temporaryDirectory.appendingPathComponent("一宸国学文化语音-" + UUID().uuidString)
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
        web = view
        let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeKey }
        guard let host = window?.contentView else { throw CocoaError(.featureUnsupported) }
        host.addSubview(view, positioned: .below, relativeTo: nil)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let page = staging.appendingPathComponent("voice.html")
        try Self.page.write(to: page, atomically: true, encoding: .utf8)
        view.loadFileURL(page, allowingReadAccessTo: staging)
    }

    /// Both physical input and the test recording feed the same outgoing WebRTC track.
    /// Capture in the app owning the microphone permission; an obscured web view can
    /// negotiate a call while its getUserMedia promise stays pending indefinitely.
    private func startInput() throws {
        guard let web, inputTask == nil else { return }
        if let testAudio {
            let file = try AVAudioFile(forReading: testAudio, commonFormat: .pcmFormatFloat32, interleaved: false)
            let rate = file.processingFormat.sampleRate
            let size = AVAudioFrameCount(rate * 0.04)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: size) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            inputTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(600))
                    while !Task.isCancelled, file.framePosition < file.length {
                        try file.read(into: buffer, frameCount: size)
                        guard let block = Self.monoSamples(buffer), let self else { return }
                        try await self.deliver(block, rate: rate, to: web)
                        try await Task.sleep(for: .seconds(Double(buffer.frameLength) / rate))
                    }
                } catch { if !Task.isCancelled { self?.fail() } }
            }
            return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Use macOS voice processing when the device supports it, including Bluetooth.
        try? input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else {
            throw CocoaError(.featureUnsupported)
        }
        let (blocks, sink) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(4))
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            if let block = Self.monoSamples(buffer) { sink.yield(block) }
        }
        inputEngine = engine
        try engine.start()
        inputTask = Task { [weak self] in
            do {
                for await block in blocks {
                    guard let self, !Task.isCancelled else { return }
                    try await self.deliver(block, rate: format.sampleRate, to: web)
                }
            } catch { if !Task.isCancelled { self?.fail() } }
        }
    }

    nonisolated private static func monoSamples(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard let samples = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        let count = Int(buffer.frameLength)
        if buffer.stride == 1 { return Data(bytes: samples[0], count: count * MemoryLayout<Float>.size) }
        let first = (0..<count).map { samples[0][$0 * buffer.stride] }
        return first.withUnsafeBytes { Data($0) }
    }

    private func deliver(_ block: Data, rate: Double, to web: WKWebView) async throws {
        guard !stopped, !Task.isCancelled else { return }
        _ = try await web.callAsyncJavaScript("return queueInput(pcm,rate)", arguments: [
            "pcm": block.base64EncodedString(), "rate": rate
        ], in: nil, contentWorld: .page)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !stopped, message.frameInfo.isMainFrame, let data = message.body as? [String: String] else { return }
        switch data["type"] {
        case "offer":
            guard process == nil, let sdp = data["sdp"], !sdp.isEmpty else { return }
            offer = sdp
            do { try openServer() } catch { fail() }
        case "inputReady":
            do { try startInput() } catch { fail() }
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
                    _ = try await web.callAsyncJavaScript("await answer(sdp,measure);return true;",
                        arguments: ["sdp": sdp, "measure": self.testAudio != nil], in: nil, contentWorld: .page)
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
        inputTask?.cancel()
        inputTask = nil
        if let engine = inputEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            inputEngine = nil
        }
        readTask?.cancel()
        readTask = nil
        try? stdin?.close()
        stdin = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "voice")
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
    let mic,context,destination,nextStart=0,ready=false,announced=false,ended=false;
    const speaker=document.getElementById('speaker');
    pc.ontrack=e=>{speaker.srcObject=new MediaStream([e.track]);speaker.play().catch(()=>emit('failure'));};
    function connected(){
      if(ended)return;
      if(pc.connectionState==='failed'){emit('failure');return;}
      if(ready && pc.connectionState==='connected' && !announced){announced=true;emit('listening');}
    }
    pc.onconnectionstatechange=connected;
    function queueInput(pcm,rate){
      if(ended || !destination)return false;
      const data=new Float32Array(Uint8Array.from(atob(pcm),c=>c.charCodeAt(0)).buffer);
      const chunk=context.createBuffer(1,data.length,rate);
      chunk.copyToChannel(data,0);
      const source=context.createBufferSource();source.buffer=chunk;source.connect(destination);
      const now=context.currentTime;
      if(nextStart>now+0.5)return false;
      if(nextStart<now)nextStart=now+0.07;
      source.onended=()=>source.disconnect();
      source.start(nextStart);nextStart+=chunk.duration;
      if(!ready){ready=true;connected();}
      return true;
    }
    async function answer(sdp,measure){
      context=new AudioContext();
      // Resume during the host's evaluation, before awaiting asynchronous negotiation.
      const running=context.resume();
      await pc.setRemoteDescription({type:'answer',sdp});
      await running;
      if(ended)return;
      destination=context.createMediaStreamDestination();mic=destination.stream;
      await tx.sender.replaceTrack(mic.getAudioTracks()[0]);
      if(ended)return;
      emit('inputReady');
      if(measure){
        const timer=setInterval(async()=>{
          if(ended){clearInterval(timer);return;}
          for(const r of (await pc.getStats()).values()){
            if(r.type==='inbound-rtp' && r.kind==='audio' && r.totalAudioEnergy>0 && !speaker.paused){
              clearInterval(timer);emit('testAudioPlayed');break;
            }
          }
        },250);
      }
    }
    function hangup(){ended=true;mic?.getTracks().forEach(t=>t.stop());pc.close();context?.close();speaker.srcObject=null;}
    addEventListener('pagehide',hangup);
    (async()=>{await pc.setLocalDescription(await pc.createOffer());emit('offer',{sdp:pc.localDescription.sdp});})().catch(()=>emit('failure'));
    </script>
    """#
}
