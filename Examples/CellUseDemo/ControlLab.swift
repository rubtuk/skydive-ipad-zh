// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import SwiftUI
import UIKit
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
import PhoneProbeCore
import CellUse

private func machineName() -> String {
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of:info.machine) { String(decoding:$0.prefix { $0 != 0 },as:UTF8.self) }
}

struct ControlLab: View {
    let model: ProbeModel
    private let trace = ControlTrace.shared
    @Environment(\.scenePhase) private var phase
    @State private var peer = ""
    @State private var job: Task<Void,Never>?
    @State private var status = "先测试连接，再进入九宫格。"
    @State private var screen: UIScreen?
    @State private var sample = ""
    @State private var testName = ""
    @FocusState private var typing: Bool

    private var route: String {
        guard let r = try? ConnectionRoute(mode:.localVPN,peer:model.vpnPeer) else { return "地址无效" }
        return VPNRouteCheck.status(for:r) == .tunnel ? "已检测到 utun 路由" : "目标未走外部隧道"
    }

    var body: some View {
        Form {
            Section("画面通道 · 构建 " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—")) {
                LabeledContent("当前模式",value:"独立截图 · 不开启 HEVC 共享")
                Text("退出诊断或切到后台会断开本地测试。若在系统设置中停止共享，系统会同时取消配对。")
                    .font(.footnote).foregroundStyle(.secondary)
                if job != nil {
                    Button("停止测试",role:.destructive) { job?.cancel() }
                }
                Text(status).font(.footnote)
            }
            Section("设备与画面") {
                LabeledContent(machineName(),value:(deviceLabel == "iPad" ? "iPadOS " : "iOS ") + UIDevice.current.systemVersion)
                TimelineView(.periodic(from:.now,by:1)) { _ in
                    VStack(spacing:8) {
                        if let s = screen {
                            LabeledContent("物理 px",value:size(s.nativeBounds))
                            LabeledContent("全屏 pt",value:size(s.bounds))
                            LabeledContent("scale / nativeScale",value:"\(s.scale) / \(s.nativeScale)")
                        }
                        if model.hasSession, let frame = model.latestFrame {
                            LabeledContent("截图 px",value:"\(frame.image.width) × \(frame.image.height)")
                            if let g = frame.glideGeometry {
                                let video = g.video(.preferred)
                                LabeledContent("截图方向",value:String(describing:g.orientation))
                                LabeledContent("视频编码目标",value:"\(video.width) × \(video.height)")
                                LabeledContent("截图 / 视频",value:String(format:"%.3f × %.3f",Double(g.displayedPixels.width)/Double(video.width),Double(g.displayedPixels.height)/video.content.height))
                            }
                        }
                        LabeledContent("回环路由",value:route)
                        LabeledContent("本次客户端配对验证成功次数",value:String(model.routeSnapshot.verificationSuccesses))
                        LabeledContent("配对",value:model.hasSession ? "会话已建立" : UserDefaults.standard.bool(forKey:"glide.connectedOnce") ? "曾连接，待验证" : "未验证")
                        LabeledContent("设备会话",value:model.closing ? "正在关闭" : model.hasSession ? "已建立" : model.connecting ? "连接中" : "当前无会话")
                        Text(trace.connection).font(.footnote).foregroundStyle(.secondary)
                        if model.hasSession {
                            LabeledContent("截图来源",value:FrameSample(bits:skydive_frame_sample()).captureSource)
                            let evidence = skydive_dvt_evidence()
                            if evidence != 0 {
                                LabeledContent("DVT 首帧 / 收到张数",value:DVTReport(bits:evidence).description)
                            }
                        }
                        LabeledContent("截图",value:fresh ? "有新帧" : "无新帧")
                        LabeledContent("触控",value:model.gridGeometry != nil ? "通道就绪，需测命中" : "未就绪")
                        LabeledContent("应用启动服务",value:skydive_launch_available() ? "可请求" : "不可用")
                    }
                }
            }
            if model.hasSession, let frame = model.latestFrame {
                AlignmentSection(frame:frame,model:model).id(frame.correctionKey).disabled(job != nil)
            }
            Section("四向诊断 · 历史样本，以时间为准") {
                Text(trace.current).font(.caption.monospaced())
                ForEach(1...4,id:\.self) { index in
                    DisclosureGroup(FrameSample.label(index)) {
                        Text(trace.byDirection[index] ?? "待真机采样").font(.caption.monospaced())
                    }
                }
            }
            Section("外部回环地址") {
                TextField("10.7.0.1",text:$peer).keyboardType(.decimalPad)
                Button("保存并应用") {
                    guard let validated = try? ConnectionRoute(mode:.localVPN,peer:peer) else { status = "请输入私有 IPv4 地址"; return }
                    run("设置路由") {
                        model.vpnPeer = validated.peerHost
                        await model.applyRoute()
                        guard model.initialized else { throw GlideReconnectError.network }
                        return route
                    }
                }.disabled(model.hasSession || job != nil || model.connecting)
                Button("断开本地连接") { run("断开") { await model.stop(); trace.recordConnection("已手动断开设备会话"); return "已断开" } }.disabled(job != nil || !model.hasSession)
            }
            Section("本机测试 · 不发送给 ChatGPT") {
                TextField("试打应用名（中文转拼音）",text:$testName).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("本地文本测试区",text:$sample).focused($typing).autocorrectionDisabled().textInputAutocapitalization(.never)
                Group {
                    Button("连接并测试截图") {
                        run("截图") {
                            trace.add(route)
                            do { try await model.restorePhone(captureOnly:true) }
                            catch GlideReconnectError.unavailable {
                                trace.add("会话提前结束，重试一次")
                                try await Task.sleep(for:.seconds(1))
                                try await model.restorePhone(captureOnly:true)
                            }
                            return try await verifyNewFrame()
                        }
                    }
                    NavigationLink("校准触控、点击、长按、滑动与九宫格") { TouchLab(model:model) }.disabled(model.gridGeometry == nil)
                    Button("逐键试打并核对") {
                        guard let keys = SpotlightSearch.keys(for:testName) else { return }
                        run("输入") {
                            sample = ""
                            typing = true
                            try await Task.sleep(for:.milliseconds(700))
                            guard let session = model.session else { throw LabError.notReady }
                            try await PhoneInputDelivery.deliver(.typeText(keys),contextIsValid:{
                                typing && model.readyToStream && model.session?.id == session.id
                            },send:{ event in
                                guard let g = model.latestFrame?.glideGeometry else { throw LabError.noFrame }
                                try await session.command(g.command(for:event))
                            })
                            try await Task.sleep(for:.milliseconds(600))
                            guard sample == keys else { throw LabError.noEcho }
                            return "文本回读匹配"
                        }
                    }.disabled(!model.readyToStream || SpotlightSearch.keys(for:testName) == nil)
                    Button("返回主屏幕") {
                        run("主屏幕") {
                            guard model.readyToStream, let session = model.session else { throw LabError.notReady }
                            try await session.command(.buttonTap(.home))
                            return "已提交，需目视验证"
                        }
                    }.disabled(!model.readyToStream)
                    launchTest(.calculator, name:"计算器")
                    launchTest(.settings, name:"系统设置")
                }.disabled(job != nil)
                Text(status)
                if job != nil { Button("停止",role:.destructive) { job?.cancel() } }
            }
            Section("最近会话 · 服务端实际接收尺寸不可见") {
                LabeledContent("WebRTC",value:trace.rtc)
                LabeledContent("工具",value:trace.tools)
                LabeledContent("最近调用",value:trace.call)
                LabeledContent("执行",value:trace.result)
                LabeledContent("错误",value:trace.error)
            }
            Section("内存日志 · 不含文本和截图") {
                Button("复制日志") { UIPasteboard.general.string = trace.export }
                ShareLink(item:trace.export) { Text("导出日志") }
                Text(trace.log).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle("设备控制诊断")
        .background(ScreenReader(screen:$screen))
        .onAppear {
            peer = model.vpnPeer
        }
        .task {
            while !Task.isCancelled {
                if model.hasSession || model.connecting { trace.sample(model) }
                await model.refreshRouteDiagnostics()
                do { try await Task.sleep(for:.milliseconds(400)) } catch { return }
            }
        }
        .onChange(of:phase) { _, next in
            if next == .background { job?.cancel() }
        }
        .onDisappear {
            job?.cancel()
        }
    }

    private func launchTest(_ app:QuickLaunch, name:String) -> some View {
        Button("打开" + name) {
            run(name) {
                guard let sessionID = model.session?.id else { throw LabError.notReady }
                let (accepted,path) = try await PairedLauncher().openApp(app) {
                    model.session?.id == sessionID && model.readyToStream &&
                        !UserDefaults.standard.bool(forKey:"launch.disabled")
                }
                guard accepted else { throw LabError.launch(path) }
                return "启动服务已接受，需目视确认"
            }
        }.disabled(!model.readyToStream || UserDefaults.standard.bool(forKey:"launch.disabled"))
    }

    private func verifyNewFrame() async throws -> String {
        let before = model.latestFrame?.metadata.receivedAt
        for _ in 0..<40 {
            try await Task.sleep(for:.milliseconds(100))
            if fresh && model.latestFrame?.metadata.receivedAt != before {
                let sample = FrameSample(bits:skydive_frame_sample())
                guard let g = model.latestFrame?.captureGeometry, sample.matches(g) else { continue }
                return sample.captureSource + (g.aligned ? " · 已收到新帧，请核对原图四边" : " · 画面轴异常，请检查原图")
            }
        }
        throw LabError.noFrame
    }

    private var fresh:Bool {
        guard model.hasSession, let f = model.latestFrame else { return false }
        return (0...1.5).contains(-f.metadata.receivedAt.timeIntervalSinceNow)
    }
    private func size(_ r:CGRect) -> String { "\(Int(r.width)) × \(Int(r.height))" }
    private func run(_ label:String,_ work:@escaping @MainActor () async throws -> String) {
        guard job == nil else { return }
        status = label + "…"
        job = Task { @MainActor in
            defer { job = nil }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                try Task.checkCancellation()
                status = try await work()
                trace.finish(label + " · " + status,since:start)
            } catch {
                if Task.isCancelled {
                    if label == "截图" { await model.endLocalCheck() }
                    status = "已停止"
                    trace.add(label + " · 已取消")
                    return
                }
                status = failureText(error,model)
                if label == "截图" { trace.sample(model,failure:status) }
                trace.finish(label + " · " + status,since:start,failed:true)
            }
        }
    }
}

// Present both rotations locally. Never infer chirality from a width/height pair.
private struct AlignmentSection: View {
    let frame:RemoteDisplayFrame
    let model:ProbeModel
    @State private var still:CGImage?
    @State private var band = false

