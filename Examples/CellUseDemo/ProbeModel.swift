// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import DeviceHubClient
import DeviceHubCore
import DeviceHubDiagnostics
import DeviceHubLive
import DeviceHubMedia
import DeviceHubPersistence
import DeviceHubTransport
import Foundation
import Observation
import PhoneProbeCore
import CellUse
import UIKit
import UserNotifications
import Vision


/// External loopback (Shadowrocket/LocalDevVPN) replaces the embedded
/// packet-tunnel extension so a free Apple ID can sign the app: no Network
/// Extension entitlement is requested and this type never starts a VPN.
/// `connect` only verifies, via the existing VPNRouteCheck, that traffic to
/// the loopback peer (10.7.0.1) already routes through a utun interface --
/// the same check RoutedNativeClient applies before pairing/session traffic.
@MainActor
final class ExternalLoopbackConnection {
    enum Status { case connected, disconnected }
    enum Failure: Error { case loopbackUnavailable }
    private(set) var status: Status = .disconnected

    func connect(peer: String) async throws {
        guard let route = try? ConnectionRoute(mode: .localVPN, peer: peer) else {
            status = .disconnected
            throw Failure.loopbackUnavailable
        }
        // Give a just-enabled external VPN a few seconds to install its route.
        for attempt in 0..<20 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(250)) }
            if VPNRouteCheck.status(for: route) == .tunnel {
                status = .connected
                return
            }
        }
        status = .disconnected
        throw Failure.loopbackUnavailable
    }

    /// Only forgets the verified state; the external VPN stays under the
    /// user's control and is never stopped by this app.
    func disconnect() { status = .disconnected }
}

@MainActor @Observable
final class ProbeModel {
    @ObservationIgnored let localConnection = ExternalLoopbackConnection()
    private(set) var advertising = false
    private(set) var pairedNow = false
    private(set) var justPairedDevice: DeviceSummary?
    var phoneReady: Bool {
        guard canArmControlDemo, let frame = latestFrame else { return false }
        guard let g = frame.glideGeometry else { return false }
        return FrameSample(bits:skydive_frame_sample()).matches(g)
    }
    private(set) var evidence = ProbeEvidence()
    private(set) var devices: [DeviceSummary] = []
    private(set) var message = "正在准备原生运行时…"
    private(set) var pairingCode: String?
    private(set) var challenge = ProbeModel.newChallenge()
    private(set) var pairing = false
    private(set) var connecting = false
    private(set) var closing = false
    private(set) var testing = false
    private(set) var inputReady = false
    private(set) var inputRevision: UInt64 = 0
    private(set) var initialized = false
    private(set) var backgrounded = false
    @ObservationIgnored private(set) var previousFrameTime = Date.distantPast
    @ObservationIgnored var liveFrameSignal: AsyncStream<Void>.Continuation?
    private(set) var latestFrame: RemoteDisplayFrame?
    private(set) var receivedFrameCount = 0
    private(set) var lastSelfTapBlocker: String?
    private(set) var targetVisibleAtLastAttempt: Bool?
    private(set) var targetGeometryStatus: ProbeTargetGeometry.Status?
    private(set) var lastFailure: DeviceHubError?
    private(set) var notificationsAvailable = false
    private(set) var discoveryActive = false
    private(set) var discoveryMessage = "发现尚未开始。"
    private(set) var discoveryStarts = 0
    private(set) var discoverySnapshots = 0
    private(set) var discoveryEndReason: AvailabilityObserver<[DeviceSummary]>.EndReason?
    private(set) var transportEvents: [TransportEvent] = []
    private(set) var mediaFailures: [MediaFailureProbe.Event] = []
    private(set) var decoderConfigurations: [MediaFailureProbe.DecoderConfiguration] = []
    private(set) var backgroundSample: RemoteDisplayFrame?
    private(set) var backgroundFrameTimings: [Double] = []
    private(set) var backgroundSampleDelay: Double?
    private(set) var lifecycleEvents: [LifecycleEvent] = []
    let continuedWork = ContinuedWork.shared
    private(set) var extendedRun = false
    private(set) var calculator = CalculatorEvidence()
    struct CalculatorEvidence: Encodable {
        var status = "notArmed"
        var matchingZeroFrames = 0
        var commandSubmitted = false
        var resultVerified = false
        var commandDelay: Double?
        var verificationDelay: Double?
        var recognition: CalculatorOCR.Diagnostics?
        var recognitionDurationSeconds: Double?
        var staleRecognitionFrames = 0
        var recognitionErrorStage: String?
        var recognitionErrorCode: Int?
    }
    private(set) var selectedTap = SelectedTapEvidence()
    private(set) var selectedReference: RemoteDisplayFrame?
    private(set) var selectedPoint: CGPoint?
    private(set) var selectedResult: RemoteDisplayFrame?
    @ObservationIgnored private var selectedSignature: ScreenMatch.Signature?
    @ObservationIgnored private var selectedGate = SelectedTapGate()
    @ObservationIgnored private var selectedAcceptedAt: Date?
    @ObservationIgnored private var selectedBackgroundEntry: Double?
    struct SelectedTapEvidence: Encodable {
        var status = "captureCalculatorFirst"
        var targetSelected = false
        var armed = false
        var matchingFrames = 0
        var comparison: ScreenMatch.Comparison?
        var commandAttempted = false
        var commandAccepted = false
        var minimumBackgroundSeconds: Double?
        var commandBackgroundSeconds: Double?
        var afterImageBackgroundSeconds: Double?
        var afterImageReceived = false
        var afterImageChanged = false
        var userConfirmedZeroToSeven = false
        let verificationMethod = "userSelectedTargetAndVisualComparison"
    }
    struct SequenceActionEvidence: Encodable {
        let step: Int
        var freshFramesBeforeCommand = 0
        var commandAttempted = false
        var commandAccepted = false
        var commandBackgroundSeconds: Double?
        var acceptedBackgroundSeconds: Double?
        var afterImageBackgroundSeconds: Double?
    }
    struct SequenceEvidence: Encodable {
        var status = "notArmed"
        var consecutiveFreshFrames = 0
        var intermediateImageReceived = false
        var finalImageReceived = false
        var userConfirmedZeroSevenSeventySeven = false
        var stopReason: String?
        var actions = [SequenceActionEvidence(step: 1), SequenceActionEvidence(step: 2)]
        let minimumBackgroundSeconds = 3
        let mode = "transportOnly"
        let verificationMethod = "orderedAcknowledgedTapsWithFreshFramesAndUserConfirmed77"
    }
    private(set) var sequence = SequenceEvidence()
    private(set) var sequenceIntermediate: RemoteDisplayFrame?
    private(set) var sequenceResult: RemoteDisplayFrame?
    @ObservationIgnored private var sequenceGate = SelectedSequenceGate(mode: .transportOnly)
    @ObservationIgnored private var sequenceAcceptedAt: Date?
    @ObservationIgnored private var sequenceBackgroundEntry: Double?

