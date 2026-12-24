// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import CellUse
import DeviceHubCore

/// The displayed screenshot and the digitizer use different coordinate spaces.
struct GlideScreenGeometry: Equatable {
    static var inputSourceKey:DeviceCommand { .keyTap(.space,modifiers:.control) }
    static var spotlightKey:DeviceCommand { .keyTap(.space,modifiers:.command) }
    let nativePixels: PixelSize
    let orientation: ScreenOrientation

    // DeviceHub uses the PNG's inferred portrait dimensions as its normalization
    // denominator. Keep those intact even when the panel encodes sideways.
    var encodedPixels: PixelSize { orientation.orientedSize(for:nativePixels) }
    var sideways: Bool { nativePixels.width > nativePixels.height }
    // Grid points originate in UIKit's full-screen coordinate space. They never
    // depend on the visibility of a remote pixel or authorize AI input.
    var localGrid = false
    var hidTurns = 0
    var correction: Int = 0 // quarter turns, counterclockwise, applied only to the video
    var aligned: Bool { sideways ? (correction == 1 || correction == -1) : correction == 0 }
    var portraitPixels: PixelSize {
        sideways ? PixelSize(width:nativePixels.height,height:nativePixels.width) : nativePixels
    }
    var displayedPixels: PixelSize { orientation.orientedSize(for:portraitPixels) }

    func matchesScreenshot(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width == encodedPixels.width && height == encodedPixels.height
    }

    func command(for event: PhoneInputEvent) throws -> DeviceCommand {
        switch event {
        case let .tap(x, y):
            return .tap(try targetPoint(x: x, y: y))
        case let .touch(x, y, phase):
            let nativePhase: TouchPhase = switch phase {
            case .began: .began
            case .moved: .moved
            case .ended: .ended
            }
            return .touch(TouchCommand(contactID: 0, point: try targetPoint(x: x, y: y), phase: nativePhase))
        case let .character(character):
            return .keyTap(.character(character), modifiers: [])
        case .releaseAll:
            return .releaseAllInput
        }
    }

    func targetPoint(x: Double, y: Double) throws -> TargetPixelPoint {
        let width = Double(displayedPixels.width)
        let height = Double(displayedPixels.height)
        let viewport = Viewport(origin: Point2D(x: 0, y: 0), size: Size2D(width: width, height: height))
        guard aligned || localGrid, let point = RemoteCoordinateMapper.mapInitialTouch(
            Point2D(x: x * width, y: y * height), in: viewport,
            targetPixels: portraitPixels, orientation: orientation
        ) else {
            throw PhoneInputDelivery.Failure.invalidAction
        }
        if !sideways && hidTurns == 0 { return point }
        let n = Self.turned(Point2D(x:point.x / Double(portraitPixels.width-1),
                                     y:point.y / Double(portraitPixels.height-1)),hidTurns)
        return TargetPixelPoint(x:n.x * Double(nativePixels.width-1),y:n.y * Double(nativePixels.height-1))
    }

    static func turned(_ p:Point2D,_ k:Int) -> Point2D {
        switch k & 3 {
        case 1: Point2D(x:1-p.y,y:p.x)
        case 2: Point2D(x:1-p.x,y:1-p.y)
        case 3: Point2D(x:p.y,y:1-p.x)
        default: p
        }
    }

    static func adjustment(target:Point2D,actual:Point2D) -> Int? {
        let candidates = (0..<4).filter { k in
            let p = turned(actual,k)
            let dx = p.x-target.x, dy = p.y-target.y
            return dx*dx+dy*dy < 0.0001
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

extension GlideScreenGeometry {
    func video(_ quality: ScreenQuality) -> GlideVideo {
        let p = displayedPixels
        return GlideVideo(quality:quality,displayedWidth:p.width,displayedHeight:p.height)
    }

    // Both rectangles use the same unit. Exclude bars before reversing a crop.
    static func normalized(_ p: Point2D, content: Viewport,
                           crop: Viewport = Viewport(origin: Point2D(x:0,y:0), size: Size2D(width:1,height:1))) throws -> Point2D {
        let x = (p.x-content.origin.x)/content.size.width
        let y = (p.y-content.origin.y)/content.size.height
        guard content.size.width > 0, content.size.height > 0,
              (0...1).contains(x), (0...1).contains(y),
              crop.origin.x >= 0, crop.origin.y >= 0,
              crop.size.width > 0, crop.size.height > 0,
              crop.origin.x+crop.size.width <= 1, crop.origin.y+crop.size.height <= 1 else {
            throw PhoneInputDelivery.Failure.invalidAction
        }
        return Point2D(x:crop.origin.x+x*crop.size.width, y:crop.origin.y+y*crop.size.height)
    }
}
