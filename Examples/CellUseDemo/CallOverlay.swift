// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
@preconcurrency import AVKit
import AVFoundation
import SwiftUI
import Combine
import CoreMedia
import UIKit

// User-initiated iPad PiP for the active WebRTC call. AVKit owns its position,
// controls and dismissal. No secondary audio session, camera, or playback loop.
@MainActor final class CallOverlay: NSObject, ObservableObject, @preconcurrency AVPictureInPictureControllerDelegate {
    private enum Phase { case idle, preparing, starting, active, stopping }
    @Published private var phase: Phase = .idle
    @Published private var pending: CallCaption?
    var opened: Bool { phase == .preparing || phase == .starting || phase == .active || pending != nil }
    @Published private(set) var errorMessage: String?
    @Published var expanded = false
    var reopenOnCollapse = false
    weak var anchor: UIView? {
        didSet {
            if anchor !== oldValue {
                if phase == .idle { discardSource() }
                else if anchor == nil { clearInline() }
                log(anchor == nil ? "detach" : "attach")
            }
        }
    }
    private var inline: CaptionSurface?
    private var began = ProcessInfo.processInfo.systemUptime
    private var lastState = ""
    #if os(iOS)
    private var observations = [NSKeyValueObservation]()
    #endif

    // Never log userInfo, localizedDescription, device names or captions.
    private func failureCode(_ error: Error?) -> String {
        guard let e = error as NSError? else { return "" }
        let known = ["AVKitErrorDomain","AVFoundationErrorDomain","NSOSStatusErrorDomain",
                     "NSCocoaErrorDomain","CoreMediaErrorDomain","NSURLErrorDomain"]
        return " \(known.contains(e.domain) ? e.domain : "other")/\(e.code)"
    }

    private func log(_ event: String = "") {
        let pip = controller
        let size = anchor?.bounds.size ?? .zero
        let scene = anchor?.window?.windowScene
        var state = "\(phase) window=\(anchor?.window != nil) scene=\(String(describing:scene?.activationState))"
        state += " \(Int(size.width))×\(Int(size.height)) visible=\(readyAnchor != nil)"
        state += " source=\(pip?.contentSource != nil) possible=\(pip?.isPictureInPicturePossible == true)"
        state += " active=\(pip?.isPictureInPictureActive == true) suspended=\(pip?.isPictureInPictureSuspended == true)"
        for view in [inline,surface] {
            if let view {
                let renderer = view.display.sampleBufferRenderer
                state += " frame=\(view.last != nil)/\(renderer.status.rawValue)" + failureCode(renderer.error)
            }
        }
        guard !event.isEmpty || state != lastState else { return }
        lastState = state
        let ms = Int((ProcessInfo.processInfo.systemUptime-began)*1000)
        ControlTrace.shared.add("PiP +\(ms)ms \(event) \(state)")
    }

    func sceneChanged() { log("scene") }
    private var controller: AVPictureInPictureController?
    private weak var sourceAnchor: UIView?
    private var call: AVPictureInPictureVideoCallViewController?
    private var current: CallCaption?
    private var surface: CaptionSurface?
    private var watchdog: Task<Void,Never>?
    private var allowRestore = false

    func clearError() { errorMessage = nil }

    // A background dismissal can leave SwiftUI showing an obsolete close button.
    func reconcile() {
        guard phase == .active, let pip = controller,
              pip.contentSource == nil || (!pip.isPictureInPictureActive && !pip.isPictureInPictureSuspended) else { return }
        finish(pip)
    }

