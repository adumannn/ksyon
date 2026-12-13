import AppKit

struct Shortcut: Codable, Equatable {
    let keyCode: UInt32
    let mods: UInt // NSEvent.ModifierFlags raw value, only ⌘⌥⌃⇧
    let key: String // display name, taken from the key event when recorded
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mods) }

    init(keyCode: UInt32, flags: NSEvent.ModifierFlags, key: String = "") {
        self.keyCode = keyCode
        mods = flags.intersection([.command, .option, .control, .shift]).rawValue
        self.key = Self.special[keyCode] ?? key.uppercased()
    }

    init(_ e: NSEvent) {
        self.init(keyCode: UInt32(e.keyCode), flags: e.modifierFlags, key: e.charactersIgnoringModifiers ?? "")
    }

    static func == (a: Shortcut, b: Shortcut) -> Bool { a.keyCode == b.keyCode && a.mods == b.mods }

    var label: String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + key
    }

    static func selfCheck() {
        // Caps Lock and other flags must not make the same combo look different.
        assert(Shortcut(keyCode: 49, flags: [.option, .capsLock]) == Shortcut(keyCode: 49, flags: .option))
        assert(Shortcut(keyCode: 49, flags: [.option, .command]).label == "⌥⌘Space")
        assert(Shortcut(keyCode: 2, flags: [.control, .shift], key: "d").label == "⌃⇧D")
        assert(Shortcut(keyCode: 2, flags: .control) != Shortcut(keyCode: 2, flags: .command))
    }

    private static let special: [UInt32: String] = [
        49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 117: "⌦", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12",
    ]
}

/// User-chosen global shortcuts that open apps. Saved in UserDefaults, keyed by app path.
final class AppHotKeys {
    private(set) var shortcuts: [String: Shortcut] = [:]
    private var hotKeys: [String: HotKey] = [:]
    /// The launcher's own combos (⌥Space, snapping); an app can't take these.
    var reserved: [Shortcut] = []
    private let defaultsKey = "appShortcuts"
    private var loading = false

    func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode([String: Shortcut].self, from: data) else { return }
        // Don't save while loading: a combo that fails now (taken by another app) stays saved for next launch.
        loading = true
        defer { loading = false }
        for (path, s) in saved { set(s, for: path) }
    }

    /// Binds (or with nil, clears) `path`'s shortcut. False if the combo is taken.
    @discardableResult
    func set(_ shortcut: Shortcut?, for path: String) -> Bool {
        guard let shortcut else {
            shortcuts[path] = nil
            hotKeys[path] = nil
            save()
            return true
        }
        guard !reserved.contains(shortcut) else { return false }
        if shortcuts[path] == shortcut, hotKeys[path] != nil { return true }
        // Taking another app's combo moves it to this app.
        if let other = shortcuts.first(where: { $0.value == shortcut && $0.key != path })?.key {
            shortcuts[other] = nil
            hotKeys[other] = nil
        }
        let url = URL(fileURLWithPath: path)
        let hk = HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.flags) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
        guard hk.isRegistered else { save(); return false } // the app's old shortcut stays
        hotKeys[path] = hk // replacing unregisters the old one
        shortcuts[path] = shortcut
        save()
        return true
    }

    private func save() {
        if !loading, let data = try? JSONEncoder().encode(shortcuts) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }
}
