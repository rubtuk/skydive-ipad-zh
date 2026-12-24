#!/bin/bash
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/check.swift" <<'SWIFT'
import Foundation
@MainActor final class GlideAccount { func usage() async -> AccountUsage? { nil } }
@main struct Check {
    @MainActor static func main() throws {
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let d = GlideDiagnostics(directory:dir)
        let now = ProcessInfo.processInfo.systemUptime
        d.start(at:now,tappedAt:now-1.25)
        func response(_ id:String,_ usage:[String:Any]) -> [String:Any] {
            ["type":"response.done","response":["id":id,"usage":usage,"output":"SECRET"]]
        }
        let first = response("SECRET-ID",["input_tokens":100,"output_tokens":12,"total_tokens":112,
            "input_token_details":["cached_tokens":60]])
        d.recordResponseUsage(first)
        d.recordResponseUsage(first)
        let raw = Data(#"{"type":"response.done","response":{"id":"SECRET-ID2","usage":{"input_tokens":8,"output_tokens":2}}}"#.utf8)
        d.recordResponseUsage(try JSONSerialization.jsonObject(with:raw) as! [String:Any])
        for bad:Any in [-1,1.5,"28",true,Int.max,NSNull()] {
            d.recordResponseUsage(response("bad",["total_tokens":bad]))
        }
        d.recordResponseUsage(response("bad",["total_tokens":50,"input_tokens":60,"output_tokens":20]))
        d.recordResponseUsage(["type":"session.usage.updated","response":["id":"other","usage":["total_tokens":999]]])
        d.recordResponseUsage(response("",["total_tokens":999]))
        d.recordResponseUsage(response("missing",[:]))
        d.firstSound()
        d.render(since:now,skipped:true,settleLimit:true)
        d.media(audio:20,video:30,seconds:1.25,energy:0.01)
        d.input(frames:48000,forwarded:47000,signal:true,status:-50)
        d.route(muted:false,builtIn:false,recordingOnly:false,signal:false)
        d.restartedAudio()
        d.route(muted:false,builtIn:true,recordingOnly:true,signal:true)
        d.input(frames:96000,forwarded:95000,signal:false,status:0)
        d.render(since:now,skipped:true,moving:true)
        d.tapFrame(delay:0.25)
        d.batch()
        d.navigationFrame(delay:0.75)
        d.navigationTimeout()
        d.connected()
        d.sharing(true)
        d.receivedScreens(5)
        d.frame(age:0.100)
        d.frame(age:0.200)
        d.tick(unavailable:true)
        d.tick(unavailable:true)
        Thread.sleep(forTimeInterval:0.01)
        d.record(.init(command:"computer.text"),.accepted,since:now)
        d.record(.init(command:"computer.SECRET"),.unsupported,since:now)
        d.interruption()
        d.sharing(false)
        d.finish(.channelClosed)
        let r = GlideDiagnostics(directory:dir).load()!
        precondition(r.tokens == .init(responses:2,total:nil,input:108,output:14))
        precondition(r.phoneSetupMs == 1250 && (r.firstSoundMs ?? 0) >= 1250)
        precondition(r.performance?.audioPackets == 20 && r.performance?.videoPackets == 30 && r.performance?.signalDetected == true && r.performance?.audioSampleMs == 1250 && r.performance?.audioRestarts == 1)
        precondition(r.performance?.inputFrames == 96000 && r.performance?.deliveredFrames == 95000)
        precondition(r.performance?.microphoneSignal == true && r.performance?.inputStatus == -50)
        precondition(r.performance?.recordingOnlySignal == true && r.performance?.inputMuted == false && r.performance?.builtInInput == true)
        precondition(r.performance?.tapFrames == 1 && r.performance?.tapDelayMs == 250 && r.performance?.movingFrames == 1 && r.performance?.settleLimitHits == 1)
        precondition(r.performance?.skipped == 1 && r.performance?.batches == 1)
        precondition(r.performance?.navigationFrames == 1 && r.performance?.navigationDelayMs == 750 && r.performance?.navigationTimeouts == 1)
        precondition(r.actions.first?.kind == .text && r.actions.last?.kind == .unknown)
        precondition(r.accepted == 1 && r.declined == 1 && r.interruptions == 1)
        precondition(r.meanFrameAgeMs == 150 && r.stalls == 1 && r.pauses == 1 && r.end == .channelClosed)
        precondition(r.receivedScreens == 5 && r.frames == 2)
        precondition((r.unavailableMs ?? 0) >= 5 && r.longestUnavailableMs == r.unavailableMs)
        let data = try Data(contentsOf:dir.appending(path:"last-run.json"))
        precondition(!String(decoding:data,as:UTF8.self).contains("SECRET"))
        if CommandLine.arguments.count > 2 { try data.write(to:URL(fileURLWithPath:CommandLine.arguments[2])) }
        d.start(at:now)
        for _ in 0..<520 { d.record(.click,.frameTimeout,since:now) }
        d.finish(.stopped)
        let next = d.load()!
        precondition(next.tokens == nil)
        precondition(next.unavailableMs == 0 && next.receivedScreens == 0 && next.stalls == 0)
        precondition(next.firstSoundMs == nil && next.phoneSetupMs == nil)
        precondition(next.performance?.skipped == 0)
        precondition(next.accepted == 0 && next.declined == 520 && next.omitted == 8 && next.actions.count == 512)
        precondition(d.history().count == 2 && d.history().last?.accepted == 1)
        for i in 1...22 {
            d.start(at:now)
            d.batch()
            d.record(.scroll,.accepted,since:now,arrival:now-0.5,scroll:.largeDown)
            d.record(.feedback,.processed,since:now,notice:.help)
            d.navigationFrame(delay:Double(i))
            d.finish(.stopped)
        }
        let history = GlideDiagnostics(directory:dir).history()
        precondition(history.count == 20)
        precondition(history.first?.actions.first?.screenMs == 22000)
        precondition(history.last?.actions.first?.screenMs == 3000)
        precondition(history.first?.actions.first?.queueMs == 500 && history.first?.actions.first?.batch == 1)
        precondition(history.first?.actions.first?.scroll == .largeDown && history.first?.actions.last?.notice == .help)
        d.start(at:now)
        d.sentReply(id:"SECRET-ID",at:now)
        d.serviceError(["error":["code":"invalid_event","event_id":"SECRET-ID","message":"SECRET"]],arrival:now+0.125)
        d.finish(.serviceError)
        let failure = d.load()!
        precondition(failure.serviceCode == "invalid_event" && failure.errorReferencesLastReply == true)
        precondition(failure.errorAfterReplyMs == 125)
        let sanitized = try JSONEncoder().encode(failure)
        precondition(!String(decoding:sanitized,as:UTF8.self).contains("SECRET"))
        d.start(at:now)
        d.serviceError(["code":"SECRET"],arrival:now)
        d.finish(.serviceError)
        precondition(d.load()?.serviceCode == "unclassified" && d.load()?.errorAfterReplyMs == nil)
        // A text refusal or absent command cannot establish Photos permission.
        for json in [
            #"{"type":"computer.ink","text":"没有权限","code":"permission_denied"}"#,
            #"{"type":"error","error":{"message":"permission_denied"}}"#,
            #"{"type":"computer.commands","updates":[]}"#,
            #"{"type":"response.done","response":{"status":"completed","status_details":{"reason":"content_filter"}}}"#
        ] {
            let event = try JSONSerialization.jsonObject(with:Data(json.utf8)) as! [String:Any]
            precondition(ServiceRestriction.read(event) == nil)
        }
        for (json,expected):(String,ServiceRestriction) in [
            (#"{"type":"error","error":{"code":"permission_denied","message":"SECRET"}}"#,.permission),
            (#"{"type":"error","code":"tool_unavailable"}"#,.unavailable),
            (#"{"type":"response.done","response":{"status":"failed","status_details":{"error":{"code":"unsupported_tool","message":"SECRET"}}}}"#,.unsupported),
            (#"{"type":"response.done","response":{"status":"incomplete","status_details":{"reason":"content_filter"}}}"#,.filtered)
        ] {
            let event = try JSONSerialization.jsonObject(with:Data(json.utf8)) as! [String:Any]
            precondition(ServiceRestriction.read(event) == expected && !expected.message.contains("相册"))
            d.start(at:now)
            d.serviceError(event,arrival:now)
            d.finish(.serviceError)
            let report = d.load()!
            precondition(report.serviceCode == expected.rawValue)
            let saved = try JSONEncoder().encode(report)
            precondition(!String(decoding:saved,as:UTF8.self).contains("SECRET"))
        }
        print("Structured restriction, tool availability, content filter and reply isolation passed")
        d.start(at:now)
        d.record(.launch,.deliveryFailed,since:now,link:.background)
        d.record(.launch,.accepted,since:now,link:.paired)
        d.finish(.stopped)
        let routes = d.load()!.actions
        precondition(routes.first?.link == .background && routes.last?.link == .paired)
        d.start(at:now)
        d.record(.launch,.deliveryFailed,since:now,link:.launchTimeout,pickupMs:2,serviceMs:2500)
        d.navigationFrame(delay:0.75)
        d.finish(.stopped)
        let timed = d.load()!.actions[0]
        precondition(timed.pickupMs == 2 && timed.serviceMs == 2500 && timed.screenMs == 750)
        precondition(timed.link?.blocksRepeat == false && timed.link?.needsVerification == true)
        precondition(!GlideReport.LinkPath.launchExpired.blocksRepeat)
        precondition(GlideReport.LinkPath.serviceUnavailable.blocksRepeat && GlideReport.LinkPath.launchRejected.blocksRepeat)
        try d.delete()
        precondition(d.history().isEmpty)
        precondition(d.load() == nil)
        d.start(at:now)
        d.recordResponseUsage(first)
        d.recordResponseUsage(response("only-total",["total_tokens":20]))
        d.finish(.stopped)
        precondition(d.load()?.tokens == .init(responses:2,total:132,input:nil,output:nil))
        try d.delete()
        // Read the exact 87 shape and archive it across a relaunch and two new sessions.
        var old = r
        old.build = "87"
        old.tokens = .init(responses:2,total:122,input:108,output:14)
        try JSONEncoder().encode(old).write(to:dir.appending(path:"last-run.json"))
        d.start(at:now)
        d.recordResponseUsage(response("zero",["input_tokens":0,"total_tokens":0]))
        d.finish(.stopped)
        d.start(at:now)
        d.recordResponseUsage(response("partial",["output_tokens":5]))
        d.finish(.stopped)
        let retained = GlideDiagnostics(directory:dir).history()
        precondition(retained.count == 3 && retained[2].build == "87")
        precondition(retained[2].tokens == old.tokens && retained[2].accepted == old.accepted)
        precondition(retained[1].tokens == .init(responses:1,total:0,input:0,output:nil))
        precondition(retained[0].tokens == .init(responses:1,total:nil,input:nil,output:5))
        try d.delete()
        // Verify async periodic checkpoints stay off the main actor while load()/finish() remain consistent.
        d.start(at:now-10)
        d.sharing(true)
        d.tick(unavailable:false)
        d.sharing(false)
        let checkpoint = d.load()!
        precondition(checkpoint.pauses == 1 && checkpoint.end == nil)
        d.finish(.stopped)
        precondition(d.load()?.end == .stopped)
        try d.delete()
        print("Diagnostics tests passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/{GlideDiagnostics,AccountUsage}.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check" "$tmp/report" "$@"
