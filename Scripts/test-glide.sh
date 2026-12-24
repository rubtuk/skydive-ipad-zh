#!/bin/bash
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
set -euo pipefail
ext=dylib
if [[ $(uname) == Linux ]]; then ext=so; fi
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -swift-version 6 -emit-module -emit-library -module-name CellUse Sources/CellUse/*.swift -o "$tmp/libCellUse.$ext" -emit-module-path "$tmp/CellUse.swiftmodule"
cat >"$tmp/main.swift" <<'SWIFT'
import Foundation
import CellUse
precondition(GlideCommand.local("Scroll down.") == .swipe(fromX:0.5,fromY:0.73,toX:0.5,toY:1.05-0.73,duration:0.5))
precondition(GlideCommand.local("TYPE Hello") == .typeText("Hello"))
precondition(GlideCommand.local("Type " + String(repeating:"x",count:33)) == nil)
precondition(GlideCommand.local("send email") == nil)
func parse(_ json: String) -> PhoneAction? {
    try? JSONDecoder().decode(GlideAgent.Reply.self, from: Data(json.utf8)).validated()
}
precondition(parse(#"{"action":"tap","x":0.2,"y":0.4}"#) == .tap(x:0.2,y:0.4))
precondition(parse(#"{"action":"tap","x":1.2,"y":0.4}"#) == nil)
precondition(parse(#"{"action":"tap"}"#) == nil)
precondition(parse(#"{"action":"submit"}"#) == nil)
precondition(parse(#"{"action":"type","text":"abc\n"}"#) == nil)
precondition(parse(#"{"action":"finish"}"#) == .finish)
#if os(macOS) || targetEnvironment(simulator)
import Vision
#if os(macOS)
import Metal
#endif
import CoreGraphics
import CoreText
import ImageIO

enum CheckFailure: Error {
    case bitmap, image, pngDestination, pngEncoding, wrongCoordinates, unexpectedTap, wrongLabels
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("[test-glide] \(message)\n".utf8))
}

// Render exactly 600x1000 pixels without a window, display scale, or TIFF conversion.
func sample(_ labels: [String]) throws -> PhoneObservation {
    guard let context = CGContext(data:nil,width:600,height:1000,bitsPerComponent:8,bytesPerRow:2400,
                                  space:CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CheckFailure.bitmap
    }
    context.setFillColor(CGColor(gray:1,alpha:1))
    context.fill(CGRect(x:0,y:0,width:600,height:1000))
    let font = CTFontCreateWithName("Helvetica" as CFString,48,nil)
    for (i, text) in labels.enumerated() {
        let line = NSAttributedString(string:text,attributes:[
            NSAttributedString.Key(kCTFontAttributeName as String):font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:0,alpha:1)
        ])
        context.textPosition = CGPoint(x:100,y:CGFloat(700-i*200))
        CTLineDraw(CTLineCreateWithAttributedString(line as CFAttributedString),context)
    }
    guard let image = context.makeImage() else { throw CheckFailure.image }
    let png = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(png as CFMutableData,"public.png" as CFString,1,nil) else {
        throw CheckFailure.pngDestination
    }
    CGImageDestinationAddImage(dest,image,nil)
    guard CGImageDestinationFinalize(dest), png.length > 0 else { throw CheckFailure.pngEncoding }
    return PhoneObservation(frame:PhoneFrame(runID:UUID(),width:600,height:1000,capturedAt:0),
                            screenshotPNG:png as Data,decisionIndex:0,acceptedTapCount:0)
}

func verify(_ name: String, _ labels: [String], expectTap: Bool) async throws {
    log("\(name) rendering")
    let observation = try sample(labels)
    log("\(name) recognizing \(observation.screenshotPNG.count) bytes")
    // An empty or unreadable image must never count as a valid "finish".
    // Check the real text first, then exercise the unmodified app agent.
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    do {
        try VNImageRequestHandler(data:observation.screenshotPNG,options:[:]).perform([request])
    } catch {
        log("accurate perform failed revision=\(request.revision) error=\(String(reflecting:error))")
        // The launcher also requires OS evidence for this process before
        // retrying the complete suite on iPad. No assertion uses this exit.
        exit(78)
    }
    let words = (request.results ?? []).compactMap { $0.topCandidates(1).first }
        .filter { $0.confidence >= 0.75 }.map { $0.string.lowercased() }.sorted()
    log("\(name) accurate labels=\(words)")
    guard words == labels.map({ $0.lowercased() }).sorted() else { throw CheckFailure.wrongLabels }
    let action = try await LabelAgent(target:"general").nextAction(for:observation).action
    if expectTap {
        guard case .tap(let x,let y) = action, (0.2...0.4).contains(x), (0.2...0.35).contains(y) else {
            throw CheckFailure.wrongCoordinates
        }
    } else if action != .finish {
        throw CheckFailure.unexpectedTap
    }
    log("\(name) passed")
}

#if os(macOS)
log("macOS Metal=\(MTLCopyAllDevices().map(\.name))")
#else
log("iPad Simulator Vision")
#endif
log("OS=\(ProcessInfo.processInfo.operatingSystemVersionString) revisions=\(Array(VNRecognizeTextRequest.supportedRevisions))")
do {
    try await verify("single",["General","Accessibility"],expectTap:true)
    try await verify("duplicate",["General","General"],expectTap:false)
    try await verify("missing",["Music"],expectTap:false)
    log("all three accurate OCR checks passed")
    print("13 Glide checks passed")
} catch {
    log("FAILED \(String(reflecting:error))")
    exit(1)
}
#else
print("Glide decoder passed (OCR requires macOS Vision)")
#endif
SWIFT
swiftc -swift-version 6 -I "$tmp" -L "$tmp" -lCellUse -Xlinker -rpath -Xlinker "$tmp" Examples/CellUseDemo/GlideAgent.swift "$tmp/main.swift" -o "$tmp/glide-vision-check"
if [[ $(uname) == Darwin ]]; then
    sw_vers
    xcodebuild -version
    swiftc --version
    echo "architecture=$(uname -m) virtualized=$(sysctl -n kern.hv_vmm_present 2>/dev/null || echo unknown) translated=$(sysctl -n sysctl.proc_translated 2>/dev/null || echo unknown)"
fi
"$tmp/glide-vision-check" &
pid=$!
if wait "$pid"; then
    exit 0
else
    result=$?
fi
# Only a model compiler failure from this very test process qualifies.
# A wrong result, an empty OCR response, or an unrelated crash stays red.
if [[ $(uname) == Darwin ]]; then
    if /usr/bin/log show --last 2m --info --style compact --predicate \
        "processID == $pid AND process == 'glide-vision-check' AND (subsystem BEGINSWITH 'com.apple.TextRecognition' OR subsystem == 'com.apple.e5rt' OR messageType == error OR messageType == fault)" \
        > "$tmp/vision-system.log"; then
        tail -n 60 "$tmp/vision-system.log"
        if [[ $result -eq 78 ]]; then
            python3 Scripts/glide-simulator.py "$tmp" "$pid"
            result=$?
        fi
    else
        echo "Runner cannot read Vision unified log"
    fi
fi
exit "$result"
