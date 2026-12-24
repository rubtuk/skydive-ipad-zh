#!/bin/bash
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
set -eu
ext=dylib
if [[ $(uname) == Linux ]]; then ext=so; fi
cd "$(dirname "$0")/.."
core=.build/devicehub/Packages/DeviceHubKit/Sources/DeviceHubCore
if [ ! -d "$core" ]; then
    python3 Scripts/bootstrap.py
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -swift-version 6 -emit-module -emit-library -module-name DeviceHubCore "$core"/*.swift \
    -o "$tmp/libDeviceHubCore.$ext" -emit-module-path "$tmp/DeviceHubCore.swiftmodule"
swiftc -swift-version 6 -emit-module -emit-library -module-name CellUse Sources/CellUse/*.swift \
    -o "$tmp/libCellUse.$ext" -emit-module-path "$tmp/CellUse.swiftmodule"
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import CellUse
import DeviceHubCore

// Absolute commands → fitted frame → native digitizer, including the outer
// pixels of two adjacent toolbar icons. No snapping or expanded hit boxes.
for orientation in ScreenOrientation.allCases {
    let g = GlideScreenGeometry(nativePixels:PixelSize(width:1668,height:2420),orientation:orientation)
    for quality in ScreenQuality.allCases {
        let video = g.video(quality)
        let shape = g.displayedPixels
        precondition(video.width == quality.rawValue && video.width % 2 == 0 && video.height % 2 == 0)
        precondition(video.content.minY >= 0 && video.content.minY < 1)
        precondition(abs(video.content.width/video.content.height - Double(shape.width)/Double(shape.height)) < 1e-10)
        var cursor = GlideCursor(video:video)
        let icon = 8 * video.width / 720
        let divider = video.width - icon
        let y = Double(video.height)*0.08
        var landed = [Double]()
        for x in [0.0,Double(divider-icon), Double(divider-icon/2),Double(divider)-0.5,
                  Double(divider)+0.5,Double(divider+icon/2),Double(video.width)-0.5] {
            let click: [String:Any] = ["type":"computer.click","x":["absolute":x],"y":y]
            guard case let .tap(u,v) = try cursor.decode(click) else { fatalError("missed click") }
            let expectedX = x / Double(video.width)
            let expectedY = 0.5 + (y-Double(video.height)/2) * Double(shape.width) / Double(video.width*shape.height)
            let expected: (Double,Double) = switch orientation {
            case .portrait: (expectedX,expectedY)
            case .portraitUpsideDown: (1-expectedX,1-expectedY)
            case .landscapeLeft: (1-expectedY,expectedX)
            case .landscapeRight: (expectedY,1-expectedX)
            }
            let command = try ControlTrace.shared.command(.tap(x:u,y:v),on:g,video:video,frameTime:Date()-0.2)
            guard case let .tap(point) = command else { fatalError("not a tap") }
            precondition(abs(point.x - expected.0*1667) < 0.00001 && abs(point.y - expected.1*2419) < 0.00001)
            let axis: Double = switch orientation {
            case .portrait: point.x / 1667
            case .portraitUpsideDown: 1 - point.x / 1667
            case .landscapeLeft: point.y / 2419
            case .landscapeRight: 1 - point.y / 2419
            }
            landed.append(axis * Double(video.width))
            var sideways = GlideScreenGeometry(nativePixels:PixelSize(width:2420,height:1668),orientation:orientation)
            for correction in [-1,1] {
                sideways.correction = correction
                for k in 0..<4 {
                    sideways.hidTurns = k
                    let q = try sideways.targetPoint(x:u,y:v)
                    let want = GlideScreenGeometry.turned(Point2D(x:expected.0,y:expected.1),k)
                    precondition(abs(q.x-want.x*2419)<0.00001 && abs(q.y-want.y*1667)<0.00001)
                }
            }
        }
        precondition(landed[3] < Double(divider) && landed[4] > Double(divider))
        let bottom = try cursor.decode(["type":"computer.click","x":0.5,"y":Double(video.height)*0.94])
        guard case .tap = bottom else { fatalError("bottom toolbar") }
        for (x,y) in [(-0.1,y),(Double(video.width),y),(2.0,0.0),(3.0,Double(video.height)*0.96)] {
            precondition((try? cursor.decode(["type":"computer.click","x":x,"y":y])) == nil)
        }
        cursor.reset()
        precondition(cursor.video == video && (try? cursor.decode(["type":"computer.click"])) == nil)
        let rotated = GlideScreenGeometry(nativePixels:g.nativePixels,orientation:orientation == .portrait ? .landscapeLeft : .portrait)
        cursor = GlideCursor(video:rotated.video(quality))
        precondition((try? cursor.decode(["type":"computer.click","x":["relative":1.0]])) == nil)
    }
}
precondition(ControlTrace.shared.log.contains("点击指令") && ControlTrace.shared.log.contains("提交帧龄"))
print("720/1080/1440 × four orientations, fractional edges, adjacent icons, calibrated HID and stale cursor passed")
let native = PixelSize(width: 1001, height: 2001)
for size in [PixelSize(width:1668,height:2420),PixelSize(width:2048,height:2732),PixelSize(width:1179,height:2556)] {
    for o in ScreenOrientation.allCases {
        let g = GlideScreenGeometry(nativePixels:size,orientation:o)
        let w = UInt64(g.displayedPixels.width), h = UInt64(g.displayedPixels.height)
        let code = UInt64(o.probeCode)
        let sample = FrameSample(bits:8 | w << 8 | h << 24 | code << 40 | code << 44)
        precondition(sample.matches(g))
        precondition(!FrameSample(bits:sample.bits - 1).matches(g))
        precondition(!FrameSample(bits:sample.bits ^ (1 << 44)).matches(g))
        let p = try g.targetPoint(x:0.25,y:0.75)
        let nx = p.x/Double(size.width-1), ny = p.y/Double(size.height-1)
        let expected:(Double,Double) = switch o {
        case .portrait: (0.25,0.75)
        case .portraitUpsideDown: (0.75,0.25)
        case .landscapeLeft: (0.25,0.25)
        case .landscapeRight: (0.75,0.75)
        }
        precondition(abs(nx-expected.0)<0.00001 && abs(ny-expected.1)<0.00001)
        precondition(g.video(.standard).height % 2 == 0)
    }
}
for direction in ScreenOrientation.allCases {
    var panel = GlideScreenGeometry(nativePixels:PixelSize(width:2420,height:1668),orientation:direction)
    let baseline = GlideScreenGeometry(nativePixels:PixelSize(width:1668,height:2420),orientation:direction)
    precondition(panel.encodedPixels.width == baseline.displayedPixels.height)
    precondition(panel.displayedPixels == baseline.displayedPixels && panel.video(.standard) == baseline.video(.standard))
    precondition(!panel.aligned && (try? panel.targetPoint(x:0.25,y:0.75)) == nil)
    for k in [-1,1] {
        panel.correction = k
        let a = try panel.targetPoint(x:0.25,y:0.75)
        let b = try baseline.targetPoint(x:0.25,y:0.75)
        precondition(abs(a.x/2419-b.x/1667)<0.00001 && abs(a.y/1667-b.y/2419)<0.00001)
    }
}
let center = Point2D(x:0.5,y:0.5)
precondition(GlideScreenGeometry.adjustment(target:center,actual:center) == nil)
let probe = Point2D(x:0.54,y:0.50)
for code in 0..<4 {
    let actual = GlideScreenGeometry.turned(probe,code)
    precondition(GlideScreenGeometry.adjustment(target:probe,actual:actual) == ((4-code)&3))
    for direction in ScreenOrientation.allCases {
        var g = GlideScreenGeometry(nativePixels:PixelSize(width:2420,height:1668),orientation:direction)
        g.localGrid = true
        let initial = try g.targetPoint(x:probe.x,y:probe.y)
        g.hidTurns = code
        let corrected = try g.targetPoint(x:probe.x,y:probe.y)
        let q = GlideScreenGeometry.turned(Point2D(x:initial.x/2419,y:initial.y/1667),code)
        precondition(abs(corrected.x/2419-q.x) < 0.00001 && abs(corrected.y/1667-q.y) < 0.00001)
        precondition(!g.aligned)
    }
}
let recovery = FrameSample(bits:(UInt64(15)<<53) | (UInt64(2)<<8) | 18)
precondition(recovery.width == 0 && recovery.status.contains("2/2") && recovery.captureSource == "DVT 后续截图超时")
for s in [6,7,17,18,19,20,21] { precondition(FrameSample(bits:UInt64(s)).waitingForCapture) }
for s in [0,1,2,3,4,5,8] { precondition(!FrameSample(bits:UInt64(s)).waitingForCapture) }
let rx = TunnelReceiveReport(bits:(UInt64(4)<<48) | (UInt64(3)<<32) | (UInt64(2)<<16) | 1)
precondition(rx.description == "隧道本次累计 · 乱序 1 · 重叠续收 2 · 补齐 3 · 超限 4")
let gaps = DVTGapReport(bits:(UInt64(101)<<32) | (UInt64(1200)<<16) | 802,hasBytes:true)
precondition(gaps.description == "DTX 采样估计 · 首批数据 101 ms · 最长间隔 1200 ms · 结束前无进展 802 ms")
precondition(DVTGapReport(bits:0,hasBytes:false).description.contains("未到达"))
let delayedFrame = FrameSample(bits:(UInt64(2)<<53) | 21)
precondition(delayedFrame.status.contains("丢弃") && !delayedFrame.matches(GlideScreenGeometry(nativePixels:native,orientation:.portrait)))
let diagnostic = DVTRequestReport(bits:(UInt64(3) << 62) | (UInt64(4010) << 32) | 512)
precondition(diagnostic.description == "超时，4010 ms，DTX 连接收到 512 B")
let report = DVTReport(bits: (UInt64(2) << 32) | (UInt64(2420) << 16) | 1668)
precondition(report.description == "1668×2420 / 2")
precondition(FrameSample(bits:UInt64(2)<<53).captureSource.contains("DVT"))
precondition(FrameSample(bits:UInt64(8)<<53).captureSource.contains("超时"))
let sources = Set((10...16).map { FrameSample(bits:UInt64($0)<<53).captureSource })
precondition(sources.count == 7 && sources.contains("DeviceHub HEVC 纯视频"))
let stream = FrameSample(bits:(UInt64(16)<<53) | (UInt64(1)<<44) | (UInt64(1)<<40) | (UInt64(2420)<<24) | (UInt64(1668)<<8) | 8)
let screen = GlideScreenGeometry(nativePixels:PixelSize(width:1668,height:2420),orientation:.portrait)
precondition(stream.matches(screen) && !FrameSample(bits:stream.bits-1).matches(screen))
precondition(!FrameSample(bits:stream.bits ^ (UInt64(3)<<44)).matches(screen))
let view = Viewport(origin:Point2D(x:50,y:100),size:Size2D(width:400,height:200))
let crop = Viewport(origin:Point2D(x:0.25,y:0.25),size:Size2D(width:0.5,height:0.5))
let mapped = try GlideScreenGeometry.normalized(Point2D(x:150,y:200),content:view,crop:crop)
precondition(mapped == Point2D(x:0.375,y:0.5))
precondition((try? GlideScreenGeometry.normalized(Point2D(x:49,y:200),content:view)) == nil)
let portrait = GlideScreenGeometry(nativePixels: native, orientation: .portrait)
let left = GlideScreenGeometry(nativePixels: native, orientation: .landscapeLeft)
let right = GlideScreenGeometry(nativePixels: native, orientation: .landscapeRight)
precondition(left != right && left.displayedPixels == right.displayedPixels)
precondition(left.matchesScreenshot(width: 2001, height: 1001))
precondition(!left.matchesScreenshot(width: 1001, height: 2001))

for (geometry, expected) in [
    (portrait, TargetPixelPoint(x: 250, y: 1500)),
    (left, TargetPixelPoint(x: 250, y: 500)),
    (right, TargetPixelPoint(x: 750, y: 1500))
] {
    let tap = try geometry.command(for: .tap(x: 0.25, y: 0.75))
    precondition(tap == .tap(expected))
}

@MainActor
func swipe(on geometry: GlideScreenGeometry, rotateAfterDown: Bool = false) async throws -> [DeviceCommand] {
    var visibleGeometry = geometry
    var sent = [DeviceCommand]()
    do {
        try await PhoneInputDelivery.deliver(
            .swipe(fromX: 0.25, fromY: 0.25, toX: 0.75, toY: 0.25, duration: 0.4),
            contextIsValid: { visibleGeometry == geometry },
            send: { sent.append(try geometry.command(for: $0)) },
            sleep: { _ in if rotateAfterDown { visibleGeometry = right } }
        )
        precondition(!rotateAfterDown)
    } catch PhoneInputDelivery.Failure.contextChanged {
        precondition(rotateAfterDown)
    }
    return sent
}

func touch(_ x: Double, _ y: Double, _ phase: TouchPhase) -> DeviceCommand {
    .touch(TouchCommand(contactID: 0, point: TargetPixelPoint(x: x, y: y), phase: phase))
}

let trace = ControlTrace()
_ = try trace.command(.character("Q"),on:left)
precondition(trace.log.isEmpty)
_ = try trace.command(.tap(x:0.25,y:0.75),on:left)
precondition(trace.export.contains("HID 16383,16383"))
for index in 0...300 { trace.add(String(index)) }
precondition(trace.rows.count == 300)
let leftSwipe = try await swipe(on: left)
precondition(leftSwipe.count == 13)
precondition(leftSwipe.first == touch(750, 500, .began))
precondition(leftSwipe.last == touch(750, 1500, .ended))
let rightSwipe = try await swipe(on: right)
precondition(rightSwipe.count == 13)
precondition(rightSwipe.first == touch(250, 1500, .began))
precondition(rightSwipe.last == touch(250, 500, .ended))
let interrupted = try await swipe(on: left, rotateAfterDown: true)
precondition(interrupted == [touch(750, 500, .began), .releaseAllInput])
guard case let .keyTap(key,mods) = GlideScreenGeometry.spotlightKey else { fatalError("Missing HID key") }
let combo = try NativeKeyboardMap.translate(KeyCommand(key:key,phase:.press,modifiers:mods))
precondition(combo.usage == 0x2c && combo.modifiers.rawValue == 0x08)
guard case let .keyTap(imeKey,imeModifiers) = GlideScreenGeometry.inputSourceKey else { fatalError() }
let imeEdge = try NativeKeyboardMap.translate(KeyCommand(key:imeKey,phase:.press,modifiers:imeModifiers))
precondition(imeEdge.usage == 0x2c && imeEdge.modifiers == .control)
var typed:[DeviceCommand] = []
let arbitrary = "View 37"
try await PhoneInputDelivery.deliver(.typeText(arbitrary),contextIsValid:{ true },send:{ event in
    typed.append(try left.command(for:event))
},sleep:{ _ in })
precondition(typed == arbitrary.map { .keyTap(.character($0),modifiers:[]) })
for command in typed {
    guard case let .keyTap(k,m) = command else { fatalError("Not a key") }
    let edge = try NativeKeyboardMap.translate(KeyCommand(key:k,phase:.press,modifiers:m))
    precondition(edge.usage != 0x28)
}
typed.removeAll()
do {
    try await PhoneInputDelivery.deliver(.typeText(arbitrary),contextIsValid:{ typed.count < 2 },send:{ event in
        typed.append(try right.command(for:event))
    },sleep:{ _ in })
    fatalError("continued typing after context loss")
} catch PhoneInputDelivery.Failure.contextChanged {}
precondition(typed == [.keyTap(.character("V"),modifiers:[]),.keyTap(.character("i"),modifiers:[]),.releaseAllInput])
print("Spotlight HID, literal text, no Return and interrupted typing checks passed")
print("Portrait and landscape tap, swipe, and rotation cleanup checks passed")
SWIFT
sed -n '1p; /^struct GlideError:/,/^}/p' Examples/CellUseDemo/GlideAccount.swift > "$tmp/Error.swift"
swiftc -swift-version 6 -I "$tmp" -L "$tmp" -lCellUse -lDeviceHubCore -Xlinker -rpath -Xlinker "$tmp" \
    "$core/../DeviceHubTransport/NativeKeyboardMap.swift" \
    Examples/CellUseDemo/{GlideCommands,GlideVideo,GlideScreenGeometry,FrameSample,ControlTrace}.swift "$tmp/Error.swift" "$tmp/main.swift" -o "$tmp/landscape"
"$tmp/landscape"
