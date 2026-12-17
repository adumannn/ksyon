import AppKit
import SwiftUI

enum Item: Identifiable {
    case app(AppEntry), snap(Snap), clipboard, clip(Int, Clip), files, file(FileEntry)

    var id: String {
        switch self {
        case .app(let a): a.url.path
        case .snap(let s): "snap.\(s)"
        case .clipboard: "clipboard"
        case .clip(let i, _): "clip.\(i)"
        case .files: "files"
        case .file(let f): "file." + f.path
        }
    }

    var title: String {
        switch self {
        case .app(let a): a.name
        case .snap(let s): s.title
        case .clipboard: "Clipboard History"
        case .clip(_, .text(let text)): text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        case .clip(_, .image): "Image"
        case .files: "Search Files"
        case .file(let f): f.name
        }
    }

    var kind: String {
        switch self {
        case .app: "Application"
        case .snap: "Window"
        case .clipboard, .files: "Command"
        case .clip: "Clipboard"
        case .file(let f): f.folder
        }
    }

    static let commands: [Item] = [.clipboard, .files] + Snap.allCases.map(Item.snap)
}

final class SearchModel: ObservableObject {
    enum Mode { case apps, clips, files }

    @Published var query = "" { didSet { update() } }
    @Published var results: [Item] = []
    @Published var selection = 0
    @Published private(set) var mode = Mode.apps
    let index = AppIndex()
    let clips = ClipboardHistory()
    /// Nil until the first scan finishes.
    @Published private(set) var fileIndex: FileIndex?
    private var scanning = false
    /// The app that was in front before the panel opened: paste and snap target.
    var previousApp: NSRunningApplication?
    var onClose: (() -> Void)?

    func reset() { mode = .apps; query = ""; selection = 0 }

    private func update() {
        switch mode {
        case .clips:
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            results = clips.items.enumerated()
                .filter {
                    guard !q.isEmpty else { return true }
                    if case .text(let s) = $0.element { return s.range(of: q, options: .caseInsensitive) != nil }
                    return "image".hasPrefix(q) // images have no text; "im" finds them
                }
                .map { Item.clip($0.offset, $0.element) }
        case .apps:
            // A lone space or slash jumps to file search. Async: the text field ignores changes made mid-edit.
            if query == " " || query == "/" {
                DispatchQueue.main.async { [self] in
                    guard mode == .apps, let first = query.first, " /".contains(first) else { return }
                    enterFiles(String(query.dropFirst()))
                }
            }
            results = index.search(query)
        case .files:
            results = fileIndex?.search(query).map(Item.file) ?? []
        }
        selection = 0
    }

    private func enterFiles(_ text: String = "") {
        mode = .files
        query = text
        guard !scanning else { return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let fresh = FileIndex(scanning: NSHomeDirectory())
            DispatchQueue.main.async { [self] in
                scanning = false
                fileIndex = fresh
                guard mode == .files else { return }
                // Keep the highlighted file highlighted when the list refreshes under the user.
                let selected = results.indices.contains(selection) ? results[selection].id : nil
                update()
                selection = results.firstIndex { $0.id == selected } ?? 0
            }
        }
    }

    static func selfCheck() {
        let index = AppIndex()
        func app(_ name: String) -> AppEntry {
            AppEntry(name: name, url: URL(fileURLWithPath: "/" + name + ".app"))
        }
        index.rebuild(["Chess", "Visual-Studio Code", "Résumé", "Linear"].map(app))
        func top(_ query: String) -> String? { index.search(query).first?.title }
        assert(index.search("c").prefix(3).map(\.title).contains("Clipboard History"))
        assert(top("cl") == "Clipboard History" && top("clip") == "Clipboard History")
        assert(top("cli") == "Clipboard History" && top("le") == "Left Half")
        assert(["l", "le", "lef", "left"].map(top) == ["Linear", "Left Half", "Left Half", "Left Half"])
        assert(index.search("left").map(\.id) == [Item.snap(.left).id])
        assert(top("files") == "Search Files")
        assert(top("lin") == "Linear" && top("max") == "Maximize Window")
        assert(top(" VSC ") == "Visual-Studio Code" && top("studio") == "Visual-Studio Code")
        assert(top("rés") == "Résumé" && top("chs") == "Chess")
        assert(index.search("chssz").isEmpty && top("ch") == "Chess")
        assert(index.search("  ").isEmpty)
        let passwords = AppEntry(name: "Passwords", url: URL(fileURLWithPath: "/System/Applications/Passwords.app"))
        index.rebuild([app("Preview"), passwords])
        assert(top("p") == "Preview" && top("PW") == "Passwords" && top(" vault ") == "Passwords")
        index.rebuild([app("Passwords")])
        assert(index.search("vault").isEmpty)
        index.rebuild((0..<60).map { app("Zulu " + String($0)) } + [app("Zulu Zebra")])
        assert(index.search("zu").count == 50 && top("zulu z") == "Zulu Zebra")
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + delta + results.count) % results.count
    }

    func openSelected() {
        guard results.indices.contains(selection) else { return }
        open(results[selection])
    }

    func open(_ item: Item) {
        switch item {
        case .app(let app):
            NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
            onClose?()
        case .snap(let snap):
            onClose?()
            guard let target = previousApp else { return }
            WindowSnapper.snap(snap, pid: target.processIdentifier)
            target.activate()
        case .clipboard:
            mode = .clips
            query = ""
        case .clip(_, let clip):
            onClose?()
            clips.paste(clip, into: previousApp)
        case .files:
            enterFiles()
        case .file(let file):
            // Fails if the file moved since the scan: keep the panel open.
            if NSWorkspace.shared.open(URL(fileURLWithPath: file.path)) { onClose?() } else { NSSound.beep() }
        }
    }

    /// Esc leaves clipboard or file mode first, then closes.
    func escape() {
        if mode != .apps { reset() } else { onClose?() }
    }

    // MARK: App shortcuts

    let appKeys = AppHotKeys()
    /// App waiting for its shortcut after ⌘K.
    @Published var recording: AppEntry?

    /// Local key monitor for the panel. Returns nil to swallow the event.
    func handleKey(_ e: NSEvent) -> NSEvent? {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if let app = recording {
            switch e.keyCode {
            case 53: recording = nil // Esc
            case 51, 117: appKeys.set(nil, for: app.url.path); recording = nil // ⌫ / ⌦ clears
            default:
                // Needs ⌘, ⌥ or ⌃ (or an F-key) so it can't clash with plain typing.
                let isFKey = (96...122).contains(e.keyCode) && e.charactersIgnoringModifiers?.unicodeScalars.first.map { $0.value >= 0xF700 } == true
                guard !mods.subtracting(.shift).isEmpty || isFKey else { NSSound.beep(); return nil }
                if appKeys.set(Shortcut(e), for: app.url.path) { recording = nil } else { NSSound.beep() }
            }
            return nil
        }
        if mods == .command, e.charactersIgnoringModifiers == "k",
           results.indices.contains(selection), case .app(let app) = results[selection] {
            recording = app
            return nil
        }
        if mods == .command, e.keyCode == 36 || e.keyCode == 76, // Return, keypad Enter
           results.indices.contains(selection), case .file(let file) = results[selection] {
            onClose?()
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
            return nil
        }
        return e
    }

    /// Right-hand label of a row.
    func trailing(_ item: Item, selected: Bool) -> String {
        guard case .app(let app) = item else { return item.kind }
        if recording == app { return "Press shortcut… ⌫ clears, ⎋ cancels" }
        if let s = appKeys.shortcuts[app.url.path] { return s.label }
        return selected ? "⌘K set shortcut" : item.kind
    }
}

