# ksyon

Swift + AppKit/SwiftUI, macOS 14+.

## Run
```sh
swift run -c release
```
Or open `Package.swift` in Xcode and press Run.

- **⌥Space** opens the panel (change it in `AppDelegate.swift`).
- Type to fuzzy-search apps, **↑/↓** to move, **Return** to open, **Esc** to close.
- Drag the panel by its search bar to move it; it opens there next time. Double-click the search bar to put it back in the center.
- Menu-bar magnifier icon has Rescan Apps and Quit.
- **Apple Passwords** (macOS 15+). Type `pw` or `vault` and press Return. Unlock Passwords and search there by website or account. To add browser logins, use [Apple’s import instructions](https://support.apple.com/guide/passwords/import-passwords-mchl2f1a184c/mac). Keep exported CSV files outside the project and delete them after importing.
- **Clipboard history**: type `clip`, press Return, then search your last 100 copies (text and images; typing `image` finds the images).
- **File search**: type `files` and press Return, or type a space or `/` first. Finds files and folders in your home folder by name only. 
**⌘Return** shows in Finder, Esc goes back. Hidden items, `~/Library`, `node_modules` and the insides of apps are skipped. The list is rebuilt each time you enter file search and kept in memory only. macOS may ask for access to Desktop, Documents and Downloads; folders you deny are left out.
- **App shortcuts**: select an app and press **⌘K**, then press the combo you want (needs ⌘, ⌥ or ⌃, or an F-key). **⌫** removes it, **Esc** cancels. The combo opens the app from anywhere and is kept across restarts.
Snapping and auto-paste need Accessibility permission. With `swift run`, turn it on for Terminal in System Settings → Privacy & Security → Accessibility, then restart the launcher.