    private func snapshot() {
        guard let f = model.latestFrame, f.correctionKey == frame.correctionKey else { return }
        still = f.image
        band = Self.blackBand(f.image)
        ControlTrace.shared.add(band ? "原始画面边缘大面积黑色，疑似缺图" : "原始画面未检测到大面积黑边")
    }

    // Only analyze a user-requested snapshot. A dark scene is not sufficient
    // evidence to infer a crop offset or to reconstruct missing pixels.
    private static func blackBand(_ image:CGImage) -> Bool {
        let n = 48
        var pixels = [UInt8](repeating:0,count:n*n)
        return pixels.withUnsafeMutableBytes { (raw:UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(data:raw.baseAddress,width:n,height:n,bitsPerComponent:8,
                bytesPerRow:n,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)
                else { return true }
            ctx.draw(image,in:CGRect(x:0,y:0,width:CGFloat(n),height:CGFloat(n)))
            for side in 0..<4 {
                var dark = 0
                for i in 1...8 {
                    for j in 2..<46 {
                        let axis = side % 2 == 0 ? i : n-1-i
                        let index = side < 2 ? j*n+axis : axis*n+j
                        if raw[index] < 10 { dark += 1 }
                    }
                }
                if dark > 340 { return true }
            }
            return false
        }
    }

    var body:some View {
        Section("原始截图 · " + FrameSample.label(frame.metadata.orientation.probeCode)) {
            Button(still == nil ? "查看未旋转原图" : "收起原图") {
                if still == nil { snapshot() } else { still = nil }
            }
            if let still {
                Image(decorative:still,scale:1,orientation:.up)
                    .resizable().scaledToFit().frame(maxHeight:300).privacySensitive()
                if band {
                    Text("检测到大面积黑边。若画面缺失，请勿旋转校正。请记录截图来源和 DVT 首帧尺寸。").foregroundStyle(.orange)
                } else if frame.captureGeometry?.sideways == true {
                    Text("仅在整幅画面完整且文字侧转时选择转正的预览。若原图已正向但缺图，请勿选择。")
                    HStack {
                        choice(still,1)
                        choice(still,-1)
                    }.buttonStyle(.borderless)
                }
            }
            if frame.captureGeometry?.sideways == true && frame.captureGeometry?.aligned == true {
                Button("清除此方向的校正") { select(0) }
            }
        }.onDisappear { still = nil }
    }

    private func choice(_ image:CGImage,_ turns:Int) -> some View {
        Button { select(turns) } label: {
            VStack {
                Image(decorative:image,scale:1,orientation:turns == 1 ? .left : .right)
                    .resizable().scaledToFit().frame(maxHeight:160).privacySensitive()
                Text((frame.captureGeometry?.correction == turns ? "✓ " : "") + (turns == 1 ? "向左转" : "向右转"))
            }
        }
    }

    private func select(_ turns:Int) {
        guard model.hasSession, model.inputReady, let current = model.latestFrame,
              current.correctionKey == frame.correctionKey,
              (0...1.5).contains(-current.metadata.receivedAt.timeIntervalSinceNow),
              let g = current.captureGeometry, FrameSample(bits:skydive_frame_sample()).matches(g) else { return }
        UserDefaults.standard.set(turns,forKey:current.correctionKey)
        ControlTrace.shared.recordConnection(turns == 0 ? "已清除校正" : "已校正截图，请测试九宫格")
        ControlTrace.shared.sample(model)
    }
}

private struct ScreenReader: UIViewRepresentable {
    @Binding var screen:UIScreen?
    func makeUIView(context:Context) -> UIView { UIView() }
    func updateUIView(_ view:UIView,context:Context) {
        DispatchQueue.main.async {
            if let current = view.window?.windowScene?.screen, screen !== current { screen = current }
        }
    }
}

private enum LabError:Error { case notReady,noFrame,noEcho,windowChanged,miss,unsafeGrid,calibration,calibrateFirst,launch(GlideReport.LinkPath) }

@MainActor private func failureText(_ e:Error,_ model:ProbeModel) -> String {
    if let l = e as? LabError {
        switch l {
        case .windowChanged: return "windowChanged · 窗口、方向或连接已变化，请重新测试"
        case .calibrateFirst: return "画面方向异常，请先点「校准触控」验证本地坐标"
        case .unsafeGrid: return "中央测试区域不足，请让应用全屏并收起键盘"
        case .calibration: return "触点与四向旋转不吻合，未保存校准。请查看日志"
        case .miss: return "miss · 未收到预期触点或手势，详见日志"
        case .noEcho: return "noEcho · 文本回读不符，请检查输入焦点和键盘"
        case .noFrame: return "noFrame · 未收到新截图，查看四向诊断"
        case .notReady: return "notReady · 设备未连接或触控通道未就绪"
        case .launch(let path): return "启动未确认 · \(path)"
        }
    }
    if e is GlideReconnectError { return connectionFailure(e,model) }
    if let d = e as? DeviceHubError ?? model.lastFailure { return "设备服务 · \(d)" }
    return "操作中断 · \(type(of:e))"
}

@MainActor private final class TargetGrid:UIView {
    var hits = [CGPoint]()
    var ends = [CGPoint]()
    var began:TimeInterval = 0
    var held:TimeInterval = 0
    let labels = (1...9).map { n in
        let label = UILabel()
        label.text = String(n)
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle:.title2)
        label.backgroundColor = .secondarySystemFill
        label.layer.cornerRadius = 12
        label.clipsToBounds = true
        return label
    }
    override init(frame:CGRect) {
        super.init(frame:frame)
        labels.forEach { addSubview($0) }
    }
    required init?(coder:NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width/3, h = bounds.height/3
        for (i,v) in labels.enumerated() {
            v.frame = CGRect(x:CGFloat(i%3)*w,y:CGFloat(i/3)*h,width:w,height:h).insetBy(dx:4,dy:4)
        }
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in:self)
        hits.append(p)
        began = t.timestamp
        for l in labels where l.frame.contains(p) { l.backgroundColor = .systemTeal }
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent?) {
        guard let t = touches.first else { return }
        ends.append(t.location(in:self))
        held = t.timestamp-began
    }
    func rect() throws -> (CGRect,CGRect) {
        guard let w = window, w.isKeyWindow, let scene = w.windowScene,
              scene.activationState == .foregroundActive, scene.screen == UIScreen.main,
              bounds.width >= 150, bounds.height >= 150 else { throw LabError.windowChanged }
        let space = scene.screen.coordinateSpace
        let r = convert(bounds,to:space)
        guard space.bounds.contains(r) else { throw LabError.windowChanged }
        return (r,space.bounds)
    }
}

