// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation

// One live call only. User speech never goes into SavedReply, ActivityKit,
// the diagnostic recorder, command delivery, or any request to the service.
struct CallConversation {
    struct Line: Equatable, Identifiable {
        let id: String
        let user: Bool
        var text: String
        var final: Bool
        var speaker: String { user ? "我" : "Skydive" }
    }

    private(set) var lines: [Line] = []
    private(set) var hearing = false

    mutating func reply(_ note: SessionNote) {
        guard note.needsAlert else { return }
        insert(Line(id:UUID().uuidString, user:false, text:note.text, final:true))
    }

    private mutating func insert(_ line: Line) {
        lines.append(line)
        if lines.count > 20 { lines.removeFirst(lines.count - 20) }
    }

    mutating func speech(id: String, text: String, final: Bool) {
        guard !id.isEmpty else { return }
        let key = "speech-" + id
        let cleaned = SessionNote(.reply, String(text.prefix(2048)))?.text
        if let index = lines.lastIndex(where: { $0.id == key }) {
            guard !lines[index].final else { return }
            if let cleaned { lines[index].text = cleaned }
            lines[index].final = final
        } else if let cleaned {
            insert(Line(id:key, user:true, text:cleaned, final:final))
        }
    }

    // Accept only explicit input transcripts. Never treat computer.text
    // (typing into another app) or a progress label as the user's words.
    mutating func receive(_ event: [String:Any], localSpeech: Bool) {
        switch event["type"] as? String {
        case "input_audio_buffer.speech_started": hearing = true
        case "input_audio_buffer.speech_stopped": hearing = false
        case "conversation.item.input_audio_transcription.completed":
            guard !localSpeech, let id = event["item_id"] as? String,
                  let text = event["transcript"] as? String else { return }
            speech(id:id,text:text,final:true)
        default: break
        }
    }
}

struct CallCaption: Equatable {
    static let hiddenMessage = "已隐藏对话预览"
    let hidden: Bool
    let title: String
    let body: String
    let warning: Bool
    let lines: [CallConversation.Line]

    init(conversation: CallConversation, issue: ControlIssue?, note: SessionNote?,
         listening: Bool, paused: Bool, hidden: Bool, acting: Bool = false) {
        self.hidden = hidden
        lines = (hidden || paused) ? [] : Array(conversation.lines.suffix(4))
        warning = !paused && (issue != nil || note?.kind == .help)
        // Only fixed status labels may cross into the hidden render queue.
        if hidden {
            if paused { title = "已暂停" }
            else if let issue { title = issue.title }
            else if note?.kind == .help { title = "需要帮助" }
            else if acting { title = "正在操作" }
            else if conversation.hearing { title = "正在聆听" }
            else { title = note?.title ?? (listening ? "正在聆听" : "正在连接") }
            body = Self.hiddenMessage
        } else if paused {
            title = "已暂停"
            body = "返回 Skydive 继续对话"
        } else if let issue {
            title = issue.title
            body = issue.hint
        } else if acting, note?.kind != .help {
            title = "正在操作"
            body = "正在等待画面更新"
        } else if conversation.hearing, note?.kind != .help {
            title = "正在聆听"
            body = "正在接收语音"
        } else if let note, note.kind == .progress || note.kind == .help {
            title = note.title
            body = note.preview.text
        } else {
            title = listening ? "正在聆听" : "正在连接"
            body = listening ? "正在共享屏幕和麦克风" : "正在准备语音会话"
        }
    }

    func visibleLines(expanded: Bool) -> [CallConversation.Line] {
        guard !warning else { return [] }
        return Array(lines.suffix(expanded ? 4 : 2))
    }
}