    private(set) var agentRun: OnDeviceAgentRun?
    var canArmAgentDemo: Bool { agentRun == nil && canArmSelectedTap }
    var agentHint: String {
        if let agentRun {
            if agentRun.demo != "calculator" {
                return agentRun.active ? (agentRun.demo == "swipe" ? "已就绪。现在竖屏打开「设置」主列表，20 秒内不要触碰。" : "已就绪。打开一个空白备忘录草稿，保持光标激活并使用英文（美国）键盘，20 秒内不要触碰。") : "查看下方控制结果，重新连接以进行另一项测试。"
            }
            return agentRun.active ? (extendedRun ? "已就绪。现在打开显示为 0 的计算器，110 秒内不要触碰；首次决策将在 60 秒后进行。" : "已就绪。现在打开显示为 0 的计算器，25 秒内不要触碰。") : "查看下方运行器结果，重新连接以开始新运行。"
        }
        if selectedPoint == nil { return "先捕获显示为 0 的计算器画面，并选择 7 键。" }
        if extendedRun && (!continuedWork.running || ProcessInfo.processInfo.systemUptime - runStartedAt > 25) {
            return "开始一次新的延长运行，并在 25 秒内就绪。"
        }
        if !hasSession || evidence.ended { return "目标已保存。重新连接后让智能体演示就绪。" }
        if !inputReady { return "正在等待输入就绪。" }
        return "智能体演示已准备好：点按、等待、点按、完成。就绪后打开显示为 0 的计算器。"
    }
    func armAgentDemo() {
        guard canArmAgentDemo, let session, let point = selectedPoint else { message = agentHint; return }
        if extendedRun && !continuedWork.requireAgentRun() { message = "延长任务已不再运行，请开始新运行。"; return }
        let agent = ScriptedPhoneAgent(actions: [.tap(x: point.x, y: point.y), .wait(seconds: 1),
                                                .tap(x: point.x, y: point.y), .finish])
        armRuntime(session: session, agent: agent, provider: "ScriptedPhoneAgent.tapWaitTapFinish", demo: "calculator")
    }
    var canArmControlDemo: Bool {
        !extendedRun && agentRun == nil && hasSession && inputReady && !backgrounded && !evidence.ended &&
        !selectedGate.attempted && !selectedGate.armed && sequenceGate.stage == .idle
    }
    var glideStatus = ""
    func armGlide(goal: String, key: String?) {
        guard canArmControlDemo, let session else { return }
        let agent: any PhoneAgent
        if let key {
            agent = GlideAgent(key: key, goal: goal) { [weak self] message in
                await self?.setGlideStatus(message)
            }
        } else if let name = LabelAgent.label(goal) {
            agent = LabelAgent(target: name)
        } else if let action = GlideCommand.local(goal) {
            agent = ScriptedPhoneAgent(actions: [action, .finish])
        } else { return }
        armRuntime(session: session, agent: agent, provider: key == nil ? "本地" : "OpenAI", demo: "Glide")
        message = "现在切换到目标应用，返回 Skydive 可取消。"
        glideStatus = ""
    }
    private func setGlideStatus(_ text: String) { glideStatus = text }
    func armControlDemo(_ demo: String) {
        guard canArmControlDemo, let session, ["swipe", "text"].contains(demo) else { return }
        let action: PhoneAction = demo == "swipe"
            ? .swipe(fromX: 0.5, fromY: 0.75, toX: 0.5, toY: 0.3, duration: 0.6)
            : .typeText("Phone harness test 20")
        armRuntime(session: session, agent: ScriptedPhoneAgent(actions: [action, .finish]),
                   provider: "ScriptedPhoneAgent." + demo, demo: demo)
    }
    private func armRuntime(session: DeviceSession, agent: any PhoneAgent, provider: String, demo: String) {
        let generation = evidence.generation
        agentRun = OnDeviceAgentRun(runID: generation, session: session, agent: agent, providerName: provider, extended: extendedRun, demo: demo) { [weak self] in
            Task { @MainActor in
                guard let self, self.evidence.generation == generation else { return }
                if self.extendedRun, self.continuedWork.running, let result = self.agentRun?.report.runner {
                    let completed = result.status == .completed
                    self.continuedWork.updateAgentProgress(resolvedDecisions: result.observations.filter { $0.resolvedSeconds != nil }.count, completed: completed)
                    if completed && !self.continuedWork.agentWorkComplete {
                        self.message = "智能体操作已完成，正在完成剩余的捕获证据。"
                        return
                    }
                    self.continuedWork.finish(success: completed)
                }
                await self.closeSession(generation: generation)
                self.message = "智能体运行器已结束。请查看结果和「查看报告」。"
            }
        }
        message = agentHint
    }

    var canArmSequence: Bool { !extendedRun && canArmSelectedTap }
    var sequenceHint: String {
        if selectedPoint == nil { return "捕获显示为 0 的计算器画面，然后在图像中选择 7 的中心。" }
        if sequenceGate.active { return "已就绪。现在打开显示为 0 的计算器，15 秒内不要触碰。" }
        if sequenceGate.stage == .complete { return "查看两张结果图，确认你是否依次看到了 0、7、77。" }
        if sequenceGate.stage == .stopped { return "序列已停止：\(sequenceGate.stopReason ?? "未知")。重新连接后重试。" }
        if extendedRun { return "此快速测试使用普通「连接」。请停止、重试发现，然后连接。" }
        if !hasSession || evidence.ended { return "目标已保存。用普通「连接」重新连接后，让两次点按就绪。" }
        if !inputReady { return "正在等待输入就绪。" }
        return "让两次点按就绪，然后打开显示为 0 的计算器并停留 15 秒。两次点按之间会截图；截图内容不会阻止下一步操作。"
    }

    var selectedTapHint: String {
        if sequenceGate.active || sequenceGate.attemptedActions > 0 { return "本次运行的输入由两步测试占用，请查看下方结果。" }
        if selectedSignature == nil { return "捕获显示为 0 的计算器画面，然后使用下方的「在此图像中选择 7」。" }
        if selectedGate.attempted { return "本次运行已尝试过它的一次点按。请查看事后图像或开始新运行。" }
        if selectedGate.armed { return extendedRun ? "已就绪。现在打开显示为 0 的计算器，90 秒内不要触碰。" : "已就绪。打开显示为 0 的计算器并停留 15 秒。" }
        if !hasSession || evidence.ended { return "目标已保存。开始延长运行以进行 60 秒测试。" }
        if extendedRun && ProcessInfo.processInfo.systemUptime - runStartedAt > 25 {
            return "已来不及在本次运行的两分钟限制内就绪。请停止、重试发现，然后重新开始延长运行。"
        }
        if !inputReady { return "正在等待输入通道就绪。" }
        return extendedRun ? "现在就绪，然后打开显示为 0 的计算器并停留 90 秒。点按至少等待连续后台 60 秒。" : "目标已保存。选择上方的「延长运行」进行延迟测试，或在此就绪进行短测试。"
    }
    var canArmSelectedTap: Bool {
        agentRun == nil && hasSession && inputReady && !evidence.ended && !backgrounded && selectedSignature != nil && !selectedGate.attempted && !selectedGate.armed && sequenceGate.stage == .idle &&
        (!extendedRun || (continuedWork.running && ProcessInfo.processInfo.systemUptime - runStartedAt <= 25))
    }

    var routeMode: ConnectionRoute.Mode = .localVPN
    var vpnPeer = UserDefaults.standard.string(forKey:"probe.vpnPeer") ?? "10.7.0.1"
    private(set) var routeSnapshot = RouteDiagnostics.Snapshot(mode: .localVPN)
    private(set) var routeMessage = "请开启小火箭/LocalDevVPN 外部回环，并保持 Wi-Fi 开启以便发现设备。"
    private(set) var applyingRoute = false
    // Diagnostic capture is foreground-only. Never tear down a live voice
    // session, another active run or the user's external VPN or pairing.
    func endLocalCheck() async {
        guard !closing, !pairing, liveFrameSignal == nil, agentRun?.active != true,
              hasSession || connecting else { return }
        ControlTrace.shared.recordConnection("结束本地测试，正在断开截图和输入")
        await stop()
    }