private struct TargetSurface:UIViewRepresentable {
    let grid:TargetGrid
    func makeUIView(context:Context) -> TargetGrid { grid }
    func updateUIView(_ view:TargetGrid,context:Context) {}
}

@MainActor private extension ProbeModel {
    var gridGeometry:GlideScreenGeometry? {
        guard canArmControlDemo, let f = latestFrame, var g = f.captureGeometry,
              (0...1.5).contains(-f.metadata.receivedAt.timeIntervalSinceNow),
              FrameSample(bits:skydive_frame_sample()).matches(g) else { return nil }
        g.localGrid = true
        return g
    }
}

private struct TouchLab:View {
    let model:ProbeModel
    @State private var grid = TargetGrid()
    @State private var task:Task<Void,Never>?
    @State private var message = "全屏、无遮挡时先点「校准触控」。会在中央附近点击三次，请勿手动触屏。"
    private let trace = ControlTrace.shared
    private enum Mode:String,CaseIterable { case calibrate = "校准触控", tap = "点击", twice = "双击", hold = "长按", swipe = "滑动", nine = "九宫格" }

    var body:some View {
        VStack {
            Text(message).font(.footnote).frame(height:54)
            TargetSurface(grid:grid).frame(maxWidth:620,maxHeight:620)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:76))]) {
                ForEach(Mode.allCases,id:\.self) { mode in
                    Button(mode.rawValue) { start(mode) }.disabled(task != nil)
                }
                Button("停止",role:.destructive) { task?.cancel() }.disabled(task == nil)
            }.buttonStyle(.bordered)
        }.padding().navigationTitle("本地触控测试").navigationBarTitleDisplayMode(.inline)
        .onDisappear { task?.cancel() }
    }

    private func start(_ mode:Mode) {
        guard task == nil else { return }
        task = Task { @MainActor in
            defer { task = nil }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                grid.labels.forEach { $0.backgroundColor = .secondarySystemFill }
                try await exercise(mode)
                if mode != .calibrate { message = mode.rawValue + "已收到预期触点，详见日志" }
                trace.finish(message,since:start)
            } catch {
                message = Task.isCancelled ? "已停止" : failureText(error,model)
                trace.finish(mode.rawValue + " · " + message,since:start,failed:true)
            }
        }
    }

    private func exercise(_ mode:Mode) async throws {
        try await Task.sleep(for:.milliseconds(350))
        guard let session = model.session, let g = model.gridGeometry, let key = model.latestFrame?.hidKey else { throw LabError.notReady }
        let revision = model.inputRevision
        let (area,screen) = try grid.rect()
        let aspect = Double(g.displayedPixels.width)/Double(g.displayedPixels.height)
        guard abs(aspect-Double(screen.width/screen.height)) < 0.02 else { throw LabError.windowChanged }
        func valid() -> Bool {
            guard let (r,s) = try? grid.rect() else { return false }
            return r == area && s == screen && model.session?.id == session.id &&
                model.inputRevision == revision && model.gridGeometry == g
        }
        func point(_ i:Int) throws -> Point2D {
            let p = grid.labels[i].center
            let x = area.minX + p.x * area.width/grid.bounds.width
            let y = area.minY + p.y * area.height/grid.bounds.height
            return try GlideScreenGeometry.normalized(Point2D(x:x,y:y),
                content:Viewport(origin:Point2D(x:screen.minX,y:screen.minY),size:Size2D(width:screen.width,height:screen.height)))
        }
        func send(_ event:PhoneInputEvent) async throws {
            if case .releaseAll = event { try await session.command(.releaseAllInput); return }
            try Task.checkCancellation()
            guard valid() else { throw LabError.windowChanged }
            try await session.command(trace.command(event,on:g))
        }
        if mode == .calibrate {
            // All four possible landing positions must be inside the foreground
            // test surface. Do not persist a correction without an independent hit.
            let targets = [Point2D(x:0.54,y:0.50),Point2D(x:0.50,y:0.54),Point2D(x:0.47,y:0.48)]
            for p in targets {
                for k in 0..<4 {
                    let q = GlideScreenGeometry.turned(p,k)
                    let screenPoint = CGPoint(x:screen.minX+CGFloat(q.x)*screen.width,
                                              y:screen.minY+CGFloat(q.y)*screen.height)
                    guard area.insetBy(dx:16,dy:16).contains(screenPoint) else { throw LabError.unsafeGrid }
                }
            }
            var proposed:Int?
            for (index,p) in targets.enumerated() {
                try Task.checkCancellation()
                guard valid() else { throw LabError.windowChanged }
                var mapping = g
                if index == 2 {
                    guard let proposed else { throw LabError.calibration }
                    mapping.hidTurns = (g.hidTurns+proposed) & 3
                }
                grid.hits.removeAll()
                grid.ends.removeAll()
                message = "校准触控 · \(index+1) / 3"
                try await session.command(trace.command(.tap(x:p.x,y:p.y),on:mapping))
                for _ in 0..<24 where grid.ends.isEmpty { try await Task.sleep(for:.milliseconds(50)) }
                try Task.checkCancellation()
                guard valid() else { throw LabError.windowChanged }
                guard grid.ends.count == 1, grid.hits.count == 1, let hit = grid.hits.first else { throw LabError.miss }
                let actual = Point2D(
                    x:Double((area.minX+hit.x*area.width/grid.bounds.width-screen.minX)/screen.width),
                    y:Double((area.minY+hit.y*area.height/grid.bounds.height-screen.minY)/screen.height))
                trace.add(String(format:"校准 %d · 目标 %.4f,%.4f · 命中 %.4f,%.4f",index+1,p.x,p.y,actual.x,actual.y))
                guard let k = GlideScreenGeometry.adjustment(target:p,actual:actual) else { throw LabError.calibration }
                if index == 2 {
                    guard k == 0 else { throw LabError.calibration }
                    UserDefaults.standard.set(mapping.hidTurns,forKey:key)
                    message = "校准命中已验证，额外顺时针校正 \(mapping.hidTurns*90)°。请再跑九宫格。"
                    trace.sample(model)
                } else {
                    guard proposed == nil || proposed == k else { throw LabError.calibration }
                    proposed = k
                    try await Task.sleep(for:.milliseconds(350))
                }
            }
            return
        }
        if g.sideways && UserDefaults.standard.object(forKey:key) == nil {
            throw LabError.calibrateFirst
        }
        let indices = mode == .nine ? Array(0..<9) : [mode == .swipe ? 7 : 4]
        for i in indices {
            try Task.checkCancellation()
            guard valid() else { throw LabError.windowChanged }
            trace.sample(model)
            grid.hits.removeAll()
            grid.ends.removeAll()
            let p = try point(i)
            let target = grid.labels[i].center
            message = "目标 \(i+1) · 等待实际触点"
            trace.add(String(format:"目标 %d · 局部 pt %.1f,%.1f",i+1,target.x,target.y))
            switch mode {
            case .calibrate: throw LabError.calibration
            case .hold:
                do {
                    try await send(.touch(x:p.x,y:p.y,phase:.began))
                    try await Task.sleep(for:.milliseconds(800))
                    try await send(.touch(x:p.x,y:p.y,phase:.ended))
                } catch {
                    do { try await session.command(.releaseAllInput) }
                    catch { trace.add("释放触控失败",failed:true) }
                    throw error
                }
            case .swipe:
                let end = try point(1)
                try await PhoneInputDelivery.deliver(.swipe(fromX:p.x,fromY:p.y,toX:end.x,toY:end.y,duration:0.5),contextIsValid:valid,send:send)
            default:
                try await send(.tap(x:p.x,y:p.y))
                if mode == .twice {
                    try await Task.sleep(for:.milliseconds(120))
                    try await send(.tap(x:p.x,y:p.y))
                }
            }
            let expected = mode == .twice ? 2 : 1
            for _ in 0..<30 where grid.ends.count < expected { try await Task.sleep(for:.milliseconds(50)) }
            try Task.checkCancellation()
            guard valid() else { throw LabError.windowChanged }
            guard grid.hits.count == expected, grid.ends.count == expected else {
                trace.add("目标 \(i+1) · 收到按下 \(grid.hits.count)，抬起 \(grid.ends.count)",failed:true)
                throw LabError.miss
            }
            for hit in grid.hits {
                let delta = hypot(hit.x-target.x,hit.y-target.y)
                trace.add(String(format:"实际 pt %.1f,%.1f · 误差 %.2f pt",hit.x,hit.y,delta))
                guard grid.labels[i].frame.contains(hit) else { throw LabError.miss }
            }
            if mode == .hold && grid.held < 0.55 { throw LabError.miss }
            if mode == .swipe && !grid.labels[1].frame.contains(grid.ends[0]) { throw LabError.miss }
            try await Task.sleep(for:.milliseconds(250))
        }
    }
}
