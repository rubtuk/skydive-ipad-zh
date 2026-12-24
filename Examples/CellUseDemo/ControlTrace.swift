// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import DeviceHubCore
import CellUse

#if canImport(UIKit)
import UIKit
import Observation
import DeviceHubMedia
extension ScreenQuality {
    @MainActor static var preferred: Self {
        selected(UserDefaults.standard.integer(forKey:key),isPad:UIDevice.current.userInterfaceIdiom == .pad)
    }
}
@MainActor var deviceLabel: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

#endif

#if canImport(UIKit)
@Observable
#endif
@MainActor final class ControlTrace {
    static let shared = ControlTrace()
    private var lastSample = ""
    var byDirection = [Int:String]()
    var current = "等待采样"
    var connection = "本次启动尚未测试"
    func recordConnection(_ text:String,failed:Bool = false) {
        connection = Date().formatted(date:.omitted,time:.standard) + " " + text
        add(text,failed:failed)
    }
    var export:String { log + "\n" + byDirection.keys.sorted().compactMap { byDirection[$0] }.joined(separator:"\n") }
    var rtc = "未连接"
    var tools = "无服务端清单"
    var call = "无"
    var result = "未测试"
    var error = "无"
    private(set) var rows = [String]()
    var log: String { rows.joined(separator:"\n") }

    // Only fixed labels, numeric geometry and local enum cases. No wire payloads.
    func add(_ line:String, failed:Bool = false) {
        if failed { error = line }
        if rows.count >= 300 { rows.removeFirst() }
        rows.append(Date().formatted(date:.omitted,time:.standard) + " " + line)
    }
    func finish(_ label:String, since start:Double, failed:Bool = false) {
        result = "\(label) · \(Int((ProcessInfo.processInfo.systemUptime-start)*1000)) ms"
        add(result,failed:failed)
    }
    func command(_ event:PhoneInputEvent, on g:GlideScreenGeometry,
                 video: GlideVideo? = nil, frameTime: Date? = nil) throws -> DeviceCommand {
        let command = try g.command(for:event)
        switch event {
        case let .tap(x,y), let .touch(x,y,_):
            let p: TargetPixelPoint
            switch command {
            case let .tap(point): p = point
            case let .touch(contact): p = contact.point
            default: return command
            }
            if case .tap = event, let video, let frameTime {
                let xy = video.pixel(CGPoint(x:x,y:y))
                add(String(format:"点击指令 %.2f,%.2f · 视频 %d×%d · 原生落点 %.2f,%.2f · 提交帧龄 %.0f ms",
                           xy.x,xy.y,video.width,video.height,p.x,p.y,max(0,-frameTime.timeIntervalSinceNow*1000)))
            }
            let hx = (p.x / Double(max(g.nativePixels.width-1,1)) * 65535).rounded(.towardZero)
            let hy = (p.y / Double(max(g.nativePixels.height-1,1)) * 65535).rounded(.towardZero)
            add(String(format:"归一化 %.5f,%.5f → 原生 %.1f,%.1f → HID %.0f,%.0f",x,y,p.x,p.y,hx,hy))
        default: break
        }
        return command
    }
}

#if canImport(UIKit)
@MainActor extension ControlTrace {
    func sample(_ model:ProbeModel, failure:String? = nil) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.screen == UIScreen.main }
        let ui = scene?.interfaceOrientation ?? .unknown
        let physical = UIDevice.current.orientation
        // UIKit names the interface from the opposite perspective to the device.
        // The scene may be in compatibility mode. Never use it to rotate the PNG.
        let uiCode:Int = switch ui {
        case .portrait: 1
        case .portraitUpsideDown: 2
        case .landscapeRight: 3
        case .landscapeLeft: 4
        default: 0
        }
        let uiName:String = switch ui {
        case .landscapeRight: "landscapeRight"
        case .landscapeLeft: "landscapeLeft"
        case .portrait: "portrait"
        case .portraitUpsideDown: "portraitUpsideDown"
        default: "unknown"
        }
        let data = FrameSample(bits:skydive_frame_sample())
        let g = model.latestFrame?.captureGeometry
        let key = (1...4).contains(physical.rawValue) ? physical.rawValue : data.after
        let fmt = FrameSample.label
        let ready = model.inputReady ? "HID 就绪" : "HID 未就绪"
        var detail = "物理 \(fmt(physical.rawValue)) · UI \(uiName)（对应\(fmt(uiCode))）"
        detail += "\nCoreDevice \(fmt(data.raw)) · 有效方向 \(fmt(data.before)) → \(fmt(data.after)) · 锁定 \(data.locked)"
        detail += "\n截图来源 · " + data.captureSource
        detail += "\n" + TunnelReceiveReport(bits:skydive_tunnel_receive_stats()).description
        let evidence = skydive_dvt_evidence()
        if evidence != 0 && data.captureCode != 2 {
            detail += "\nDVT 首帧 / 回退前收到张数 " + DVTReport(bits:evidence).description
        }
        if !model.inputReady || data.stage == 18 || data.stage == 21 || (3...15).contains(data.captureCode) {
            let metrics = skydive_dvt_request_stats()
            if metrics != 0 {
                detail += "\n最近一次 DVT 截图请求 · " + DVTRequestReport(bits:metrics).description
                let gaps = DVTGapReport(bits:skydive_dvt_gaps(),hasBytes:(metrics & 0xffff_ffff) != 0)
                detail += "\n" + gaps.description
                let fragments = skydive_dvt_fragment_stats()
                if fragments != 0 {
                    detail += "\n最近活跃 DTX 大型或多片消息 · 已收集 \(fragments & 0xffff_ffff) / 声明 \(fragments >> 32) B"
                }
            }
        }
        let format = data.captureCode == 16 ? "HEVC" : "PNG"
        detail += "\n本地已接收 \(model.receivedFrameCount) 帧 · " + (model.backgrounded ? "后台" : "前台")
        detail += "\n\(format) \(data.width)×\(data.height) · \(data.status) · \(ready)"
        if let g, data.matches(g) {
            detail += "\n原生 px [0,\(g.nativePixels.width-1)] × [0,\(g.nativePixels.height-1)] · HID 0…65535"
            detail += "\n触控额外顺时针校正 \(g.hidTurns*90)°"
            if g.aligned {
                detail += "\n画面逆时针校正 \(g.correction*90)° · 基础矩阵 " + g.orientation.matrix
            } else { detail += "\n截图轴与方向不符，暂停 AI 输入，可独立测九宫格" }
            if uiCode != data.after { detail += "\n应用界面与设备服务方向不同" }
        } else { detail += "\nHID 0…65535 · 暂无匹配帧，不应用矩阵" }
        if let failure { detail += "\n失败 · " + failure }
        guard lastSample != detail else { return }
        lastSample = detail
        current = Date().formatted(date:.omitted,time:.standard) + " · " + detail
        if (1...4).contains(key) { byDirection[key] = current }
        add(detail,failed:failure != nil)
    }
}
#endif