    func prepareForMicrophoneTest() async throws {
        guard !pairing, !applyingRoute, liveFrameSignal == nil, agentRun?.active != true else {
            throw GlideReconnectError.busy
        }
        await endLocalCheck()
        for _ in 0..<20 where closing {
            try await Task.sleep(for:.milliseconds(100))
        }
        try Task.checkCancellation()
        guard !closing, !hasSession, !connecting, !pairing, liveFrameSignal == nil,
              agentRun?.active != true else { throw GlideReconnectError.busy }
    }

    struct TransportEvent: Encodable {
        let sequence: UInt64
        let timestamp: Date
        let stage: DiagnosticStage
        let kind: DiagnosticEventKind
        let failureCode: DiagnosticFailureCode?
    }

    struct LifecycleEvent: Encodable {
        enum Kind: String, Encodable {
            case enteredBackground, enteredForeground, backgroundLeaseStarted
            case firstBackgroundFrame, sessionFailed, sessionEnded, backgroundLeaseExpired
        }
        let kind: Kind
        let elapsedSeconds: Double
        let backgrounded: Bool
        let receivedFrames: Int
        let backgroundSecondsRemaining: Double?
    }

    @ObservationIgnored private var client: DeviceHubClient?
    @ObservationIgnored private var diagnosticsRecorder: DiagnosticRecorder?
    @ObservationIgnored private var routeDiagnostics: RouteDiagnostics?
    @ObservationIgnored private let availability = AvailabilityObserver<[DeviceSummary]>()
    @ObservationIgnored private var discoveryStoppedByUser = false
    @ObservationIgnored private(set) var session: DeviceSession?
    @ObservationIgnored private var nativeGeneration: SessionGeneration?
    @ObservationIgnored private var runStartedAt = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var backgroundStartedAt: Double?
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var framesTask: Task<Void, Never>?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundLease: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var pendingTargetActivation = false
    @ObservationIgnored private var probeDeadline: Date?
    @ObservationIgnored private var calculatorSentAt: Date?
    @ObservationIgnored private var calculatorZeroLayout: CalculatorScreen?
    @ObservationIgnored private var calculatorArmed = false

    var hasSession: Bool { session != nil }
    var canStart: Bool { initialized && !pairing && !connecting && !closing && !hasSession && !applyingRoute && !continuedWork.pending }

    var canStartExtended: Bool {
        canStart || (initialized && hasSession && !extendedRun && !pairing && !connecting && !closing && !testing && !applyingRoute && !continuedWork.pending && selectedSignature != nil)
    }

    func startExtended(to device: DeviceSummary) {
        guard canStartExtended, !backgrounded else { return }
        if hasSession {
            let generation = evidence.generation
            closing = true
            Task {
                await closeSession(generation: generation)
                guard evidence.generation == generation, !discoveryStoppedByUser, !backgrounded else { return }
                startExtended(to: device)
            }
            return
        }
        continuedWork.submit(start: { [weak self] in
            guard let self, !self.backgrounded else {
                ContinuedWork.shared.finish(success: false)
                return
            }
            self.connect(to: device, extended: true)
        }, expire: { [weak self] in
            guard let self else { return }
            self.calculatorArmed = false
            self.calculator.status = "backgroundWorkExpired"
            self.agentRun?.cancel("backgroundWorkExpired", notify: false)
            Task { await self.stop() }
        })
    }

    func prepare() async {
        guard !initialized else { return }
        routeMode = .localVPN
        vpnPeer = UserDefaults.standard.string(forKey:"probe.vpnPeer") ?? "10.7.0.1"
        await configureClient()
    }

    private func configureClient() async {
        do {
            let route = try ConnectionRoute(mode: routeMode, peer: vpnPeer)
            let directory = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let diagnostics = try DeviceHubDiagnosticsRuntime.live(applicationSupportDirectory: directory)
            diagnosticsRecorder = diagnostics.recorder
            let routeRecorder = RouteDiagnostics(mode: route.mode)
            routeDiagnostics = routeRecorder
            // No system audio stream is requested. ChatGPT audio stays on WebRTC.
            let native = RoutedNativeClient.wrap(try NativeSessionClient.deviceHubLive(probeScreenshots: true),
                route: route, diagnostics: routeRecorder)
            let configuration = try DeviceHubTransportConfiguration(
                controllerDisplayName: "Skydive", controllerModel: "Mac17,7",
                remoteTargetPolicy: .authenticatedDevices)
            let persistence = PairingPersistenceClient.live(
                descriptor: .pairingVault(service: "\(Bundle.main.bundleIdentifier ?? "PhoneProbe").pairing"))
            client = DeviceHubClient.live(nativeSessions: native, configuration: configuration,
                diagnostics: diagnostics.recorder, pairingPersistence: persistence)
            devices = try await client!.pairedDevices()
            initialized = true
            ControlTrace.shared.add(devices.isEmpty ? "服务已初始化，无配对记录" : "服务已初始化，有配对记录")
            message = "请保持小火箭/LocalDevVPN 外部回环开启，已保存的配对将通过所选路由验证。"
            await refreshRouteDiagnostics()
            startDiscovery()
        } catch {
            ControlTrace.shared.add("控制服务初始化失败 · \(type(of:error))",failed:true)
            message = "无法准备连接，请检查设备 IP 和内置运行时。"
        }
    }

    func applyRoute() async {
        guard !pairing, !connecting, !closing, !hasSession, !applyingRoute else { return }
        guard (try? ConnectionRoute(mode: routeMode, peer: vpnPeer)) != nil else {
            routeMessage = "请输入 LocalDevVPN 的私有 IPv4 设备 IP，可选以 /32 结尾。"
            return
        }
        applyingRoute = true
        defer { applyingRoute = false }
        await availability.stop()
        client = nil
        initialized = false
        discoveryStarts = 0
        discoverySnapshots = 0
        transportEvents = []
        newRun()
        UserDefaults.standard.set(routeMode.rawValue, forKey: "probe.routeMode")
        UserDefaults.standard.set(vpnPeer, forKey: "probe.vpnPeer")
        await configureClient()
    }

    func refreshRouteDiagnostics() async {
        guard let routeDiagnostics else { return }
        let snapshot = await routeDiagnostics.snapshot()
        // An older client may still finish a verification while a route changes.
        guard self.routeDiagnostics === routeDiagnostics else { return }
        routeSnapshot = snapshot
        if snapshot.verificationSuccesses > 0 {
            routeMessage = "已通过此路由完成配对验证，连接以测试下一阶段。"
        } else if let event = snapshot.events.last, event.outcome == "failed" {
            routeMessage = "验证失败：\(event.code ?? "未知")，阶段 \(event.stage ?? "未知")。"
        } else {
            switch snapshot.path {
            case .direct: routeMessage = "已选择 Wi-Fi 直连路由用于对比。"
            case .tunnel: routeMessage = "已检测到 VPN 路由，正在等待配对验证…"
            case .localAddress: routeMessage = "那是接口地址。请使用 LocalDevVPN 的设备 IP，而不是隧道 IP。"
            case .otherInterface: routeMessage = "流量未走 VPN。请开启小火箭/LocalDevVPN 并检查设备 IP。"
            case .unavailable: routeMessage = "正在等待发现设备。请保持 Wi-Fi 和小火箭/LocalDevVPN 开启。"
            }
        }
    }

