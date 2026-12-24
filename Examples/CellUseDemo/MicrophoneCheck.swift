// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import SwiftUI
import AVFoundation

@MainActor enum PhoneMic {
    static func activate() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode:.measurement)
        try? audio.setPreferredSampleRate(48000)
        try? audio.setPreferredIOBufferDuration(0.01)
        try audio.setActive(true)
        try preferBuiltIn(alternate:false)
    }

    static var routeSummary:String {
        let audio = AVAudioSession.sharedInstance()
        let port = audio.currentRoute.inputs.first?.portType.rawValue ?? "无输入"
        let output = audio.currentRoute.outputs.first?.portType.rawValue ?? "无输出"
        return "\(port) → \(output) · \(Int(audio.sampleRate)) Hz · \(audio.inputNumberOfChannels) 声道"
    }

    static func preferBuiltIn(alternate:Bool) throws {
        let audio = AVAudioSession.sharedInstance()
        if let mic = audio.availableInputs?.first(where:{ $0.portType == .builtInMic }) {
            try audio.setPreferredInput(mic)
            if alternate, let front = mic.dataSources?.first(where:{ $0.orientation == .front && $0.dataSourceID != mic.selectedDataSource?.dataSourceID }) {
                do { try mic.setPreferredDataSource(front) }
                catch { ControlTrace.shared.add("备选麦克风不可用，保持当前输入",failed:true) }
            }
        }
    }
}

// A standalone check with no WebRTC, screen capture or file output.
struct MicrophoneCheck: View {
    let model:ProbeModel
    @State private var detail = ""
    @Environment(\.scenePhase) private var phase
    @State private var running = false
    @State private var muted = false
    @State private var result = "在五秒测试中说几句话。"
    @State private var peak: Float = 0
    var body: some View {
        VStack(spacing:24) {
            Image(systemName:running ? "waveform" : "mic").font(.system(size:52)).foregroundStyle(.blue)
            Text(result).font(.title3.weight(.medium)).multilineTextAlignment(.center)
            ProgressView(value:min(1,peak * 8)).accessibilityLabel("麦克风峰值电平")
            Button(muted ? "取消静音并测试" : running ? "停止测试" : "测试麦克风") {
                if muted {
                    do { try AVAudioApplication.shared.setInputMuted(false); muted = false }
                    catch { result = "无法取消此应用的静音。"; return }
                }
                running.toggle()
            }.buttonStyle(.borderedProminent)
            if !detail.isEmpty {
                Text(detail).font(.caption.monospacedDigit()).multilineTextAlignment(.center)
            }
            Text("仅在这台 \(deviceLabel) 上进行，仅看电平，不回放、保存或发送音频，其他音频可能暂停。")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32).navigationTitle("麦克风")
        .onChange(of:phase) { _, next in if next == .background { running = false } }
        .task(id:running) { if running { await check() } }
    }

    private func check() async {
        defer { running = false }
        peak = 0
        detail = ""
        result = "正在准备独立录音测试…"
        do { try await model.prepareForMicrophoneTest() }
        catch {
            result = Task.isCancelled ? "已停止" : "请先结束设备操作再测试麦克风。"
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            result = "请在「设置」中允许 Skydive 访问麦克风。"; return
        }
        guard !Task.isCancelled, phase == .active else { return }
        muted = AVAudioApplication.shared.isInputMuted
        guard !muted else { result = "Skydive 的麦克风已静音。"; return }
        let engine = AVAudioEngine()
        let session = AVAudioSession.sharedInstance()
        defer {
            engine.stop()
            try? session.setPreferredInput(nil)
            try? session.setActive(false,options:.notifyOthersOnDeactivation)
        }
        do {
            try PhoneMic.activate()
            let node = engine.inputNode
            let format = node.outputFormat(forBus:0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                result = "无可用麦克风。"; return
            }
            guard format.commonFormat == .pcmFormatFloat32 else {
                result = "音频格式不支持本地电平测试。"; return
            }
            let (levels, sink) = AsyncStream<Float>.makeStream(bufferingPolicy:.bufferingNewest(128))
            node.installTap(onBus:0,bufferSize:2048,format:format,block:Self.meter(sink))
            defer { node.removeTap(onBus:0); sink.finish() }
            try engine.start()
            result = "请说话…"
            let timeout = Task {
                try await Task.sleep(for:.seconds(5))
                sink.finish()
            }
            defer { timeout.cancel() }
            detail = PhoneMic.routeSummary
            var stats = MicrophoneLevels()
            for await level in levels {
                stats.include(level)
                peak = stats.peak
            }
            guard !Task.isCancelled else { result = "测试已停止。"; return }
            muted = AVAudioApplication.shared.isInputMuted
            detail = PhoneMic.routeSummary + String(format:"\n%d 个音频缓冲 · 峰值 %.6f",stats.buffers,stats.peak)
            if muted {
                result = "Skydive 的麦克风已静音。"
            } else {
                switch stats.outcome {
                case .noSamples: result = "未收到麦克风数据，请检查输入设备。"
                case .quiet: result = "收到音频数据，但电平接近零。请检查系统共享状态，并用语音备忘录对照。"
                case .signal: result = "已检测到声音"
                }
            }
            ControlTrace.shared.add("麦克风 · " + result + " · " + detail,
                                    failed:muted || stats.outcome != .signal)
        } catch {
            result = "无法启动麦克风。\(error.localizedDescription)"
            ControlTrace.shared.add("本地麦克风启动失败 · 代码 \((error as NSError).code)",failed:true)
        }
    }

    nonisolated private static func meter(_ sink: AsyncStream<Float>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let samples = buffer.floatChannelData else { return }
            if let value = MicrophoneLevels.maximum(
                frames:Int(buffer.frameLength),channels:Int(buffer.format.channelCount),
                interleaved:buffer.format.isInterleaved,plane:{ UnsafePointer(samples[$0]) }) {
                sink.yield(value)
            }
        }
    }
}
