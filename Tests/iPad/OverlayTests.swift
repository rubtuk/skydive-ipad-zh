// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Run the real toggle, timers and delegate callbacks without an AVKit window.
@MainActor final class ControlTrace {
    static let shared = ControlTrace()
    var rows = [String]()
    func add(_ text: String) { rows.append(text) }
}
protocol ObservableObject {}
@MainActor protocol UIViewRepresentable {}
typealias Context = Void
@propertyWrapper struct Published<Value> { var wrappedValue: Value }
protocol AVPictureInPictureControllerDelegate {}
@MainActor struct UIDevice {
    enum Idiom { case pad }
    static let current = UIDevice()
    let userInterfaceIdiom = Idiom.pad
}

@MainActor class UIView {
    enum State { case foregroundActive, background }
    enum Mask { case flexibleWidth, flexibleHeight }
    var activationState = State.foregroundActive
    var alpha = 1.0, clipsToBounds = false
    var frame: CGRect { get { bounds } set { bounds = newValue } }
    func layoutIfNeeded() { layoutSubviews() }
    func convert(_ rect: CGRect, to: UIView?) -> CGRect { rect }
    var attached = true, isHidden = false, isUserInteractionEnabled = true
    func didMoveToWindow() {}
    var window: UIView? { attached ? self : nil }
    var windowScene: UIView? { self }
    var bounds = CGRect(x:0, y:0, width:360, height:160)
    var autoresizingMask: [Mask] = []
    weak var superview: UIView?
    var child: UIView?
    init() {}
    init(frame:CGRect) { bounds = frame }
    func addSubview(_ view:UIView) { child = view; view.superview = self }
    func removeFromSuperview() { superview?.child = nil; superview = nil }
    func layoutSubviews() {}
}
@MainActor final class TestDisplay {
    enum Status: Int { case unknown, rendering, failed }
    var error: Error?
    var status = Status.rendering
    var sampleBufferRenderer: TestDisplay { self }
    var requiresFlushToResumeDecoding = false
    var image: CallCaption?
    static var failNextFrame = false
    var frames = 0
    func flush() { requiresFlushToResumeDecoding = false }
    func flush(removingDisplayedImage:Bool, completionHandler:(() -> Void)?) {
        if removingDisplayedImage { image = nil }
        completionHandler?()
    }
    func enqueue(_ caption: CallCaption) -> Bool {
        if Self.failNextFrame { Self.failNextFrame = false; return false }
        frames += 1
        image = caption
        return true
    }
}
@MainActor final class AVPictureInPictureVideoCallViewController {
    var preferredContentSize = CGSize(width:0, height:0)
    let view = UIView()
}
@MainActor final class AVPictureInPictureController {
    struct ContentSource {
        let activeVideoCallSourceView: UIView
        let contentViewController: AVPictureInPictureVideoCallViewController
    }
    static var latest: AVPictureInPictureController!
    static var supported = true
    static func isPictureInPictureSupported() -> Bool { supported }
    var canStartPictureInPictureAutomaticallyFromInline = true
    weak var delegate: CallOverlay?
    var contentSource: ContentSource?
    var isPictureInPicturePossible = true
    var isPictureInPictureActive = false
    var isPictureInPictureSuspended = false
    var starts = 0, stops = 0
    var surface: CaptionSurface { contentSource!.contentViewController.view.child as! CaptionSurface }
    init(contentSource:ContentSource) { self.contentSource = contentSource; Self.latest = self }
    func startPictureInPicture() { starts += 1 }
    func stopPictureInPicture() { stops += 1 }
    func started() {
        isPictureInPictureActive = true
        delegate?.pictureInPictureControllerDidStartPictureInPicture(self)
    }
    func stopped() {
        isPictureInPictureActive = false
        delegate?.pictureInPictureControllerDidStopPictureInPicture(self)
        precondition(contentSource == nil && delegate == nil)
    }
}

