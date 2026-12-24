// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import AVFoundation
import UIKit
import UserNotifications
import CellUse
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
import Foundation
@preconcurrency import WebRTC

extension RemoteDisplayFrame {
    var correctionKey:String {
        "panel.v2.\(FrameSample(bits:skydive_frame_sample()).captureCode).\(metadata.orientation.probeCode).\(image.width)x\(image.height)"
    }
    var hidKey:String { "hid.v1.\(metadata.orientation.probeCode).\(image.width)x\(image.height)" }
    var captureGeometry: GlideScreenGeometry? {
        var geometry = GlideScreenGeometry(nativePixels: metadata.pixelSize, orientation: metadata.orientation)
        geometry.hidTurns = UserDefaults.standard.integer(forKey:hidKey) & 3
        if geometry.sideways { geometry.correction = UserDefaults.standard.integer(forKey:correctionKey) }
        return geometry.matchesScreenshot(width: image.width, height: image.height) ? geometry : nil
    }
    var glideGeometry: GlideScreenGeometry? {
        guard let g = captureGeometry, g.aligned else { return nil }
        return g
    }
}

private struct IncomingEvent: Sendable {
    let data: Data
    let arrival: Double
}

private struct IncomingFeedback: Sendable {
    let feedback: FastFeedback
    let arrival: Double
}

private final class Events: NSObject, RTCDataChannelDelegate {
    let stream: AsyncStream<IncomingEvent>
    let feedbackStream: AsyncStream<IncomingFeedback>
    private let sink: AsyncStream<IncomingEvent>.Continuation
    private let feedbackSink: AsyncStream<IncomingFeedback>.Continuation
    override init() {
        (stream,sink) = AsyncStream.makeStream(of:IncomingEvent.self,bufferingPolicy:.bufferingOldest(128))
        (feedbackStream,feedbackSink) = AsyncStream.makeStream(of:IncomingFeedback.self,bufferingPolicy:.bufferingOldest(256))
        super.init()
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed {
            sink.finish()
            feedbackSink.finish()
        }
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let arrival = ProcessInfo.processInfo.systemUptime
        if let fast = ReplyPipeline.extractFastFeedback(from:buffer.data) {
            if case .ignore = fast { return }
            if case .dropped = feedbackSink.yield(IncomingFeedback(feedback:fast,arrival:arrival)) {
                if case .inkBatch = fast {
                    if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { sink.finish() }
                }
            }
            return
        }
        if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { sink.finish() }
    }
    func finish() {
        sink.finish()
        feedbackSink.finish()
    }
}

@MainActor @Observable final class GlideLive {
    private static let ssl: Void = { RTCInitializeSSL() }()
    @ObservationIgnored private var capture: SkydiveAudio?
    @ObservationIgnored private var callFactory: RTCPeerConnectionFactory?
    private(set) var active = false
    private(set) var connected = false
    private(set) var message = ""
    private(set) var note: SessionNote? { didSet { refreshOverlay() } }
    @ObservationIgnored let overlay = CallOverlay()
    @ObservationIgnored private let localSpeech = LocalCaptions()
    private(set) var conversation = CallConversation() { didSet { refreshOverlay() } }
    var localSpeechRunning: Bool { localSpeech.running }

    private var caption: CallCaption {
        CallCaption(conversation:conversation,issue:issue ?? (quietInput ? .silent : nil),note:note,
                    listening:audioReady,paused:paused,hidden:UserDefaults.standard.bool(forKey:"replies.private"),
                    acting:feedback.pending != nil)
    }

    func toggleOverlay() {
        overlay.reconcile()
        if overlay.opened { overlay.close(); return }
        guard streaming, !leftApp, UIDevice.current.userInterfaceIdiom == .pad else { return }
        overlay.open(caption)
    }

    func refreshOverlay(force: Bool = false) {
        guard overlay.opened, connected else { return }
        overlay.update(caption,force:force)
    }

    private var lastHelp: (text:String, time:Double)?
    private var lastServerReplyAt = -Double.infinity
    private var noteExpiry: Task<Void,Never>?
    private var acceptingNotesSince = Double.infinity

