import AVFoundation
import Speech
import SwiftUI

@MainActor
final class MagicVoice: ObservableObject {
    enum Phase { case idle, authorizing, connecting, live, recording, transcribing }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var hint = ""
    @Published private(set) var reply = ""
    private var finishedReplies: [String] = []
    private var currentReply = ""
    private var pendingWords = ""
    private var live: RealtimeVoice?
    private var recorder: AVAudioRecorder?
    private var file: URL?
    private var timeout: Task<Void, Never>?
    private var token = UUID()
    private var localAfterFailure = false
    private var legacyTask: SFSpeechRecognitionTask?
    private var append: ((String) -> Void)?
    private var fixture: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--voice-test-audio"), args.indices.contains(i + 1) else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    func title(preferLive: Bool) -> String {
        switch phase {
        case .idle: return preferLive && !localAfterFailure ? "实时语音" : "语音转文字"
        case .authorizing: return "等待麦克风权限"
        case .connecting: return "正在连接语音"
        case .live: return "结束通话"
        case .recording: return "结束并转文字"
        case .transcribing: return "正在转文字"
        }
    }

    func toggle(model: EditorModel, preferLive: Bool, retry: Bool = false) {
        switch phase {
        case .live, .authorizing, .connecting: cancel(); return
        case .recording: finishRecording(); return
        case .transcribing: return
        case .idle: break
        }
        if retry { localAfterFailure = false }
        hint = ""
        let id = UUID()
        token = id
        append = { [weak model] text in
            guard let model else { return }
            let prior = model.magicPrompt
            let separator = prior.isEmpty || prior.last?.isWhitespace == true ? "" : "\n"
            model.magicPrompt = prior + separator + text
        }
        model.pause()
        phase = .authorizing
        Task {
            let allowed = fixture != nil ? true : await AVCaptureDevice.requestAccess(for: .audio)
            guard token == id else { return }
            guard allowed else { cancel(); hint = "请在系统设置的“隐私与安全性 → 麦克风”中允许 AI 剪片使用麦克风。"; return }
            if preferLive, !localAfterFailure, let cli = AgentConnect.shared.codexCLI {
                phase = .connecting
                hint = "连接后即可开始说话"
                let session = RealtimeVoice(cli: cli, testAudio: fixture) { [weak self] event in
                    guard let self, self.token == id else { return }
                    switch event {
                    case .listening:
                        self.timeout?.cancel()
                        self.phase = .live
                        self.hint = "通话中，可以直接说，也可以打断回复"
                    case .transcript(let role, let text):
                        if role == "user" { self.pendingWords = ""; self.append?(text) }
                        if role == "assistant" {
                            self.finishedReplies.append(text)
                            self.currentReply = ""
                            self.updateReply()
                        }
                    case .delta(let role, let delta):
                        if role == "user" { self.pendingWords += delta }
                        if role == "assistant" {
                            self.currentReply += delta
                            self.updateReply()
                        }
                    case .unavailable: self.fallback()
                    }
                }
                live = session
                do { try session.start() } catch { fallback(); return }
                timeout = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 18_000_000_000)
                    guard !Task.isCancelled, let self, self.token == id, self.phase == .connecting else { return }
                    self.fallback()
                }
            } else { beginRecording() }
        }
    }

    private func updateReply() {
        reply = (finishedReplies + (currentReply.isEmpty ? [] : [currentReply])).joined(separator: "\n\n")
    }

    private func fallback() {
        commitPendingWords()
        live?.stop()
        live = nil
        timeout?.cancel()
        localAfterFailure = true
        beginRecording()
        if phase == .recording { hint = "实时语音未接通，已切换本机听写。现在可以说话。" }
    }

    private func beginRecording() {
        if fixture != nil { phase = .recording; hint = "正在听写"; return }
        let location = FileManager.default.temporaryDirectory.appendingPathComponent("剪辑听写-" + UUID().uuidString + ".caf")
        do {
            let audio = try AVAudioRecorder(url: location, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ])
            guard audio.record() else { throw CocoaError(.fileWriteUnknown) }
            file = location
            recorder = audio
            phase = .recording
            hint = "正在听写，说完点“结束并转文字”"
        } catch {
            try? FileManager.default.removeItem(at: location)
            cancel()
            hint = "麦克风未能开始录音，请检查输入设备。"
        }
    }

    private func finishRecording() {
        recorder?.stop()
        recorder = nil
        let id = token
        guard let url = fixture ?? file else { cancel(); return }
        file = nil
        phase = .transcribing
        hint = "正在把语音转成文字"
        let remove = fixture == nil
        Task {
            defer { if remove { try? FileManager.default.removeItem(at: url) } }
            let text: String?
            if #available(macOS 26, *), let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")) {
                let heard = try? await SpeechReader.read(url, locale: locale)
                text = heard?.words.map(\.text).joined()
            } else {
                text = await legacyRecognition(url, id: id)
            }
            guard token == id else { return }
            let words = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !words.isEmpty { append?(words) }
            cancel()
            hint = words.isEmpty ? "没有识别到文字，请检查麦克风和中文听写权限后重试。" : "已填入，可以修改或继续口述"
        }
    }

    private func legacyRecognition(_ url: URL, id: UUID) async -> String? {
        let allowed = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard token == id, allowed, let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.supportsOnDeviceRecognition else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        return await withCheckedContinuation { continuation in
            var pending = true
            legacyTask = recognizer.recognitionTask(with: request) { result, error in
                guard pending, result?.isFinal == true || error != nil else { return }
                pending = false
                continuation.resume(returning: result?.bestTranscription.formattedString)
            }
        }
    }

    private func commitPendingWords() {
        let text = pendingWords.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { append?(text) }
        pendingWords = ""
    }

    func cancel(reset: Bool = false) {
        commitPendingWords()
        token = UUID()
        timeout?.cancel()
        timeout = nil
        live?.stop()
        live = nil
        recorder?.stop()
        recorder = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        legacyTask?.cancel()
        legacyTask = nil
        append = nil
        if !currentReply.isEmpty { finishedReplies.append(currentReply); currentReply = ""; updateReply() }
        phase = .idle
        hint = ""
        if reset { finishedReplies = []; reply = ""; localAfterFailure = false }
    }
}

struct MagicVoiceButton: View {
    let model: EditorModel
    @ObservedObject var voice: MagicVoice
    @ObservedObject private var ai = MagicAgent.shared
    private var preferLive: Bool { ai.tab == .chatgpt && ai.connected(.chatgpt) }
    var body: some View {
        let label = voice.title(preferLive: preferLive)
        Button { voice.toggle(model: model, preferLive: preferLive) } label: {
            Label(label, systemImage: voice.phase == .idle ? "mic" : "stop.circle")
                .font(EditorTypeface.ui(size: 11, weight: .medium))
                .padding(.horizontal, 7).frame(height: 25)
                .background(Capsule().fill(Theme.raised))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(voice.hint.isEmpty ? label : voice.hint)
        .disabled(voice.phase == .transcribing)
        .contextMenu {
            if voice.phase == .idle {
                Button("使用本机语音转文字") { voice.toggle(model: model, preferLive: false) }
                if preferLive { Button("连接实时语音") { voice.toggle(model: model, preferLive: true, retry: true) } }
            }
        }
    }
}