/// App icons drawn once into bitmaps. NSWorkspace's icons load lazily and SwiftUI sometimes draws them blank.
enum IconCache {
    /// NSCache because FileIcon fills it from background threads.
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 1000
        return cache
    }()

    static func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }

    static func icon(_ path: String) -> NSImage {
        if let img = cached(path) { return img }
        let img = rasterize(NSWorkspace.shared.icon(forFile: path), pixels: 64)
        cache.setObject(img, forKey: path as NSString)
        return img
    }
}

/// A file's first icon can take over 100 ms, so it loads in the background and typing never waits for it.
struct FileIcon: View {
    let path: String
    @State private var loaded: NSImage?

    var body: some View {
        ZStack {
            if let image = loaded ?? IconCache.cached(path) { Image(nsImage: image).resizable() } else { Color.clear }
        }
        .task(id: path) {
            loaded = await Task.detached(priority: .userInitiated) { [path] in IconCache.icon(path) }.value
        }
    }
}

struct SearchView: View {
    @ObservedObject var model: SearchModel
    @FocusState private var focused: Bool

    private var prompt: String {
        switch model.mode {
        case .apps: "Search apps and commands…"
        case .clips: "Search clipboard…"
        case .files: "Search files and folders…"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(prompt, text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22))
                    .focused($focused)
                    .onSubmit { model.openSelected() }
                    .onKeyPress(.downArrow) { model.move(1); return .handled }
                    .onKeyPress(.upArrow) { model.move(-1); return .handled }
                    .onKeyPress(.escape) { model.escape(); return .handled }
                if model.mode == .files, model.fileIndex == nil {
                    Text("Indexing…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18).frame(height: 58)
            .background(DragArea())

            if !model.results.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(model.results.enumerated()), id: \.element.id) { i, item in
                                ResultRow(item: item, selected: i == model.selection,
                                          trailing: model.trailing(item, selected: i == model.selection))
                                    .onTapGesture { model.open(item) }
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: model.selection) { _, i in
                        guard model.results.indices.contains(i) else { return }
                        proxy.scrollTo(model.results[i].id)
                    }
                    .onChange(of: model.query) { _, _ in
                        if let first = model.results.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in focused = true }
    }
}

struct ResultRow: View {
    let item: Item
    let selected: Bool
    let trailing: String

    @ViewBuilder private var icon: some View {
        switch item {
        case .app(let app): Image(nsImage: IconCache.icon(app.url.path)).resizable()
        case .file(let f): FileIcon(path: f.path)
        case .files: Image(systemName: "folder").resizable().scaledToFit().padding(4)
        case .snap(let s): Image(systemName: s.symbol).resizable().scaledToFit().padding(4)
        case .clip(_, .image(_, _, let thumb)): Image(nsImage: thumb).resizable().scaledToFit()
        case .clipboard, .clip: Image(systemName: "doc.on.clipboard").resizable().scaledToFit().padding(4)
        }
    }

    private var isImage: Bool {
        if case .clip(_, .image) = item { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: isImage ? 56 : 28, height: isImage ? 56 : 28)
            Text(item.title).font(.system(size: 15)).lineLimit(1)
            Spacer()
            Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 10).frame(height: isImage ? 68 : 42)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.25) : .clear))
        .contentShape(Rectangle())
    }
}

/// Behind the search bar: dragging its empty parts moves the panel (the text field still gets its own clicks).
struct DragArea: NSViewRepresentable {
    final class View: NSView {
        override func mouseDown(with event: NSEvent) {
            (window as? LauncherPanel)?.drag(with: event) ?? super.mouseDown(with: event)
        }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ nsView: View, context: Context) {}
}
