import Foundation

public struct PhonePairedDevice: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public enum PhoneSetupIssue: Error, Equatable, Sendable {
    case tunnel, pairing, developerMode, unlockPhone, prepareServices, localNetwork
    case unreachable, anotherSession, incompatibleRuntime, screenUnavailable
    case inputUnavailable, portraitRequired, connectionLost, invalidSelection, failed

    public var message: String {
        switch self {
        case .tunnel: "请先开启小火箭/LocalDevVPN 外部回环（10.7.0.1），再重试。"
        case .pairing: "请在「设置」中配对这台 iPhone，然后返回应用。"
        case .developerMode: "请在「设置」>「隐私与安全性」中开启开发者模式，并完成重启提示。"
        case .unlockPhone: "请解锁 iPhone 后重试。"
        case .prepareServices: "请用兼容的桌面工具准备这台 iPhone 的开发者服务，然后重新连接。"
        case .localNetwork: "请在「设置」中允许此应用访问本地网络。"
        case .unreachable: "请保持 iPhone 唤醒且 Wi-Fi 开启，并重新连接外部回环 VPN。"
        case .anotherSession: "请关闭其他设备控制会话后重试。"
        case .incompatibleRuntime: "请使用与此 iOS 版本兼容的运行时构建。"
        case .screenUnavailable: "没有新的截图可用。请在手机唤醒时重新连接。"
        case .inputUnavailable: "屏幕已连接，但输入未就绪。请重新连接会话。"
        case .portraitRequired: "请保持 iPhone 竖屏。"
        case .connectionLost: "会话已结束。重新连接以开始新会话。"
        case .invalidSelection: "请从本应用已保存的配对中选择一台设备。"
        case .failed: "连接设置失败，请重新连接。"
        }
    }
}

public enum PhoneConnectionState: Equatable, Sendable {
    case idle, startingTunnel, pairingRequired, pairing(code: String?)
    case chooseDevice([PhonePairedDevice]), connecting, checkingReadiness, ready
    case needsAction(PhoneSetupIssue), stopping

    public var isReady: Bool { self == .ready }
}

public enum PhoneConnectionEvent: Sendable {
    case inputReady(Bool)
    /// Monotonic capture time in the same clock domain as systemUptime.
    case frame(capturedAt: Double, portrait: Bool)
    case ended(PhoneSetupIssue)
}

/// Boundary for connection backends. Implementations own their streams and close
/// resources before returning from close(). Pairing must respond to cancellation.
@MainActor public protocol PhoneConnectionDriver: AnyObject {
    var onEvent: ((PhoneConnectionEvent) -> Void)? { get set }
    func startTunnel() async throws
    func savedDevices() async throws -> [PhonePairedDevice]
    func pair(onCode: @escaping @MainActor (String) -> Void) async throws -> PhonePairedDevice
    func open(deviceID: String) async throws
    func close() async
}

/// UI-independent setup flow. Retain it in the host and explicitly disconnect
/// when its connection is no longer needed. It never forgets saved pairings.
@MainActor public final class PhoneConnectionSetup {
    public private(set) var state: PhoneConnectionState = .idle
    public var onChange: ((PhoneConnectionState) -> Void)?
    private let driver: any PhoneConnectionDriver
    private let now: () -> Double
    private let maximumFrameAge: Double
    private let readinessTimeout: Double
    private var operation: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var cleanup: Task<Void, Never>?
    private var disconnection: Task<Void, Never>?
    private var generation = UUID()
    private var stopping = false
    private var preparing = false
    private var observing = false
    private var inputReady = false
    private var frame: (time: Double, portrait: Bool)?
    private var waitingSince: Double?

    public init(driver: any PhoneConnectionDriver, maximumFrameAge: Double = 2,
                readinessTimeout: Double = 30) {
        precondition(maximumFrameAge.isFinite && maximumFrameAge > 0)
        precondition(readinessTimeout.isFinite && readinessTimeout > 0)
        self.driver = driver
        self.maximumFrameAge = maximumFrameAge
        self.readinessTimeout = readinessTimeout
        self.now = { ProcessInfo.processInfo.systemUptime }
    }

    // Deterministic clock for testing readiness transitions without sleeping.
    init(driver: any PhoneConnectionDriver, now: @escaping () -> Double,
         maximumFrameAge: Double = 2, readinessTimeout: Double = 30) {
        self.driver = driver; self.now = now
        self.maximumFrameAge = maximumFrameAge; self.readinessTimeout = readinessTimeout
    }

    /// Starts the tunnel and reuses an existing pairing. Multiple pairings require
    /// an explicit selection; a missing pairing is surfaced without deleting data.
    public func connect(deviceID: String? = nil) { begin(pairing: false, deviceID: deviceID) }

