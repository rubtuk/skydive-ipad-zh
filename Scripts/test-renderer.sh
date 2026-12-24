#!/bin/bash
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/check.swift" <<'SWIFT'
import CoreGraphics
import CoreVideo
import Foundation

@main struct Test {
    static func picture(_ change:Bool, row:Int = 0, status:Bool = false, green:Bool = false) -> CGImage {
        let c = CGContext(data:nil,width:64,height:128,bitsPerComponent:8,bytesPerRow:256,
                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray:0.5,alpha:1))
        c.fill(CGRect(x:0,y:0,width:64,height:128))
        if green {
            c.setFillColor(CGColor(red:0.1,green:0.85,blue:0.1,alpha:1))
            c.fill(CGRect(x:52,y:62,width:9,height:4))
        }
        if row > 0 {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:4,y:row,width:20,height:8))
        }
        if status {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:12,y:126,width:14,height:2))
        }
        if change {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:42,y:78,width:1,height:1))
        }
        return c.makeImage()!
    }
    static func checkHD() async {
        let t = Date()
        for quality in ScreenQuality.allCases {
            for (w,h) in [(2420,1668),(1668,2420)] {
                let video = GlideVideo(quality:quality,displayedWidth:w,displayedHeight:h)
                let renderer = SkydiveRenderer(video:video)
                let c = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                c.setFillColor(gray:0,alpha:1)
                c.fill(CGRect(x:0,y:0,width:w,height:h))
                c.setFillColor(gray:1,alpha:1)
                for x in [0,w-32] {
                    for y in [0,h-32] { c.fill(CGRect(x:x,y:y,width:32,height:32)) }
                }
                let image = c.makeImage()!
                let start = ProcessInfo.processInfo.systemUptime
                let first = await renderer.prepare(image,time:t,compareWith:nil)!
                let elapsed = (ProcessInfo.processInfo.systemUptime-start)*1000
                let pixel = first.buffer
                precondition(CVPixelBufferGetWidth(pixel) == video.width && CVPixelBufferGetHeight(pixel) == video.height)
                precondition(CVPixelBufferLockBaseAddress(pixel,.readOnly) == kCVReturnSuccess)
                let base = CVPixelBufferGetBaseAddress(pixel)!
                for x in [3,video.width-4] {
                    for y in [3,video.height-4] {
                        precondition(base.load(fromByteOffset:y*CVPixelBufferGetBytesPerRow(pixel)+4*x,as:UInt8.self) > 200)
                    }
                }
                CVPixelBufferUnlockBaseAddress(pixel,.readOnly)
                let target = CGPoint(x:0.5,y:0.25)
                let early = await renderer.prepare(image,time:t+0.15,compareWith:nil,tapTarget:target,reference:t,tapTime:t)
                precondition(early?.moving == true)
                let same = await renderer.prepare(image,time:t+0.35,compareWith:nil,tapTarget:target,reference:t,tapTime:t)
                precondition(same?.pageChanged == false && same?.moving == false)
                c.fill(CGRect(x:0,y:h/3,width:w,height:h/3))
                let page = await renderer.prepare(c.makeImage()!,time:t+0.75,compareWith:nil,
                    tapTarget:target,reference:t+0.35,tapTime:t+0.35)
                precondition(page?.pageChanged == true)
                print("Full-frame \(video.width)x\(video.height) corners and tap feedback passed, first render \(Int(elapsed)) ms on host")
            }
        }
    }
    static func main() async {
        await checkHD()
        let renderer = SkydiveRenderer(width:64,height:128)
        let t = Date()
        var pacing = ScreenPacing()
        for i in 0..<3 {
            precondition(pacing.shouldRender(t+Double(i)*0.15,urgent:false))
            pacing.rendered(duplicate:true)
        }
        precondition(!pacing.shouldRender(t+0.5,urgent:false))
        precondition(pacing.shouldRender(t+0.5,urgent:true))
        pacing.rendered(duplicate:false)
        precondition(pacing.shouldRender(t+0.65,urgent:false))
        let first = await renderer.prepare(picture(false),time:t,compareWith:nil)
        precondition(first?.duplicate == false)
        let repeatFrame = await renderer.prepare(picture(false),time:t+0.1,compareWith:t)
        precondition(repeatFrame?.duplicate == true)
        let status = await renderer.prepare(picture(false,status:true),time:t+0.15,compareWith:t)
        precondition(status?.duplicate == true)
        let changed = await renderer.prepare(picture(true),time:t+0.2,compareWith:t)
        precondition(changed?.duplicate == false)
        let forced = await renderer.prepare(picture(true),time:t+0.3,compareWith:nil)
        precondition(forced?.duplicate == false)
        let stale = await renderer.prepare(picture(true),time:t+0.4,compareWith:t)
        precondition(stale?.duplicate == false)
        let lift = t+1
        for (delay,row,expected) in [(0.4,30,true),(0.45,30,true),(0.7,50,true),(1.0,50,false),(2.1,60,false)] {
            let frame = await renderer.prepare(picture(false,row:row),time:lift+delay,compareWith:nil,scrollEnded:lift)
            precondition(frame?.moving == expected)
            precondition(frame?.settleLimitReached == (delay >= 2))
        }
        let secondLift = t+3
        for (delay,row,expected) in [(0.13,0,true),(0.27,50,true),(0.45,0,false),(0.61,50,false),(0.8,80,true)] {
            let frame = await renderer.prepare(picture(false,row:row),time:secondLift+delay,compareWith:nil,scrollEnded:secondLift)
            precondition(frame?.moving == expected && frame?.settleLimitReached == false)
        }
        let tick = t+5
        _ = await renderer.prepare(picture(false),time:tick,compareWith:nil)
        let point = CGPoint(x:0.88,y:0.5)
        let toggle = await renderer.prepare(picture(false,green:true),time:tick+0.2,compareWith:nil,tapTarget:point,reference:tick)
        precondition(toggle?.switchChanged == true)
        let unchanged = await renderer.prepare(picture(false,green:true),time:tick+0.4,compareWith:nil,tapTarget:point,reference:tick+0.2)
        precondition(unchanged?.switchChanged == false)
        let shifted = await renderer.prepare(picture(false,row:20),time:tick+0.6,compareWith:nil,tapTarget:point,reference:tick+0.4)
        precondition(shifted?.switchChanged == false)
        let unrelated = await renderer.prepare(picture(false,row:20,green:true),time:tick+0.8,compareWith:nil,tapTarget:CGPoint(x:0.88,y:0.3),reference:tick+0.6)
        precondition(unrelated?.switchChanged == false)
        print("Local switch change, unchanged view, scroll and unrelated switch passed")
        print("Vertical scroll settling and animated content timeout passed")
        print("Frame pool, identical screen, single-pixel change, forced update and stale reference passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/{GlideVideo,SkydiveRenderer}.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