    func startPairing() {
        guard canStart, let client else { return }
        startDiscovery()
        newRun()
        pairedNow = false
        justPairedDevice = nil
        advertising = false
        pairing = true
        evidence.stage(.pairing, generation: evidence.generation)
        message = "打开这台 \(deviceLabel) 的「设置」→「隐私与安全性」→「开发者模式」，选择 Skydive。"
        let generation = evidence.generation
        pairingTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.evidence.generation == generation {
                    self.pairing = false
                    self.pairingCode = nil
                    self.endBackgroundLease()
                    self.clearPairingNotification()
                }
            }
            do {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                notificationsAvailable = settings.authorizationStatus == .authorized
                guard !Task.isCancelled else { return }
                for try await event in client.pair(PairingRequest()) {
                    guard !Task.isCancelled, evidence.generation == generation else { return }
                    switch event {
                    case .advertising:
                        advertising = true
                        message = "配对可被发现。请在这台 \(deviceLabel) 的「设置」中打开开发者模式。"
                    case .waitingForCodeEntry(let code):
                        // First event displays the fresh code before leaving the app.
                        // The second is the same challenge when Settings connects.
                        let repeated = pairingCode == code.displayValue
                        pairingCode = code.displayValue
                        if repeated && backgrounded { await showPairingNotification(code.displayValue) }
                    case .saving:
                        pairingCode = nil
                        message = "正在将配对保存到本应用的钥匙串…"
                        clearPairingNotification()
                    case .paired(let device):
                        ControlTrace.shared.add("配对完成")
                        pairedNow = true
                        justPairedDevice = device
                        // Keep current discovery results: pairedDevices() only
                        // returns saved records with unavailable reachability.
                        if !devices.contains(where: { $0.id == device.id }) {
                            devices.append(device)
                        }
                        message = "配对已保存。返回此处并连接这台 \(deviceLabel)。"
                    }
                }
            } catch {
                if !Task.isCancelled, evidence.generation == generation { fail(error) }
            }
        }
    }

    /// Discovery is owned by the model, not the view task or report sheet.
    func startDiscovery() {
        guard initialized, let client, !availability.isRunning else { return }
        discoveryStoppedByUser = false
        discoveryActive = true
        discoveryStarts += 1
        discoveryEndReason = nil
        discoveryMessage = "正在搜索已配对设备…"
        availability.start(source: { client.availability() }, onValue: { [weak self] snapshot in
            guard let self else { return }
            self.devices = snapshot
            self.discoverySnapshots += 1
            self.discoveryMessage = snapshot.contains(where: { $0.reachability == .reachable })
                ? "已配对设备可达。" : "正在搜索已配对设备…"
        }, onEnd: { [weak self] reason in
            guard let self else { return }
            self.discoveryActive = false
            self.discoveryEndReason = reason
            self.devices = self.devices.map { device in
                var copy = device
                copy.reachability = .unavailable
                return copy
            }
            self.discoveryMessage = reason == .cancelled
                ? "发现已取消。点「重试发现」重新开始。"
                : "发现已结束。点「查看报告」查看传输详情，或点「重试发现」。"
            Task { [weak self] in await self?.refreshDiagnostics() }
        })
    }

    func refreshDiagnostics() async {
        await refreshRouteDiagnostics()
        if let nativeGeneration {
            mediaFailures = MediaFailureProbe.shared.snapshot(generation: nativeGeneration)
            decoderConfigurations = MediaFailureProbe.shared.decoderConfigurations(generation: nativeGeneration)
        }
        guard let diagnosticsRecorder else { return }
        let snapshot = await diagnosticsRecorder.snapshot()
        // Export only typed event metadata, never recorder context, identifiers,
        // addresses, pairing material, or screen contents.
        transportEvents = snapshot.events.suffix(24).map {
            TransportEvent(sequence: $0.sequence, timestamp: $0.timestamp,
                stage: $0.stage, kind: $0.kind, failureCode: $0.fields.failureCode)
        }
    }

    func connect(to device: DeviceSummary, extended: Bool = false) {
        guard canStart, let client else { return }
        guard discoveryActive,
              devices.contains(where: { $0.id == device.id && $0.reachability == .reachable }) else {
            message = "正在等待设备发现。配对已保存，但尚未找到可达连接。"
            return
        }
        newRun()
        extendedRun = extended
        calculator.status = "manualSelectionMode"
        calculatorArmed = false
        skydive_reset_sample()
        ControlTrace.shared.recordConnection("已发现设备，正在连接")
        connecting = true
        let generation = evidence.generation
        evidence.stage(.locating, generation: generation)
        message = "正在连接所选已配对设备…"
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let opened = try await client.connect(device.id)
                guard !Task.isCancelled, evidence.generation == generation else {
                    await opened.disconnect()
                    return
                }
                session = opened
                ControlTrace.shared.recordConnection("本地设备会话已创建，等待 HID 与画面")
                nativeGeneration = SessionGeneration(rawValue: opened.id.rawValue)
                connecting = false
                evidence.connect(generation: generation)
                eventsTask = Task { [weak self] in
                    do {
                        for try await update in opened.events {
                            guard !Task.isCancelled, let self,
                                  self.evidence.generation == generation,
                                  update.generation.rawValue == opened.id.rawValue else { return }
                            self.handle(update.event, generation: generation)
                        }
                        if !Task.isCancelled, let self, self.evidence.generation == generation {
                            await self.closeSession(generation: generation)
                        }
                    } catch {
                        if !Task.isCancelled, let self, self.evidence.generation == generation {
                            self.fail(error)
                            await self.closeSession(generation: generation)
                        }
                    }
                }
                framesTask = Task { [weak self] in
                    for await frame in opened.frames {
                        guard !Task.isCancelled, let self,
                              self.evidence.generation == generation,
                              frame.metadata.generation.rawValue == opened.id.rawValue else { return }
                        self.previousFrameTime = self.latestFrame?.metadata.receivedAt ?? .distantPast
                        if self.latestFrame == nil { ControlTrace.shared.recordConnection("设备会话收到新截图") }
                        let changed = self.latestFrame?.captureGeometry != frame.captureGeometry
                        self.latestFrame = frame
                        self.receivedFrameCount += 1
                        if changed { ControlTrace.shared.sample(self) }
                        self.liveFrameSignal?.yield(())
                        // Voice sessions consume the latest image directly. Skip
                        // development-only sample collection and target probes.
                        if self.liveFrameSignal != nil { continue }
                        if self.backgrounded, !self.evidence.ended,
                           let startedAt = self.backgroundStartedAt {
                            let delay = ProcessInfo.processInfo.systemUptime - startedAt
                            self.backgroundFrameTimings.append(delay)
                            self.backgroundFrameTimings = Array(self.backgroundFrameTimings.suffix(45))
                            // Keep one recent image from beyond the app-switch transition.
                            // It is memory-only and never included in the exported report.
                            if delay >= 2 {
                                self.backgroundSample = frame
                                self.backgroundSampleDelay = delay
                            }
                        }
                        if self.backgrounded && self.evidence.framesReceivedInBackground == 0 {
                            self.recordLifecycle(.firstBackgroundFrame)
                        }
                        self.evidence.image(generation: generation, whileBackgrounded: self.backgrounded)
                        if self.backgrounded { self.agentRun?.receive(frame, inputReady: self.inputReady) }
                        if self.extendedRun, let result = self.agentRun?.report.runner {
                            self.continuedWork.updateAgentProgress(resolvedDecisions: result.observations.filter { $0.resolvedSeconds != nil }.count, completed: result.status == .completed)
                        }
                        await self.checkSequence(frame, generation: generation)
                        guard !Task.isCancelled, self.evidence.generation == generation else { return }
                        await self.checkSelectedTap(frame, generation: generation)
                        guard !Task.isCancelled, self.evidence.generation == generation else { return }
                        if self.extendedRun && self.continuedWork.receivedImage(selectedInputFinished:
                            self.sequenceGate.stage == .complete ||
                            (self.selectedTap.commandAccepted && self.selectedTap.afterImageReceived &&
                            (self.selectedTap.commandBackgroundSeconds ?? 0) >= 60)) {
                            self.continuedWork.finish(success: true)
                            await self.closeSession(generation: generation)
                            self.message = "延长任务已完成。请查看事后图像和「查看报告」；完成仍需你确认计算器结果。"
                            return
                        }
                    }
                }
            } catch {
                if !Task.isCancelled, evidence.generation == generation {
                    connecting = false
                    fail(error)
                    if extendedRun { continuedWork.finish(success: false) }
                }
            }
        }
    }

    func runSelfTap(target: ProbeTargetControl) {
        guard !testing else { return }
        lastSelfTapBlocker = nil
        let geometry = target.measure()
        targetGeometryStatus = geometry.status
        targetVisibleAtLastAttempt = geometry.status == .valid
        guard !backgrounded else {
            blockSelfTap("backgrounded", message: "测试前请返回 Skydive，未发送点按。")
            return
        }
        guard let session else {
            blockSelfTap("noSession", message: "请先连接这台 \(deviceLabel)，未发送点按。")
            return
        }
        guard inputReady else {
            blockSelfTap("inputNotReady", message: "输入通道未就绪，未发送点按。")
            return
        }
        guard let frame = latestFrame else {
            blockSelfTap("noFrame", message: "屏幕图像尚未到达，未发送点按。")
            return
        }
        guard frame.metadata.orientation == .portrait else {
            blockSelfTap("notPortrait", message: "捕获的画面不是竖屏。请竖直握持手机后重试。")
            return
        }
        guard let normalizedPoint = geometry.normalizedCenter else {
            switch geometry.status {
            case .unavailable, .invalidBounds:
                blockSelfTap("targetGeometryUnavailable", message: "无法测量目标的屏幕位置，未发送点按。")
            case .occluded:
                blockSelfTap("targetOccluded", message: "目标被其他视图遮挡或已隐藏，未发送点按。")
            case .clipped:
                blockSelfTap("targetOffscreen", message: "滚动到顶部让「测试目标」完全可见，然后使用其下方的「运行自点按」。")
            case .valid: break
            }
            return
        }
        guard ProbeChecks.isFresh(receivedAt: frame.metadata.receivedAt, now: Date()) else {
            blockSelfTap("staleFrame", message: "最新屏幕图像已过期，未发送点按。「查看报告」包含其年龄和帧数。")
            return
        }
        testing = true
        let generation = evidence.generation
        let expectedChallenge = challenge
        evidence.stage(.verifyingSelfScreen, generation: generation)
        message = "正在检查捕获画面中的随机标记，请勿触碰测试目标。"
        probeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.evidence.generation == generation {
                    self.testing = false
                    self.pendingTargetActivation = false
                    self.probeDeadline = nil
                }
            }
            do {
                let matches = try await Self.recognizeChallenge(frame, expected: expectedChallenge)
                guard !Task.isCancelled, evidence.generation == generation else { return }
                guard matches else {
                    blockSelfTap("markerNotFound", message: "捕获图像不包含本次运行的标记，未发送点按。")
                    return
                }
                guard !backgrounded, inputReady else {
                    blockSelfTap("readinessChanged", message: "验证期间应用或输入通道变得不可用，未发送点按。")
                    return
                }
                guard ProbeChecks.isFresh(receivedAt: frame.metadata.receivedAt, now: Date()) else {
                    blockSelfTap("frameExpiredDuringOCR", message: "标记验证期间屏幕图像已过期，未发送点按。")
                    return
                }
                let currentGeometry = target.measure()
                targetGeometryStatus = currentGeometry.status
                targetVisibleAtLastAttempt = currentGeometry.status == .valid
                guard currentGeometry == geometry else {
                    blockSelfTap("targetMovedDuringOCR", message: "验证期间目标已移动或变得不可用，未发送点按。")
                    return
                }
                evidence.verifySelfScreen(generation: generation)
                guard evidence.submitInput(generation: generation) else { return }
                let point = TargetPixelPoint(
                    x: Double(normalizedPoint.x) * Double(frame.image.width),
                    y: Double(normalizedPoint.y) * Double(frame.image.height))
                pendingTargetActivation = true
                probeDeadline = Date().addingTimeInterval(3)
                try await session.command(.tap(point))
                guard !Task.isCancelled, evidence.generation == generation else { return }
                try await Task.sleep(for: .seconds(2))
                if !evidence.targetActivated {
                    message = "输入已提交，但目标未激活，这不算通过。"
                }
            } catch {
                if !Task.isCancelled, evidence.generation == generation { fail(error) }
            }
        }
    }

    private func blockSelfTap(_ code: String, message: String) {
        lastSelfTapBlocker = code
        self.message = message
    }

    func testTargetActivated() {
        guard pendingTargetActivation, let deadline = probeDeadline, Date() <= deadline else {
            message = "手动按压目标。请使用「运行自点按」测试自动化连接。"
            return
        }
        pendingTargetActivation = false
        evidence.receiveTargetActivation(generation: evidence.generation)
        message = "已观察到提交点按后目标激活。同应用探针通过；跨应用控制尚未测试。"
    }

    func sceneChanged(isBackground: Bool, streamingAudio: Bool = false) {
        ControlTrace.shared.add(isBackground ? "切入后台" : "返回前台")
        let returnedFromBackground = backgrounded && !isBackground
        if backgrounded != isBackground {
            backgrounded = isBackground
            backgroundStartedAt = isBackground ? ProcessInfo.processInfo.systemUptime : nil
            recordLifecycle(isBackground ? .enteredBackground : .enteredForeground)
        }
        if isBackground, hasSession || pairing || connecting {
            if let started = backgroundStartedAt { agentRun?.beginBackground(at: started) }
            evidence.stage(.background, generation: evidence.generation)
            if !streamingAudio && (!extendedRun || !continuedWork.running) { beginBackgroundLease() }
        } else if !isBackground {
            if returnedFromBackground { agentRun?.cancel("returnedToForeground") }
            if returnedFromBackground { stopSequence("returnedToForegroundBeforeCompletion") }
            if returnedFromBackground, selectedGate.armed { disarmSelectedTap(status: "returnedBeforeTap") }
            if calculator.commandSubmitted && !calculator.resultVerified { calculator.status = "returnedBeforeVerification" }
            endBackgroundLease()
            if !discoveryStoppedByUser { startDiscovery() }
        }
    }

    func stop() async {
        agentRun?.cancel("stoppedByUser", notify: false)
        stopSequence("stoppedByUser")
        disarmSelectedTap(status: "stopped")
        calculatorArmed = false
        continuedWork.finish(success: false)
        closing = true
        discoveryStoppedByUser = true
        await availability.stop()
        let generation = evidence.generation
        pairingTask?.cancel()
        connectTask?.cancel()
        probeTask?.cancel()
        eventsTask?.cancel()
        framesTask?.cancel()
        pairing = false
        connecting = false
        testing = false
        pendingTargetActivation = false
        pairingCode = nil
        clearPairingNotification()
        evidence.finish(generation: generation, cancelled: true)
        await closeSession(generation: generation)
        message = "已停止。保存的证据仅描述实际观察到的阶段。"
    }

    var report: String {
        struct Report: Encodable {
            let schema = 20
            let build = "20"
            let runtime = "device-hub-ios@1fcdfb0a6799b62f05625d0cbb359bec57256b94+probe-png-input-v2"
            let observationMode = "pngWithTapInput"
            let extendedRun: Bool
            let continuedWork: ContinuedWork.Snapshot
            let calculator: CalculatorEvidence
            let selectedTap: SelectedTapEvidence
            let sequence: SequenceEvidence
            let agentRun: OnDeviceAgentRun.Report?
            let backgroundObservationBeyond60Seconds: Bool
            let osVersion: String
            let evidence: ProbeEvidence
            let failure: DeviceHubError?
            let discoveryActive: Bool
            let discoveryStarts: Int
            let discoverySnapshots: Int
            let discoveryEndReason: AvailabilityObserver<[DeviceSummary]>.EndReason?
            let backgrounded: Bool
            let initialized: Bool
            let transportEvents: [TransportEvent]
            let mediaFailures: [MediaFailureProbe.Event]
            let backgroundFrameTimings: [Double]
            let backgroundSampleDelay: Double?
            let decoderConfigurations: [MediaFailureProbe.DecoderConfiguration]
            let lifecycleEvents: [LifecycleEvent]
            let route: RouteDiagnostics.Snapshot
            let pairedDeviceCount: Int
            let reachableDeviceCount: Int
            let inputReady: Bool
            let receivedFrameCount: Int
            let latestFrameAgeSeconds: Double?
            let latestFrameOrientation: ScreenOrientation?
            let lastSelfTapBlocker: String?
            let targetVisibleAtLastAttempt: Bool?
            let targetGeometryStatus: ProbeTargetGeometry.Status?
            let latestFrameKind: ScreenMetadata.Kind?
            let crossAppControlTested: Bool
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload = Report(extendedRun: extendedRun, continuedWork: continuedWork.snapshot,
            calculator: calculator, selectedTap: selectedTap, sequence: sequence, agentRun: agentRun?.report, backgroundObservationBeyond60Seconds: backgroundFrameTimings.contains { $0 >= 60 },
            osVersion: UIDevice.current.systemVersion, evidence: evidence, failure: lastFailure,
            discoveryActive: discoveryActive, discoveryStarts: discoveryStarts,
            discoverySnapshots: discoverySnapshots, discoveryEndReason: discoveryEndReason,
            backgrounded: backgrounded, initialized: initialized, transportEvents: transportEvents,
            mediaFailures: mediaFailures, backgroundFrameTimings: backgroundFrameTimings,
            backgroundSampleDelay: backgroundSampleDelay,
            decoderConfigurations: decoderConfigurations, lifecycleEvents: lifecycleEvents,
            route: routeSnapshot,
            pairedDeviceCount: devices.count,
            reachableDeviceCount: devices.filter { $0.reachability == .reachable }.count,
            inputReady: inputReady, receivedFrameCount: receivedFrameCount,
            latestFrameAgeSeconds: latestFrame.map { Date().timeIntervalSince($0.metadata.receivedAt) },
            latestFrameOrientation: latestFrame?.metadata.orientation,
            lastSelfTapBlocker: lastSelfTapBlocker,
            targetVisibleAtLastAttempt: targetVisibleAtLastAttempt,
            targetGeometryStatus: targetGeometryStatus, latestFrameKind: latestFrame?.metadata.kind,
            crossAppControlTested: (agentRun?.report.runner.inputs.isEmpty == false) || sequence.actions.contains(where: { $0.commandAttempted }) || selectedTap.commandAttempted || calculator.commandSubmitted)
        return (try? String(decoding: encoder.encode(payload), as: UTF8.self)) ?? "报告编码失败"
    }

    private func newRun() {
        agentRun?.cancel("replacedByNewRun", notify: false)
        agentRun = nil
        evidence = ProbeEvidence()
        runStartedAt = ProcessInfo.processInfo.systemUptime
        nativeGeneration = nil
        mediaFailures = []
        decoderConfigurations = []
        lifecycleEvents = []
        latestFrame = nil
        backgroundSample = nil
        backgroundSampleDelay = nil
        backgroundFrameTimings = []
        backgroundStartedAt = nil
        receivedFrameCount = 0
        calculator = CalculatorEvidence()
        sequence = SequenceEvidence()
        sequenceGate = SelectedSequenceGate(mode: .transportOnly)
        sequenceAcceptedAt = nil
        sequenceBackgroundEntry = nil
        sequenceIntermediate = nil
        sequenceResult = nil
        selectedTap = SelectedTapEvidence()
        selectedTap.targetSelected = selectedSignature != nil
        selectedGate = SelectedTapGate()
        selectedAcceptedAt = nil
        selectedBackgroundEntry = nil
        selectedResult = nil
        calculatorSentAt = nil
        calculatorZeroLayout = nil
        calculatorArmed = false
        lastSelfTapBlocker = nil
        targetVisibleAtLastAttempt = nil
        targetGeometryStatus = nil
        inputReady = false
        lastFailure = nil
        challenge = Self.newChallenge()
    }

    private func handle(_ event: DeviceSessionEvent, generation: UUID) {
        switch event {
        case .phaseChanged(let phase):
            evidence.stage(ProbeEvidence.Stage(rawValue: phase.rawValue) ?? .locating, generation: generation)
            if message != phase.title {
                ControlTrace.shared.add("设备连接阶段 · " + phase.title)
            }
            message = phase.title
        case .hidReadinessChanged(let readiness):
            inputReady = readiness == .ready
            ControlTrace.shared.add(inputReady ? "触控通道就绪" : "触控通道未就绪")
            ControlTrace.shared.sample(self)
            if readiness == .unavailable {
                inputRevision &+= 1
                latestFrame = nil
                previousFrameTime = .distantPast
                liveFrameSignal?.yield(())
            }
            agentRun?.updateInputReadiness(inputReady)
        case .ended(let error):
            agentRun?.cancel("sessionEnded", notify: false)
            stopSequence("sessionEndedBeforeCompletion")
            if selectedGate.armed { disarmSelectedTap(status: "sessionEndedBeforeTap") }
            if extendedRun && continuedWork.running { continuedWork.finish(success: false) }
            if let error { fail(error) }
            else if !evidence.backgroundLeaseExpired {
                message = "截图实验已结束。请查看后台样本和「查看报告」。"
            }
            evidence.finish(generation: generation, cancelled: false)
            inputReady = false
        default: break
        }
    }

    private func fail(_ error: Error) {
        recordLifecycle(.sessionFailed)
        lastFailure = error as? DeviceHubError
        ControlTrace.shared.sample(self,failure:lastFailure.map { String(describing:$0) } ?? "服务连接异常")
        ControlTrace.shared.recordConnection("本地服务 · " + (lastFailure.map { String(describing:$0) } ?? "unknown"),failed:true)
        evidence.stage(.failed, generation: evidence.generation)
        if let error = lastFailure {
            if case .decoderFailed = error {
                message = "屏幕流已停止。打开「查看报告」查看媒体故障详情，然后重新连接重试。"
            } else {
                message = "\(error.userFacing.title). \(error.userFacing.message)"
            }
        } else {
            message = "探针在此阶段失败，不假定已完成。"
        }
    }

    private func closeSession(generation: UUID) async {
        guard evidence.generation == generation else { return }
        agentRun?.cancel("sessionEnded", notify: false)
        stopSequence("sessionEndedBeforeCompletion")
        if selectedGate.armed { disarmSelectedTap(status: "sessionEndedBeforeTap") }
        recordLifecycle(.sessionEnded)
        if extendedRun && (continuedWork.running || continuedWork.pending) { continuedWork.finish(success: false) }
        closing = true
        inputReady = false
        let oldSession = session
        session = nil
        framesTask?.cancel()
        endBackgroundLease()
        if let oldSession {
            await oldSession.disconnect()
            ControlTrace.shared.add("本地设备会话已执行断开")
        }
        // Avoid changing a new run while old transport teardown was awaiting.
        if evidence.generation == generation {
            evidence.finish(generation: generation, cancelled: false)
            closing = false
        }
    }

    private func beginBackgroundLease() {
        guard backgroundLease == .invalid else { return }
        let generation = evidence.generation
        backgroundLease = UIApplication.shared.beginBackgroundTask(withName: "PhoneProbe") { [weak self] in
            Task { @MainActor in
                guard let self, self.evidence.generation == generation else { return }
                self.recordLifecycle(.backgroundLeaseExpired)
                self.evidence.expireBackgroundLease(generation: generation)
                self.pairingTask?.cancel()
                self.connectTask?.cancel()
                self.probeTask?.cancel()
                self.eventsTask?.cancel()
                self.framesTask?.cancel()
                self.endBackgroundLease()
                await self.closeSession(generation: generation)
                self.message = "iOS 已结束后台许可，持久执行尚未建立。"
            }
        }
        recordLifecycle(.backgroundLeaseStarted)
    }

    private func recordLifecycle(_ kind: LifecycleEvent.Kind) {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        lifecycleEvents.append(LifecycleEvent(kind: kind,
            elapsedSeconds: ProcessInfo.processInfo.systemUptime - runStartedAt,
            backgrounded: backgrounded, receivedFrames: receivedFrameCount,
            backgroundSecondsRemaining: remaining.isFinite && remaining >= 0 && remaining < 86400
                ? remaining : nil))
        lifecycleEvents = Array(lifecycleEvents.suffix(24))
    }

    private func endBackgroundLease() {
        guard backgroundLease != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundLease)
        backgroundLease = .invalid
    }

    private func showPairingNotification(_ code: String) async {
        guard notificationsAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = "Skydive 配对码"
        content.body = code
        let request = UNNotificationRequest(identifier: "phone-probe-pairing", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    private func clearPairingNotification() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["phone-probe-pairing"])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["phone-probe-pairing"])
    }

    private static func newChallenge() -> String {
        "PROBE" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
    }

    nonisolated private static func recognizeChallenge(_ frame: RemoteDisplayFrame, expected: String) async throws -> Bool {
        try await Task.detached {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: frame.image).perform([request])
            let observations = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return ProbeChecks.containsChallenge(observations, challenge: expected)
        }.value
    }

    func selectTarget(frame: RemoteDisplayFrame, x: Double, y: Double) {
        guard !backgrounded, agentRun == nil, !sequenceGate.active, frame.metadata.orientation == .portrait,
              x.isFinite, y.isFinite, (0.03...0.75).contains(x), (0.42...0.90).contains(y),
              let signature = ScreenMatch.signature(frame.image),
              ScreenMatch.compare(signature, signature).matches else {
            message = "在清晰的竖屏计算器图像中选择 7 的中心。"
            return
        }
        disarmSelectedTap(status: "targetSelected")
        selectedReference = frame
        selectedPoint = CGPoint(x: x, y: y)
        selectedSignature = signature
        selectedTap.targetSelected = true
        message = "目标已保存。让两次点按就绪，然后打开显示为 0 的计算器并停留 15 秒。"
    }

    func armSelectedTap() {
        guard canArmSelectedTap else { message = selectedTapHint; return }
        let timing: SelectedTapGate.Timing = extendedRun ? .after60Seconds : .immediate
        if extendedRun && !continuedWork.requireSelectedInput() { message = "延长任务已不再运行，请开始新运行。"; return }
        guard selectedGate.arm(generation: evidence.generation, timing: timing) else { return }
        selectedTap.minimumBackgroundSeconds = timing.earliest
        selectedTap.armed = true
        selectedTap.matchingFrames = 0
        selectedTap.status = "armedReturnToCalculator"
        message = extendedRun ? "已就绪，将在后台 60 秒后点按一次。现在打开显示为 0 的计算器，90 秒内不要触碰。" : "已就绪，将点按一次。打开同一显示为 0 的计算器画面，15 秒内不要触碰。"
    }

    func confirmSelectedResult() {
        guard selectedTap.commandAccepted, selectedTap.afterImageReceived else { return }
        selectedTap.userConfirmedZeroToSeven = true
        selectedTap.status = "userConfirmedZeroToSeven"
    }

    private func disarmSelectedTap(status: String) {
        selectedGate.disarm()
        selectedTap.armed = false
        if !selectedTap.commandAttempted { selectedTap.status = status }
    }

    private func checkSelectedTap(_ frame: RemoteDisplayFrame, generation: UUID) async {
        guard sequenceGate.stage == .idle, backgrounded, !evidence.ended, (!extendedRun || continuedWork.running),
              generation == evidence.generation, let reference = selectedSignature,
              let point = selectedPoint, let began = backgroundStartedAt else { return }
        let fresh = ProbeChecks.isFresh(receivedAt: frame.metadata.receivedAt, now: Date())
        let portrait = frame.metadata.orientation == .portrait
        if selectedTap.commandAttempted {
            if selectedTap.commandAccepted, !selectedTap.afterImageReceived, selectedBackgroundEntry == began,
               fresh, portrait, let accepted = selectedAcceptedAt,
               frame.metadata.receivedAt.timeIntervalSince(accepted) >= 1 {
                selectedResult = frame
                selectedTap.afterImageReceived = true
                selectedTap.afterImageBackgroundSeconds = ProcessInfo.processInfo.systemUptime - began
                if let image = ScreenMatch.signature(frame.image) {
                    selectedTap.afterImageChanged = !ScreenMatch.compare(reference, image).matches
                }
                if !selectedTap.userConfirmedZeroToSeven { selectedTap.status = "inspectAfterImage" }
            }
            return
        }
        guard selectedGate.armed else { return }
        let delay = ProcessInfo.processInfo.systemUptime - began
        if delay > selectedGate.timing.deadline {
            disarmSelectedTap(status: "matchingScreenTimedOut")
            if extendedRun { await closeSession(generation: generation) }
            return
        }
        let comparison = ScreenMatch.signature(frame.image).map { ScreenMatch.compare(reference, $0) }
        selectedTap.comparison = comparison
        let eligible = fresh && portrait && inputReady
        let submit = selectedGate.observe(generation: generation, eligible: eligible, matches: comparison?.matches == true, backgroundSeconds: delay)
        selectedTap.matchingFrames = selectedGate.matchingFrames
        selectedTap.status = delay < selectedGate.timing.earliest ? "waitingForMinimumBackgroundTime" :
            (eligible ? (comparison?.matches == true ? "matchingReference" : "screenDoesNotMatchReference") : "waitingForFreshInputReadyFrame")
        guard submit, let session else { return }
        // Mark the attempt before awaiting transport; never retry uncertain delivery.
        selectedTap.armed = false
        selectedTap.commandAttempted = true
        selectedTap.commandBackgroundSeconds = ProcessInfo.processInfo.systemUptime - began
        selectedTap.status = "sendingSelectedTap"
        selectedBackgroundEntry = began
        do {
            try await session.command(.tap(TargetPixelPoint(x: point.x * Double(frame.image.width),
                                                           y: point.y * Double(frame.image.height))))
            guard !Task.isCancelled, evidence.generation == generation else { return }
            selectedAcceptedAt = Date()
            selectedTap.commandAccepted = true
            selectedTap.status = "tapAcceptedAwaitingImage"
        } catch {
            if evidence.generation == generation { selectedTap.status = "commandFailedNoRetry" }
        }
    }

    func armSequence() {
        guard canArmSequence else { message = sequenceHint; return }
        guard sequenceGate.arm(generation: evidence.generation) else { return }
        syncSequence()
        message = "已就绪，将在所选 7 键上点按两次。现在打开显示为 0 的计算器，15 秒内不要触碰。"
    }

    func confirmSequenceResult() {
        guard sequenceGate.stage == .complete, sequence.finalImageReceived,
              sequence.actions.allSatisfy({ $0.commandAccepted }), sequence.intermediateImageReceived else { return }
        sequence.userConfirmedZeroSevenSeventySeven = true
        sequence.status = "userConfirmedZeroSevenSeventySeven"
    }

    private func syncSequence() {
        if !sequence.userConfirmedZeroSevenSeventySeven { sequence.status = sequenceGate.stage.rawValue }
        sequence.consecutiveFreshFrames = sequenceGate.matchingFrames
        sequence.stopReason = sequenceGate.stopReason
    }

    private func stopSequence(_ reason: String) {
        guard sequenceGate.active else { return }
        sequenceGate.stop(reason)
        syncSequence()
    }

    private func checkSequence(_ frame: RemoteDisplayFrame, generation: UUID) async {
        guard sequenceGate.active, backgrounded, !evidence.ended, !extendedRun,
              generation == evidence.generation, let reference = selectedReference,
              let point = selectedPoint, let began = backgroundStartedAt else { return }
        if let entry = sequenceBackgroundEntry, entry != began { stopSequence("backgroundVisitChanged"); return }
        sequenceBackgroundEntry = began
        let now = Date()
        let delay = ProcessInfo.processInfo.systemUptime - began
        let decision = sequenceGate.observe(generation: generation, backgroundSeconds: delay,
            frameTimestamp: frame.metadata.receivedAt.timeIntervalSinceReferenceDate,
            eligible: ProbeChecks.isFresh(receivedAt: frame.metadata.receivedAt, now: now) &&
                frame.metadata.orientation == .portrait && inputReady &&
                frame.image.width == reference.image.width && frame.image.height == reference.image.height,
            afterAcceptance: sequenceAcceptedAt.map { frame.metadata.receivedAt.timeIntervalSince($0) >= 1 } ?? false,
            matchesZero: false, matchesSeven: false)
        syncSequence()
        if sequenceGate.stage == .stopped {
            await closeSession(generation: generation)
            return
        }
        switch decision {
        case .none: return
        case .captureFinalImage:
            sequenceResult = frame
            sequence.finalImageReceived = true
            sequence.actions[1].afterImageBackgroundSeconds = delay
            await closeSession(generation: generation)
            message = "两次点按已被接受，两张事后图像均已捕获。请查看并确认计算器是否达到 77。"
        case .tap(let step):
            guard let session else { stopSequence("sessionUnavailable"); return }
            if step == 2 {
                sequenceIntermediate = frame
                sequence.intermediateImageReceived = true
                sequence.actions[0].afterImageBackgroundSeconds = delay
            }
            let index = step - 1
            sequence.actions[index].freshFramesBeforeCommand = sequenceGate.matchingFrames
            sequence.actions[index].commandAttempted = true
            sequence.actions[index].commandBackgroundSeconds = ProcessInfo.processInfo.systemUptime - began
            do {
                try await session.command(.tap(TargetPixelPoint(x: point.x * Double(frame.image.width),
                                                               y: point.y * Double(frame.image.height))))
                guard !Task.isCancelled, evidence.generation == generation else { return }
                let acceptedDelay = ProcessInfo.processInfo.systemUptime - began
                sequence.actions[index].commandAccepted = true
                sequence.actions[index].acceptedBackgroundSeconds = acceptedDelay
                sequenceAcceptedAt = Date()
                if !backgrounded || backgroundStartedAt != began { stopSequence("returnedDuringDelivery") }
                sequenceGate.acknowledge(generation: generation, step: step, accepted: true, backgroundSeconds: acceptedDelay)
            } catch {
                guard evidence.generation == generation else { return }
                sequenceGate.acknowledge(generation: generation, step: step, accepted: false,
                                         backgroundSeconds: ProcessInfo.processInfo.systemUptime - began)
            }
            syncSequence()
            if sequenceGate.stage == .stopped { await closeSession(generation: generation) }
        }
    }

    private func checkCalculator(_ frame: RemoteDisplayFrame, generation: UUID) async {
        guard calculatorArmed, (!extendedRun || continuedWork.running),
              backgrounded, inputReady, !evidence.ended,
              !calculator.resultVerified, let began = backgroundStartedAt,
              ProcessInfo.processInfo.systemUptime - began >= 3,
              frame.metadata.orientation == .portrait else { return }
        if let sent = calculatorSentAt, Date().timeIntervalSince(sent) > 12 {
            calculator.status = "resultNotVerified"
            return
        }
        do {
            let recognitionStarted = ProcessInfo.processInfo.systemUptime
            let reading = try await Task.detached {
                try CalculatorOCR.read(frame.image)
            }.value
            guard !Task.isCancelled, evidence.generation == generation, backgrounded,
                  calculatorArmed, (!extendedRun || continuedWork.running), !evidence.ended, inputReady else { return }
            calculator.recognition = reading.diagnostics
            calculator.recognitionDurationSeconds = ProcessInfo.processInfo.systemUptime - recognitionStarted
            guard ProbeChecks.isFresh(receivedAt: frame.metadata.receivedAt, now: Date()) else {
                calculator.staleRecognitionFrames += 1
                calculator.matchingZeroFrames = 0
                calculatorZeroLayout = nil
                if !calculator.commandSubmitted { calculator.status = "frameExpiredDuringRecognition" }
                return
            }
            guard let layout = reading.screen else {
                calculator.matchingZeroFrames = 0
                calculatorZeroLayout = nil
                if !calculator.commandSubmitted { calculator.status = "calculatorLayoutNotRecognized" }
                return
            }
            if calculator.commandSubmitted {
                if let sent = calculatorSentAt, frame.metadata.receivedAt > sent, layout.display == "7" {
                    calculator.resultVerified = true
                    calculator.status = "verifiedZeroToSeven"
                    calculator.verificationDelay = ProcessInfo.processInfo.systemUptime - began
                }
                return
            }
            guard layout.display == "0", let session else {
                calculator.status = "calculatorMustShowZero"
                calculator.matchingZeroFrames = 0
                calculatorZeroLayout = nil
                return
            }
            if let previous = calculatorZeroLayout,
               abs(previous.sevenX - layout.sevenX) < 0.015,
               abs(previous.sevenY - layout.sevenY) < 0.015 {
                calculator.matchingZeroFrames += 1
            } else { calculator.matchingZeroFrames = 1 }
            calculatorZeroLayout = layout
            guard calculator.matchingZeroFrames >= 2 else { return }
            // One semantic tap, once per connection. Never retry on ambiguous delivery.
            calculator.commandSubmitted = true
            calculator.status = "tapSubmitted"
            calculator.commandDelay = ProcessInfo.processInfo.systemUptime - began
            calculatorSentAt = Date()
            try await session.command(.tap(TargetPixelPoint(
                x: layout.sevenX * Double(frame.image.width),
                y: layout.sevenY * Double(frame.image.height))))
        } catch {
            if evidence.generation == generation {
                calculator.status = calculator.commandSubmitted ? "commandFailed" : "recognitionFailed"
                if let failure = error as? CalculatorOCR.Failure {
                    calculator.recognitionErrorStage = failure.stage
                    calculator.recognitionErrorCode = failure.code
                }
            }
        }
    }

}

@MainActor extension ProbeModel {
    func traceConnection(_ line:String, failed:Bool = false) {
        ControlTrace.shared.recordConnection(line,failed:failed)
    }
    var needsAlignment:Bool { latestFrame?.captureGeometry?.aligned == false }
}

@MainActor func connectionFailure(_ error:Error,_ model:ProbeModel) -> String {
    guard let stage = error as? GlideReconnectError else {
        return "本地设备服务 · " + String(describing:type(of:error))
    }
    switch stage {
    case .unavailable, .opening, .capture, .input, .stale:
        if let failure = model.lastFailure { return stage.localizedDescription + " · " + String(describing:failure) }
        let sample = FrameSample(bits:skydive_frame_sample())
        if sample.stage > 0 { return stage.localizedDescription + " · " + sample.status }
    default: break
    }
    return stage.localizedDescription
}
