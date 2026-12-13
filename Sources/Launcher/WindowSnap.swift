import AppKit
import ApplicationServices

/// Asks for Accessibility permission (system prompt) the first time; true once granted.
@discardableResult
func ensureAccessibility() -> Bool {
    AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
}

enum Snap: CaseIterable {
    case left, right, top, bottom, maximize, center

    var title: String {
        switch self {
        case .left: "Left Half"
        case .right: "Right Half"
        case .top: "Top Half"
        case .bottom: "Bottom Half"
        case .maximize: "Maximize Window"
        case .center: "Center Window"
        }
    }

    var symbol: String {
        switch self {
        case .left: "rectangle.lefthalf.filled"
        case .right: "rectangle.righthalf.filled"
        case .top: "rectangle.tophalf.filled"
        case .bottom: "rectangle.bottomhalf.filled"
        case .maximize: "rectangle.fill"
        case .center: "rectangle.center.inset.filled"
        }
    }

    /// Target frame in Cocoa coordinates (origin bottom-left), `v` = screen's visibleFrame.
    func frame(for w: CGRect, in v: CGRect) -> CGRect {
        switch self {
        case .left: return CGRect(x: v.minX, y: v.minY, width: v.width / 2, height: v.height)
        case .right: return CGRect(x: v.midX, y: v.minY, width: v.width / 2, height: v.height)
        case .top: return CGRect(x: v.minX, y: v.midY, width: v.width, height: v.height / 2)
        case .bottom: return CGRect(x: v.minX, y: v.minY, width: v.width, height: v.height / 2)
        case .maximize: return v
        case .center:
            let size = CGSize(width: min(w.width, v.width), height: min(w.height, v.height))
            return CGRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height)
        }
    }

    /// AX uses top-left origin of the primary screen; Cocoa uses bottom-left. Same flip both ways.
    static func flip(_ r: CGRect, primaryHeight h: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    static func selfCheck() {
        let v = CGRect(x: 0, y: 25, width: 1000, height: 800)
        assert(Snap.left.frame(for: .zero, in: v) == CGRect(x: 0, y: 25, width: 500, height: 800))
        assert(Snap.top.frame(for: .zero, in: v) == CGRect(x: 0, y: 425, width: 1000, height: 400))
        assert(Snap.center.frame(for: CGRect(x: 0, y: 0, width: 200, height: 100), in: v)
               == CGRect(x: 400, y: 375, width: 200, height: 100))
        let r = CGRect(x: 10, y: 20, width: 30, height: 40)
        assert(flip(flip(r, primaryHeight: 900), primaryHeight: 900) == r)
        assert(flip(r, primaryHeight: 900).minY == 840)
    }
}

enum WindowSnapper {
    /// Moves the focused window of app `pid`.
    static func snap(_ snap: Snap, pid: pid_t) {
        guard ensureAccessibility() else { return }
        let app = AXUIElementCreateApplication(pid)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return }
        let win = ref as! AXUIElement

        var pos = CGPoint.zero, size = CGSize.zero
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef)
        AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeRef)
        if let posRef { AXValueGetValue(posRef as! AXValue, .cgPoint, &pos) }
        if let sizeRef { AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) }

        guard let primaryH = NSScreen.screens.first?.frame.height else { return }
        let current = Snap.flip(CGRect(origin: pos, size: size), primaryHeight: primaryH)
        let center = CGPoint(x: current.midX, y: current.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return }
        let target = Snap.flip(snap.frame(for: current, in: screen.visibleFrame), primaryHeight: primaryH)

        var newPos = target.origin, newSize = target.size
        let p = AXValueCreate(.cgPoint, &newPos)!, s = AXValueCreate(.cgSize, &newSize)!
        // Size, move, size again: apps clamp size to the screen the window is currently on.
        AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, s)
        AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, s)
    }
}
