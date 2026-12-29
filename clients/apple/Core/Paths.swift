import CryptoKit
import Foundation

struct Rx {
    let re: NSRegularExpression

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        re = try! NSRegularExpression(pattern: pattern, options: options)
    }

    func first(_ s: NSString, in range: NSRange? = nil) -> NSTextCheckingResult? {
        re.firstMatch(in: s as String, range: range ?? NSRange(location: 0, length: s.length))
    }

    func all(_ s: NSString, in range: NSRange? = nil) -> [NSTextCheckingResult] {
        re.matches(in: s as String, range: range ?? NSRange(location: 0, length: s.length))
    }

    func replace(_ s: String, with template: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }
}

func sha256hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

struct Day: Hashable, Comparable {
    let y, m, d: Int

    // Paths are the same on every device, whatever calendar its region uses.
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }

    init(y: Int, m: Int, d: Int) {
        self.y = y
        self.m = m
        self.d = d
    }

    init(_ date: Date, calendar: Calendar = Day.calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(y: c.year!, m: c.month!, d: c.day!)
    }

    init?(_ s: String) {
        let parts = s.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, s.count == 10 else { return nil }
        self.init(y: parts[0], m: parts[1], d: parts[2])
    }

    static var today: Day { Day(Date()) }

    var string: String { String(format: "%04d-%02d-%02d", y, m, d) }
    var dir: String { String(format: "daily/%04d/", y) + string + "/" }
    var notePath: String { dir + "note.md" }

    var date: Date {
        Day.calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) ?? Date()
    }

    func adding(days: Int) -> Day {
        Day(Day.calendar.date(byAdding: .day, value: days, to: date) ?? date)
    }

    var week: Int {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = Calendar.current.timeZone
        return iso.component(.weekOfYear, from: date)
    }

    static func < (a: Day, b: Day) -> Bool { (a.y, a.m, a.d) < (b.y, b.m, b.d) }
}

