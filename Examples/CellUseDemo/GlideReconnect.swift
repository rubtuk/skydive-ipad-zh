// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation
import DeviceHubCore
import DeviceHubMedia

enum GlideReconnectError: LocalizedError {
    case tunnel, unavailable, choose, pairing, network, busy, discovery, opening, capture, stale, calibration, input
    var errorDescription:String? {
        switch self {
        case .tunnel: "未检测到指向设备地址的外部 VPN 路由"
        case .network: "本地服务未能初始化，请检查本地网络权限"
        case .pairing: "未发现可用的已配对设备，请在设备设置中检查配对记录"
        case .choose: "需要重新选择已配对设备"
        case .busy: "当前有其他设备操作，请稍后重试"
        case .discovery: "已保存配对，但等待设备可达超时，请检查解锁状态和本地网络"
        case .opening: "已发现设备，建立设备会话超时"
        case .unavailable: "设备会话提前结束，详见设备控制诊断"
        case .capture: "设备会话已建立，等待稳定截图超时"
        case .stale: "收到过截图，但最近 1.5 秒没有新帧"
        case .calibration: "截图尺寸与方向不一致。请在设备控制诊断中查看原图和截图来源，若缺失内容请停止语音控制"
        case .input: "已收到新截图，触控或方向尚未就绪"
        }
    }
}

@MainActor extension ProbeModel {
    var readyToStream: Bool {
        guard phoneReady, let frame = latestFrame else { return false }
        return (0...1.5).contains(-frame.metadata.receivedAt.timeIntervalSinceNow)
    }

    private func connectionReady(_ captureOnly:Bool) -> Bool {
        if !captureOnly { return readyToStream }
        guard hasSession, let frame = latestFrame else { return false }
        return (0...1.5).contains(-frame.metadata.receivedAt.timeIntervalSinceNow)
    }

    // Called only following an explicit Start. Never start pairing here.
    func restorePhone(captureOnly:Bool = false) async throws {
        do {
            try await reconnect(captureOnly:captureOnly)
            traceConnection(captureOnly ? "截图连接成功" : "截图与控制通道就绪")
        } catch let error as GlideReconnectError {
            traceConnection(error.localizedDescription,failed:true)
            throw error
        }
    }

    private func reconnect(captureOnly:Bool) async throws {
        try Task.checkCancellation()
        if connectionReady(captureOnly) { return }
        guard agentRun?.active != true, !pairing else { throw GlideReconnectError.busy }
        // Allow a returning foreground session to deliver its next frame.
        for _ in 0..<10 where closing || hasSession || connecting {
            try await Task.sleep(for:.milliseconds(150))
            if connectionReady(captureOnly) { return }
        }
        guard !closing else { throw GlideReconnectError.busy }
        // Stop already closed the transport. Keep the idle paired client.
        if hasSession || connecting || discoveryActive { await stop() }
        try Task.checkCancellation()
        traceConnection("正在检查外部回环路由")
        do { try await localConnection.connect(peer:vpnPeer) }
        catch { try Task.checkCancellation(); throw GlideReconnectError.tunnel }
        try Task.checkCancellation()
        traceConnection("已检测到隧道路由，正在初始化设备服务")
        await prepare()
        try Task.checkCancellation()
        guard initialized else { throw GlideReconnectError.network }
        traceConnection("正在发现已配对设备")
        startDiscovery()
        let saved = UserDefaults.standard.string(forKey:"glide.lastPhone")
        for _ in 0..<60 where devices.isEmpty {
            try await Task.sleep(for:.milliseconds(40))
        }
        try Task.checkCancellation()
        guard !devices.isEmpty else { throw GlideReconnectError.pairing }
        let selected: DeviceSummary
        if let saved, let match = devices.first(where:{ $0.id.rawValue == saved }) {
            selected = match
        } else if saved == nil && devices.count == 1 {
            // Upgrade from builds that saved only the connected-once flag.
            selected = devices[0]
        } else {
            throw GlideReconnectError.choose
        }
        do {
            try await waitForPhone(selected,captureOnly:captureOnly)
        } catch {
            if !closing && (hasSession || connecting) { await stop() }
            throw error
        }
    }

    func waitForPhone(_ selected: DeviceSummary, captureOnly:Bool = false) async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(40))
        var requested = false
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if requested && connectionReady(captureOnly) {
                if captureOnly { return }
                UserDefaults.standard.set(selected.id.rawValue,forKey:"glide.lastPhone")
                UserDefaults.standard.set(true,forKey:"glide.connectedOnce")
                return
            }
            if !requested, !backgrounded, canStart, discoveryActive,
               let target = devices.first(where:{ $0.id == selected.id && $0.reachability == .reachable }) {
                connect(to:target)
                requested = true
            }
            if requested && !connecting && !hasSession { break }
            if requested && !captureOnly && connectionReady(true) && needsAlignment {
                throw GlideReconnectError.calibration
            }
            try await Task.sleep(for:.milliseconds(40))
        }
        guard requested else { throw GlideReconnectError.discovery }
        if connecting { throw GlideReconnectError.opening }
        guard hasSession else { throw GlideReconnectError.unavailable }
        guard latestFrame != nil else { throw GlideReconnectError.capture }
        guard connectionReady(true) else { throw GlideReconnectError.stale }
        throw GlideReconnectError.input
    }
}
