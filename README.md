# Launcher

A tiny native macOS launcher (Raycast-style). Swift + AppKit/SwiftUI, macOS 14+.

## Run
```sh
cd Launcher
swift run -c release
```
Or open `Package.swift` in Xcode and press Run.

- **⌥Space** opens the panel (change it in `AppDelegate.swift`).
- Type to fuzzy-search apps, **↑/↓** to move, **Return** to open, **Esc** to close.
- Drag the panel by its search bar to move it; it opens there next time. Double-click the search bar to put it back in the center.
- Menu-bar magnifier icon has Rescan Apps and Quit.
- **Clipboard history**: type `clip`, press Return, then search your last 100 copies (text and images; typing `image` finds the images). Return pastes the clip into the app you were in; Esc goes back. Password-manager copies are skipped. Kept in memory only (cleared on quit).
- **App shortcuts**: select an app and press **⌘K**, then press the combo you want (needs ⌘, ⌥ or ⌃, or an F-key). **⌫** removes it, **Esc** cancels. The combo opens the app from anywhere and is kept across restarts.
- **Window snapping**: search `left`, `maximize` and so on, or use **⌃⌥** with **←/→/↑/↓** for halves, **⌃⌥↩** to maximize and **⌃⌥C** to center.

Snapping and auto-paste need Accessibility permission. With `swift run`, turn it on for Terminal in System Settings → Privacy & Security → Accessibility, then restart the launcher.
