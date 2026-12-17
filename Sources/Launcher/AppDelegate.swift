import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: LauncherPanel!
    private var hotKeys: [HotKey] = []
    private let model = SearchModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Launcher")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Launcher  ⌥Space", action: #selector(togglePanel), keyEquivalent: "")
        menu.addItem(withTitle: "Rescan Apps", action: #selector(rescan), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
        statusItem.menu = menu

        model.onClose = { [weak self] in self?.hidePanel() }
        panel = LauncherPanel(rootView: SearchView(model: model))
        panel.onResignKey = { [weak self] in self?.hidePanel() }

        #if DEBUG
        Snap.selfCheck()
        ClipboardHistory.selfCheck()
        Shortcut.selfCheck()
        SearchModel.selfCheck()
        FileIndex.selfCheck()
        #endif

        model.index.reload()
        model.clips.start()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.model.handleKey(e) ?? e }

        // ⌥Space. Change keyCode/modifiers here if it clashes with something.
        hotKeys.append(HotKey(keyCode: 49, modifiers: .option) { [weak self] in self?.togglePanel() })
        // ⌃⌥ + ← → ↑ ↓ / Return / C
        let snaps: [(UInt32, Snap)] = [(123, .left), (124, .right), (126, .top), (125, .bottom), (36, .maximize), (8, .center)]
        for (code, snap) in snaps {
            hotKeys.append(HotKey(keyCode: code, modifiers: [.control, .option]) { [weak self] in self?.snapFrontmost(snap) })
        }
        model.appKeys.reserved = [Shortcut(keyCode: 49, flags: .option)] + snaps.map { Shortcut(keyCode: $0.0, flags: [.control, .option]) }
        model.appKeys.load()
    }

    @objc func togglePanel() {
        panel.isVisible ? hidePanel() : showPanel()
    }

    @objc func rescan() { model.index.reload() }

    private func snapFrontmost(_ snap: Snap) {
        let front = NSWorkspace.shared.frontmostApplication
        guard let target = front == .current ? model.previousApp : front else { return }
        WindowSnapper.snap(snap, pid: target.processIdentifier)
    }

    private func showPanel() {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { model.previousApp = front }
        model.reset()
        panel.centerOnActiveScreen()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func hidePanel() {
        panel.orderOut(nil)
    }
}
