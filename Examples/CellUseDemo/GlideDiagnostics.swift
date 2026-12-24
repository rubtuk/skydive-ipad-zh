// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation
import CoreFoundation

// Only explicit protocol fields are evidence of a service restriction. Neither
// a computer.ink reply nor a failed local tap diagnoses another app's TCC state.
enum ServiceRestriction: String {
    case permission = "permission_denied", forbidden, insufficient = "insufficient_permissions"
    case unavailable = "tool_unavailable", unsupported = "unsupported_tool", missing = "tool_not_found"
    case filtered = "content_filter", policy = "content_policy_violation"

    var message: String {
        switch self {
        case .permission, .forbidden, .insufficient:
            "服务端拒绝了请求。请先核对上一操作的结果，必要时在目标应用中手动完成。"
        case .unavailable, .unsupported, .missing:
            "服务端工具不可用。请先核对上一操作的结果，必要时在目标应用中手动完成。"
        case .filtered, .policy:
            "服务端安全检查已阻止操作，已停止会话。"
        }
    }

    static func read(_ event: [String:Any]) -> Self? {
        let detail: [String:Any]?
        switch event["type"] as? String {
        case "error": detail = event
        case "response.done":
            guard let response = event["response"] as? [String:Any],
                  let status = response["status"] as? String, ["failed","incomplete"].contains(status)
            else { return nil }
            detail = response["status_details"] as? [String:Any]
        default: return nil
        }
        let error = detail?["error"] as? [String:Any]
        let fields = [error?["code"], error?["type"], detail?["code"], detail?["reason"], detail?["error"]]
        return fields.compactMap { ($0 as? String).flatMap(Self.init(rawValue:)) }.first
    }
}

// Keep timings, app build and fixed categories only. No command payloads or message text.
struct GlideReport: Codable, Sendable {
    enum End: String, Codable {
        case stopped, setupInterrupted, connectionFailed, phoneDisconnected, channelClosed
        case serviceEnded, serviceError, confirmation, safetyBlocked, hangup, invalidEvent, replyFailed
    }
    enum Kind: String, Codable {
        case launch, shortcut, home, move, click, drag, hold, scroll, hotkey, press, text, release
        case wait, sleep, inspect, confirm, hangup, feedback, unknown
        init(command: String?) {
            guard let command, command.hasPrefix("computer.") else { self = .unknown; return }
            self = Kind(rawValue:String(command.dropFirst(9))) ?? .unknown
        }
    }
    enum Result: String, Codable {
        case accepted, processed, ended, paused, oldView, frameTimeout, screenChanged, safetyCheck
        case controlChanged, unreadable
        case inputUnavailable, invalidAction, unsupported, deliveryFailed, contextChanged
    }
    enum LinkPath: String, Codable {
        var blocksRepeat: Bool { self == .serviceUnavailable || self == .launchRejected }
        var needsVerification: Bool { self == .launchTimeout || self == .launchExpired || self == .launchRejected }
        case alarmShortcut
        case paired, serviceUnavailable, launchRejected, launchTimeout, launchExpired
        case foreground, background, foregroundUnknown, backgroundUnknown
        case foregroundUniversal, backgroundUniversal
        var label: String {
            switch self {
            case .alarmShortcut: "闹钟快捷指令"
            case .paired: "已接受配对启动"
            case .serviceUnavailable: "应用服务不可用"
            case .launchRejected: "应用服务拒绝或无法确认启动"
            case .launchTimeout: "应用服务超时"
            case .launchExpired: "启动请求已过期"
            case .foreground: "前台 · 已注册链接"
            case .background: "后台 · 已注册链接"
            case .foregroundUnknown: "前台 · 未识别链接"
            case .backgroundUnknown: "后台 · 未识别链接"
            case .foregroundUniversal: "前台 · 通用链接回退"
            case .backgroundUniversal: "后台 · 通用链接回退"
            }
        }
    }
    enum Scroll: String, Codable { case fineUp, fineDown, normalUp, normalDown, largeUp, largeDown, horizontal }
    enum Notice: String, Codable { case help, progress, done, reply, cleared }
    struct Action: Codable {
        let atMs: Int
        let durationMs: Int
        let kind: Kind
        let result: Result
        var scroll: Scroll?
        var notice: Notice?
        var islandRequested: Bool?
        var screenMs: Int?
        var queueMs: Int?
        var batch: Int?
        var timedOut: Bool?
        var link: LinkPath?
        var pickupMs: Int?
        var serviceMs: Int?
    }
    // Never persist event identifiers, free-form messages or server payloads.
    var serviceCode: String?
    var errorReferencesLastReply: Bool?
    var errorAfterReplyMs: Int?
    var errorQueueMs: Int?
    var startedAt: Date?
    var build: String?
    var usageChange: [AccountUsage.Change]?
    // Sum only per-response usage that actually reached this client.
    // Missing usage (including old reports) is distinct from a reported zero.
    struct TokenCounts: Codable, Sendable, Equatable {
        var responses = 0
        var total: Int?
        var input: Int?
        var output: Int?

