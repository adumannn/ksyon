import AppKit
import SwiftUI

/// Borderless floating panel that can take keyboard focus and hides when it loses it.
final class LauncherPanel: NSPanel {
    var onResignKey: (() -> Void)?

    init<V: View>(rootView: V) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 680, height: 420),
                   styleMask: [.borderless, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        hidesOnDeactivate = false

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true

        let host = NSHostingView(rootView: rootView)
        host.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            host.topAnchor.constraint(equalTo: effect.topAnchor),
            host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        contentView = effect

        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: self, queue: .main) { [weak self] _ in
            guard let self, self.userDragging else { return }
            UserDefaults.standard.set(NSStringFromPoint(self.frame.origin), forKey: Self.originKey)
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    private static let originKey = "panelOrigin"
    private var userDragging = false

    /// Where the user last dragged the panel, if it still fits on a connected screen.
    private var savedOrigin: NSPoint? {
        guard let s = UserDefaults.standard.string(forKey: Self.originKey) else { return nil }
        let origin = NSPointFromString(s)
        let rect = NSRect(origin: origin, size: frame.size)
        return NSScreen.screens.contains { $0.visibleFrame.intersects(rect) } ? origin : nil
    }

    /// Drags the panel along with the mouse, then remembers where it was left. Double-click recenters.
    func drag(with event: NSEvent) {
        if event.clickCount == 2 {
            UserDefaults.standard.removeObject(forKey: Self.originKey)
            centerOnActiveScreen()
            return
        }
        userDragging = true
        performDrag(with: event) // the window server moves it, possibly after this returns; saved in didMove
    }

    func centerOnActiveScreen() {
        userDragging = false
        if let origin = savedOrigin { setFrameOrigin(origin); return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        let x = vf.midX - frame.width / 2
        let y = vf.minY + vf.height * 0.62 - frame.height / 2
        setFrameOrigin(NSPoint(x: x, y: y))
    }
}
