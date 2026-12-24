// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ScreenQuality: Int, CaseIterable, Sendable {
    case standard = 720, clear = 1080, precise = 1440
    static let key = "glide.videoWidth"

    static func selected(_ value: Int, isPad: Bool) -> Self {
        Self(rawValue:value) ?? (isPad ? .precise : .standard)
    }

    var label: String {
        switch self {
        case .standard: "720 标准"
        case .clear: "1080 清晰"
        case .precise: "1440 精准"
        }
    }

    var lower: Self? {
        switch self {
        case .precise: .clear
        case .clear: .standard
        case .standard: nil
        }
    }

    var maxBitrate: Int {
        switch self {
        case .standard: 2_500_000
        case .clear: 5_000_000
        case .precise: 8_000_000
        }
    }
}

// Full-width aspect fit. Round the buffer up to an even height, leaving
// less than one pixel above/below the image. Invert this exact rect for HID.
struct GlideVideo: Equatable, Sendable {
    let width: Int
    let height: Int
    let content: CGRect

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        content = CGRect(x:0,y:0,width:CGFloat(width),height:CGFloat(height))
    }

    init(quality: ScreenQuality, displayedWidth: Int, displayedHeight: Int) {
        width = quality.rawValue
        let numerator = width * displayedHeight
        height = 2 * ((numerator + 2 * displayedWidth - 1) / (2 * displayedWidth))
        let h = CGFloat(numerator) / CGFloat(displayedWidth)
        let top = (CGFloat(height) - h) / 2
        content = CGRect(x:0,y:top,width:CGFloat(width),height:h)
    }

    func normalized(x: Double, y: Double) -> CGPoint? {
        guard x >= 0, x < Double(width), y >= content.minY, y < content.maxY else { return nil }
        return CGPoint(x:x / Double(width),y:(y-content.minY)/content.height)
    }

    func pixel(_ point: CGPoint) -> CGPoint {
        CGPoint(x:point.x * content.width,y:content.minY + point.y * content.height)
    }
}

// Only numeric outbound video counters cross the WebRTC callback boundary.
struct VideoSample: Sendable {
    let width, height, frames, bytes: Int
    let time: Double

    init?(values: [String:NSObject], time: Double) {
        guard (values["kind"] ?? values["mediaType"]) as? String == "video",
              let frames = (values["framesSent"] ?? values["framesEncoded"]) as? NSNumber,
              let bytes = values["bytesSent"] as? NSNumber else { return nil }
        self.frames = frames.intValue
        self.bytes = bytes.intValue
        width = (values["frameWidth"] as? NSNumber)?.intValue ?? 0
        height = (values["frameHeight"] as? NSNumber)?.intValue ?? 0
        self.time = time
    }
}

struct VideoHealth {
    private var previous: VideoSample?
    private var lastProgress: Double?
    private var mismatches = 0
    private var slowFrames = 0
    private(set) var blocked = false
    private(set) var reduce = false
    private(set) var kbps: Int?

    // Called only while fresh captures are being submitted. Static screens
    // get a forced refresh every second. Never upscale again mid-session.
    mutating func observe(_ sample: VideoSample, expected: GlideVideo) {
        if let previous, sample.time <= previous.time { return }
        defer { previous = sample }
        // A pause or a gap in local capture says nothing about the encoder.
        if let previous, sample.time-previous.time > 2.5 {
            self.previous = nil
            mismatches = 0
            kbps = nil
        }
        if let previous {
            let bits = Double(max(0,sample.bytes-previous.bytes)) * 8
            kbps = Int(bits / max(0.001,sample.time-previous.time) / 1000)
        }
        let advanced = previous == nil || sample.frames != previous?.frames
        if advanced { lastProgress = sample.time }
        let stalled = sample.time - (lastProgress ?? sample.time) >= 2.5
        let wrongSize = sample.width > 0 && sample.height > 0 &&
            (sample.width != expected.width || sample.height != expected.height)
        mismatches = wrongSize ? mismatches + 1 : 0
        blocked = wrongSize || stalled || sample.frames == 0
        if stalled || mismatches >= 2 { reduce = true }
    }

    mutating func rendered(seconds: Double) {
        slowFrames = seconds > 0.18 ? slowFrames + 1 : 0
        if slowFrames >= 4 { reduce = true }
    }
}

// Compare BGRA captures locally. Ignore status-bar animation and sparse
// noise. A visual change is evidence to inspect, never proof of success.
enum ScreenDifference {
    static func changed(_ old: UnsafeRawPointer, _ new: UnsafeRawPointer,
                        width: Int, height: Int, stride: Int) -> Bool {
        let step = max(1,width / 320)
        let threshold = max(12,(width / step) * (height / step) / 500)
        var changes = 0
        for y in Swift.stride(from:height/20,to:height,by:step) {
            for x in Swift.stride(from:0,to:width,by:step) {
                let offset = y * stride + x * 4
                if old.load(fromByteOffset:offset,as:UInt32.self) == new.load(fromByteOffset:offset,as:UInt32.self) { continue }
                for channel in 0..<3 {
                    let a = old.load(fromByteOffset:offset+channel,as:UInt8.self)
                    let b = new.load(fromByteOffset:offset+channel,as:UInt8.self)
                    if abs(Int(a)-Int(b)) > 24 {
                        changes += 1
                        if changes >= threshold { return true }
                        break
                    }
                }
            }
        }
        return false
    }
}