    func open(_ caption: CallCaption) {
        reconcile()
        errorMessage = nil
        if phase == .stopping {
            // Serialize a quick second tap (or collapse after Restore) with AVKit.
            pending = caption
            return
        }
        guard phase == .idle else { return }
        began = ProcessInfo.processInfo.systemUptime
        let supported = AVPictureInPictureController.isPictureInPictureSupported()
        log("open supported=\(supported)")
        #if os(iOS)
        let audio = AVAudioSession.sharedInstance()
        let route = (audio.currentRoute.inputs + audio.currentRoute.outputs).map { $0.portType.rawValue }
        let modes = Bundle.main.object(forInfoDictionaryKey:"UIBackgroundModes") as? [String] ?? []
        ControlTrace.shared.add("PiP audio \(audio.category.rawValue) \(audio.mode.rawValue) route=\(route) background=\(modes)")
        #endif
        guard supported else {
            errorMessage = "此设备不支持画中画。可在应用中查看本次对话。"
            return
        }
        current = caption
        phase = .preparing
        prepare()
        // SwiftUI can attach the source after the tap. Bound the entire wait,
        // including AVKit availability and a missing didStart callback.
        watchdog = Task { [weak self] in
            // Give AVKit its own callback budget even if readiness arrived late.
            var ticks = 0
            while ticks < 30 {
                if ticks == 3 { self?.refreshFirstFrame() }
                let preparing = self?.phase == .preparing
                guard !Task.isCancelled, self?.advanceStart() == true else { return }
                ticks = preparing && self?.phase == .starting ? 1 : ticks + 1
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            if let pip = self?.controller, pip.isPictureInPictureActive {
                self?.started(pip,event:"active observed")
                return
            }
            if let pip = self?.controller { self?.failed(pip) }
            else {
                self?.log("timeout: anchor unavailable")
                self?.close()
                self?.errorMessage = "请回到 Skydive 前台再开启悬浮对话。"
            }
        }
    }

    private var readyAnchor: UIView? {
        guard let anchor, anchor.window?.windowScene?.activationState == .foregroundActive,
              let window = anchor.window, !anchor.bounds.isEmpty,
              window.bounds.intersects(anchor.convert(anchor.bounds,to:window)) else { return nil }
        var parent: UIView? = anchor
        while let view = parent {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            if view.clipsToBounds && !view.bounds.intersects(anchor.convert(anchor.bounds,to:view)) { return nil }
            parent = view.superview
        }
        return anchor
    }

    // Give AVKit time to establish availability while the call UI is visible.
    // No caption, automatic start, or pending user request during warm-up.
    func warmUp() {
        guard phase == .idle, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        prepare()
    }

    private func prepare() {
        guard let anchor = readyAnchor else { return }
        if sourceAnchor === anchor, controller?.contentSource != nil {
            if let current, surface == nil || inline == nil {
                render(current)
                call?.view.layoutIfNeeded()
                log("reuse")
            }
            return
        }
        discardSource()
        let call = AVPictureInPictureVideoCallViewController()
        call.preferredContentSize = CGSize(width:360,height:160)
        call.view.frame = CGRect(origin:.zero,size:call.preferredContentSize)
        call.view.layoutIfNeeded()
        self.call = call
        if let current { render(current) }
        call.view.layoutIfNeeded()
        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView:anchor, contentViewController:call)
        let pip = AVPictureInPictureController(contentSource:source)
        pip.canStartPictureInPictureAutomaticallyFromInline = false
        pip.delegate = self
        sourceAnchor = anchor
        controller = pip
        allowRestore = true
        #if os(iOS)
        observations = [\AVPictureInPictureController.isPictureInPicturePossible,
                        \AVPictureInPictureController.isPictureInPictureActive,
                        \AVPictureInPictureController.isPictureInPictureSuspended].map { path in
            pip.observe(path,options:[.new]) { [weak self] _,_ in
                Task { @MainActor [weak self] in self?.log() }
            }
        }
        #endif
        log("source prepared")
    }

    private func refreshFirstFrame() {
        guard phase == .preparing, readyAnchor != nil, let current,
              inline?.display.sampleBufferRenderer.status == .unknown else { return }
        // A static caption may have been queued during a layout transaction.
        log("first frame pending")
        render(current,force:true)
    }

