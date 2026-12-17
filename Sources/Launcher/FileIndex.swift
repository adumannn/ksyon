import Foundation

struct FileEntry: Equatable {
    let path: String
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath }
}

/// Immutable list of every file and folder name under `root`. Build it off the main thread, search it from anywhere.
/// Entries are stored newest first, so a search meets ties in their final order and never sorts.
final class FileIndex {
    private let root: String
    /// Original names, and lowercased names for matching, each back to back.
    private var names: [UInt8] = [], lower: [UInt8] = []
    /// Entry i spans starts[i]..<starts[i + 1].
    private var nameStarts: [UInt32] = [0], lowerStarts: [UInt32] = [0]
    /// Which bytes occur in each lowercased name. Rejects most names without reading them.
    private var masks: [UInt64] = []
    /// Index of the containing folder, -1 for the root.
    private var parents: [Int32] = []
    /// Every folder that contains something, outer folders before inner ones.
    private var folders: [Int32] = []
    var count: Int { parents.count }

    /// Names in the order they were found; parents index into this order.
    private struct Listing {
        var names: [UInt8] = []
        var items: [(end: Int, parent: Int32, modified: Int)] = []
        /// Folders still to be read.
        var pending: [(path: String, entry: Int32)] = []

        mutating func add(_ name: some Collection<UInt8>, parent: Int32, modified: Int) {
            names += name
            items.append((names.count, parent, modified))
        }
    }

    /// Skips hidden items, the top-level Library, node_modules and the insides of packages.
    convenience init(scanning root: String) {
        var all = Listing()
        all.pending = [(root, -1)]
        // One level at a time, merged in order: parallel, yet the same order on every scan.
        while !all.pending.isEmpty {
            let level = all.pending
            all.pending = []
            var lists = [Listing](repeating: Listing(), count: level.count)
            lists.withUnsafeMutableBufferPointer { lists in
                DispatchQueue.concurrentPerform(iterations: level.count) {
                    lists[$0] = Self.list(level[$0].path, entry: level[$0].entry)
                }
            }
            for list in lists {
                let nameBase = all.names.count, itemBase = Int32(all.items.count)
                all.names += list.names
                all.items += list.items.lazy.map { ($0.end + nameBase, $0.parent, $0.modified) }
                all.pending += list.pending.lazy.map { ($0.path, $0.entry + itemBase) }
            }
        }
        self.init(root: root, all)
    }

    /// Reads one folder. Names and attributes arrive in bulk, which saves a system call per file.
    private static func list(_ folder: String, entry: Int32) -> Listing {
        var list = Listing()
        let fd = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return list }
        defer { close(fd) }
        var want = attrlist()
        want.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        want.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(bitPattern: ATTR_CMN_ERROR | ATTR_CMN_NAME
            | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_FLAGS)
        withUnsafeTemporaryAllocation(byteCount: 1 << 16, alignment: 8) { buffer in
            while true {
                let n = getattrlistbulk(fd, &want, buffer.baseAddress!, buffer.count, UInt64(FSOPT_PACK_INVAL_ATTRS))
                guard n > 0 else { return }
                var item = UnsafeRawPointer(buffer.baseAddress!)
                for _ in 0..<n {
                    // Fixed layout: length 0, returned 4, error 24, name 28, type 36, modified 40, flags 56.
                    let nameAt = 28 + Int(item.loadUnaligned(fromByteOffset: 28, as: Int32.self))
                    let length = Int(item.loadUnaligned(fromByteOffset: 32, as: UInt32.self)) - 1 // without the NUL
                    let raw = UnsafeRawBufferPointer(start: item + nameAt, count: length)
                    let ok = item.loadUnaligned(fromByteOffset: 24, as: UInt32.self) == 0
                    let isFolder = ok && item.loadUnaligned(fromByteOffset: 36, as: UInt32.self) == VDIR.rawValue
                    let modified = ok ? item.loadUnaligned(fromByteOffset: 40, as: Int.self) : 0
                    let flags = ok ? item.loadUnaligned(fromByteOffset: 56, as: UInt32.self) : 0
                    item += Int(item.loadUnaligned(as: UInt32.self))

                    if raw.first == 46 || flags & UInt32(UF_HIDDEN) != 0 || raw.elementsEqual("node_modules".utf8)
                        || (entry < 0 && raw.elementsEqual("Library".utf8)) { continue }
                    list.add(raw, parent: entry, modified: modified)
                    guard isFolder else { continue }
                    let path = folder + "/" + String(decoding: raw, as: UTF8.self)
                    // Packages always have an extension, so plain folders skip the slow lookup.
                    if raw.contains(46),
                       (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { continue }
                    list.pending.append((path, Int32(list.items.count - 1)))
                }
            }
        }
        return list
    }