    /// Call from the user's Pair action. Successful pairing continues to connection.
    public func pair() { begin(pairing: true, deviceID: nil) }

    public func disconnect() async {
        if let disconnection { await disconnection.value; return }
        let task = Task { await self.closeConnection() }
        disconnection = task
        await task.value
        disconnection = nil
    }

    private func closeConnection() async {
        if let cleanup { await cleanup.value }
        guard !stopping else { return }
        stopping = true; generation = UUID(); observing = false
        publish(.stopping)
        monitor?.cancel(); monitor = nil
        let old = operation; old?.cancel()
        await old?.value
        operation = nil
        driver.onEvent = nil
        await driver.close()
        frame = nil; inputReady = false; waitingSince = nil
        stopping = false; publish(.idle)
    }

    private func begin(pairing: Bool, deviceID: String?) {
        guard disconnection == nil, !preparing, operation == nil, !stopping, !observing else { return }
        preparing = true
        let token = UUID(); generation = token
        frame = nil; inputReady = false; waitingSince = nil
        publish(.startingTunnel)
        operation = Task { [weak self] in
            guard let self else { return }
            defer { self.operation = nil; self.preparing = false }
            do {
                await self.driver.close()
                try self.validate(token)
                self.driver.onEvent = { [weak self] event in
                    guard let self, self.generation == token, !self.stopping else { return }
                    self.receive(event)
                }
                try await self.driver.startTunnel()
                try self.validate(token)
                let selected: PhonePairedDevice
                if pairing {
                    self.publish(.pairing(code: nil))
                    selected = try await self.driver.pair { [weak self] code in
                        guard let self, self.generation == token, !self.stopping else { return }
                        self.publish(.pairing(code: code))
                    }
                } else {
                    let devices = try await self.driver.savedDevices()
                    try self.validate(token)
                    if let deviceID {
                        guard let match = devices.first(where: { $0.id == deviceID }) else { throw PhoneSetupIssue.invalidSelection }
                        selected = match
                    } else if devices.count == 1 {
                        selected = devices[0]
                    } else {
                        self.publish(devices.isEmpty ? .pairingRequired : .chooseDevice(devices))
                        return
                    }
                }
                try self.validate(token)
                self.publish(.connecting)
                try await self.driver.open(deviceID: selected.id)
                try self.validate(token)
                self.observing = true
                self.waitingSince = self.now()
                self.tick()
                self.monitor = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                        guard let self, self.generation == token, self.observing else { return }
                        self.tick()
                    }
                }
            } catch {
                self.observing = false
                await self.driver.close()
                guard self.generation == token, !self.stopping else { return }
                self.publish(error is CancellationError ? .idle : .needsAction(error as? PhoneSetupIssue ?? .failed))
            }
        }
    }

    private func validate(_ token: UUID) throws {
        try Task.checkCancellation()
        guard generation == token, !stopping else { throw CancellationError() }
    }

    private func receive(_ event: PhoneConnectionEvent) {
        switch event {
        case .inputReady(let ready): inputReady = ready
        case .frame(let time, let portrait): frame = (time, portrait)
        case .ended(let issue):
            // Native open can emit an end before returning. Cancel that operation
            // too, so it cannot later overwrite the terminal state with ready.
            fail(issue); return
        }
        if observing { tick() }
    }

    func tick() {
        guard observing else { return }
        let fresh = frame.map { (0...maximumFrameAge).contains(now() - $0.time) } ?? false
        if fresh, frame?.portrait == true, inputReady {
            waitingSince = nil; publish(.ready)
        } else {
            if waitingSince == nil { waitingSince = now() }
            publish(.checkingReadiness)
            if now() - (waitingSince ?? now()) >= readinessTimeout {
                fail(!fresh ? .screenUnavailable : frame?.portrait == false ? .portraitRequired : .inputUnavailable)
            }
        }
    }

    private func fail(_ issue: PhoneSetupIssue) {
        guard !stopping else { return }
        generation = UUID(); observing = false
        monitor?.cancel(); monitor = nil
        operation?.cancel()
        // Block reconnect until teardown has finished.
        stopping = true
        let pending = operation
        cleanup = Task { [weak self] in
            await pending?.value
            guard let self else { return }
            self.driver.onEvent = nil
            await self.driver.close()
            self.cleanup = nil; self.stopping = false
            self.publish(.needsAction(issue))
        }
        publish(.needsAction(issue))
    }

    private func publish(_ next: PhoneConnectionState) {
        guard state != next else { return }
        state = next; onChange?(next)
    }
}
