// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import PhoneProbeCore
import UIKit

/// Read the actual control synchronously, rather than a SwiftUI preference
/// cached during a different layout pass or a window from another scene.
@MainActor
final class ProbeTargetControl {
    weak var button: UIButton?

    func measure() -> ProbeTargetGeometry {
        guard let button, let window = button.window,
              window.windowScene?.activationState == .foregroundActive else {
            return ProbeTargetGeometry(unavailable: .unavailable)
        }
        let screenSpace = window.screen.coordinateSpace
        let target = button.convert(button.bounds, to: screenSpace)
        var visibleArea = window.convert(window.bounds, to: screenSpace)
        var ancestor: UIView? = button
        while let view = ancestor {
            guard !view.isHidden, view.alpha > 0.01 else {
                return ProbeTargetGeometry(unavailable: .occluded)
            }
            if view.clipsToBounds {
                visibleArea = visibleArea.intersection(view.convert(view.bounds, to: screenSpace))
            }
            ancestor = view.superview
        }
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        let hit = window.hitTest(point, with: nil)
        return ProbeTargetGeometry(target: target, screen: screenSpace.bounds,
            visibleArea: visibleArea,
            hitTestMatches: hit === button || (hit?.isDescendant(of: button) ?? false))
    }
}
