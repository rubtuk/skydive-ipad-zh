// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation
import DeviceHubCore

/// Atomic sample from the paired PNG or video transport, before Swift validation.
struct FrameSample {
    let bits:UInt64
    var stage:Int { Int(bits & 255) }
    // Input may be suspended by stale capture while the HID connection is intact.
    var waitingForCapture:Bool { [6,7,17,18,19,20,21].contains(stage) }
    private var field:Int { Int((bits >> 8) & 65535) }
    var width:Int { stage == 18 ? 0 : field }
    var height:Int { Int((bits >> 24) & 65535) }
    var before:Int { Int((bits >> 40) & 15) }
    var after:Int { Int((bits >> 44) & 15) }
    var raw:Int { Int((bits >> 48) & 15) }
    var captureCode:Int { Int((bits >> 53) & 255) }
    var captureSource:String {
        if stage == 18 {
            return sourceLabel.replacingOccurrences(of:"CoreDevice · ",with:"")
        }
        return sourceLabel
    }
    private var sourceLabel:String {
        switch captureCode {
        case 0: "CoreDevice"
        case 1: "CoreDevice 尺寸异常，正在尝试 Instruments"
        case 2: "Instruments (DVT 独立截图)"
        case 3: "CoreDevice · DVT 服务未提供"
        case 4: "CoreDevice · DVT 连接失败"
        case 5: "CoreDevice · DVT 截图通道未打开"
        case 6: "CoreDevice · DVT 截图请求失败"
        case 7: "CoreDevice · DVT 未返回有效 PNG"
        case 8: "CoreDevice · DVT 总等待超时"
        case 9: "CoreDevice · DVT 通道已结束"
        case 10: "CoreDevice · DTX 能力交换失败"
        case 11: "CoreDevice · DVT 服务连接超时"
        case 12: "CoreDevice · DTX 能力交换超时"
        case 13: "CoreDevice · DVT 开通道超时"
        case 14: "CoreDevice · DVT 首张截图超时"
        case 15: "CoreDevice · DVT 后续截图超时"
        case 16: "DeviceHub HEVC 纯视频"
        default: "未知来源"
        }
    }
    var locked:Bool { bits & (1 << 52) != 0 }
    static let names = ["未知","正常竖屏","倒置竖屏","左横屏","右横屏","面朝上","面朝下"]
    static func label(_ n:Int) -> String { names.indices.contains(n) ? names[n] : names[0] }
    var status:String {
        switch stage {
        case 1: "检查开发者服务"
        case 2: "连接 Universal HID"
        case 3: "连接 Indigo HID"
        case 4: "连接方向服务"
        case 5: "准备按需键盘"
        case 6: "等待截图或初始方向"
        case 7 where after == 0 || before == 0: "方向未知，暂停输入"
        case 7 where before != after: "方向变化，等待稳定帧"
        case 7 where captureCode == 16: "等待视频方向与设备方向稳定"
        case 7: "等待方向和尺寸连续三帧稳定"
        case 8 where captureCode == 16: "视频尺寸与方向采样稳定"
        case 17: "正在协商 HEVC 视频，等待首帧"
        case 19: "截图轴与设备方向不符，暂停输入"
        case 20: "上次有效帧已过期，暂停输入"
        case 21: "DVT 截图耗时达到 1.5 秒，已丢弃并等待新图"
        case 18: "暂停输入，正在重试独立截图（\(field)/2）"
        case 8: "PNG 方向与尺寸已验证"
        default: "尚无原生样本"
        }
    }
    func matches(_ g:GlideScreenGeometry) -> Bool {
        stage == 8 && after == g.orientation.probeCode && before == after &&
            g.matchesScreenshot(width:width,height:height)
    }
}

extension ScreenOrientation {
    var probeCode:Int {
        switch self {
        case .portrait: 1
        case .portraitUpsideDown: 2
        case .landscapeLeft: 3
        case .landscapeRight: 4
        }
    }
    // Normalized displayed -> digitizer; positive angles clockwise in y-down axes.
    var matrix:String {
        switch self {
        case .portrait: "0° [1 0 0; 0 1 0]"
        case .portraitUpsideDown: "180° [-1 0 1; 0 -1 1]"
        case .landscapeLeft: "+90° [0 -1 1; 1 0 0]"
        case .landscapeRight: "−90° [0 1 0; -1 0 1]"
        }
    }
}

struct DVTRequestReport {
    let bits:UInt64
    var description:String {
        let outcome:String = switch bits >> 62 {
        case 1: "已完成"
        case 2: "失败"
        case 3: "超时"
        default: "未知"
        }
        let bytes = bits & 0xffff_ffff
        let ms = (bits >> 32) & 0x3fff_ffff
        return "\(outcome)，\(ms) ms，DTX 连接收到 \(bytes) B"
    }
}

struct TunnelReceiveReport {
    let bits:UInt64
    var description:String {
        let ahead = bits & 65535
        let overlap = (bits >> 16) & 65535
        let drained = (bits >> 32) & 65535
        return "隧道本次累计 · 乱序 \(ahead) · 重叠续收 \(overlap) · 补齐 \(drained) · 超限 \(bits >> 48)"
    }
}

struct DVTGapReport {
    let bits:UInt64
    let hasBytes:Bool
    var description:String {
        let first = hasBytes ? "\((bits >> 32) & 65535) ms" : "未到达"
        let longest = (bits >> 16) & 65535
        return "DTX 采样估计 · 首批数据 \(first) · 最长间隔 \(longest) ms · 结束前无进展 \(bits & 65535) ms"
    }
}

struct DVTReport {
    let bits:UInt64
    var description:String { "\(bits & 65535)×\((bits >> 16) & 65535) / \(bits >> 32)" }
}