    private func advanceStart() -> Bool {
        guard phase == .preparing || phase == .starting else { return false }
        if phase == .preparing { prepare() }
        log()
        guard let pip = controller else { return true }
        if pip.isPictureInPictureActive {
            started(pip,event:"active observed")
            return false
        }
        guard let anchor = readyAnchor else { return true }
        if phase == .starting && (sourceAnchor !== anchor || pip.contentSource == nil) {
            // Serialize replacement with the in-flight start, just like a rapid reopen.
            pending = current
            allowRestore = false
            stopping(pip)
            pip.stopPictureInPicture()
            return false
        }
        if phase == .preparing, let current {
            // Recheck asynchronous renderer failures, even on a static screen.
            if surface?.display.sampleBufferRenderer.status == .failed || inline?.display.sampleBufferRenderer.status == .failed {
                log("renderer failed")
                render(current,force:true)
                return true
            }
            guard surface?.last == current, inline?.last == current,
                  inline?.display.sampleBufferRenderer.status == .rendering,
                  pip.isPictureInPicturePossible else { return true }
            phase = .starting
            log("start")
            pip.startPictureInPicture()
        }
        return true
    }

    func update(_ caption: CallCaption, force: Bool = false) {
        if pending != nil { pending = caption; return }
        guard opened else { return }
        current = caption
        render(caption,force:force)
    }

    // Keep the video call and PiP alive across privacy changes. Remove the
    // previous image and its cache before submitting anything to a fresh layer.
    private func render(_ caption: CallCaption, force: Bool = false, retry: Bool = true) {
        guard let call else { return }
        // AVKit animates from a visible in-call layer. Keep it until handoff.
        if phase == .preparing || phase == .starting, let anchor {
            if inline?.last?.hidden != caption.hidden || inline?.superview !== anchor ||
               inline?.display.sampleBufferRenderer.status == .failed {
                clearInline()
                let preview = CaptionSurface(frame:anchor.bounds)
                preview.autoresizingMask = [.flexibleWidth,.flexibleHeight]
                anchor.addSubview(preview)
                anchor.layoutIfNeeded()
                inline = preview
            }
            if let inline, !inline.show(caption,force:force) {
                log("inline enqueue failed")
                if retry { retryFrame(on:inline) } else { inline.clear() }
            }
        }
        if let surface, surface.superview === call.view, surface.last?.hidden == caption.hidden,
           surface.show(caption,force:force) { return }
        if surface?.display.sampleBufferRenderer.status == .failed { log("content renderer failed") }
        discardSurface()
        let bounds = call.view.bounds
        let frame = bounds.width > 0 && bounds.height > 0 ? bounds : CGRect(x:0,y:0,width:360,height:160)
        let view = CaptionSurface(frame:frame)
        view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        call.view.addSubview(view)
        surface = view
        view.onResizeFailure = { [weak self] failed in self?.retryFrame(on:failed) }
        if !view.show(caption) {
            log("enqueue failed")
            if retry { retryFrame(on:view) }
            else {
                view.clear()
                errorMessage = "暂时无法显示悬浮对话，会话仍在继续。"
            }
        }
    }

    private func retryFrame(on view: CaptionSurface) {
        view.clear()
        // A static hidden caption might never receive another text event.
        // Retry once using only the latest state, never a captured old frame.
        Task { [weak self, weak view] in
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            guard let self, let view, (self.surface === view || self.inline === view), let current = self.current else { return }
            self.render(current,force:true,retry:false)
        }
    }

    private func discardSurface() {
        surface?.clear()
        surface?.removeFromSuperview()
        surface = nil
    }

    private func clearInline() {
        inline?.clear()
        inline?.removeFromSuperview()
        inline = nil
    }

    private func discardSource() {
        #if os(iOS)
        observations.removeAll()
        #endif
        clearInline()
        controller?.delegate = nil
        controller?.contentSource = nil
        controller = nil
        sourceAnchor = nil
        discardSurface()
        call = nil
    }

    func endSession() {
        expanded = false
        close()
        // A new session must not queue behind an old or missing didStop.
        if let controller { finish(controller) }
    }

    func pause() {
        pending = nil
        reopenOnCollapse = false
        if phase == .idle { discardSource() }
        if phase == .preparing || phase == .starting { close() }
    }