enum VaultPath {
    static let maxSize = 16 << 20
    private static let dayRx = Rx(#"^daily/\d{4}/(\d{4}-\d\d-\d\d)/([^/]+)$"#)
    private static let reserved = Set("\\:*?\"<>|".unicodeScalars)

    static func clean(_ raw: String) -> String? {
        let p = raw.precomposedStringWithCanonicalMapping
        guard !p.isEmpty, p.utf8.count <= 512 else { return nil }
        for seg in p.split(separator: "/", omittingEmptySubsequences: false) {
            guard !seg.isEmpty, seg != ".", seg != "..", seg.first != ".", seg.last != "~", seg.last != ".",
                  seg.utf8.count <= 255,
                  seg.trimmingCharacters(in: .whitespacesAndNewlines).count == seg.count else { return nil }
            for u in seg.unicodeScalars where u.value < 0x20 || u.value == 0x7f || reserved.contains(u) {
                return nil
            }
        }
        return p
    }

    static func dayOf(_ path: String) -> (day: Day, file: String)? {
        let s = path as NSString
        guard let m = dayRx.first(s), let day = Day(s.substring(with: m.range(at: 1))) else { return nil }
        return (day, s.substring(with: m.range(at: 2)))
    }

    static func misspelled(_ path: String) -> Bool {
        guard let slash = path.firstIndex(of: "/") else { return false }
        let top = path[..<slash], low = top.lowercased()
        return (low == "daily" || low == "book") && top != low
    }

    static func isMarkdown(_ path: String) -> Bool {
        let p = path.lowercased()
        return p.hasSuffix(".md") || p.hasSuffix(".markdown")
    }

    static func stem(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)) : name
    }

    // A path in a folder that no other note has, with a number behind the name if need be.
    static func free(_ name: String, in dir: String, taken: Set<String>, folder: Bool = false) -> String {
        let dot = folder ? nil : name.lastIndex(of: "."), stem = dot.map { String(name[..<$0]) } ?? name, ext = dot.map { String(name[$0...]) } ?? ""
        var path = dir + name, n = 2
        while taken.contains(path.lowercased()) {
            path = "\(dir)\(stem) \(n)\(ext)"
            n += 1
        }
        return path
    }

    static func folder(_ path: String) -> String {
        guard let i = path.lastIndex(of: "/") else { return "" }
        return String(path[..<i])
    }

    private static let leadRx = Rx(#"^\s*(#{1,6}\s+|[-*+] (\[[ xX]\] )?|>+ ?)"#)
    private static let linkRx = Rx(#"\[([^\]]+)\]\([^)]+\)"#)
    private static let marksRx = Rx(#"\*\*|~~|`"#)
    private static let badRx = Rx(#"[\\:*?"<>|#%\x00-\x1f]"#)
    private static let spaceRx = Rx(#"\s+"#)
    private static let edgeRx = Rx(#"^\.+|[. ~]+$"#)

    static func bare(_ s: String) -> String {
        marksRx.replace(linkRx.replace(s, with: "$1"), with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let emphasisRx = Rx(#"\*|(?<!\w)_|_(?!\w)|</?u>"#)

    // The first line of a note with words in it, past front matter and without its Markdown.
    static func titleOf(_ text: String) -> String {
        var lines = text.components(separatedBy: .newlines)[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        for line in lines where !Markdown.isFence(line as NSString) {
            let words = emphasisRx.replace(bare(leadRx.replace(line, with: "")), with: "").trimmingCharacters(in: .whitespaces)
            if words.contains(where: { $0.isLetter || $0.isNumber }) { return String(words.prefix(200)) }
        }
        return ""
    }

    static func nameOf(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).map(String.init).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        let words = bare(leadRx.replace(line, with: "")).replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "_", with: "")
        let segs = words.split(separator: "/").map { seg -> String in
            let s = spaceRx.replace(badRx.replace(String(seg), with: " "), with: " ").trimmingCharacters(in: .whitespaces)
            return edgeRx.replace(s, with: "")
        }.filter { !$0.isEmpty }
        // A disk counts a name in bytes, and " 2.md" still has to fit behind it.
        var name = String(segs.joined(separator: "/").precomposedStringWithCanonicalMapping.prefix(120))
        while name.utf8.count > 200 { name.removeLast() }
        return name.split(separator: "/").map { edgeRx.replace($0.trimmingCharacters(in: .whitespaces), with: "") }.filter { !$0.isEmpty }.joined(separator: "/")
    }
}

enum Disk {
    // Empty for a file that is not there, nothing for one that is there but cannot be read.
    static func hash(_ url: URL) -> String? {
        if let data = try? Data(contentsOf: url) { return sha256hex(data) }
        return exists(url) ? nil : ""
    }

    static func exists(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }

    // The same paths, with folders spelled the way the sync knows them, where the disk sees no difference.
    static func spelled(_ files: [String: Int64], like known: Set<String>, in root: URL) -> [String: Int64] {
        var right: [String: String] = ["daily": "daily", "book": "book"]
        for folder in known { right[folder.lowercased()] = folder }
        var out: [String: Int64] = [:]
        for (path, size) in files {
            let folder = VaultPath.folder(path)
            var parts = folder.split(separator: "/").map(String.init), at = ""
            for i in parts.indices {
                let want = (at.isEmpty ? "" : at + "/") + parts[i]
                at = known.contains(want) ? want : right[want.lowercased()] ?? want
                parts[i] = at.split(separator: "/").last.map(String.init) ?? parts[i]
            }
            let next = at == folder ? path : at + "/" + (path.split(separator: "/").last.map(String.init) ?? "")
            out[next == path || (files[next] == nil && exists(root.appendingPathComponent(next))) ? next : path] = size
        }
        return out
    }

    static func folders(of paths: some Sequence<String>) -> Set<String> {
        var out: Set<String> = []
        for path in paths {
            var folder = VaultPath.folder(path)
            while !folder.isEmpty, out.insert(folder).inserted { folder = VaultPath.folder(folder) }
        }
        return out
    }

    static func writeAtomic(_ url: URL, _ data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    // Swaps a file outside the notes folder in one step, so a crash halfway leaves the old one.
    static func replace(_ url: URL, _ data: Data) throws {
        let fm = FileManager.default, target = url.resolvingSymlinksInPath()
        guard exists(target), fm.isWritableFile(atPath: target.path),
              let room = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true) else {
            try data.write(to: target)
            return
        }
        defer { try? fm.removeItem(at: room) }
        let next = room.appendingPathComponent(target.lastPathComponent)
        try data.write(to: next)
        do { _ = try fm.replaceItemAt(target, withItemAt: next) } catch { try data.write(to: target) }
    }

    static func remove(_ url: URL, upTo root: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        prune(url, upTo: root)
    }

    // The folders a file or folder has left go too, once nothing is in them.
    private static func prune(_ url: URL, upTo root: URL) {
        let fm = FileManager.default
        var dir = url.deletingLastPathComponent()
        while dir.path.count > root.path.count, (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty == true {
            try? fm.removeItem(at: dir)
            dir = dir.deletingLastPathComponent()
        }
    }

    static func move(_ url: URL, to next: URL, upTo root: URL) throws {
        try FileManager.default.createDirectory(at: next.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: next)
        prune(url, upTo: root)
    }

    static func walk(_ root: URL) -> [String: Int64] { scan(root).files }

    // Whole says every folder could be read: without that, a missing file is not a deleted one.
    static func scan(_ root: URL) -> (files: [String: Int64], whole: Bool) {
        var out: [String: Int64] = [:], whole = true
        let fm = FileManager.default
        func visit(_ dir: URL, _ prefix: String) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]) else {
                whole = false
                return
            }
            for item in items {
                let name = item.lastPathComponent
                if name.hasPrefix(".") { continue }
                let v = try? item.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
                if v == nil { whole = false }
                if v?.isDirectory == true {
                    visit(item, prefix + name + "/")
                } else if v?.isRegularFile == true, let clean = VaultPath.clean(prefix + name) {
                    out[clean] = Int64(v?.fileSize ?? 0)
                }
            }
        }
        visit(root, "")
        return (out, whole)
    }
}
