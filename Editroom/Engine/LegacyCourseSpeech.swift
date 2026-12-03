import AVFoundation
import Speech

/// On systems before SpeechAnalyzer, the URL recognizer accepts short local audio files.
enum LegacyCourseSpeech {
    static func supported(_ locale: Locale) -> Locale? {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else { return nil }
        return recognizer.locale
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func authorize() async throws {
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            // A directly exec'd process can inherit its launcher's TCC identity. Requesting
            // speech access then terminates the app if that launcher has no usage description.
            guard getppid() == 1 else {
                throw Failure(message: "首次授权请从 Finder 打开“一宸国学文化”，再点讲稿或字幕识别。")
            }
            status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard status == .authorized else { throw Failure(message: "请在系统设置的“隐私与安全性 → 语音识别”中允许本应用转写，再点重新识别。") }
    }

    static func read(_ url: URL, locale: Locale, vocabulary: [String],
                     report: (@Sendable (TranscriptionStep) -> Void)?) async throws -> Transcript {
        let asset = AVURLAsset(url: url)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else {
            return Transcript(words: [], language: locale.identifier)
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw Failure(message: "此 Mac 缺少所选语言的本机听写，请在系统设置中启用该语言后重试。")
        }
        try await authorize()
        guard recognizer.isAvailable else { throw Failure(message: "本机语音识别暂时不可用，请检查听写语言后重试。") }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite && duration >= 0 else { throw Failure(message: "无法读取原片时长。") }
        var words: [Transcript.Word] = []
        var start = 0.0
        report?(.recognizing(seconds: 0))
        while start < duration {
            try Task.checkCancellation()
            let end = min(duration, start + 48)
            let lower = max(0, start - 1)
            let upper = min(duration, end + 1)
            let slice = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
            defer { try? FileManager.default.removeItem(at: slice) }
            guard let writer = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                throw Failure(message: "无法读取这段音频，请检查原片是否能正常播放。")
            }
            writer.outputURL = slice
            writer.outputFileType = .m4a
            writer.timeRange = CMTimeRange(start: CMTime(seconds: lower, preferredTimescale: 48_000),
                                           end: CMTime(seconds: upper, preferredTimescale: 48_000))
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in writer.exportAsynchronously { continuation.resume() } }
            } onCancel: { writer.cancelExport() }
            try Task.checkCancellation()
            guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileReadUnknown) }
            let recognized = try await recognize(slice, with: recognizer, vocabulary: vocabulary)
            for item in recognized {
                let from = max(0, lower + item.start), to = min(duration, lower + item.end)
                let middle = (from + to) / 2
                guard to > from, middle >= start && middle < end else { continue }
                if let previous = words.last, previous.text == item.text, from < previous.end,
                   min(previous.end, to) - from > (to - from) / 2 { continue }
                words.append(.init(start: from, end: to, text: item.text))
            }
            start = end
            report?(.recognizing(seconds: end))
        }
        report?(.organizing)
        return Transcript(words: words, language: locale.identifier)
    }

    private static func recognize(_ file: URL, with recognizer: SFSpeechRecognizer,
                                  vocabulary: [String]) async throws -> [Transcript.Word] {
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.contextualStrings = vocabulary
        let results = AsyncThrowingStream<[Transcript.Word], Error> { result in
            let task = recognizer.recognitionTask(with: request) { response, error in
                if let response, response.isFinal {
                    let words = response.bestTranscription.segments.map {
                        Transcript.Word(start: $0.timestamp, end: $0.timestamp + $0.duration, text: $0.substring)
                    }
                    result.yield(words)
                    result.finish()
                } else if let error = error as NSError? {
                    if error.domain == "kAFAssistantErrorDomain", error.code == 1110 { result.yield([]); result.finish() }
                    else { result.finish(throwing: error) }
                }
            }
            let timeout = Task {
                do { try await Task.sleep(nanoseconds: 120_000_000_000) } catch { return }
                result.finish(throwing: Failure(message: "本机语音识别超时，请点重新识别。"))
            }
            result.onTermination = { termination in
                timeout.cancel()
                if case .finished(nil) = termination { return }
                DispatchQueue.global(qos: .utility).async { task.cancel() }
            }
        }
        for try await words in results { return words }
        throw CancellationError()
    }
}