    func close() {
        pending = nil
        allowRestore = false
        reopenOnCollapse = false
        errorMessage = nil
        current = nil
        if phase == .idle || phase == .preparing {
            watchdog?.cancel()
            watchdog = nil
            discardSource()
            phase = .idle
            return
        }
        guard let pip = controller, phase != .stopping else { return }
        stopping(pip)
        pip.stopPictureInPicture()
    }

    private func stopping(_ pip: AVPictureInPictureController) {
        guard controller === pip, phase != .stopping else { return }
        phase = .stopping
        clearInline()
        log("stopping")
        current = nil
        surface?.clear()
        watchdog?.cancel()
        watchdog = Task { [weak self, weak pip] in
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            guard let self, let pip, self.controller === pip else { return }
            if pip.isPictureInPictureActive || pip.isPictureInPictureSuspended {
                self.pending = nil
                self.errorMessage = "画中画尚未关闭，请关闭系统小窗后重试。"
            }
            self.finish(pip)
        }
    }

    private func finish(_ pip: AVPictureInPictureController) {
        guard controller === pip else { return }
        watchdog?.cancel()
        watchdog = nil
        current = nil
        discardSource()
        phase = .idle
        if let next = pending {
            pending = nil
            open(next)
        }
    }

    private func failed(_ pip: AVPictureInPictureController) {
        guard controller === pip else { return }
        if phase == .stopping { finish(pip); return }
        let reason: String
        if phase == .starting { reason = "系统启动画中画超时" }
        else if readyAnchor == nil { reason = "请回到前台并确保通话画面可见" }
        else if surface?.last == nil || inline?.last == nil || inline?.display.sampleBufferRenderer.status != .rendering {
            reason = "画中画首帧未就绪"
        } else { reason = "系统画中画尚不可用" }
        log("timeout " + reason)
        if pip.isPictureInPictureActive || phase == .starting { close() }
        else { finish(pip) }
        errorMessage = "\(reason)。会话仍在继续，可在应用中查看对话。"
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard controller === pip else { return }
        log("failedToStart 系统拒绝启动" + failureCode(error))
        if phase != .stopping { errorMessage = "系统未能启动画中画，请检查设置或关闭其他画中画。会话仍在继续。" }
        finish(pip)
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pip: AVPictureInPictureController) {
        guard controller === pip, phase == .starting else { return }
        log("willStart")
        if let current { render(current,force:true) }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pip: AVPictureInPictureController) {
        started(pip,event:"didStart")
    }

    private func started(_ pip: AVPictureInPictureController, event: String) {
        guard controller === pip else { return }
        log(event)
        if phase == .stopping || phase == .idle { pip.stopPictureInPicture(); return }
        clearInline()
        watchdog?.cancel()
        watchdog = nil
        phase = .active
        if let current { render(current,force:true) }
    }

    func pictureInPictureController(_ pip: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler complete: @escaping @Sendable (Bool) -> Void) {
        guard controller === pip, allowRestore else { complete(false); return }
        stopping(pip)
        log("restore")
        reopenOnCollapse = true
        expanded = true
        complete(true)
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ pip: AVPictureInPictureController) {
        if controller === pip { log("willStop") }
        stopping(pip)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pip: AVPictureInPictureController) {
        if controller === pip { log("didStop") }
        finish(pip)
    }
}

struct CallOverlayButtons: View {
    @ObservedObject var overlay: CallOverlay
    let live: GlideLive

    var body: some View {
        Button { live.toggleOverlay() } label: {
            Label(overlay.opened ? "关闭悬浮" : "悬浮对话",
                  systemImage:overlay.opened ? "pip.exit" : "pip.enter")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal,16).frame(minHeight:46)
                .background(.white.opacity(0.85),in:Capsule())
        }.buttonStyle(.plain)
        .disabled(live.paused && !overlay.opened)
        .accessibilityHint("在其他应用上方显示本次会话的状态和对话")
        .alert("悬浮对话",isPresented:Binding(get:{ overlay.errorMessage != nil },
            set:{ if !$0 { overlay.clearError() } })) {
            Button("好",role:.cancel) {}
        } message: { Text(overlay.errorMessage ?? "") }