@MainActor @main struct OverlayTests {
    typealias PiP = AVPictureInPictureController
    static func starting() async throws -> PiP {
        let pip = PiP.latest!
        for _ in 0..<100 {
            if pip.starts == 1 { return pip }
            try await Task.sleep(for:.milliseconds(5))
        }
        fatalError("PiP start not requested")
    }
    static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        fatalError("Timed out waiting for AVKit lifecycle change")
    }

    static func privacyCycles() async throws {
        let live = Session(), overlay = live.overlay, anchor = UIView()
        let key = "replies.private", defaults = UserDefaults.standard
        let previous = defaults.object(forKey:key)
        defer { defaults.set(previous,forKey:key) }
        func hide(_ enabled: Bool) {
            defaults.set(enabled,forKey:key)
            live.refreshOverlay(force:true)
        }
        func checkHidden(_ pip: PiP, _ title: String) {
            let frame = pip.surface.display.image!
            precondition(frame.hidden && frame.title == title && frame.body == "已隐藏对话预览")
            precondition(frame.lines.isEmpty && frame.visibleLines(expanded:true).isEmpty)
            precondition(pip.surface.last == frame && overlay.opened && pip.stops == 0)
        }

        overlay.anchor = anchor
        hide(true)
        for _ in 0..<10 {
            live.toggleOverlay()
            let pip = try await starting()
            pip.started()
            checkHidden(pip,"正在聆听")
            live.toggleOverlay()
            pip.stopped()
            precondition(!overlay.opened)
        }
        live.note = SessionNote(.reply,"回复正文")!
        live.conversation.speech(id:"1",text:"语音正文",final:true)
        live.conversation.reply(live.note!)
        for i in 0..<10 {
            let hidden = i.isMultiple(of:2)
            hide(hidden)
            live.toggleOverlay()
            let pip = try await starting()
            if hidden { checkHidden(pip,"回复") }
            else { precondition(pip.surface.last?.lines.count == 2) }
            pip.started()
            hide(false)
            let exposed = pip.surface
            precondition(exposed.display.image?.lines.map(\.text) == ["语音正文","回复正文"])
            hide(true)
            precondition(exposed.superview == nil && exposed.last == nil && exposed.display.image == nil)
            checkHidden(pip,"回复")
            let display = pip.surface.display, count = display.frames
            live.refreshOverlay()
            precondition(display.frames == count)
            anchor.activationState = .background
            pip.isPictureInPictureActive = false
            pip.isPictureInPictureSuspended = true
            overlay.reconcile()
            display.image = nil
            anchor.activationState = .foregroundActive
            pip.isPictureInPictureActive = true
            pip.isPictureInPictureSuspended = false
            overlay.reconcile()
            live.refreshOverlay(force:true)
            checkHidden(pip,"回复")
            precondition(display.frames == count + 1)
            display.requiresFlushToResumeDecoding = true
            live.refreshOverlay()
            precondition(!display.requiresFlushToResumeDecoding && display.frames == count + 2)
            display.status = .failed
            live.refreshOverlay()
            checkHidden(pip,"回复")
            precondition(pip.surface.display !== display && display.image == nil)
            pip.surface.removeFromSuperview()
            live.refreshOverlay(force:true)
            checkHidden(pip,"回复")
            hide(false)
            precondition(PiP.latest === pip && pip.starts == 1 && pip.stops == 0)
            precondition(pip.surface.last?.lines.count == 2)
            live.toggleOverlay()
            pip.stopped()
            precondition(!overlay.opened)
        }

        // Settings can change while awaiting attachment or a queued reopen.
        anchor.attached = false
        live.toggleOverlay()
        let old = PiP.latest
        hide(true)
        try await Task.sleep(for:.milliseconds(120))
        precondition(overlay.opened && PiP.latest === old)
        let source = OverlayAnchor(overlay:overlay)
        let stale = source.makeUIView(context:())
        stale.didMoveToWindow()
        let next = source.makeUIView(context:())
        next.bounds.size.width = 0
        next.didMoveToWindow()
        source.updateUIView(stale,context:())
        precondition(overlay.anchor === next)
        stale.attached = false
        stale.didMoveToWindow()
        OverlayAnchor.dismantleUIView(stale,coordinator:())
        precondition(overlay.anchor === next)
        try await Task.sleep(for:.milliseconds(120))
        precondition(PiP.latest === old)
        next.bounds.size.width = 320
        try await waitUntil { PiP.latest !== old }
        let detached = try await starting()
        checkHidden(detached,"回复")
        anchor.attached = true
        overlay.anchor = anchor
        try await waitUntil { detached.stops == 1 }
        hide(false)
        detached.stopped()
        let rebound = try await starting()
        precondition(rebound.contentSource?.activeVideoCallSourceView === anchor)
        rebound.started()
        precondition(rebound.surface.last?.lines.count == 2)
        live.toggleOverlay()
        live.toggleOverlay()
        hide(true)
        rebound.stopped()
        let reopened = try await starting()
        checkHidden(reopened,"回复")
        reopened.started()
        hide(false)
        let unmasked = reopened.surface
        TestDisplay.failNextFrame = true
        hide(true)
        precondition(unmasked.display.image == nil && reopened.surface.display.image == nil)
        try await waitUntil { reopened.surface.display.image != nil }
        checkHidden(reopened,"回复")
        reopened.surface.display.status = .failed
        reopened.surface.bounds.size.width = 500
        reopened.surface.layoutSubviews()
        try await waitUntil { reopened.surface.display.image != nil }
        checkHidden(reopened,"回复")
        live.paused = true
        overlay.pause()
        live.conversation = CallConversation()
        live.note = nil
        live.refreshOverlay()
        checkHidden(reopened,"已暂停")
        live.paused = false
        live.refreshOverlay()
        checkHidden(reopened,"正在聆听")
        live.quietInput = true
        live.refreshOverlay()
        checkHidden(reopened,ControlIssue.silent.title)
        live.quietInput = false
        let previousLayer = reopened.surface
        overlay.endSession()
        precondition(reopened.stops == 1 && reopened.contentSource == nil && reopened.delegate == nil)
        precondition(!overlay.opened && !overlay.expanded && !overlay.reopenOnCollapse)
        precondition(previousLayer.display.image == nil && previousLayer.last == nil)
        hide(false)
        live.toggleOverlay()
        let restarted = try await starting()
        restarted.started()
        overlay.pictureInPictureControllerDidStopPictureInPicture(reopened)
        precondition(restarted !== reopened && overlay.opened && restarted.surface.last?.lines.isEmpty == true)
        overlay.endSession()
        overlay.anchor = nil
        live.toggleOverlay()
        overlay.endSession()
        overlay.anchor = anchor
        try await Task.sleep(for:.milliseconds(130))
        precondition(!overlay.opened && PiP.latest === restarted)
        print("Preview privacy ×10, foreground redraw, layer and anchor recovery, queued reopen, pause/resume and session restart passed (AVKit doubles)")
    }

    static func readiness() async throws {
        let live = Session(), anchor = UIView(), overlay = live.overlay
        let logs = ControlTrace.shared
        overlay.anchor = anchor
        overlay.warmUp()
        let warm = PiP.latest!
        precondition(!overlay.opened && warm.starts == 0 && anchor.child == nil)
        precondition(!warm.canStartPictureInPictureAutomaticallyFromInline)
        live.toggleOverlay()
        let reused = try await starting()
        precondition(reused === warm && reused.surface.last != nil)
        reused.started()
        reused.stopped()
        overlay.warmUp()
        let unused = PiP.latest!
        overlay.endSession()
        precondition(unused.contentSource == nil && unused.starts == 0 && unused.stops == 0)
        anchor.alpha = 0
        let previous = PiP.latest
        live.toggleOverlay()
        try await Task.sleep(for:.milliseconds(130))
        precondition(PiP.latest === previous)
        TestDisplay.failNextFrame = true
        anchor.alpha = 1
        try await waitUntil { PiP.latest !== previous }
        let pip = PiP.latest!
        pip.isPictureInPicturePossible = false
        try await waitUntil { (anchor.child as? CaptionSurface)?.last != nil }
        let inline = anchor.child as! CaptionSurface
        inline.display.status = .unknown
        pip.isPictureInPicturePossible = true
        try await Task.sleep(for:.milliseconds(150))
        precondition(pip.starts == 0)
        inline.display.status = .rendering
        try await waitUntil { pip.starts == 1 }
        overlay.pictureInPictureControllerWillStartPictureInPicture(pip)
        pip.isPictureInPicturePossible = false
        pip.isPictureInPictureActive = true // didStart missing
        try await waitUntil { anchor.child == nil }
        precondition(pip.starts == 1 && overlay.opened && inline.last == nil)
        pip.stopped()
        live.toggleOverlay()
        let rejected = try await starting()
        let error = NSError(domain:"AVKitErrorDomain",code:-1001,userInfo:[NSLocalizedDescriptionKey:"PRIVATE"])
        overlay.pictureInPictureController(rejected,failedToStartPictureInPictureWithError:error)
        precondition(logs.rows.last!.contains("AVKitErrorDomain/-1001") && !overlay.opened)
        live.toggleOverlay()
        let unavailable = PiP.latest!
        unavailable.isPictureInPicturePossible = false
        for _ in 0..<90 {
            if !overlay.opened { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        precondition(unavailable.starts == 0 && overlay.errorMessage?.contains("尚不可用") == true)
        precondition(!logs.rows.contains { $0.contains("PRIVATE") || $0.contains("语音正文") || $0.contains("回复正文") })
        precondition(live.streaming && anchor.child == nil)
        print("Inline readiness, active without didStart, unavailable vs refusal and redacted diagnostics passed")
    }

    static func main() async throws {
        let live = Session(), anchor = UIView(), overlay = live.overlay
        overlay.anchor = anchor
        for i in 0..<10 {
            let old = PiP.latest
            live.toggleOverlay()
            let pip = try await starting()
            precondition(old !== pip && overlay.opened && pip.contentSource != nil)
            pip.started()
            anchor.activationState = .background
            if i.isMultiple(of:2) {
                overlay.pictureInPictureControllerWillStopPictureInPicture(pip)
            } else {
                anchor.activationState = .foregroundActive
                live.toggleOverlay()
                precondition(pip.stops == 1)
            }
            pip.stopped()
            anchor.activationState = .foregroundActive
            precondition(!overlay.opened && !overlay.expanded)
        }

        live.toggleOverlay()
        let first = try await starting()
        first.started()
        live.toggleOverlay()
        live.toggleOverlay() // before didStop
        precondition(PiP.latest === first)
        first.stopped()
        let second = try await starting()
        second.started()
        overlay.pictureInPictureControllerDidStopPictureInPicture(first)
        precondition(overlay.opened && second !== first)
        overlay.pictureInPictureController(second,restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:{
            precondition($0)
        })
        precondition(overlay.expanded && overlay.reopenOnCollapse && !overlay.opened)
        overlay.expanded = false
        live.toggleOverlay()
        second.stopped()
        let restored = try await starting()
        restored.started()
        overlay.pause()
        precondition(overlay.opened && !overlay.reopenOnCollapse)
        restored.isPictureInPictureActive = false // dismissal with missing didStop
        live.toggleOverlay()
        let replacement = try await starting()
        precondition(replacement !== restored && restored.contentSource == nil)
        overlay.pictureInPictureController(replacement,failedToStartPictureInPictureWithError:CancellationError())
        precondition(!overlay.opened && overlay.errorMessage != nil)
        live.toggleOverlay()
        let interrupted = try await starting()
        overlay.pause()
        interrupted.started() // late start must be stopped, not resurrected
        interrupted.stopped()
        precondition(!overlay.opened)
        live.toggleOverlay()
        let ended = try await starting()
        ended.started()
        live.toggleOverlay()
        live.toggleOverlay()
        overlay.close()
        ended.stopped()
        precondition(!overlay.opened && PiP.latest === ended)
        PiP.supported = false
        live.toggleOverlay()
        precondition(!overlay.opened && overlay.errorMessage != nil)
        PiP.supported = true
        live.toggleOverlay()
        PiP.latest.isPictureInPicturePossible = false
        try await Task.sleep(for:.milliseconds(130))
        precondition(PiP.latest.starts == 0)
        PiP.latest.isPictureInPicturePossible = true
        let delayed = try await starting()
        // Simulate missing start and stop callbacks and verify eventual retry.
        for _ in 0..<160 {
            if delayed.contentSource == nil { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        precondition(!overlay.opened && delayed.contentSource == nil && overlay.errorMessage != nil)
        precondition(overlay.errorMessage?.contains("超时") == true && delayed.starts == 1)
        live.toggleOverlay()
        let retry = try await starting()
        retry.started()
        retry.stopped()
        precondition(live.streaming && !overlay.opened)
        try await privacyCycles()
        try await readiness()
        print("PiP toggle ×10, background close, rapid restart, restore, pause, failure and timeout passed (AVKit doubles)")
    }
}
