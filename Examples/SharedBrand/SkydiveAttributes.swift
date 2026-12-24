// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import ActivityKit

struct SkydiveAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: Phase = .ready
        var levels = [Int](repeating:0,count:5)
        var turns = 0
        var issue: ControlIssue?
        // Separate from phase so a retained preview never retriggers an alert.
        var summaryEnabled: Bool?
        var latestReply: SessionNote?
        var visibleReply: SessionNote? {
            if let note = feedbackNote, note.needsAlert { return note }
            return latestReply
        }
        var title: String { issue?.title ?? phase.title }
        var sharingActive: Bool { phase.sharingActive }
        var feedbackNote: SessionNote? {
            if case .feedback(let note) = phase { return note }
            return nil
        }
    }

    enum Phase: Codable, Hashable {
        case ready, sharing, paused, feedback(SessionNote)

        var title: String {
            switch self {
            case .ready: "正在连接"
            case .sharing: "正在聆听"
            case .paused: "共享已暂停"
            case .feedback(let note): note.title
            }
        }

        var sharingActive: Bool {
            switch self {
            case .sharing, .feedback: true
            default: false
            }
        }
    }
}
