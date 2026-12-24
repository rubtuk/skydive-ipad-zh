#!/bin/bash
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
# Exercise the production activity coordinator and scene transition on a host
# without an iPad. Only the system surfaces and RTC dependencies are doubles.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed '/import ActivityKit/d' Examples/SharedBrand/SkydiveAttributes.swift Examples/CellUseDemo/SessionActivity.swift > "$tmp/Activity.swift"
cat > "$tmp/Check.swift" <<'SWIFT'
import Foundation

protocol ActivityAttributes {}
struct ActivityAuthorizationInfo { var areActivitiesEnabled = true }
struct ActivityContent {
    let state: SkydiveAttributes.ContentState
    let staleDate: Date?
    let relevanceScore: Double
}
struct AlertConfiguration {
    enum Sound { case `default` }
    let title, body: String
    let sound: Sound
}
final class SkydiveAudio { let waveformSnapshot: UInt64 = 0 }
enum Status { case active, stale, dismissed, ended }
enum Policy { case immediate, after(Date) }
@MainActor var created = [Activity<SkydiveAttributes>]()
@MainActor final class Activity<A> {
    static var activities: [Activity<SkydiveAttributes>] { created.filter { $0.activityState == .active } }
    var activityState = Status.active
    let (activityStateUpdates, events) = AsyncStream.makeStream(of:Status.self)
    var state = SkydiveAttributes.ContentState()
    var alerts = 0
    static func request(attributes:A, content:ActivityContent, pushType:String?) throws -> Activity<SkydiveAttributes> {
        let item = Activity<SkydiveAttributes>()
        item.state = content.state
        created.append(item)
        return item
    }
    func update(_ content:ActivityContent, alertConfiguration:AlertConfiguration?) async {
        state = content.state
        if alertConfiguration != nil { alerts += 1 }
    }
    func end(_ content:ActivityContent?, dismissalPolicy:Policy) async {
        state = content?.state ?? .init()
        activityState = .ended
        events.finish()
    }
}
struct GlideCursor { let width, height: Int; var dragStart: CGPoint?; mutating func reset() { dragStart = nil } }
struct SpotlightSearch {}
@MainActor final class Device {
    enum Command { case releaseAllInput }
    var releases = 0
    func command(_ command:Command) async throws { releases += 1 }
}
struct ControlTrace {
    static let shared = ControlTrace()
    func add(_ message:String,failed:Bool) { fatalError(message) }
}
@MainActor final class Session {
    let activity = SessionActivity()
    var active = true, connected = true, armed = true, leftApp = false
    var transition = UUID(), cursor = GlideCursor(width:720,height:1080)
    var frameTime = Date(), shareAfter = Date.distantPast
    var keyboardUsed = false, touching = false
    var spotlight = SpotlightSearch()
    var contactTimeout: Task<Void,Never>?
    let device: Device? = Device()
    var releases: Int { device!.releases }
    let frameGate = SignalGate()
    enum Reason { case setupInterrupted }
    func stop(_ message:String, _ reason:Reason) { active = false }
SWIFT
sed -n '/^    private func cancelContact()/,/^    }/p; /^    func background(_ value: Bool) {/,/^    }/p' Examples/CellUseDemo/GlideLive.swift >> "$tmp/Check.swift"
cat >> "$tmp/Check.swift" <<'SWIFT'
}
@MainActor @main struct Check {
    static func wait(_ done: () -> Bool) async throws {
        for _ in 0..<200 {
            if done() { return }
            try await Task.sleep(for:.milliseconds(5))
        }
        fatalError("Activity transition timed out")
    }
    static func main() async throws {
        let live = Session(), activity = live.activity
        activity.start(retainingReplies:true)
        let first = created[0]
        let original = live.transition
        live.touching = true
        live.background(true)
        try await wait { live.releases == 1 }
        precondition(!live.touching)
        precondition(live.active && live.connected && live.leftApp && live.armed)
        precondition(live.transition != original && live.frameTime == .distantPast && live.shareAfter > Date())
        live.background(true)
        precondition(live.releases == 1)
        let note = SessionNote(.reply,String(repeating:"中文换行",count:100))!.preview
        precondition(note.text.utf8.count <= 240 && activity.requestReply(note))
        try await wait { first.alerts == 1 }
        activity.update(.sharing)
        try await wait { first.state.phase == .sharing }
        precondition(first.state.visibleReply == note && first.state.feedbackNote == nil)
        let progress = SessionNote(.progress,"正在检查画面")!
        activity.update(.feedback(progress))
        activity.setIssue(.screen)
        try await wait { first.state.issue == .screen }
        precondition(first.state.visibleReply == note && first.state.feedbackNote == progress && first.alerts == 1)
        // A keyboard-only session also needs a release barrier on handoff.
        live.keyboardUsed = true
        live.background(false)
        try await wait { live.releases == 2 }
        precondition(!live.keyboardUsed)
        precondition(live.active && live.connected && !live.leftApp && live.releases == 2 && created.count == 1)
        activity.pause()
        try await wait { first.activityState == .ended }
        precondition(!activity.requestReply(note))
        activity.start(retainingReplies:true)
        let second = created[1]
        precondition(second.state.visibleReply == nil)
        precondition(activity.requestReply(note.islandPreview(hidden:true),hidden:true))
        try await wait { second.alerts == 1 }
        precondition(second.state.latestReply?.text == "消息")
        activity.end()
        try await wait { second.activityState == .ended }
        activity.start(retainingReplies:false)
        let fallback = created[2]
        precondition(activity.requestReply(note))
        try await wait { fallback.alerts == 1 }
        activity.update(.sharing)
        try await wait { fallback.state.phase == .sharing }
        precondition(fallback.state.visibleReply == nil)
        activity.pause()
        try await wait { fallback.state.phase == .paused }
        activity.end()
        activity.start(retainingReplies:true)
        let closed = created[3]
        closed.activityState = .dismissed
        closed.events.yield(.dismissed)
        try await wait { activity.dismissed }
        live.keyboardUsed = true
        live.background(true)
        try await wait { live.releases == 3 }
        live.background(false)
        precondition(!live.keyboardUsed && live.releases == 3)
        print("Keyboard-only and touch handoff, repeated input and cleanup passed")
        precondition(!activity.requestReply(note) && created.count == 4 && live.connected)
        let setup = Session()
        setup.connected = false
        setup.background(true)
        precondition(!setup.active)
        print("Activity retention, privacy, pause, resume, dismissal, stop and background transitions passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/SharedBrand/SessionNote.swift Examples/CellUseDemo/{ReplyPipeline,AudioHealth}.swift \
    "$tmp/Activity.swift" "$tmp/Check.swift" -o "$tmp/check"
"$tmp/check"