    private func display(_ next: SessionNote?, arrival: Double? = nil) {
        guard streaming else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if ReplyPipeline.shouldIgnoreDisplay(
            incoming:next,
            current:note,
            isLocal:arrival == nil,
            sinceLastServerReply:now - lastServerReplyAt
        ) { return }
        if let next, next.kind == .help, arrival == nil {
            if let lastHelp, lastHelp.text == next.text, now - lastHelp.time < 15 { return }
            lastHelp = (next.text,now)
        }
        guard note != next || arrival != nil else { return }
        let start = ProcessInfo.processInfo.systemUptime
        noteExpiry?.cancel()
        if next?.kind == .help, arrival != nil { edit.asked(at:start) }
        if let next, next.needsAlert, arrival != nil, UIDevice.current.userInterfaceIdiom == .pad {
            conversation.reply(next)
        }
        note = next
        if let next, next.needsAlert, arrival != nil {
            ControlTrace.shared.add("computer.ink · 收到助手回复")
            lastServerReplyAt = start
        }
        var islandRequested: Bool?
        if let next {
            let hidePreview = UserDefaults.standard.bool(forKey:"replies.private")
            let preview = next.islandPreview(hidden:hidePreview)
            if next.needsAlert {
                let requested = activity.requestReply(preview,hidden:hidePreview)
                islandRequested = requested
                if !requested && leftApp && !activity.dismissed {
                    deliverFallbackNotification(preview,hidden:hidePreview)
                }
            } else {
                activity.update(.feedback(preview))
            }
        } else {
            activity.update(audioReady ? .sharing : .ready)
        }
        diagnostics.record(.feedback,.processed,since:start,arrival:arrival,
            notice:next.flatMap { GlideReport.Notice(rawValue:$0.kind.rawValue) } ?? .cleared,
            islandRequested:islandRequested)
        guard let next else { return }
        let lifetime: Int = switch next.kind {
        case .reply: 24
        case .done, .help: 18
        case .progress: 5
        }
        noteExpiry = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(lifetime)) } catch { return }
            self?.display(nil)
        }
    }

    private func deliverFallbackNotification(_ preview: SessionNote, hidden: Bool) {
        let title = SessionActivity.alertTitle(for:preview.kind,hidden:hidden)
        let body = hidden ? "打开 Skydive 阅读回复。" : preview.text
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            let status = settings.authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.interruptionLevel = .active
            let request = UNNotificationRequest(
                identifier:"skydive-reply-\(UUID().uuidString)",
                content:content,
                trigger:nil
            )
            try? await center.add(request)
        }
    }

    private func clearNotes() {
        lastHelp = nil
        lastServerReplyAt = -Double.infinity
        acceptingNotesSince = .infinity
        noteExpiry?.cancel()
        noteExpiry = nil
        note = nil
    }
    private(set) var issue: ControlIssue? {
        didSet { activity.setIssue(issue); refreshOverlay() }
    }
    private(set) var inputs = 0
    @ObservationIgnored private let activity = SessionActivity()
    private var run: Task<Void,Never>?
    private var pump: Task<Void,Never>?
    private var feedbackPump: Task<Void,Never>?
    private var heartbeat: Task<Void,Never>?
    private var audioMonitor: Task<Void,Never>?
    private(set) var audioReady = false { didSet { refreshOverlay() } }
    private(set) var quietInput = false { didSet { refreshOverlay() } }
    private weak var frameModel: ProbeModel?
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var events: Events?
    private var cursor = GlideCursor(width:1,height:1)
    private var quality = ScreenQuality.standard
    @ObservationIgnored private var videoHealth = VideoHealth()
    @ObservationIgnored private var nextVideoProbe = 0.0
    @ObservationIgnored private var lastVideoLog = -Double.infinity
    private var receipts: [String:[String:Any]] = [:]
    @ObservationIgnored let diagnostics = GlideDiagnostics()
    @ObservationIgnored private let frameGate = SignalGate()
    @ObservationIgnored private var audioObserver: NSObjectProtocol?
    private var failure: GlideReport.End = .connectionFailed
    private var origin = 0.0
    private var frameTime = Date.distantPast
    private var lastAction = Date.distantPast
    private var checking = false
    private var generation = UUID()
    private var device: DeviceSession?
    private var screenGeometry: GlideScreenGeometry?
    private var inputSince = 0.0
    private var inputRevision: UInt64 = 0
    @ObservationIgnored private let launcher = PairedLauncher()
    private var failedLaunches = Set<QuickLaunch>()
    private var leftApp = false
    private var shareAfter = Date.distantFuture

    private(set) var paused = false
    private(set) var failedInputs = 0
    @ObservationIgnored private var edit = ImageEdit()
    private var transition = UUID() {
        didSet { edit.invalidate() }
    }
    private var microphone: RTCAudioTrack?
    private var contactTimeout: Task<Void,Never>?
    private var scrollInFlight = false
    private var feedback = NavigationFeedback()
    private var spotlight = SpotlightSearch()
    private var searchOnly = false
    private var previousCount = 0
    private var contactStart = 0.0
    private var lastMovement = 0.0
    private var touching = false
    // HID may still be registering or draining key taps after Swift delivery.
    private var keyboardUsed = false

    private func cancelContact() {
        spotlight = SpotlightSearch()
        contactTimeout?.cancel()
        contactTimeout = nil
        if touching || cursor.dragStart != nil {
            cursor.reset()
            transition = UUID()
            frameGate.signal()
        }
        if (touching || keyboardUsed), let device {
            Task {
                do { try await device.command(.releaseAllInput) }
                catch { ControlTrace.shared.add("释放触控或键盘失败 · \(type(of:error))",failed:true) }
            }
        }
        touching = false
        keyboardUsed = false
    }

    private func resetTouchTimeout() {
        contactTimeout?.cancel()
        contactTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            self?.cancelContact()
        }
    }


    private weak var usageAccount: GlideAccount?
    private var armed = false
    var streaming: Bool { connected && armed }

    private(set) var needsUnmute = false

    func resumeFromButton(_ model: ProbeModel) {
        guard paused else { return }
        if needsUnmute {
            do { try AVAudioApplication.shared.setInputMuted(false) }
            catch { message = "无法取消 Skydive 静音。"; return }
        }
        resume(model)
    }

    func resume(_ model: ProbeModel) {
        guard connected, !leftApp, !armed, !model.backgrounded,
              let device, model.session?.id == device.id else { return }
        transition = UUID()
        needsUnmute = false
        paused = false
        armed = true
        shareAfter = Date()
        frameTime = .distantPast
        do {
            try Self.activateAudio()
        } catch { audioFailed(); return }
        microphone?.isEnabled = true
        guard capture?.startCapture() == true else {
            recordInput()
            audioFailed()
            return
        }
        previousCount = model.receivedFrameCount
        diagnostics.sharing(true)
        acceptingNotesSince = ProcessInfo.processInfo.systemUptime
        issue = nil
        activity.start(retainingReplies: UserDefaults.standard.bool(forKey:"replies.retainInActivity"))
        if let capture {
            activity.follow(capture)
            if UIDevice.current.userInterfaceIdiom == .pad {
                localSpeech.start(capture) { [weak self] id,text,final in
                    guard let self, self.streaming else { return }
                    if final && !text.isEmpty { self.edit.speechEnded(at:ProcessInfo.processInfo.systemUptime) }
                    self.conversation.speech(id:id,text:text,final:final)
                }
            }
        }
        monitorAudio()
        refreshOverlay()
    }

    private func recordInput() {
        guard let capture else { return }
        let session = AVAudioSession.sharedInstance()
        diagnostics.route(muted:AVAudioApplication.shared.isInputMuted,
                          builtIn:session.currentRoute.inputs.contains { $0.portType == .builtInMic },
                          recordingOnly:session.category == .record, signal:capture.hasSignal)
        diagnostics.input(frames:Int(capture.inputFrames), forwarded:Int(capture.deliveredFrames),
                          signal:capture.hasSignal, status:capture.lastStatus)
    }

    private func monitorAudio() {
        audioMonitor?.cancel()
        audioReady = false
        quietInput = false
        message = "正在启动麦克风…"
        guard let pc = peer else { return }
        audioMonitor = Task {
            var health = AudioHealth(now:ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled && streaming {
                do { try await Task.sleep(for:.milliseconds(audioReady ? 500 : (quietInput ? 400 : 125))) } catch { return }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                let counters: MediaCounters = await withCheckedContinuation { reply in
                    pc.statistics { report in
                        var sample = MediaCounters()
                        for stat in report.statistics.values {
                            sample.include(type:stat.type,values:stat.values)
                        }
                        reply.resume(returning:sample)
                    }
                }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                recordInput()
                if AVAudioApplication.shared.isInputMuted {
                    pause()
                    issue = .muted
                    needsUnmute = true
                    message = "Skydive 的麦克风已静音。"
                    return
                }
                diagnostics.media(audio:counters.audioPackets,video:counters.videoPackets,
                                  seconds:counters.sampledSeconds,energy:counters.energy)
                var measured = counters
                measured.rawSignal = capture?.hasSignal
                measured.deliveredFrames = capture?.deliveredFrames
                switch health.update(measured,now:ProcessInfo.processInfo.systemUptime) {
                case .pending: break
                case .flowing:
                    if !audioReady {
                        diagnostics.firstSound()
                        audioReady = true
                        if note == nil { activity.update(.sharing) }
                        quietInput = false
                        message = "你想做什么？"
                    }
                case .quiet:
                    if !quietInput {
                        audioReady = false
                        quietInput = true
                        message = "请关闭 Skydive 后试用语音备忘录；若仍无声，请重启 \(deviceLabel)。"
                    }
                case .noVideo:
                    stop("屏幕未在发送，请开始新会话重试。", .connectionFailed)
                    return
                case .restart:
                    audioReady = false
                    quietInput = false
                    diagnostics.restartedAudio()
                    message = "正在重新连接麦克风…"
                    microphone?.isEnabled = false
                    capture?.stopCapture()
                    do {
                        try await Task.sleep(for:.milliseconds(250))
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        try AVAudioSession.sharedInstance().setActive(false)
                        // RemoteIO disables playback when the category is .record.
                        // Always reopen the duplex route, including after silence.
                        try Self.activateAudio()
                        let audio = AVAudioSession.sharedInstance()
                        if audio.currentRoute.inputs.first?.portType == .builtInMic {
                            try PhoneMic.preferBuiltIn(alternate:true)
                        }
                        ControlTrace.shared.add("语音重试 · " + PhoneMic.routeSummary)
                        microphone?.isEnabled = true
                        guard capture?.startCapture() == true else {
                            recordInput()
                            audioFailed()
                            return
                        }
                    } catch {
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        audioFailed()
                        return
                    }
                case .stalled:
                    audioFailed()
                    return
                }
            }
        }
    }

    private func audioFailed() {
        stop("麦克风已停止发送音频，请开始新会话重试。", .connectionFailed)
    }

    func pause() {
        guard streaming else { return }
        launcher.cancelLaunch()
        transition = UUID()
        cancelContact()
        armed = false
        paused = true
        overlay.pause()
        localSpeech.stop()
        conversation = CallConversation()
        refreshOverlay()
        frameGate.signal()
        shareAfter = .distantFuture
        frameTime = .distantPast
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false
        capture?.stopCapture()
        recordInput()
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        diagnostics.sharing(false)
        clearNotes()
        issue = nil
        activity.pause()
        message = "屏幕和麦克风已关闭。"
    }

    func background(_ value: Bool) {
        guard active, leftApp != value else { return }
        cancelContact()
        leftApp = value
        activity.setBackgrounded(value)
        guard connected else {
            if value { stop("会话连接期间请留在 Skydive 内。", .setupInterrupted) }
            return
        }
        transition = UUID()
        frameGate.signal()
        frameTime = .distantPast
        cursor.reset()
        if armed { shareAfter = Date().addingTimeInterval(0.25) }
    }

    func stop(_ reason: String = "会话已结束。", _ end: GlideReport.End = .stopped) {
        guard active else { return }
        overlay.endSession()
        localSpeech.stop()
        conversation = CallConversation()
        launcher.cancelLaunch()
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
        audioObserver = nil
        cancelContact()
        recordInput()
        capture?.stopCapture()
        clearNotes()
        let failureIssue: ControlIssue? = switch end {
        case .phoneDisconnected: .disconnected
        case .channelClosed, .serviceEnded, .serviceError: .service
        case .confirmation: .confirmation
        default: nil
        }
        activity.end(issue:failureIssue)
        issue = nil
        ControlTrace.shared.rtc = "已结束 · \(end)"
        ControlTrace.shared.add(ControlTrace.shared.rtc)
        diagnostics.finish(end)
        if let usageAccount { diagnostics.measureEnd(usageAccount) }
        needsUnmute = false
        active = false; connected = false; generation = UUID()
        armed = false; paused = false
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false; microphone = nil
        transition = UUID()
        frameGate.signal()
        frameModel?.liveFrameSignal?.finish()
        frameModel?.liveFrameSignal = nil
        if let model = frameModel, let id = device?.id {
            // Stop local capture too. Leave the paired VPN available.
            Task { @MainActor in
                guard !self.active, model.session?.id == id, !model.closing else { return }
                await model.stop()
            }
        }
        frameModel = nil
        heartbeat?.cancel(); heartbeat = nil
        feedbackPump?.cancel(); feedbackPump = nil
        run?.cancel(); pump?.cancel(); run = nil; pump = nil
        events?.finish(); events = nil
        channel?.delegate = nil; channel?.close(); channel = nil
        peer?.close(); peer = nil; device = nil
        callFactory = nil
        capture = nil
        try? AVAudioSession.sharedInstance().setPreferredInput(nil)
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        message = end == .stopped || end == .hangup ? "" : reason
    }

    func start(_ model: ProbeModel, _ account: GlideAccount, meter: Task<AccountUsage?,Never>, tappedAt: Double) {
        guard !active, model.readyToStream, let session = model.session,
              let geometry = model.latestFrame?.glideGeometry else {
            message = "无法读取屏幕。"; return
        }
        active = true; message = "正在连接…"; device = session
        frameModel = model
        origin = ProcessInfo.processInfo.systemUptime
        failedInputs = 0; frameTime = .distantPast; lastAction = .distantPast
        failedLaunches.removeAll()
        edit = ImageEdit()
        leftApp = false; checking = false; inputs = 0; receipts.removeAll()
        quality = .preferred
        setScreenGeometry(geometry)
        inputSince = 0
        inputRevision = model.inputRevision
        let id = generation
        feedback = NavigationFeedback()
        diagnostics.start(at:origin,tappedAt:tappedAt)
        usageAccount = account
        diagnostics.measureStart(meter)
        failure = .connectionFailed
        audioObserver = NotificationCenter.default.addObserver(forName:AVAudioSession.interruptionNotification,
            object:AVAudioSession.sharedInstance(),queue:.main) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.diagnostics.interruption()
                if self.streaming {
                    self.pause()
                    self.issue = .interrupted
                    self.message = ControlIssue.interrupted.hint
                }
            }
        }
        run = Task {
            do {
                guard await AVAudioApplication.requestRecordPermission() else { throw GlideError("请在「设置」中允许麦克风访问。") }
                try Task.checkCancellation()
                try await connect(model,account)
            } catch { if generation == id { stop(error.localizedDescription, failure) } }
        }
    }

    private static func activateAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker,.allowBluetoothHFP,.mixWithOthers])
        try? audio.setPreferredSampleRate(48000)
        try? audio.setPreferredIOBufferDuration(0.01)
        try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try audio.setActive(true)
        ControlTrace.shared.add("AVAudioSession · setActive(true) 成功")
    }

    private func connect(_ model: ProbeModel, _ account: GlideAccount) async throws {
        try Self.activateAudio()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        _ = Self.ssl
        let io = SkydiveAudio()
        capture = io
        let factory = RTCPeerConnectionFactory(encoderFactory:RTCDefaultVideoEncoderFactory(),
            decoderFactory:RTCDefaultVideoDecoderFactory(),audioDevice:io)
        callFactory = factory
        let constraints = RTCMediaConstraints(mandatoryConstraints:nil,optionalConstraints:nil)
        guard let pc = factory.peerConnection(with:config,constraints:constraints,delegate:nil) else {
            throw GlideError("WebRTC 无法启动。")
        }
        peer = pc
        let mic = factory.audioTrack(withTrackId:"mic")
        let source = factory.videoSource(forScreenCast:true)
        let capturer = RTCVideoCapturer(delegate:source)
        let video = factory.videoTrack(with:source,trackId:"screen")
        let send = RTCRtpTransceiverInit()
        send.direction = .sendOnly
        mic.isEnabled = false
        microphone = mic
        guard pc.add(mic,streamIds:["glide"]) != nil else { throw GlideError("麦克风轨道不可用。") }
        guard let screen = pc.addTransceiver(with:video,init:send) else { throw GlideError("屏幕轨道不可用。") }
        let dc = RTCDataChannelConfiguration()
        dc.isNegotiated = true; dc.channelId = 0; dc.isOrdered = true
        guard let data = pc.dataChannel(forLabel:"",configuration:dc) else { throw GlideError("无命令通道。") }
        let listener = Events()
        events = listener; channel = data; data.delegate = listener
        let offer = try await pc.offer(for:constraints)
        try Task.checkCancellation()
        try await pc.setLocalDescription(offer)
        for _ in 0..<150 where pc.iceGatheringState != .complete { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        let trace = ControlTrace.shared
        trace.call = "未收到 ready 指令"
        trace.tools = "请求 skydive/computer · 未单独请求相册工具"
        trace.rtc = "协商中"
        trace.add(trace.tools)
        searchOnly = UserDefaults.standard.object(forKey:"launch.searchOnly") as? Bool ?? (UIDevice.current.userInterfaceIdiom == .pad)
        trace.add(searchOnly ? "应用导航 · 系统搜索" : "应用导航 · 按启动偏好")
        let answer = try await account.answer(pc.localDescription?.sdp ?? offer.sdp,width:cursor.width,height:cursor.height,deviceLabel:deviceLabel,pairedLaunchAvailable:!searchOnly && skydive_launch_available())
        try Task.checkCancellation()
        try await pc.setRemoteDescription(RTCSessionDescription(type:.answer,sdp:answer))
        for _ in 0..<750 where data.readyState != .open { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        guard data.readyState == .open else { throw GlideError("无法打开 Skydive 的命令通道。") }
        configureVideo(screen)
        activity.setBackgrounded(leftApp)
        diagnostics.connected()
        connected = true
        trace.rtc = "已连接"
        trace.add("WebRTC 已连接")
        resume(model)
        try Task.checkCancellation()
        var renderer = SkydiveRenderer(video:cursor.video)
        let (signals,signal) = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        model.liveFrameSignal = signal
        // Also check for disconnection or a stalled stream without new frames.
        // Wake faster while waiting for a post-action screenshot so responses arrive sooner.
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                signal.yield(())
                let fast = self.map { $0.feedback.pending != nil || Date() <= $0.shareAfter } ?? false
                do { try await Task.sleep(for:fast ? .milliseconds(50) : .milliseconds(150),clock:.continuous) } catch { return }
            }
        }
        pump = Task {
            var processed = Date.distantPast
            var pacing = ScreenPacing()
            var wait = ControlWait()
            var lastStallSample = -Double.infinity
            var keyboardRegistered = false
            for await _ in signals {
                guard !Task.isCancelled else { return }
                let registered = skydive_keyboard_registered()
                if registered != keyboardRegistered {
                    keyboardRegistered = registered
                    ControlTrace.shared.add(registered ? "键盘 HID · 已注册" : "键盘 HID · 已释放本地连接")
                }
                let frame = model.latestFrame
                let newGeometry = frame.flatMap { isFresh($0) ? $0.glideGeometry : nil }
                let geometryChanged = newGeometry.map { $0 != screenGeometry } ?? false
                let reduce = videoHealth.reduce && quality.lower != nil && newGeometry != nil
                if inputRevision != model.inputRevision || geometryChanged || reduce {
                    if reduce, let lower = quality.lower {
                        quality = lower
                        configureVideo(screen)
                        ControlTrace.shared.add("持续渲染或编码异常 · 本次会话降至 " + quality.label)
                    }
                    cancelContact()
                    inputRevision = model.inputRevision
                    transition = UUID()
                    inputSince = .infinity
                    frameTime = .distantPast
                    feedback = NavigationFeedback()
                    pacing = ScreenPacing()
                    if let newGeometry { setScreenGeometry(newGeometry) }
                    else { cursor.reset() }
                    renderer = SkydiveRenderer(video:cursor.video)
                    frameGate.signal()
                }
                let state = GlideControlState.evaluate(
                    sameDevice: device != nil && model.session?.id == device?.id,
                    channelOpen: data.readyState == .open,
                    background: streaming && leftApp == model.backgrounded && Date() > shareAfter,
                    inputReady: model.inputReady,
                    freshFrame: frame.map { valid($0) && $0.metadata.receivedAt > shareAfter } ?? false)
                if streaming && leftApp == model.backgrounded && Date() > shareAfter {
                    let reason: ControlIssue?
                    if quietInput { reason = .silent }
                    else if checking { reason = .safety }
                    else if !model.inputReady {
                        reason = FrameSample(bits:skydive_frame_sample()).waitingForCapture ? .screen : .touch
                    }
                    else if state == .paused || videoHealth.blocked { reason = .screen }
                    else { reason = nil }
                    let currentIssue = wait.update(reason,now:ProcessInfo.processInfo.systemUptime)
                    // Preserve new DVT error/progress evidence during a prolonged stall,
                    // not only when the user-facing issue first appears.
                    if (currentIssue == .screen || currentIssue == .touch) &&
                        ProcessInfo.processInfo.systemUptime - lastStallSample >= 2 {
                        ControlTrace.shared.sample(model)
                        lastStallSample = ProcessInfo.processInfo.systemUptime
                    }
                    if currentIssue != issue {
                        if currentIssue == .screen || currentIssue == .touch {
                            ControlTrace.shared.sample(model)
                            let source = FrameSample(bits:skydive_frame_sample())
                            let age = frame.map { Int(-$0.metadata.receivedAt.timeIntervalSinceNow * 1000) } ?? -1
                            ControlTrace.shared.add("暂停输入 · " + source.captureSource + " · " + source.status
                                + (age < 0 ? " · 暂无本地有效帧" : " · 最近帧距今 " + String(age) + " ms"))
                        } else if (issue == .screen || issue == .touch) && state == .ready {
                            ControlTrace.shared.add("已收到可用画面，控制通道就绪")
                        }
                        issue = currentIssue
                    }
                } else { wait = ControlWait() }
                // App transitions and the deliberate post-input hold aren't capture stalls.
                let count = model.receivedFrameCount
                diagnostics.receivedScreens(count >= previousCount ? count - previousCount : count)
                previousCount = count
                diagnostics.tick(unavailable:state == .paused && streaming && Date() > shareAfter &&
                                 leftApp == model.backgrounded && (frame == nil || frame.map(valid) == false))
                switch state {
                case .disconnected:
                    stop(data.readyState == .open ? "设备控制已断开。" : "实时通道已关闭。",
                         data.readyState == .open ? .phoneDisconnected : .channelClosed)
                    return
                case .paused:
                    // A late frame must not erase the cursor between down and up.
                    if !model.inputReady || (frame != nil && frame?.glideGeometry == nil) {
                        cancelContact()
                        if frameTime != .distantPast {
                            transition = UUID()
                            frameGate.signal()
                            cursor.reset()
                        }
                    }
                    frameTime = .distantPast
                case .ready:
                    guard let f = frame, f.metadata.receivedAt > processed else { continue }
                    let stamp = f.metadata.receivedAt
                    let prior = model.previousFrameTime
                    guard !scrollInFlight, feedback.canSample(previous:prior,frame:stamp) else { continue }
                    let urgent = feedback.pending != nil || touching || frameTime <= max(lastAction,shareAfter)
                    guard pacing.shouldRender(stamp,urgent:urgent) else { continue }
                    let started = ProcessInfo.processInfo.systemUptime
                    let before = transition
                    // Always submit the first new frame after input, during a drag,
                    // or after one second of an unchanged screen.
                    let compare = !edit.needsFrame && feedback.pending == nil && !touching && frameTime > max(lastAction,shareAfter)
                        && stamp.timeIntervalSince(frameTime) < 1
                    let pending = feedback.pending
                    let scroll = feedback.vertical ? pending : nil
                    let result = await renderer.prepare(f.image,correction:screenGeometry?.correction ?? 0,time:stamp,compareWith:compare ? frameTime : nil,
                                                        scrollEnded:scroll,tapTarget:feedback.target,reference:frameTime,
                                                        tapTime:feedback.tap ? pending : nil,canPublish:feedback.ready(previous:prior,frame:stamp))
                    if !Task.isCancelled, before == transition, streaming {
                        videoHealth.rendered(seconds:ProcessInfo.processInfo.systemUptime-started)
                    }
                    guard !Task.isCancelled, before == transition, streaming,
                          leftApp == model.backgrounded, stamp > shareAfter,
                          model.inputReady, model.session?.id == device?.id,
                          data.readyState == .open, valid(f), model.latestFrame.map(valid) == true else { continue }
                    guard !scrollInFlight, pending == feedback.pending, let result else { continue }
                    if feedback.tap && result.moving { processed = stamp; continue }
                    guard feedback.ready(previous:prior,frame:stamp,switchChanged:result.switchChanged) else { continue }
                    pacing.rendered(duplicate:result.duplicate)
                    if result.moving {
                        processed = stamp
                        diagnostics.render(since:started,skipped:true,moving:true)
                        continue
                    }
                    if result.duplicate && frameTime > lastAction && !touching {
                        processed = stamp
                        diagnostics.render(since:started,skipped:true)
                        continue
                    }
                    let pixel = result.buffer
                    processed = stamp
                    diagnostics.render(since:started,skipped:false,settleLimit:result.settleLimitReached)
                    let rtc = RTCVideoFrame(buffer:RTCCVPixelBuffer(pixelBuffer:pixel),rotation:._0,
                        timeStampNs:Int64(ProcessInfo.processInfo.systemUptime*1e9))
                    source.capturer(capturer,didCapture:rtc)
                    probeVideo(pc)
                    if frameTime == .distantPast && leftApp {
                        let stats = skydive_dvt_request_stats()
                        let detail = stats != 0 && FrameSample(bits:skydive_frame_sample()).captureCode == 2
                            ? " · 最近 DVT 请求 " + DVTRequestReport(bits:stats).description : ""
                        ControlTrace.shared.add("后台首帧或恢复帧已提交 · 本地第 \(model.receivedFrameCount) 帧" + detail)
                    }
                    if note?.kind == .help && note?.text == "正在等待画面稳定。" { display(nil) }
                    if let lift = feedback.pending {
                        let changed = result.switchChanged ? true : result.pageChanged
                        if feedback.tap {
                            diagnostics.tapFrame(delay:Date().timeIntervalSince(lift))
                            ControlTrace.shared.add(changed == true ? "点击后画面有变化 · 待核对目标" :
                                "点击后未确认变化 · 等待重新识别")
                        } else { diagnostics.navigationFrame(delay:Date().timeIntervalSince(lift)) }
                        feedback.published(at:ProcessInfo.processInfo.systemUptime,changed:changed)
                        refreshOverlay()
                    }
                    frameTime = stamp
                    edit.submitted(stamp,at:ProcessInfo.processInfo.systemUptime)
                    if inputSince == .infinity && !videoHealth.blocked { inputSince = ProcessInfo.processInfo.systemUptime }
                    frameGate.signal()
                    diagnostics.frame(age:-frameTime.timeIntervalSinceNow)
                }
            }
        }
        feedbackPump = Task(priority:.userInitiated) { [weak self] in
            for await item in listener.feedbackStream {
                guard !Task.isCancelled, let self else { return }
                self.receiveFastFeedback(item.feedback,arrival:item.arrival)
            }
        }
        for await bytes in listener.stream {
            try Task.checkCancellation()
            try await receive(bytes.data,model,arrival:bytes.arrival)
        }
        try Task.checkCancellation()
        stop("通道已关闭。", .channelClosed)
    }

    private func receiveFastFeedback(_ feedback: FastFeedback, arrival: Double) {
        guard active else { return }
        switch feedback {
        case .ignore: return
        case .label(let progress):
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
        case .inkBatch(let commands):
            diagnostics.batch()
            var results = [[String:Any]]()
            var batchReply: SessionNote?
            func flushReply() {
                guard let reply = batchReply else { return }
                batchReply = nil
                display(reply,arrival:arrival)
                ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
            }
            defer { flushReply() }
            let allowed = streaming && arrival >= acceptingNotesSince
            for (index,cmd) in commands.enumerated() {
                if let result = receipts[cmd.id] { results.append(result); continue }
                let began = ProcessInfo.processInfo.systemUptime
                let handled = allowed && (cmd.note != nil || cmd.isClear)
                if handled {
                    if let reply = cmd.note {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCommandCoalesces(in:commands,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if ReplyPipeline.shouldClearNote(note) {
                        display(nil)
                    }
                }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":cmd.id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[cmd.id] = result
                results.append(result)
            }
            flushReply()
            if !results.isEmpty {
                do {
                    let replyID = UUID().uuidString
                    let reply: [String:Any] = ["type":"computer.command.results","event_id":replyID,"results":results,"held_modifiers":[String]()]
                    let buffer = RTCDataBuffer(data:try JSONSerialization.data(withJSONObject:reply),isBinary:false)
                    let sent = ProcessInfo.processInfo.systemUptime
                    guard channel?.sendData(buffer) == true else {
                        stop("无法确认命令。", .replyFailed)
                        return
                    }
                    diagnostics.sentReply(id:replyID,at:sent)
                } catch {
                    stop("无法确认命令。", .replyFailed)
                }
            }
        }
    }

    private func setScreenGeometry(_ geometry: GlideScreenGeometry) {
        screenGeometry = geometry
        cursor = GlideCursor(video:geometry.video(quality))
        videoHealth = VideoHealth()
        nextVideoProbe = 0
        lastVideoLog = -Double.infinity
        ControlTrace.shared.add("视频目标 \(cursor.width)×\(cursor.height) · 码率上限 \(quality.maxBitrate/1000) kbps")
    }

    private func configureVideo(_ screen: RTCRtpTransceiver) {
        let sender = screen.sender
        let parameters = sender.parameters
        parameters.degradationPreference = NSNumber(value:RTCDegradationPreference.maintainResolution.rawValue)
        for encoding in parameters.encodings {
            encoding.scaleResolutionDownBy = 1
            encoding.maxBitrateBps = NSNumber(value:quality.maxBitrate)
        }
        sender.parameters = parameters
    }

    // Observe the encoder, not just the size passed to RTCVideoCapturer.
    // No stats reports, network addresses or media content enter diagnostics.
    private func probeVideo(_ pc: RTCPeerConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextVideoProbe else { return }
        nextVideoProbe = now + 1
        let revision = transition
        pc.statistics { @Sendable [weak self] report in
            guard let sample = report.statistics.values.lazy.filter({ $0.type == "outbound-rtp" })
                .compactMap({ VideoSample(values:$0.values,time:now) }).first else { return }
            Task { @MainActor [weak self] in
                guard let self, self.transition == revision, self.streaming else { return }
                let blocked = self.videoHealth.blocked
                self.videoHealth.observe(sample,expected:self.cursor.video)
                if blocked != self.videoHealth.blocked {
                    self.inputSince = self.videoHealth.blocked ? .infinity : ProcessInfo.processInfo.systemUptime
                    if self.videoHealth.blocked {
                        self.edit.invalidate()
                        self.cancelContact()
                        self.cursor.reset()
                    }
                }
                if self.videoHealth.kbps != nil && (now - self.lastVideoLog >= 10 || blocked != self.videoHealth.blocked) {
                    self.lastVideoLog = now
                    let scale = Double(sample.width)/Double(self.cursor.width)
                    ControlTrace.shared.add(String(format:"WebRTC 实发 %d×%d · 缩放 %.3f · %d kbps · 累计 %d 帧",
                        sample.width,sample.height,scale,self.videoHealth.kbps ?? 0,sample.frames)
                        + (self.videoHealth.blocked ? " · 等待有效输出" : ""))
                }
            }
        }
    }

    private func isFresh(_ frame: RemoteDisplayFrame) -> Bool {
        (0...1.5).contains(-frame.metadata.receivedAt.timeIntervalSinceNow)
    }

    private func valid(_ frame: RemoteDisplayFrame) -> Bool {
        guard frameModel?.inputRevision == inputRevision,
              let geometry = frame.glideGeometry else { return false }
        return geometry == screenGeometry && isFresh(frame) && FrameSample(bits:skydive_frame_sample()).matches(geometry)
    }

    private func receive(_ bytes: Data, _ model: ProbeModel, arrival: Double) async throws {
        failure = .invalidEvent
        guard let event = (try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any] else {
            ControlTrace.shared.add("invalidEvent · 实时消息格式错误",failed:true)
            throw GlideError("无法解析实时消息。")
        }
        if let progress = SessionNote.label(event) {
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
            return
        }
        switch event["type"] as? String {
        case "input_audio_buffer.speech_started", "input_audio_buffer.speech_stopped",
             "conversation.item.input_audio_transcription.completed":
            if streaming, arrival >= acceptingNotesSince, UIDevice.current.userInterfaceIdiom == .pad {
                switch event["type"] as? String {
                case "input_audio_buffer.speech_started": edit.speechStarted(at:arrival)
                case "input_audio_buffer.speech_stopped": edit.speechEnded(at:arrival)
                case "conversation.item.input_audio_transcription.completed":
                    if let text = event["transcript"] as? String, !text.isEmpty { edit.speechEnded(at:arrival) }
                default: break
                }
                conversation.receive(event,localSpeech:localSpeech.running)
            }
            return
        case "response.done", "error":
            diagnostics.recordResponseUsage(event)
            let restriction = ServiceRestriction.read(event)
            guard event["type"] as? String == "error" || restriction != nil else { return }
            if edit.engaged { ControlTrace.shared.add("图片编辑 · 服务错误或限制",failed:true) }
            diagnostics.serviceError(event,arrival:arrival)
            ControlTrace.shared.add("serviceError · " + (restriction?.rawValue ?? "服务端返回错误"),failed:true)
            failure = .serviceError
            throw GlideError(restriction?.message ?? "服务返回错误。重新开始前请检查上一个操作。")
        case "computer.safety.started":
            edit.invalidate()
            cancelContact()
            checking = true
            return
        case "computer.safety.finished":
            guard event["outcome"] as? String != "blocked" else {
                ControlTrace.shared.add("computer.safety.finished · blocked",failed:true)
                if edit.engaged { ControlTrace.shared.add("图片编辑 · 服务安全阻止",failed:true) }
                failure = .safetyBlocked
                throw GlideError("OpenAI 已阻止该操作。")
            }
            checking = false; return
        case "session.closed":
            failure = .serviceEnded
            throw GlideError("Skydive 已结束会话。")
        case "computer.commands": diagnostics.batch(); ControlTrace.shared.add("收到 computer.commands")
        default: return
        }
        var results = [[String:Any]]()
        guard let batch = event["updates"] as? [[String:Any]] else {
            ControlTrace.shared.add("invalidEvent · updates 格式错误",failed:true)
            throw GlideError("命令批次格式错误。")
        }
        let updates = batch.filter { $0["op"] as? String == "ready" }
        if updates.isEmpty { ControlTrace.shared.add("批次无 ready 指令") }
        // A mixed batch may put a tap before its marker. Reject all inputs in
        // that batch, regardless of order, before they can reach the decoder.
        let mixedEdit = updates.count > 1 && updates.contains { item in
            guard let body = item["command"] as? [String:Any] else { return false }
            return ImageEdit.reserved(body)
        }
        var batchReply: SessionNote?
        func flushReply() {
            guard let reply = batchReply else { return }
            batchReply = nil
            display(reply,arrival:arrival)
            ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
        }
        defer { flushReply() }
        for (index,item) in updates.enumerated() {
            try Task.checkCancellation()
            guard let id = item["command_id"] as? String, !id.isEmpty,
                  let body = item["command"] as? [String:Any] else {
                ControlTrace.shared.add("invalidEvent · 指令缺少 ID 或正文",failed:true)
                throw GlideError("命令无效。")
            }
            if let result = receipts[id] { results.append(result); continue }
            let kind = body["type"] as? String
            if kind != "computer.ink" { flushReply() }
            let began = ProcessInfo.processInfo.systemUptime
            let launch = QuickLaunch.parse(body)
            let actionKind: GlideReport.Kind
            if let launch { actionKind = launch == .routine ? .shortcut : .launch }
            else { actionKind = GlideCursor.requestsHome(body) ? .home : .init(command:kind) }
            let trace = ControlTrace.shared
            if kind != "computer.ink" && kind != "computer.annotations.clear" {
                trace.call = launch == .settings ? "launch · 系统设置" : String(describing:actionKind)
                trace.add("ready · " + trace.call)
            }
            // Text replies never enter the touch or keyboard decoder.
            if kind == "computer.ink" || kind == "computer.annotations.clear" {
                let reply = SessionNote.ink(body)
                let allowed = streaming && arrival >= acceptingNotesSince
                let handled = allowed && (reply != nil || kind == "computer.annotations.clear")
                if handled {
                    if let reply {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCoalesces(in:updates,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if ReplyPipeline.shouldClearNote(note) { display(nil) }
                }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[id] = result
                results.append(result)
                continue
            }
            if kind == "computer.confirm" {
                trace.finish("需要确认，已停止",since:began,failed:true)
                diagnostics.record(actionKind,.ended,since:began)
                failure = .confirmation
                throw GlideError("因请求需要确认而停止。") }
            if kind == "computer.hangup" {
                diagnostics.record(actionKind,.ended,since:began)
                stop("语音助手已结束通话。", .hangup); return
            }
            var linkPath: GlideReport.LinkPath?
            var pickupMs: Int?
            var serviceMs: Int?
            var unconfirmed = false
            var scrollStep: GlideReport.Scroll?
            var tapPoint: CGPoint?
            var editSend = false
            var tapped = false
            var navigated = false
            var verticalScroll = false
            var issue: GlideReport.Result = .paused
            let before = inputs
            var receipt: [String:Any] = ["command_id":id,"status":"succeeded"]
            do {
                let current = transition
                guard !mixedEdit else {
                    if deviceLabel == "iPad" { edit.invalidate(force:true) }
                    throw GlideError("图片编辑指令必须单独提交。")
                }
                guard streaming, leftApp == model.backgrounded,
                      launch != nil || GlideCursor.permitsCommand(body, outsideApp:leftApp) else { throw GlideError("屏幕控制已暂停。") }
                guard !videoHealth.blocked, arrival >= inputSince, feedback.accepts(arrival:arrival,kind:kind) else {
                    issue = .oldView
                    throw GlideError("正在等待基于新画面的命令。")
                }
                // The server can batch a tap and subsequent typing. Give the next
                // frame time to arrive instead of rejecting all but the first input.
                let until = ContinuousClock.now.advanced(by:.milliseconds(1200))
                try await frameGate.wait(until:until) {
                    frameTime <= max(lastAction,shareAfter) && transition == current
                }
                diagnostics.frameWait(since:began)
                issue = transition != current ? .screenChanged : (!model.inputReady ? .inputUnavailable : .frameTimeout)
                guard transition == current, streaming, !videoHealth.blocked, arrival >= inputSince, leftApp == model.backgrounded,
                      frameTime > max(lastAction,shareAfter), let geometry = screenGeometry,
                      model.latestFrame.map(valid) == true else { throw GlideError("画面已变化。") }
                issue = actionKind == .unknown ? .unsupported : .invalidAction
                if edit.engaged && GlideCursor.requestsHome(body) {
                    edit.invalidate()
                } else if ImageEdit.reserved(body) || edit.engaged {
                    guard deviceLabel == "iPad", !checking, leftApp, model.backgrounded, !touching,
                          model.inputReady, let device, model.session?.id == device.id else {
                        throw GlideError("图片编辑已暂停。")
                    }
                    let decision = edit.route(body,single:updates.count == 1,transition:current,
                                              arrival:arrival,frame:frameTime,now:Date())
                    if decision != .ordinary { trace.add("图片编辑 · " + edit.diagnostic,failed:decision == .blocked) }
                    switch decision {
                    case .blocked: throw GlideError("图片编辑已停止。")
                    case .marker:
                        cursor.reset()
                        spotlight = SpotlightSearch()
                        diagnostics.record(actionKind,.processed,since:began,arrival:arrival)
                        receipt["timestamp"] = Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)
                        receipts[id] = receipt
                        results.append(receipt)
                        continue
                    case .send: editSend = true
                    case .ordinary: break
                    }
                }
                let verticalDrag = cursor.isVerticalDrag
                let opensSearch = SpotlightSearch.requested(body)
                let changesInput = LiveTextInput.requestsInputSource(body)
                let query = try spotlight.consume(body,transition:current,now:began)
                let composition = query == nil ? try LiveTextInput.composition(body) : nil
                var inputBody = body
                if let keys = query ?? composition { inputBody["text"] = keys }
                if kind == "computer.wait" || kind == "computer.sleep" {
                    let seconds = (body["duration"] ?? body["seconds"]) as? Double ?? ((body["ms"] as? Double ?? 250) / 1000)
                    try await Task.sleep(for:.seconds(min(2,max(0,seconds))))
                } else if kind == "computer.inspect" {
                    // Frames are sent continuously by the capture task.
                } else if let events = try cursor.contact(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, leftApp, model.backgrounded, let device, model.inputReady,
                          model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                        throw GlideError("触摸不可用。")
                    }
                    issue = .deliveryFailed
                    if !touching {
                        contactStart = began
                        lastMovement = 0
                    }
                    // Let vertical lists stop under the finger. Keep paging
                    // gestures quick and retain the longer icon drop hold.
                    let longPress = began-contactStart >= 0.5
                    if kind == "computer.release", lastMovement > 0, longPress || verticalDrag {
                        let remaining = (longPress ? 0.16 : 0.12) - (began-lastMovement)
                        if remaining > 0 { try await Task.sleep(for:.seconds(remaining)) }
                        guard transition == current, touching else { throw GlideError("拖动已取消。") }
                    }
                    touching = true
                    resetTouchTimeout()
                    let motionStart = ContinuousClock.now
                    for (i,event) in events.enumerated() {
                        // Schedule against the start of this segment so transport
                        // delays do not compound with an extra delay at every point.
                        if i > 0 {
                            try await Task.sleep(until:motionStart.advanced(by:.milliseconds(i*22)),clock:.continuous)
                        }
                        try Task.checkCancellation()
                        guard transition == current, streaming, leftApp, model.backgrounded, model.inputReady,
                              model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                            throw GlideError("触摸已中断。")
                        }
                        try await device.command(ControlTrace.shared.command(event,on:geometry))
                    }
                    try Task.checkCancellation()
                    guard transition == current else { throw GlideError("触摸已中断。") }
                    inputs += 1
                    if kind == "computer.move" { lastMovement = ProcessInfo.processInfo.systemUptime }
                    if kind == "computer.release" {
                        navigated = true
                        verticalScroll = verticalDrag
                        touching = false
                        contactTimeout?.cancel()
                        lastAction = Date()
                    }
                } else if (opensSearch || changesInput) && UIDevice.current.userInterfaceIdiom == .pad {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, cursor.dragStart == nil, leftApp, model.backgrounded,
                          model.inputReady, let device, model.session?.id == device.id,
                          Date().timeIntervalSince(frameTime) < 1.5,
                          model.latestFrame.map(valid) == true else { throw GlideError("键盘操作不可用。") }
                    issue = .deliveryFailed
                    let key = opensSearch ? GlideScreenGeometry.spotlightKey : GlideScreenGeometry.inputSourceKey
                    keyboardUsed = true
                    try await device.command(key)
                    try Task.checkCancellation()
                    guard transition == current, streaming, !checking else { throw GlideError("键盘操作已中断。") }
                    trace.add(opensSearch ? "系统搜索 · 已发送 Command + 空格，等待新画面" :
                        "输入法切换 · 已发送 Control + 空格，等待新画面")
                    inputs += 1
                    navigated = true
                    lastAction = Date()
                    frameTime = .distantPast
                } else if let launch {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, cursor.dragStart == nil, model.inputReady,
                          let device, model.session?.id == device.id, model.latestFrame.map(valid) == true,
                          Date().timeIntervalSince(frameTime) < 1.5,
                          launch.permitted(disabled:UserDefaults.standard.bool(forKey:"launch.disabled"),
                              routineEnabled:UserDefaults.standard.bool(forKey:"launch.alarmRoutine"),
                              outside:leftApp,attempted:failedLaunches,searchOnly:searchOnly) else { throw GlideError("启动不可用。") }
                    // An open callback acknowledges the handoff only. Require a fresh
                    // view before accepting another command, even across scene changes.
                    let sessionID = generation
                    let (opened,path) = try await launcher.openApp(launch) {
                        streaming && !checking && generation == sessionID && model.session?.id == device.id
                    }
                    if launch == .settings {
                        trace.add("系统设置 · " + String(describing:path) +
                            (opened ? " · 已接受，等待画面验证" : " · 未确认"),failed:!opened)
                    }
                    linkPath = path
                    pickupMs = launcher.pickupMs
                    serviceMs = launcher.serviceMs
                    try Task.checkCancellation()
                    guard sessionID == generation, streaming else { throw GlideError("会话已变化。") }
                    if path.blocksRepeat || launch == .routine { failedLaunches.insert(launch) }
                    issue = .deliveryFailed
                    guard opened || path.needsVerification else { throw GlideError("请使用视觉导航。") }
                    // A timed-out request may still have foregrounded the app.
                    // Keep the navigation fence until a post-launch image is sent.
                    if opened { inputs += 1 }
                    else {
                        unconfirmed = true
                        failedInputs += 1
                        receipt["status"] = "failed"
                        receipt["code"] = "execution_failed"
                    }
                    navigated = true
                    lastAction = Date()
                    shareAfter = lastAction.addingTimeInterval(0.35)
                    frameTime = .distantPast
                } else if GlideCursor.requestsHome(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, model.session?.id == device.id, model.inputReady,
                          frameTime > lastAction,
                          Date().timeIntervalSince(frameTime) < 1.5, model.latestFrame.map(valid) == true
                    else { throw GlideError("主屏幕操作不可用。") }
                    issue = .deliveryFailed
                    try await device.command(.buttonTap(.home))
                    try Task.checkCancellation()
                    inputs += 1
                    lastAction = Date()
                    navigated = true
                    shareAfter = lastAction.addingTimeInterval(0.35)
                    frameTime = .distantPast
                    cursor.reset()
                } else if let action = try cursor.decode(inputBody) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, frameTime > lastAction else { throw GlideError("输入不可用。") }
                    if case let .tap(x,y) = action {
                        let point = CGPoint(x:x,y:y)
                        guard feedback.allowsTap(point,count:cursor.tapCount,video:cursor.video) else {
                            issue = .oldView
                            cursor.reset()
                            trace.add("拦截重复点击 · 等待重新识别")
                            throw GlideError("请重新识别目标。")
                        }
                        tapped = true
                        tapPoint = point
                    }
                    issue = .deliveryFailed
                    if case let .swipe(x,y,endX,endY,_) = action {
                        navigated = true
                        if kind == "computer.scroll" {
                            let distance = abs(endY-y)
                            if abs(endX-x) > distance { scrollStep = .horizontal }
                            else if distance < 0.15 { scrollStep = endY < y ? .fineDown : .fineUp }
                            else if distance < 0.4 { scrollStep = endY < y ? .normalDown : .normalUp }
                            else { scrollStep = endY < y ? .largeDown : .largeUp }
                        }
                        verticalScroll = kind != "computer.hotkey" && abs(endY-y) > abs(endX-x)
                    }
                    // A candidate selection or Send tap needs a new image after
                    // typing. Reject earlier queued clicks, even in this batch.
                    let typing:Bool
                    if case .typeText = action { typing = true } else { typing = false }
                    if typing { navigated = true }
                    scrollInFlight = kind == "computer.scroll" || typing || tapped
                    defer { scrollInFlight = false }
                    let pace = typing ? 0.60 : (navigated ? 1.0 : 0.65)
                    try await PhoneInputDelivery.deliver(action,settleVertical:kind != "computer.hotkey",contextIsValid:{
                        !self.checking && !self.videoHealth.blocked && self.transition == current && self.streaming && self.leftApp && model.backgrounded && model.inputReady &&
                        model.session?.id == device.id && Date().timeIntervalSince(self.frameTime) < 1.5 &&
                        model.latestFrame.map(self.valid) == true
                    },send:{ event in
                        if case .character = event { self.keyboardUsed = true }
                        try await device.command(ControlTrace.shared.command(event,on:geometry,video:self.cursor.video,frameTime:self.frameTime))
                    },sleep:{ delay in try await Task.sleep(for:.seconds(delay * pace)) })
                    try Task.checkCancellation()
                    inputs += 1; lastAction = Date()
                    if query != nil { trace.add("系统搜索 · 已发送按键，等待结果画面") }
                    if composition != nil { trace.add("中文输入 · 已键入拼音，等待核对候选字") }
                }
                if opensSearch && navigated {
                    spotlight.began(transition:current,now:ProcessInfo.processInfo.systemUptime)
                }
                try Task.checkCancellation()
                let outcome: GlideReport.Result = unconfirmed ? .deliveryFailed : (inputs > before ? .accepted : .processed)
                trace.finish("\(actionKind) · \(outcome)",since:began,failed:unconfirmed)
                diagnostics.record(actionKind,outcome,since:began,arrival:arrival,scroll:scrollStep,
                                   link:linkPath,pickupMs:pickupMs,serviceMs:serviceMs)
                if inputs > before && streaming {
                    activity.performedAction()
                    lastHelp = nil
                    if note?.kind == .help || note?.kind == .done { display(nil) }
                }
                if (navigated || tapped) && streaming {
                    if note == nil {
                        display(SessionNote(.progress,verticalScroll ? "正在滚动…" : "正在检查画面…"))
                    }
                    feedback.began(at:lastAction,vertical:verticalScroll,tap:tapped,target:tapPoint)
                    refreshOverlay()
                    if navigated || tapped { cursor.reset() }
                    // Wait for a post-input image before acknowledging a tap or lift. If
                    // capture stalls, retain the guard against stale input.
                    let home = actionKind == .home
                    let actionTime = lastAction
                    let timeout = ContinuousClock.now.advanced(by:.milliseconds(home ? 8500 : 2600))
                    try await frameGate.wait(until:timeout) {
                        streaming && feedback.waitingForImage(home:home, outside:leftApp && model.backgrounded,
                            submitted:frameTime, after:max(actionTime,shareAfter))
                    }
                    if editSend {
                        edit.feedback(submitted:frameTime,after:actionTime,transition:transition)
                        trace.add("图片编辑 · " + edit.diagnostic)
                        if frameTime <= actionTime || transition != current {
                            display(SessionNote(.help,"图片发送状态不明，请手动核对，不要重发。"))
                        }
                    }
                    if streaming && feedback.waitingForImage(home:home, outside:leftApp && model.backgrounded,
                        submitted:frameTime, after:max(actionTime,shareAfter)) {
                        diagnostics.navigationTimeout()
                        if !editSend { display(SessionNote(.help,"正在等待画面稳定。")) }
                    } else if home && streaming {
                        trace.add("Home 后已向 WebRTC 提交新画面 · 等待后续指令")
                    }
                }
            } catch {
                try Task.checkCancellation()
                if edit.engaged || ImageEdit.reserved(body) {
                    edit.invalidate(force:deviceLabel == "iPad")
                    trace.add(editSend ? "图片编辑 · HID 未确认，禁止重发" : "图片编辑 · 本地合约停止",failed:true)
                }
                cancelContact()
                if let delivery = error as? PhoneInputDelivery.Failure {
                    switch delivery {
                    case .contextChanged: issue = .contextChanged
                    case .invalidAction: issue = .invalidAction
                    }
                }
                let unsupportedText = issue == .invalidAction && kind == "computer.text" && (body["text"] as? String)?.contains(where:{ !$0.isASCII }) == true
                let reason = unsupportedText ? "请选择简体拼音键盘，每次输入 1 至 6 个汉字。英文和标点请分开输入。" : String(describing:issue)
                trace.finish("\(actionKind) · \(reason)",since:began,failed:true)
                diagnostics.record(actionKind,issue,since:began,arrival:arrival,scroll:scrollStep,link:linkPath,pickupMs:pickupMs,serviceMs:serviceMs)
                if launch == nil && streaming && arrival >= acceptingNotesSince && !checking {
                    if editSend {
                        display(SessionNote(.help,"图片发送状态不明，请手动核对，不要重发。"))
                    } else if edit.engaged {
                        display(SessionNote(.help,"图片编辑已停止，请核对当前会话、草稿和发送状态。"))
                    } else {
                        switch issue {
                        case .unsupported, .invalidAction: display(SessionNote(.help,unsupportedText ? reason : "我无法在这台 \(deviceLabel) 上执行该操作。"))
                        case .deliveryFailed, .inputUnavailable: display(SessionNote(.help,"我无法控制此画面，请重试。"))
                        case .frameTimeout: display(SessionNote(.help,"我看不到更新后的画面。"))
                        default: break
                        }
                    }
                }
                // Keep stale commands blocked. Use the previously accepted
                // failure receipt without replaying input on a changed screen.
                if issue != .oldView { failedInputs += 1 }
                receipt["status"] = "failed"
                receipt["code"] = "execution_failed"
            }
            receipt["timestamp"] = Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)
            receipts[id] = receipt; results.append(receipt)
        }
        if !results.isEmpty {
            failure = .replyFailed
            let replyID = UUID().uuidString
            let reply: [String:Any] = ["type":"computer.command.results","event_id":replyID,"results":results,"held_modifiers":[String]()]
            let buffer = RTCDataBuffer(data:try JSONSerialization.data(withJSONObject:reply),isBinary:false)
            let sent = ProcessInfo.processInfo.systemUptime
            guard channel?.sendData(buffer) == true else { throw GlideError("无法确认命令。") }
            diagnostics.sentReply(id:replyID,at:sent)

        }
    }
}