        mutating func add(input: Int?, output: Int?, total: Int?) {
            // Missing one field invalidates only that column for this session.
            func sum(_ previous: Int?, _ value: Int?) -> Int? {
                guard responses > 0 else { return value }
                guard let previous, let value else { return nil }
                return previous + value
            }
            self.input = sum(self.input, input)
            self.output = sum(self.output, output)
            self.total = sum(self.total, total)
            responses += 1
        }
    }
    var tokens: TokenCounts?
    struct Performance: Codable {
        var rendered = 0, skipped = 0, renderMs = 0
        var batches = 0, frameWaitMs = 0, commandMs = 0, sleepMs = 0
        var inputFrames: Int?
        var deliveredFrames: Int?
        var microphoneSignal: Bool?
        var inputMuted: Bool?
        var builtInInput: Bool?
        var recordingOnlySignal: Bool?
        var inputStatus: Int32?
        var audioPackets: Int?
        var videoPackets: Int?
        var audioSampleMs: Int?
        var signalDetected: Bool?
        var audioRestarts: Int?
        var tapFrames: Int?
        var tapDelayMs: Int?
        var movingFrames: Int?
        var settleLimitHits: Int?
        var navigationFrames: Int?
        var navigationDelayMs: Int?
        var navigationTimeouts: Int?
        var firstInputMs: Int?
        var lastInputMs: Int?
        var inputSpanMs: Int? {
            guard let firstInputMs, let lastInputMs, lastInputMs > firstInputMs else { return nil }
            return lastInputMs - firstInputMs
        }
    }
    var performance: Performance?
    var end: End?
    var durationMs = 0, sharingMs = 0, frames = 0, maxFrameAgeMs = 0
    var connectionMs: Int?
    var phoneSetupMs: Int?
    var firstSoundMs: Int?
    var frameAgeTotalMs = 0, interruptions = 0, pauses = 0, stalls = 0
    var accepted = 0, declined = 0, omitted = 0
    var actions = [Action]()
    // Optional for history from earlier builds.
    var receivedScreens: Int?, unavailableMs: Int?, longestUnavailableMs: Int?
    mutating func includeUnavailable(_ milliseconds: Int) {
        unavailableMs = (unavailableMs ?? 0) + max(0,milliseconds)
        longestUnavailableMs = max(longestUnavailableMs ?? 0,milliseconds)
    }
    var fps: Double { sharingMs > 0 ? Double(frames)*1000/Double(sharingMs) : 0 }
    var meanFrameAgeMs: Int { frames > 0 ? frameAgeTotalMs/frames : 0 }
}

@MainActor final class GlideDiagnostics {
    private let file: URL
    private let store = DiagnosticsStore()
    private var usageTask: Task<Void,Never>?
    private var baseline: AccountUsage?

    func waitForUsage() async { await usageTask?.value }

    func measureStart(_ meter: Task<AccountUsage?,Never>) {
        usageTask?.cancel()
        baseline = nil
        usageTask = Task {
            let snapshot = await meter.value
            guard !Task.isCancelled, report.connectionMs == nil else { return }
            baseline = snapshot
        }
    }

    func measureEnd(_ account: GlideAccount) {
        usageTask?.cancel()
        guard let baseline else { return }
        usageTask = Task {
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            guard let after = await account.usage(), !Task.isCancelled else { return }
            report.usageChange = after.changes(since:baseline)
            persistSync(report)
        }
    }
    // Ephemeral replay protection. Retain no IDs or server payloads in history.
    private var meteredIDs = Set<String>()