    private init(root: String, _ list: Listing) {
        self.root = root
        let items = list.items
        let order = items.indices.sorted { (items[$1].modified, $0) < (items[$0].modified, $1) }
        var place = [Int32](repeating: 0, count: items.count)
        for (new, old) in order.enumerated() { place[old] = Int32(new) }
        func placed(_ parent: Int32) -> Int32 { parent < 0 ? -1 : place[Int(parent)] }

        names.reserveCapacity(list.names.count)
        lower.reserveCapacity(list.names.count)
        nameStarts.reserveCapacity(items.count + 1)
        lowerStarts.reserveCapacity(items.count + 1)
        masks.reserveCapacity(items.count)
        parents.reserveCapacity(items.count)
        for old in order {
            let raw = list.names[(old == 0 ? 0 : items[old - 1].end)..<items[old].end]
            if raw.allSatisfy({ $0 < 128 }) {
                names += raw
                lower += raw.lazy.map { (65...90).contains($0) ? $0 + 32 : $0 }
            } else {
                let name = String(decoding: raw, as: UTF8.self)
                names += Array(name.utf8)
                lower += Self.fold(name)
            }
            masks.append(Self.mask(lower[Int(lowerStarts.last!)...]))
            nameStarts.append(UInt32(names.count))
            lowerStarts.append(UInt32(lower.count))
            parents.append(placed(items[old].parent))
        }
        // Siblings are adjacent, so this lists each folder about once.
        for item in items where item.parent >= 0 && placed(item.parent) != folders.last { folders.append(placed(item.parent)) }
    }

    private static func fold(_ s: String) -> [UInt8] {
        Array(s.precomposedStringWithCanonicalMapping.lowercased().utf8)
    }

    /// Letters get a bit each, apart from digits and punctuation.
    private static func mask(_ bytes: some Sequence<UInt8>) -> UInt64 {
        bytes.reduce(0) { $0 | 1 << UInt64($1 & 31 | ($1 & 64 == 0 ? 32 : 0)) }
    }