        Button { overlay.reopenOnCollapse = false; overlay.expanded = true } label: {
            Image(systemName:"text.bubble").font(.headline).frame(width:46,height:46)
                .background(.white.opacity(0.85),in:Circle())
        }.buttonStyle(.plain).accessibilityLabel("本次对话")
        .sheet(isPresented:$overlay.expanded,onDismiss:{
            if overlay.reopenOnCollapse && live.streaming && !overlay.opened {
                live.toggleOverlay()
            }
            overlay.reopenOnCollapse = false
        }) { CallHistory(live:live,overlay:overlay) }
    }
}

// Mount on the call artwork. Ignore detach events from an older layout.
struct OverlayAnchor: UIViewRepresentable {
    let overlay: CallOverlay
    final class SourceView: UIView {
        weak var owner: CallOverlay?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { owner?.anchor = self }
            else if owner?.anchor === self { owner?.anchor = nil }
        }
    }
    func makeUIView(context: Context) -> SourceView {
        let view = SourceView()
        view.isUserInteractionEnabled = false
        view.owner = overlay
        return view
    }
    func updateUIView(_ view: SourceView, context: Context) {
        if view.owner !== overlay, view.owner?.anchor === view { view.owner?.anchor = nil }
        view.owner = overlay
        if view.window != nil && overlay.anchor?.window == nil { overlay.anchor = view }
    }
    static func dismantleUIView(_ view: SourceView, coordinator: ()) {
        if view.owner?.anchor === view { view.owner?.anchor = nil }
        view.owner = nil
    }
}

private struct CallHistory: View {
    let live: GlideLive
    @ObservedObject var overlay: CallOverlay
    @AppStorage("replies.private") private var hidePreviews = false
    @AppStorage("captions.onDevice") private var onDevice = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:16) {
                    Text(live.paused ? "已暂停" : live.issue?.title ?? live.note?.title ?? "正在聆听")
                        .font(.headline).foregroundStyle(.secondary)
                    if hidePreviews { Text(CallCaption.hiddenMessage) }
                    ForEach(hidePreviews ? [] : live.conversation.lines) { line in
                        VStack(alignment:.leading,spacing:5) {
                            Text(line.speaker).font(.subheadline.bold())
                                .foregroundStyle(line.user ? Color.blue : Color.secondary)
                            Text(verbatim:line.text).textSelection(.enabled)
                                .multilineTextAlignment(.leading).privacySensitive()
                        }
                        .padding(14).background(line.user ? Color.blue.opacity(0.09) : Color.secondary.opacity(0.09),
                                                in:RoundedRectangle(cornerRadius:18))
                        .frame(maxWidth:.infinity,alignment:line.user ? .trailing : .leading)
                    }
                }.padding()
            }.defaultScrollAnchor(.bottom)
            .navigationTitle("本次对话").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("收起") { overlay.expanded = false } }
            .safeAreaInset(edge:.bottom) {
                VStack(spacing:10) {
                    if !live.paused && !live.localSpeechRunning {
                        Text(onDevice ? "本机转写暂不可用，仅显示服务端返回的内容。" : "未收到语音文字时，可在设置中开启「本机中文转写」。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    HStack(spacing:24) {
                        if !live.paused { Button("暂停共享") { live.pause() } }
                        Button("停止会话",role:.destructive) { live.stop() }
                    }
                }.frame(maxWidth:.infinity).padding().background(.bar)
            }
        }.presentationDetents([.medium,.large])
    }
}