    func recordResponseUsage(_ event: [String:Any]) {
        guard report.end == nil, event["type"] as? String == "response.done",
              let response = event["response"] as? [String:Any],
              let id = response["id"] as? String, (1...256).contains(id.utf8.count),
              meteredIDs.count < 4096, !meteredIDs.contains(id),
              let usage = response["usage"] as? [String:Any] else { return }
        func count(_ key:String) -> Int? {
            guard let number = usage[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = number as? Int, (0...1_000_000_000).contains(value) else { return nil }
            return value
        }
        let input = count("input_tokens"), output = count("output_tokens")
        let parts = input.flatMap { i in output.map { i + $0 } }
        let total = count("total_tokens")
        guard total != nil || input != nil || output != nil,
              usage["total_tokens"] == nil || total != nil,
              usage["input_tokens"] == nil || input != nil,
              usage["output_tokens"] == nil || output != nil else { return }
        if let total {
            if let input, input > total { return }
            if let output, output > total { return }
            if let parts, parts != total { return }
        }
        meteredIDs.insert(id)
        var tally = report.tokens ?? .init()
        tally.add(input:input, output:output, total:total)
        report.tokens = tally
    }

    private var lastReply: (id: String, sent: Double)?
    func sentReply(id: String, at time: Double) {
        lastReply = (id,time)
    }
    func serviceError(_ event: [String:Any], arrival: Double) {
        let detail = event["error"] as? [String:Any]
        let known: Set<String> = ["invalid_event","invalid_request_error","invalid_session","client_upgrade_required",
            "server_error","internal_error","rate_limit_exceeded","rate_limit_error","insufficient_quota",
            "usage_limit_reached","session_expired","session_timeout","authentication_error","invalid_parameter"]
        let candidates = [detail?["code"],event["code"],detail?["type"],event["error"]]
        report.serviceCode = ServiceRestriction.read(event)?.rawValue
            ?? candidates.compactMap { $0 as? String }.first(where:known.contains) ?? "unclassified"
        report.errorQueueMs = max(0,Int((ProcessInfo.processInfo.systemUptime-arrival)*1000))
        if let lastReply {
            report.errorAfterReplyMs = Int((arrival-lastReply.sent)*1000)
            if let ref = (detail?["event_id"] ?? event["client_event_id"]) as? String {
                report.errorReferencesLastReply = ref == lastReply.id
            }
        }
    }
    private var report = GlideReport()
    private var origin = 0.0, lastWrite = 0.0
    private var sharingSince: Int?
    private var unavailableSince: Int?
    private var elapsed: Int { Int((ProcessInfo.processInfo.systemUptime-origin)*1000) }

    init(directory: URL = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appending(path:"Glide")) {
        file = directory.appending(path:"last-run.json")
    }
    func load() -> GlideReport? {
        store.drain()
        guard let data = try? Data(contentsOf:file) else { return nil }
        return try? JSONDecoder().decode(GlideReport.self,from:data)
    }
    private var archives: [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at:file.deletingLastPathComponent(),
            includingPropertiesForKeys:nil)) ?? []
        return urls.filter { $0.lastPathComponent.hasPrefix("session-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    func history() -> [GlideReport] {
        store.drain()
        return ([file] + archives).prefix(20).compactMap { url in
            guard let data = try? Data(contentsOf:url),
                  var record = try? JSONDecoder().decode(GlideReport.self,from:data) else { return nil }
            if record.startedAt == nil {
                record.startedAt = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
            }
            return record
        }
    }
    private func archiveLast() {
        store.drain()
        let fs = FileManager.default
        guard fs.fileExists(atPath:file.path) else { return }
        let next = (archives.first.flatMap { Int($0.deletingPathExtension().lastPathComponent.dropFirst(8)) } ?? 0) + 1
        let path = file.deletingLastPathComponent().appending(path:String(format:"session-%012ld.json",next))
        do {
            try fs.copyItem(at:file,to:path)
            for older in archives.dropFirst(19) { try fs.removeItem(at:older) }
        } catch { print("无法归档上一次运行。") }
    }
    func delete() throws {
        usageTask?.cancel()
        meteredIDs.removeAll()
        let items = archives + [file]
        try store.clearSync {
            for item in items where FileManager.default.fileExists(atPath:item.path) {
                try FileManager.default.removeItem(at:item)
            }
        }
    }
    func start(at uptime: Double, tappedAt: Double? = nil) {
        usageTask?.cancel()
        archiveLast()
        lastReply = nil
        meteredIDs.removeAll()
        origin = uptime
        report = GlideReport()
        report.startedAt = Date()
        report.build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String
        report.performance = .init()
        report.performance?.movingFrames = 0
        report.performance?.settleLimitHits = 0
        report.performance?.tapFrames = 0
        report.performance?.tapDelayMs = 0
        if let tappedAt { report.phoneSetupMs = max(0,Int((uptime-tappedAt)*1000)) }
        sharingSince = nil
        unavailableSince = nil
        report.receivedScreens = 0
        report.unavailableMs = 0
        report.longestUnavailableMs = 0
        lastWrite = ProcessInfo.processInfo.systemUptime
        persistSync(report)
    }
    func connected() { report.connectionMs = elapsed }
    func firstSound() {
        if report.firstSoundMs == nil, let setup = report.phoneSetupMs {
            report.firstSoundMs = setup + elapsed
        }
    }
    func interruption() { report.interruptions += 1; save() }
    func sharing(_ on: Bool) {
        if on { if sharingSince == nil { sharingSince = elapsed } }
        else if let start = sharingSince {
            let now = elapsed
            endUnavailable(at:now)
            report.sharingMs += now-start
            sharingSince = nil
            report.pauses += 1
            save()
        }
    }
    func receivedScreens(_ count: Int) {
        guard sharingSince != nil, count > 0 else { return }
        report.receivedScreens = (report.receivedScreens ?? 0) + count
    }
    private func endUnavailable(at now: Int) {
        guard let start = unavailableSince else { return }
        report.includeUnavailable(now-start)
        unavailableSince = nil
    }
    func tick(unavailable: Bool) {
        if unavailable && sharingSince != nil {
            if unavailableSince == nil {
                unavailableSince = elapsed
                report.stalls += 1
            }
        } else { endUnavailable(at:elapsed) }
        if ProcessInfo.processInfo.systemUptime-lastWrite >= 5 { save() }
    }
    func route(muted: Bool, builtIn: Bool, recordingOnly: Bool, signal: Bool) {
        if report.performance?.inputMuted != true { report.performance?.inputMuted = muted }
        report.performance?.builtInInput = builtIn
        if recordingOnly && report.performance?.recordingOnlySignal != true {
            report.performance?.recordingOnlySignal = signal
        }
    }
    func input(frames: Int, forwarded: Int, signal: Bool, status: Int32) {
        let prior = report.performance?.inputFrames ?? 0
        let sent = report.performance?.deliveredFrames ?? 0
        report.performance?.inputFrames = max(prior,frames)
        report.performance?.deliveredFrames = max(sent,forwarded)
        if report.performance?.microphoneSignal != true { report.performance?.microphoneSignal = signal }
        if status != 0 { report.performance?.inputStatus = status }
    }
    func media(audio: Int, video: Int, seconds: Double?, energy: Double?) {
        report.performance?.audioPackets = audio
        report.performance?.videoPackets = video
        if let seconds, seconds.isFinite && (0...86400).contains(seconds) {
            report.performance?.audioSampleMs = Int(seconds*1000)
        }
        if let energy, energy.isFinite, report.performance?.signalDetected != true {
            report.performance?.signalDetected = energy > 0
        }
    }
    func restartedAudio() {
        let count = report.performance?.audioRestarts ?? 0
        report.performance?.audioRestarts = count + 1
    }
    private func markScreen(delay: TimeInterval? = nil) {
        guard let index = report.actions.lastIndex(where:{ $0.result == .accepted || $0.link?.needsVerification == true }) else { return }
        if let delay { report.actions[index].screenMs = Int(max(0,delay)*1000) }
        else { report.actions[index].timedOut = true }
    }
    func tapFrame(delay: TimeInterval) {
        markScreen(delay:delay)
        report.performance?.tapFrames? += 1
        report.performance?.tapDelayMs? += Int(delay*1000)
    }
    func render(since start: Double, skipped: Bool, moving: Bool = false, settleLimit: Bool = false) {
        if settleLimit { report.performance?.settleLimitHits? += 1 }
        if moving { report.performance?.movingFrames? += 1 }
        report.performance?.rendered += 1
        report.performance?.renderMs += Int((ProcessInfo.processInfo.systemUptime-start)*1000)
        if skipped && !moving { report.performance?.skipped += 1 }
    }
    func navigationFrame(delay:TimeInterval) {
        markScreen(delay:delay)
        guard var perf = report.performance else { return }
        perf.navigationFrames = (perf.navigationFrames ?? 0)+1
        perf.navigationDelayMs = (perf.navigationDelayMs ?? 0)+Int(max(0,delay)*1000)
        report.performance = perf
    }
    func navigationTimeout() {
        markScreen()
        let count = report.performance?.navigationTimeouts ?? 0
        report.performance?.navigationTimeouts = count+1
    }
    func batch() { report.performance?.batches += 1 }
    func frameWait(since start: Double) {
        report.performance?.frameWaitMs += Int((ProcessInfo.processInfo.systemUptime-start)*1000)
    }
    func frame(age: TimeInterval) {
        let ms = Int(max(0,age)*1000)
        report.frames += 1
        report.frameAgeTotalMs += ms
        report.maxFrameAgeMs = max(ms,report.maxFrameAgeMs)
    }
    func record(_ kind: GlideReport.Kind, _ result: GlideReport.Result, since start: Double, arrival: Double? = nil, scroll: GlideReport.Scroll? = nil, notice: GlideReport.Notice? = nil, islandRequested: Bool? = nil, link: GlideReport.LinkPath? = nil, pickupMs: Int? = nil, serviceMs: Int? = nil) {
        let at = Int((start-origin)*1000)
        let end = elapsed
        report.performance?.commandMs += end-at
        if (kind == .sleep || kind == .wait) && result == .processed {
            report.performance?.sleepMs += end-at
        }
        switch result {
        case .accepted:
            report.accepted += 1
            if report.performance?.firstInputMs == nil { report.performance?.firstInputMs = at }
            report.performance?.lastInputMs = end
        case .processed, .ended: break
        default: report.declined += 1
        }
        if report.actions.count >= 512 { report.actions.removeFirst(); report.omitted += 1 }
        report.actions.append(.init(atMs:at,durationMs:end-at,kind:kind,result:result,
                                    scroll:scroll,notice:notice,islandRequested:islandRequested,queueMs:arrival.map { max(0,Int((start-$0)*1000)) },
                                    batch:report.performance?.batches,link:link,pickupMs:pickupMs,serviceMs:serviceMs))
    }
    func finish(_ reason: GlideReport.End) {
        meteredIDs.removeAll()
        report.end = reason
        report.durationMs = elapsed
        endUnavailable(at:report.durationMs)
        if let start = sharingSince { report.sharingMs += report.durationMs-start }
        sharingSince = nil
        persistSync(report)
    }
    private func save() {
        lastWrite = ProcessInfo.processInfo.systemUptime
        var snapshot = report
        snapshot.durationMs = elapsed
        if let start = unavailableSince { snapshot.includeUnavailable(snapshot.durationMs-start) }
        if let start = sharingSince { snapshot.sharingMs += snapshot.durationMs-start }
        // Keep periodic checkpoints off the main actor so live replies and waveform updates never stall on flash I/O.
        store.saveAsync(snapshot,to:file)
    }
    private func persistSync(_ snapshot: GlideReport) {
        store.saveSync(snapshot,to:file)
    }
}

private final class DiagnosticsStore: @unchecked Sendable {
    private let queue = DispatchQueue(label:"skydive.diagnostics.store",qos:.utility)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var directoryPrepared = false

