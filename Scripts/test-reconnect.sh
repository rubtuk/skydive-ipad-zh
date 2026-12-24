#!/bin/bash
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
set -eu
# Starting a display stream has coincided with system-wide mic silence.
# Neither diagnostics nor a reconnect may enable a persistent display stream.
if grep -nE 'switchCaptureMode|videoOnly' Examples/CellUseDemo/*.swift; then exit 1; fi
if grep -q 'enable-video-capture.py' Scripts/build-glide-pairing.sh; then exit 1; fi
grep -q 'display_stream_disabled' Scripts/build-glide-pairing.sh
calls=$(grep -h 'NativeSessionClient.deviceHubLive(' Examples/CellUseDemo/*.swift)
test -n "$calls"
if echo "$calls" | grep -vF 'NativeSessionClient.deviceHubLive(probeScreenshots: true)'; then
    echo "Unexpected screen transport" >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Compile the production coordinator against a deterministic phone and tunnel.
sed -e '/^import DeviceHub/d' -e '/^import NetworkExtension/d' -e 's/UserDefaults.standard/MockDefaults.shared/g' Examples/CellUseDemo/GlideReconnect.swift > "$tmp/reconnect.swift"
cat > "$tmp/test.swift" <<'SWIFT'
import Foundation
@MainActor final class MockDefaults {
    static let shared = MockDefaults()
    var values = [String:Any]()
    func string(forKey key:String) -> String? { values[key] as? String }
    func set(_ value:Any,forKey key:String) { values[key] = value }
}
struct DeviceSummary {
    struct ID: Equatable { let rawValue:String }
    enum State { case reachable, unavailable }
    let id:ID
    var reachability:State = .reachable
}
struct Frame {
    struct Metadata {
        enum Orientation { case portrait, landscape }
        var receivedAt = Date()
        var orientation = Orientation.portrait
    }
    var metadata = Metadata()
}
@MainActor final class Tunnel {
    var calls = 0
    func connect(peer:String) async throws { calls += 1 }
}
@MainActor final class ProbeModel {
    struct Agent { var active = false }
    var agentRun:Agent?
    var latestFrame:Frame?
    var hasSession = false, pairing = false, connecting = false, closing = false
    var initialized = false, backgrounded = false, canStart = true, discoveryActive = false
    var needsAlignment = false
    var log = [String]()
    func traceConnection(_ line:String,failed:Bool = false) { log.append(line) }
    var hidReady = true
    var phoneReady:Bool { hidReady && hasSession && latestFrame != nil }
    let localConnection = Tunnel()
    let vpnPeer = "10.7.0.1"
    var devices = [DeviceSummary(id:.init(rawValue:"one"))]
    var opened:String?
    var fail = false
    var frameOrientation = Frame.Metadata.Orientation.portrait
    var stops = 0
    func stop() async { stops += 1; discoveryActive = false; hasSession = false; latestFrame = nil }
    func prepare() async { initialized = true }
    func startDiscovery() { discoveryActive = true }
    func connect(to device:DeviceSummary) {
        opened = device.id.rawValue
        if !fail { hasSession = true; latestFrame = Frame(metadata: .init(orientation: frameOrientation)) }
    }
}
@main struct Test {
    @MainActor static func main() async throws {
        let model = ProbeModel()
        try await model.restorePhone()
        precondition(model.opened == "one" && model.readyToStream)
        try await model.restorePhone()
        precondition(model.localConnection.calls == 1)
        model.latestFrame = nil
        Task { @MainActor in model.latestFrame = Frame() }
        try await model.restorePhone()
        precondition(model.localConnection.calls == 1)
        model.latestFrame?.metadata.receivedAt = .distantPast
        model.devices.insert(.init(id:.init(rawValue:"two")),at:0)
        try await model.restorePhone()
        precondition(model.localConnection.calls == 2 && model.opened == "one")
        await model.stop()
        model.opened = nil
        model.devices.removeLast()
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.choose {}
        precondition(model.opened == nil)
        MockDefaults.shared.values = [:]
        model.devices.append(.init(id:.init(rawValue:"three")))
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.choose {}
        model.devices.removeLast()
        model.devices[0].reachability = .unavailable
        let task = Task { try await model.restorePhone() }
        try await Task.sleep(for:.milliseconds(70))
        task.cancel()
        do { try await task.value; fatalError() } catch is CancellationError {}
        precondition(model.opened == nil)
        model.devices[0].reachability = .reachable
        model.fail = true
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.unavailable {}
        model.devices = []
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.pairing {}
        let idle = ProbeModel()
        idle.initialized = true
        idle.discoveryActive = false
        try await idle.restorePhone()
        precondition(idle.stops == 0 && idle.readyToStream)
        await idle.stop()
        try await idle.restorePhone()
        precondition(idle.readyToStream && idle.opened == "one")
        let capture = ProbeModel()
        capture.hidReady = false
        try await capture.restorePhone(captureOnly:true)
        precondition(!capture.readyToStream && capture.latestFrame != nil)
        let panel = ProbeModel()
        panel.needsAlignment = true
        do { try await panel.restorePhone(); fatalError() } catch GlideReconnectError.calibration {}
        precondition(panel.log.last?.contains("截图尺寸与方向不一致") == true)
        try await panel.restorePhone(captureOnly:true)
        precondition(panel.hasSession && panel.latestFrame != nil)
        let landscape = ProbeModel()
        landscape.frameOrientation = .landscape
        try await landscape.restorePhone()
        precondition(landscape.readyToStream && landscape.latestFrame?.metadata.orientation == .landscape)
        print("Reconnect, repeated screenshot sessions, cancellation and landscape startup passed")
    }
}
SWIFT
swiftc -swift-version 6 "$tmp/reconnect.swift" "$tmp/test.swift" -o "$tmp/test"
"$tmp/test"