// Render a new local caption only on a change. The display layer retains the
// last frame; neither the display refresh rate nor WebRTC drives this work.
@MainActor private final class CaptionSurface: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var display: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    private(set) var last: CallCaption?
    var onResizeFailure: ((CaptionSurface) -> Void)?
    private var expanded = false

    override func layoutSubviews() {
        super.layoutSubviews()
        // On systems that resize the content view with PiP, show more turns.
        let large = bounds.width >= 420
        guard large != expanded else { return }
        expanded = large
        if let last, !show(last,force:true) { onResizeFailure?(self) }
    }

    func clear() {
        last = nil
        display.sampleBufferRenderer.flush(removingDisplayedImage:true, completionHandler:nil)
    }

    func show(_ caption: CallCaption, force: Bool = false) -> Bool {
        let renderer = display.sampleBufferRenderer
        guard renderer.status != .failed else { return false }
        if renderer.requiresFlushToResumeDecoding { renderer.flush(); last = nil }
        if !force && last == caption { return true }
        guard enqueue(caption), renderer.status != .failed else { return false }
        last = caption
        return true
    }

    private func enqueue(_ caption: CallCaption) -> Bool {
        guard let pixels = draw(caption) else { return false }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator:kCFAllocatorDefault,
            imageBuffer:pixels,formatDescriptionOut:&format) == noErr, let format else { return false }
        var timing = CMSampleTimingInfo(duration:.invalid,
            presentationTimeStamp:CMClockGetTime(CMClockGetHostTimeClock()),decodeTimeStamp:.invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator:kCFAllocatorDefault,
            imageBuffer:pixels,formatDescription:format,sampleTiming:&timing,
            sampleBufferOut:&sample) == noErr, let sample else { return false }
        // The image buffer contains one video sample. Core Media owns the
        // mutable per-sample dictionary for the lifetime of the sample.
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:true),
              CFArrayGetCount(attachments) == 1,
              let first = CFArrayGetValueAtIndex(attachments,0) else { return false }
        let flags = Unmanaged<CFMutableDictionary>.fromOpaque(first).takeUnretainedValue()
        CFDictionarySetValue(flags,Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        display.sampleBufferRenderer.enqueue(sample)
        return true
    }

    private func draw(_ caption: CallCaption) -> CVPixelBuffer? {
        let width = 720, height = 320
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String:Any]]
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault,width,height,kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary,&pixel) == kCVReturnSuccess, let pixel,
              CVPixelBufferLockBaseAddress(pixel,[]) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixel,[]) }
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data:CVPixelBufferGetBaseAddress(pixel),width:width,height:height,
            bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(pixel),
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:flags) else { return nil }
        context.translateBy(x:0,y:CGFloat(height))
        context.scaleBy(x:1,y:-1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        UIColor(red:0.045,green:0.067,blue:0.12,alpha:1).setFill()
        context.fill(CGRect(x:0,y:0,width:CGFloat(width),height:CGFloat(height)))
        let tint = caption.warning ? UIColor.systemOrange : UIColor(red:0.35,green:0.83,blue:1,alpha:1)
        UIImage(named:"SkydiveMark")?.withTintColor(tint,renderingMode:.alwaysOriginal)
            .draw(in:CGRect(x:32,y:22,width:42,height:42))
        let header = "Skydive  ·  " + caption.title
        (header as NSString).draw(at:CGPoint(x:88,y:23),
            withAttributes:[.font:UIFont.systemFont(ofSize:31,weight:.semibold),.foregroundColor:tint])
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let lines = caption.visibleLines(expanded:expanded)
        if lines.isEmpty {
            (caption.body as NSString).draw(with:CGRect(x:34,y:90,width:652,height:202),
                options:[.usesLineFragmentOrigin,.truncatesLastVisibleLine],
                attributes:[.font:UIFont.systemFont(ofSize:40,weight:.medium),
                            .foregroundColor:UIColor.white,.paragraphStyle:style],context:nil)
        } else {
            let step = 216 / CGFloat(lines.count)
            let size: CGFloat = lines.count > 2 ? 32 : 38
            for (index,line) in lines.enumerated() {
                let color = line.user ? UIColor(red:0.5,green:0.88,blue:1,alpha:1) : UIColor.white
                let label = line.speaker + "   " + line.text.prefix(240).split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
                (label as NSString).draw(with:CGRect(x:34,y:85+step*CGFloat(index),width:652,height:step-5),
                    options:[.usesLineFragmentOrigin,.truncatesLastVisibleLine],
                    attributes:[.font:UIFont.systemFont(ofSize:size,weight:.medium),
                                .foregroundColor:color,.paragraphStyle:style],context:nil)
            }
        }
        return pixel
    }
}
