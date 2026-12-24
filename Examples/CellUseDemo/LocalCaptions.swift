// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import AVFoundation
import Speech
import SwiftUI

// No secondary mic session. Only the existing authorized call can supply PCM.
@MainActor final class LocalCaptions {
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var reader: Task<Void,Never>?
    private weak var audio: SkydiveAudio?
    private var deliver: ((String,String,Bool) -> Void)?
    private var generation = UUID()
    private var failures = 0
    private var currentText = ""
    private var lastResult = Date.distantPast
    private var started = Date.distantPast
    var running: Bool { reader != nil }

    func start(_ source: SkydiveAudio, deliver: @escaping (String,String,Bool) -> Void) {
        stop()
        guard UserDefaults.standard.bool(forKey:"captions.onDevice"),
              SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale:Locale(identifier:"zh-CN")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable,
              let format = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:48000,
                                         channels:1,interleaved:false) else { return }
        self.recognizer = recognizer
        self.deliver = deliver
        failures = 0
        audio = source
        source.enableCaptionSamples(true)
        beginUtterance()
        guard request != nil else { return }
        reader = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(80)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.feed(format)
            }
        }
    }

    private func feed(_ format: AVAudioFormat) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { stop(); return }
        guard let audio, let request,
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:24000),
              let target = buffer.int16ChannelData?[0] else { return }
        let count = audio.readCaptionSamples(target,capacity:UInt(buffer.frameCapacity))
        if count > 0 {
            buffer.frameLength = AVAudioFrameCount(count)
            request.append(buffer)
        }
        // Bound recognizer sessions and separate questions after a speech gap.
        if Date().timeIntervalSince(started) > 50 ||
            (!currentText.isEmpty && Date().timeIntervalSince(lastResult) > 1.6) {
            finishUtterance()
        }
    }

    private func beginUtterance() {
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable,
              SFSpeechRecognizer.authorizationStatus() == .authorized else { stop(); return }
        let id = UUID()
        generation = id
        started = Date()
        currentText = ""
        let next = SFSpeechAudioBufferRecognitionRequest()
        next.requiresOnDeviceRecognition = true
        next.shouldReportPartialResults = true
        next.taskHint = .dictation
        request = next
        task = recognizer.recognitionTask(with:next) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                if !text.isEmpty && text != self.currentText {
                    self.currentText = text
                    self.lastResult = Date()
                    self.failures = 0
                    self.deliver?(id.uuidString,text,false)
                }
                if final || failed {
                    // Do not repeatedly spin up a broken or missing local model.
                    if failed && self.currentText.isEmpty && Date().timeIntervalSince(self.started) < 3 {
                        self.failures += 1
                    }
                    self.finishUtterance()
                }
            }
        }
    }

    private func finishUtterance() {
        if !currentText.isEmpty { deliver?(generation.uuidString,currentText,true) }
        generation = UUID()
        request?.endAudio()
        task?.cancel()
        if failures >= 2 { stop() } else { beginUtterance() }
    }

    func stop() {
        generation = UUID()
        reader?.cancel()
        reader = nil
        audio?.enableCaptionSamples(false)
        audio = nil
        deliver = nil
        currentText = ""
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
    }
}

// TCC may call back on a global queue. Keep the entire registration outside
// SwiftUI's actor and cross the boundary with just the authorization decision.
enum CaptionAuthorization {
    enum Decision: Sendable { case granted, denied, unsupported }

    @MainActor static func enable() async -> Decision {
        guard SFSpeechRecognizer(locale:Locale(identifier:"zh-CN"))?.supportsOnDeviceRecognition == true
        else { return .unsupported }
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status == .notDetermined else { return status == .authorized ? .granted : .denied }
        return await request()
    }

    private nonisolated static func request() async -> Decision {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning:status == .authorized ? .granted : .denied)
            }
        }
    }
}

struct CaptionPreference: View {
    @AppStorage("captions.onDevice") private var enabled = false
    @State private var requesting = false
    @State private var message: String?

    private func setEnabled(_ value: Bool) {
        message = nil
        guard value else { enabled = false; return }
        guard !requesting else { return }
        requesting = true
        Task { @MainActor in
            let decision = await CaptionAuthorization.enable()
            requesting = false
            enabled = decision == .granted
            switch decision {
            case .granted: break
            case .unsupported: message = "此设备暂不支持本机中文转写。"
            case .denied: message = "请在系统设置中允许 Skydive 使用语音识别。"
            }
        }
    }

    var body: some View {
        Toggle("本机中文转写",isOn:Binding(get:{ enabled },set:{ setEnabled($0) })).disabled(requesting)
        if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
    }
}