    /// Every word must appear in the name; `folder/word` also needs `folder` in the containing path.
    /// Exact names first, then prefix, word start, anywhere. Ties: most recently modified.
    func search(_ query: String, limit: Int = 50) -> [FileEntry] {
        var words: [[UInt8]] = [], folderWords: [[UInt8]] = []
        for term in query.split(whereSeparator: \.isWhitespace) {
            let slash = term.lastIndex(of: "/")
            if let slash, slash != term.startIndex { folderWords.append(Self.fold(String(term[..<slash]))) }
            let word = slash.map { term[term.index(after: $0)...] } ?? term
            if !word.isEmpty { words.append(Self.fold(String(word))) }
        }
        guard !words.isEmpty || !folderWords.isEmpty else { return [] }
        let whole = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))

        return lower.withUnsafeBufferPointer { lower in
            let inside = folderWords.map { foldersMatching($0, lower) }
            // Common letters make the scan read every name, so it is spread over the cores.
            let parts = 16
            var found = [[[Int]]](repeating: [], count: parts)
            found.withUnsafeMutableBufferPointer { found in
                DispatchQueue.concurrentPerform(iterations: parts) {
                    found[$0] = hits(in: count * $0 / parts..<count * ($0 + 1) / parts,
                                     words, whole: whole, inside: inside, lower, limit: limit)
                }
            }
            return (0..<2 * words.count + 2).lazy.flatMap { slot in found.lazy.flatMap { $0[slot] } }
                .prefix(limit).map { FileEntry(path: root + "/" + folderPath($0) + name($0)) }
        }
    }

    /// Entries of `range` that can make the list. hits[0] holds exact names, hits[r + 1] those of rank r, newest first.
    private func hits(in range: Range<Int>, _ words: [[UInt8]], whole: [UInt8], inside: [[Bool]],
                      _ lower: UnsafeBufferPointer<UInt8>, limit: Int) -> [[Int]] {
        let needed = Self.mask(words.joined())
        var hits = [[Int]](repeating: [], count: 2 * words.count + 2)
        // Lists from `cutoff` on are closed: they and the ones before hold enough. `kept` counts the open ones.
        var cutoff = hits.count, kept = 0
        entries: for i in range where masks[i] & needed == needed {
            if !inside.isEmpty {
                let p = Int(parents[i])
                guard p >= 0, inside.allSatisfy({ $0[p] }) else { continue }
            }
            let name = UnsafeBufferPointer(rebasing: lower[Int(lowerStarts[i])..<Int(lowerStarts[i + 1])])
            // A match on the name without its extension counts as exact too.
            let exact = name.starts(with: whole)
                && (name.count == whole.count || name.lastIndex(of: 46) == whole.count)
            var slot = 1
            for word in words {
                guard exact || slot < cutoff, let r = Self.rank(word, in: name) else { continue entries }
                slot += r
            }
            if exact { slot = 0 }
            guard slot < cutoff else { continue }
            hits[slot].append(i)
            kept += 1
            while kept >= limit, cutoff > 0 {
                cutoff -= 1
                kept -= hits[cutoff].count
            }
            if cutoff == 0 { break }
        }
        return hits
    }

    /// For each entry, whether it is a folder whose path below the root, `a/b/`, contains `word`.
    private func foldersMatching(_ word: [UInt8], _ lower: UnsafeBufferPointer<UInt8>) -> [Bool] {
        func name(_ i: Int) -> UnsafeBufferPointer<UInt8> {
            UnsafeBufferPointer(rebasing: lower[Int(lowerStarts[i])..<Int(lowerStarts[i + 1])])
        }
        let parts = word.split(separator: 47, omittingEmptySubsequences: false).map(Array.init)
        let needed = Self.mask(parts.last!)
        /// Whether `word` has a match that ends in the name of folder f or the slash after it.
        func matchEnds(in f: Int) -> Bool {
            guard parts.count > 1 else { return Self.rank(word, in: name(f)) != nil }
            var p = f
            if !parts.last!.isEmpty {
                guard name(f).starts(with: parts.last!) else { return false }
                p = Int(parents[f])
            }
            // Going outwards: whole names, then the end of one.
            for i in (0..<parts.count - 1).reversed() {
                guard p >= 0 else { return false }
                let part = parts[i], name = name(p)
                guard i == 0 ? name.count >= part.count : name.count == part.count,
                      name.suffix(part.count).elementsEqual(part) else { return false }
                p = Int(parents[p])
            }
            return true
        }
        var matches = [Bool](repeating: false, count: count)
        for folder in folders {
            let f = Int(folder), parent = Int(parents[f])
            matches[f] = parent >= 0 && matches[parent] || masks[f] & needed == needed && matchEnds(in: f)
        }
        return matches
    }

    /// 0 at the start, 1 at a word start, 2 anywhere, nil when absent.
    private static func rank(_ word: [UInt8], in name: UnsafeBufferPointer<UInt8>) -> Int? {
        guard name.count >= word.count else { return nil }
        var best: Int?
        let first = word[0]
        for at in 0...(name.count - word.count) where name[at] == first {
            // By hand: a call to memcmp or starts(with:) costs more than the few bytes compared.
            var same = 1
            while same < word.count, name[at + same] == word[same] { same += 1 }
            guard same == word.count else { continue }
            if at == 0 { return 0 }
            let before = name[at - 1]
            let inWord = before >= 128 || (48...57).contains(before) || (97...122).contains(before)
            if !inWord { return 1 }
            best = 2
        }
        return best
    }

    private func name(_ i: Int) -> String {
        String(decoding: names[Int(nameStarts[i])..<Int(nameStarts[i + 1])], as: UTF8.self)
    }

    /// Containing folder relative to the root, with a trailing slash; empty at the top level.
    private func folderPath(_ i: Int) -> String {
        var path = "", p = Int(parents[i])
        while p >= 0 {
            path = name(p) + "/" + path
            p = Int(parents[p])
        }
        return path
    }

    static func selfCheck() {
        var list = Listing()
        list.add("Launcher".utf8, parent: -1, modified: 1)
        list.add("README.md".utf8, parent: 0, modified: 1)
        list.add("readme-old.md".utf8, parent: -1, modified: 9)
        list.add("my readme.md".utf8, parent: -1, modified: 9)
        list.add("xreadme.md".utf8, parent: -1, modified: 99)
        list.add("Invoice 2026.pdf".utf8, parent: -1, modified: 1)
        list.add("2026 invoice.pdf".utf8, parent: -1, modified: 2)
        list.add("individual.txt".utf8, parent: -1, modified: 1)
        list.add("Résumé.pdf".decomposedStringWithCanonicalMapping.utf8, parent: -1, modified: 1)
        let index = FileIndex(root: "/r", list)
        func found(_ q: String) -> [String] { index.search(q).map { String($0.path.dropFirst(3)) } }
        assert(found("readme") == ["Launcher/README.md", "readme-old.md", "my readme.md", "xreadme.md"])
        assert(found("launcher/readme") == ["Launcher/README.md"] && found("launcher/") == ["Launcher/README.md"])
        assert(found("inv") == ["Invoice 2026.pdf", "2026 invoice.pdf"])
        assert(found(".pdf 2026 INVOICE") == ["2026 invoice.pdf", "Invoice 2026.pdf"])
        assert(found("résumé").count == 1 && found("ivc").isEmpty && found("  ").isEmpty && found("/").isEmpty)
        assert(index.search("e", limit: 2).count == 2)
        // Nothing matches across two names, and a NUL is an ordinary byte.
        assert(found("launcherreadme").isEmpty && found("mdreadme").isEmpty && found("e\0").isEmpty && found("\0").isEmpty)
        assert(found("README.md/x").isEmpty && found("RÉSUMÉ.pdf").count == 1 && found("é.p").count == 1)
        assert(FileIndex(root: "/r", Listing()).search("a/b c").isEmpty)

        var deep = Listing()
        deep.add("Été".utf8, parent: -1, modified: 1)
        deep.add("src".utf8, parent: 0, modified: 1)
        deep.add("app".utf8, parent: 1, modified: 1)
        deep.add("main.c".utf8, parent: 2, modified: 1)
        let nested = FileIndex(root: "/r", deep)
        for q in ["été/main", "té/src/ap/main", "rc/app/main", "src//main", "pp//main"] {
            assert(nested.search(q).map(\.path) == ["/r/Été/src/app/main.c"], q)
        }
        for q in ["///main", "sr/app/main", "src/pp/main", "/été/main", "été/app/main", "srcapp/main", "main.c/main"] {
            assert(nested.search(q).isEmpty, q)
        }

        // Newest first beyond the limit, wherever the entries sit; exact names still win.
        var many = Listing()
        for i in 0..<5000 { many.add("note \(i).txt".utf8, parent: -1, modified: i) }
        many.add("note".utf8, parent: -1, modified: -1)
        assert(FileIndex(root: "/r", many).search("note").map(\.name) == ["note"] + (4951..<5000).reversed().map { "note \($0).txt" })

        let fm = FileManager.default
        let root = NSTemporaryDirectory() + "launcher-index-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: root) }
        for dir in ["a/b", "Library", "a/Library", ".git", "node_modules/x", "T.app/Contents"] {
            try? fm.createDirectory(atPath: root + "/" + dir, withIntermediateDirectories: true)
            fm.createFile(atPath: root + "/" + dir + "/zed.txt", contents: nil)
        }
        let scanned = FileIndex(scanning: root)
        assert(Set(scanned.search("zed").map(\.path)) == Set(["/a/b/zed.txt", "/a/Library/zed.txt"].map { root + $0 }))
        assert(scanned.search("t.app").map(\.path) == [root + "/T.app"] && scanned.count == 6)
    }
}
