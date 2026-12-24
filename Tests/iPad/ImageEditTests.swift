// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation
import CellUse

@MainActor func checkImageEdits() async throws {
    let session = UUID()
    let start = Date()
    func marker(_ tag: String) -> [String:Any] {
        ["type":"computer.text","text":"[[skydive:\(tag)]]"]
    }
    let click: [String:Any] = ["type":"computer.click","count":1,"x":648.0,"y":720.0]
    for app in ["gemini","chatgpt"] {
        var gate = ImageEdit()
        func route(_ body: [String:Any], _ time: Double, single: Bool = true,
                   revision: UUID = session, age: Double = 0) -> ImageEdit.Decision {
            gate.route(body,single:single,transition:revision,arrival:time,
                       frame:start.addingTimeInterval(time-age),now:start.addingTimeInterval(time))
        }
        let review = marker(app + ":review"), approved = marker(app + ":approved")
        let sent = marker(app + ":sent")
        precondition(route(marker("edit:unrecognized"),1) == .blocked)
        gate = ImageEdit()
        precondition(route(approved,1) == .blocked)
        gate = ImageEdit()
        precondition(route(review,1) == .marker)
        let pending = gate
        precondition(route(click,2) == .blocked)
        gate = pending
        gate.speechEnded(at:2)
        precondition(route(approved,3) == .blocked) // no question
        gate = pending
        gate.asked(at:2)
        gate.speechEnded(at:1.9)
        let asked = gate
        precondition(route(approved,3) == .blocked) // no new speech
        gate = asked
        gate.speechEnded(at:3)
        let heard = gate
        precondition(route(approved,4) == .blocked) // no fresh image
        gate = heard
        gate.submitted(start.addingTimeInterval(3.5),at:3.5)
        let reviewed = gate
        for tag in ["edit:mismatch","edit:blocked","edit:unknown",
                    (app == "gemini" ? "chatgpt" : "gemini") + ":approved"] {
            gate = reviewed
            precondition(route(marker(tag),4) == .blocked)
            precondition(route(click,5) == .blocked)
        }
        gate = reviewed
        precondition(route(approved,4) == .marker)
        let ready = gate
        precondition(route(click,5) == .blocked)
        gate = ready
        gate.submitted(start.addingTimeInterval(4.5),at:4.5)
        let permitted = gate
        precondition(route(click,4.4) == .blocked)
        gate = permitted
        precondition(route(click,5,revision:UUID()) == .blocked)
        gate = permitted
        gate.invalidate() // pause, connection or service safety check
        precondition(route(click,5) == .blocked)
        gate = permitted
        gate.speechStarted(at:4.7)
        precondition(route(click,5) == .blocked)
        gate = permitted
        precondition(route(click,5,single:false) == .blocked)
        gate = permitted
        precondition(route(click,7,age:1.6) == .blocked)
        gate = permitted
        precondition(route(click,15) == .blocked)
        gate = permitted
        precondition(route(["type":"computer.click","count":2,"x":600.0,"y":600.0],5) == .blocked)
        gate = permitted
        precondition(route(["type":"computer.click","x":["relative":2],"y":600.0],5) == .blocked)
        gate = permitted
        var cursor = GlideCursor(width:720,height:1080)
        var inputs = [PhoneInputEvent]()
        for time in [5.0,6.0] {
            if route(click,time) == .send {
                let action = try cursor.decode(click)!
                try await PhoneInputDelivery.deliver(action,contextIsValid:{ true },
                                                     send:{ inputs.append($0) },sleep:{ _ in })
            }
        }
        precondition(inputs == [.tap(x:0.9,y:720.0/1080.0)])
        gate = permitted
        precondition(route(click,5) == .send)
        let attempted = gate
        precondition(route(sent,6) == .blocked)
        gate = attempted
        let tap = start.addingTimeInterval(5)
        gate.feedback(submitted:tap,after:tap,transition:session)
        precondition(route(sent,6) == .blocked && route(click,7) == .blocked)
        gate = attempted
        gate.feedback(submitted:tap.addingTimeInterval(0.2),after:tap,transition:session)
        precondition(route(sent,6) == .marker)
        precondition(route(marker("edit:cancel"),7) == .blocked)
        precondition(route(click,8) == .blocked)
        gate.speechEnded(at:8.5)
        precondition(route(marker("edit:cancel"),8.6) == .blocked)
        gate.speechStarted(at:9)
        precondition(route(marker("edit:cancel"),10) == .marker)
        precondition(route(["type":"computer.text","text":"hello"],11) == .ordinary)
    }
    print("Gemini/ChatGPT review, speech, draft mismatch, upload, transitions, single HID tap and post-frame checks passed")
}
