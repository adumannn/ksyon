import AppKit

struct AppEntry: Identifiable, Hashable {
    var id: URL { url }
    let name: String
    let url: URL
}

/// Scans the usual app folders. Fast enough to run on every launch (a few ms).
final class AppIndex {
    private static let passwordsURL = URL(fileURLWithPath: "/System/Applications/Passwords.app")
    private var passwords: AppEntry?
    private var entries: [Entry] = []
    private var previous: [Character] = []
    private var matches: [Int] = []

    func reload() {
        let fm = FileManager.default
        let roots = [
            "/Applications",
            "/Applications/Utilities",
            "/System/Applications",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices/Applications",
            NSHomeDirectory() + "/Applications",
        ]
        var seen = Set<String>()
        var found: [AppEntry] = []
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for item in items where item.hasSuffix(".app") {
                // Only the system app can supply the vault shortcuts.
                if item == "Passwords.app", root != "/System/Applications",
                   fm.fileExists(atPath: Self.passwordsURL.path) { continue }
                let name = String(item.dropLast(4))
                guard seen.insert(name.lowercased()).inserted else { continue }
                let url = URL(fileURLWithPath: root).appendingPathComponent(item)
                found.append(AppEntry(name: name, url: url))
            }
        }
        // Finder lives in CoreServices
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        if seen.insert("finder").inserted, fm.fileExists(atPath: finder.path) {
            found.append(AppEntry(name: "Finder", url: finder))
        }
        rebuild(found)
    }

    func rebuild(_ apps: [AppEntry]) {
        passwords = apps.first { $0.url.path == Self.passwordsURL.path }
        // Stable score sorting preserves this tie order across keystrokes.
        entries = (apps.map(Item.app) + Item.commands).map(Entry.init).sorted {
            if $0.name.count != $1.name.count { return $0.name.count < $1.name.count }
            return $0.name.lexicographicallyPrecedes($1.name)
        }
        previous = []
        matches = []
    }

    func search(_ query: String) -> [Item] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let passwords, term == "pw" || (term.hasPrefix("vau") && "vault".hasPrefix(term)) {
            return [.app(passwords)]
        }
        let q = Array(term)
        guard !q.isEmpty else { return [] }
        // Every match is a subsequence. Keep even matches below the display limit.
        let candidates = !previous.isEmpty && q.starts(with: previous) ? matches : Array(entries.indices)
        let scored = candidates.compactMap { i -> (index: Int, score: Int)? in
            guard let score = entries[i].score(q) else { return nil }
            return (i, score)
        }
        previous = q
        matches = scored.map(\.index)
        var apps = 0
        return scored.sorted { $0.score > $1.score }.compactMap {
            let item = entries[$0.index].item
            if case .app = item {
                apps += 1
                if apps > 50 { return nil }
            }
            return item
        }
    }

    private struct Entry {
        let item: Item
        let name: [Character]
        let starts: [Int]
        let initials: [Character]

        init(_ item: Item) {
            self.item = item
            let name = Array(item.title.lowercased())
            self.name = name
            starts = name.indices.filter { i in
                !name[i].isSeparator && (i == 0 || name[i - 1].isSeparator)
            }
            initials = starts.map { name[$0] }
        }

        func score(_ q: [Character]) -> Int? {
            guard q.count <= name.count else { return nil }
            var hit = 0, streak = 0, points = 0
            for c in name {
                if c == q[hit] {
                    hit += 1
                    streak += 1
                    points += streak
                    if hit == q.count { break }
                } else {
                    streak = 0
                }
            }
            guard hit == q.count else { return nil }
            if name.count == q.count { return 1000 }
            if name.starts(with: q) { return 900 }
            if starts.contains(where: { name[$0...].starts(with: q) }) { return 800 }
            if initials.starts(with: q) { return 700 }
            if name.contains(q) { return 600 }
            return min(points, 599)
        }
    }
}

private extension Character {
    var isSeparator: Bool { isWhitespace || self == "-" }
}