    func saveAsync(_ snapshot: GlideReport, to file: URL) {
        let ticket: UInt64 = lock.withLock {
            generation &+= 1
            return generation
        }
        queue.async {
            let latest = self.lock.withLock { self.generation }
            guard ticket == latest else { return }
            self.writeOnQueue(snapshot,to:file)
        }
    }

    func saveSync(_ snapshot: GlideReport, to file: URL) {
        lock.withLock { generation &+= 1 }
        queue.sync {
            self.writeOnQueue(snapshot,to:file)
        }
    }

    func clearSync(_ body: @Sendable () throws -> Void) throws {
        lock.withLock { generation &+= 1 }
        try queue.sync {
            self.directoryPrepared = false
            try body()
        }
    }

    func drain() {
        queue.sync {}
    }

    private func writeOnQueue(_ snapshot: GlideReport, to file: URL) {
        do {
            if !directoryPrepared {
                var directory = file.deletingLastPathComponent()
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                var attributes = URLResourceValues()
                attributes.isExcludedFromBackup = true
                try directory.setResourceValues(attributes)
                directoryPrepared = true
            }
            let data = try JSONEncoder().encode(snapshot)
            #if os(iOS)
            try data.write(to:file,options:[.atomic,.completeFileProtection])
            #else
            try data.write(to:file,options:.atomic)
            #endif
        } catch {
            directoryPrepared = false
            // A storage failure must never interrupt phone control.
            print("Glide 无法保存本地诊断信息。")
        }
    }
}
