// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation

// Stand-ins for user-authorized call audio and Apple's asynchronous Speech API.
@MainActor final class SkydiveAudio {
    var enabled = false
    func enableCaptionSamples(_ value:Bool) { enabled = value }
    func readCaptionSamples(_ samples:UnsafeMutablePointer<Int16>,capacity:UInt) -> UInt { 0 }
}
typealias AVAudioFrameCount = UInt32
struct AVAudioFormat {
    enum Format { case pcmFormatInt16 }
    init?(commonFormat:Format,sampleRate:Double,channels:Int,interleaved:Bool) {}
}
final class AVAudioPCMBuffer {
    var frameLength: AVAudioFrameCount = 0
    let frameCapacity: Int
    let int16ChannelData: [UnsafeMutablePointer<Int16>]? = nil
    init?(pcmFormat:AVAudioFormat,frameCapacity:Int) { self.frameCapacity = frameCapacity }
}
final class SFSpeechAudioBufferRecognitionRequest {
    enum Hint { case dictation }
    var requiresOnDeviceRecognition = false, shouldReportPartialResults = false
    var taskHint = Hint.dictation
    func append(_ buffer:AVAudioPCMBuffer) {}
    func endAudio() {}
}
struct SFSpeechRecognitionTask { func cancel() {} }
struct SpeechResult {
    var bestTranscription: Self { self }
    var formattedString: String
    var isFinal = false
}
@MainActor final class SFSpeechRecognizer {
    enum Status { case notDetermined, authorized, denied, restricted }
    static var status = Status.notDetermined, answer = Status.authorized
    static var supported = true, requests = 0
    static var handler: (@Sendable (SpeechResult?,Error?) -> Void)?
    var supportsOnDeviceRecognition: Bool { Self.supported }
    var isAvailable = true
    init?(locale:Locale) { precondition(locale.identifier == "zh-CN") }
    static func authorizationStatus() -> Status { status }
    nonisolated static func requestAuthorization(_ reply:@escaping @Sendable (Status) -> Void) {
        Task { @MainActor in
            requests += 1
            status = answer
            let result = status
            DispatchQueue.global(qos:.default).async { reply(result) }
        }
    }
    func recognitionTask(with request:SFSpeechAudioBufferRecognitionRequest,
                         resultHandler:@escaping @Sendable (SpeechResult?,Error?) -> Void) -> SFSpeechRecognitionTask {
        precondition(request.requiresOnDeviceRecognition)
        Self.handler = resultHandler
        return SFSpeechRecognitionTask()
    }
}

@MainActor @main struct SpeechTests {
    typealias Speech = SFSpeechRecognizer
    static func main() async throws {
        let toggle = Preference()
        func enable() async throws {
            toggle.setEnabled(true)
            toggle.setEnabled(true)
            for _ in 0..<200 {
                if !toggle.requesting { return }
                try await Task.sleep(for:.milliseconds(5))
            }
            fatalError("authorization timed out")
        }
        Speech.supported = false
        try await enable()
        precondition(!toggle.enabled && toggle.message != nil && Speech.requests == 0)
        Speech.supported = true
        Speech.answer = .denied
        try await enable()
        precondition(!toggle.enabled && toggle.message != nil && Speech.requests == 1)
        for status in [Speech.Status.denied,.restricted] {
            Speech.status = status
            try await enable()
            precondition(!toggle.enabled && Speech.requests == 1)
        }
        Speech.status = .notDetermined
        Speech.answer = .authorized
        for _ in 0..<10 {
            try await enable()
            precondition(toggle.enabled && toggle.message == nil && Speech.requests == 2)
            toggle.setEnabled(false)
            precondition(!toggle.enabled)
        }

        UserDefaults.standard.register(defaults:["captions.onDevice":true])
        let audio = SkydiveAudio(), captions = LocalCaptions()
        var lines: [String] = []
        captions.start(audio) { _,text,_ in
            MainActor.preconditionIsolated()
            lines.append(text)
        }
        precondition(captions.running && audio.enabled)
        let callback = Speech.handler!
        await Task.detached { callback(SpeechResult(formattedString:"你好"),nil) }.value
        for _ in 0..<100 where lines.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
        precondition(lines == ["你好"])
        captions.stop()
        precondition(!captions.running && !audio.enabled)
        captions.start(audio) { _,_,_ in fatalError("stale result") }
        await Task.detached { callback(SpeechResult(formattedString:"旧",isFinal:true),nil) }.value
        Speech.status = .denied
        for _ in 0..<100 where captions.running { try await Task.sleep(for:.milliseconds(5)) }
        precondition(!captions.running && !audio.enabled)
        print("Off-actor Speech authorization and results, denied/restricted, unsupported, toggle ×10, stop and revoke passed (Speech doubles)")
    }
}
