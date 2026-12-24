// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation

// Only the visual assistant can identify a third-party composer and interpret
// speech. These local markers attest those checks; they never contain the draft.
// A speech boundary alone is NOT consent. Keep all taps on the normal HID path.
struct ImageEdit {
    enum Decision: Equatable {
        case ordinary, marker, send, blocked
    }
    private enum Phase { case idle, review, asked, heard, approved, verifying, locked }
    private var phase = Phase.idle
    private var app = ""
    private var revision = UUID()
    private var since = 0.0
    private var image = Date.distantPast
    private var published = Double.infinity
    private var attempted = false
    private(set) var diagnostic = ""
    var engaged: Bool { phase != .idle }
    var needsFrame: Bool { (phase == .approved || phase == .heard) && published == .infinity }

    mutating func submitted(_ frame: Date, at time: Double) {
        guard needsFrame, time > since, frame > image else { return }
        published = time
    }

    static func reserved(_ body: [String:Any]) -> Bool {
        guard body["type"] as? String == "computer.text", let text = body["text"] as? String else { return false }
        return ["gemini","chatgpt","edit"].contains { text.lowercased().hasPrefix("[[skydive:\($0):") }
    }

    mutating func asked(at time: Double) {
        guard phase == .review, time > since else { return }
        phase = .asked
        since = time
    }

    mutating func speechStarted(at time: Double) {
        guard time > since else { return }
        if phase == .approved { invalidate() }
        // Only a new utterance can release the lock after an attempted send.
        // A delayed transcript of the original approval cannot do this.
        if phase == .locked || phase == .verifying { attempted = false }
    }

    mutating func speechEnded(at time: Double) {
        guard time > since, phase == .asked else { return }
        phase = .heard
        since = time
    }

    mutating func invalidate(force: Bool = false) {
        guard engaged || force else { return }
        phase = .locked
        diagnostic = "本地合约 · 确认已失效"
    }

    mutating func feedback(submitted: Date, after tap: Date, transition: UUID) {
        guard phase == .verifying else { return }
        guard revision == transition, submitted > tap else {
            phase = .locked
            diagnostic = "HID · 未收到点击后画面，禁止重发"
            return
        }
        image = submitted
        diagnostic = "HID · 新画面待核对"
    }

    mutating func route(_ body: [String:Any], single: Bool, transition: UUID,
                        arrival: Double, frame: Date, now: Date) -> Decision {
        let marker = Self.reserved(body)
        let kind = body["type"] as? String
        if !marker && (!engaged || ["computer.wait","computer.sleep","computer.inspect"].contains(kind)) {
            return .ordinary
        }
        guard single, frame <= now, now.timeIntervalSince(frame) < 1.5 else {
            return deny("本地合约 · 批次或旧画面")
        }
        if marker {
            guard let text = body["text"] as? String,
                  body["modifiers"] == nil || (body["modifiers"] as? [Any])?.isEmpty == true else {
                return deny("本地合约 · 无效标记")
            }
            if text == "[[skydive:edit:mismatch]]" { return deny("本地合约 · 目标会话或草稿不匹配") }
            if text == "[[skydive:edit:blocked]]" { return deny("UI · 上传、权限或按钮不可用") }
            if text == "[[skydive:edit:unknown]]" { return deny("HID · 发送状态不明，禁止重发") }
            if text == "[[skydive:edit:cancel]]" {
                guard !attempted else { return deny("HID · 禁止重发") }
                self = ImageEdit()
                diagnostic = "本地合约 · 已取消"
                return .marker
            }
            for target in ["gemini","chatgpt"] where text == "[[skydive:\(target):review]]" {
                guard phase == .idle else { return deny("本地合约 · 重复或未结束") }
                app = target
                revision = transition
                phase = .review
                since = arrival
                image = frame
                diagnostic = "本地合约 · 待确认"
                return .marker
            }
            guard revision == transition, arrival > since else { return deny("本地合约 · 上下文变化") }
            if text == "[[skydive:\(app):approved]]", phase == .heard, arrival >= published, frame > image, arrival-since < 60 {
                phase = .approved
                published = .infinity
                since = arrival
                image = frame
                diagnostic = "本地合约 · 已收到明确授权及草稿核对标记"
                return .marker
            }
            if text == "[[skydive:\(app):sent]]", phase == .verifying, image != .distantPast {
                phase = .locked
                diagnostic = "HID · 助手已核对新消息"
                return .marker
            }
            return deny("本地合约 · 目标、确认或结果不匹配")
        }
        func absolute(_ key: String) -> Bool {
            if let axis = body[key] as? [String:Any] {
                return axis["absolute"] as? Double != nil && axis["relative"] == nil
            }
            return body[key] as? Double != nil
        }
        guard phase == .approved, transition == revision, arrival > since, arrival-since < 10,
              arrival >= published, frame > image, kind == "computer.click", absolute("x"), absolute("y"),
              (body["count"] ?? 1) as? Int == 1, (body["clicks"] ?? 1) as? Int == 1 else {
            return deny("本地合约 · 未获授权、画面过期或重复操作")
        }
        // Consume BEFORE delivery. An error or timeout cannot restore consent.
        phase = .verifying
        attempted = true
        image = .distantPast
        since = arrival
        diagnostic = "HID · 仅尝试一次"
        return .send
    }

    private mutating func deny(_ reason: String) -> Decision {
        phase = .locked
        diagnostic = reason
        return .blocked
    }
}
