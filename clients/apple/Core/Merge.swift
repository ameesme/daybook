import Foundation

// Port of server/vault/merge.go. Works on bytes, because Swift strings call different spellings of the same letter equal.
enum Merge {
    static let limit = 2 << 20
    private static let newline = UInt8(ascii: "\n")

    static func mergeable(_ data: Data) -> Bool {
        data.count <= limit && !data.contains(0) && String(data: data, encoding: .utf8) != nil
    }

    static func three(_ base: Data, _ a: Data, _ b: Data) -> (merged: Data, overlap: Bool) {
        if a == b || b == base { return (a, false) }
        if a == base { return (b, false) }
        var ids: [Data: Int] = [:]
        let (bl, be) = lines(base, &ids), (al, ae) = lines(a, &ids), (cl, ce) = lines(b, &ids)
        let ha = hunks(bl, al), hb = hunks(bl, cl)
        var i = 0, j = 0, pos = 0, overlap = false
        var out: [Data] = []
        while i < ha.count || j < hb.count {
            var ga: [Hunk] = [], gb: [Hunk] = []
            if j == hb.count || (i < ha.count && !hb[j].before(ha[i])) {
                ga.append(ha[i])
                i += 1
            } else {
                gb.append(hb[j])
                j += 1
            }
            var grew = true
            while grew {
                grew = false
                if i < ha.count, let last = gb.last, ha[i].touches(last) {
                    ga.append(ha[i])
                    i += 1
                    grew = true
                }
                if j < hb.count, let last = ga.last, hb[j].touches(last) {
                    gb.append(hb[j])
                    j += 1
                    grew = true
                }
            }
            let all = ga + gb
            let lo = all.map(\.lo).min()!, hi = all.map(\.hi).max()!
            out += bl.s[pos..<lo]
            pos = hi
            let va = apply(bl, ga, lo, hi), vb = apply(bl, gb, lo, hi)
            if gb.isEmpty || va.id == vb.id {
                out += va.s
            } else if ga.isEmpty {
                out += vb.s
            } else {
                overlap = true
                out += union(va, vb)
            }
        }
        out += bl.s[pos...]
        var merged = Data(out.joined())
        let eol = ae == be ? ce : ae
        if !eol, merged.last == newline { merged.removeLast() }
        return (merged, overlap)
    }

    private struct Text {
        var s: [Data] = []
        var id: [Int] = []
    }

    private struct Hunk {
        var lo, hi: Int
        var text: Text

        func before(_ o: Hunk) -> Bool { lo < o.lo || (lo == o.lo && hi < o.hi) }

        func touches(_ o: Hunk) -> Bool {
            if lo == hi, o.lo == o.hi { return lo == o.lo }
            if lo == hi { return o.lo < lo && lo < o.hi }
            if o.lo == o.hi { return lo < o.lo && o.lo < hi }
            return lo < o.hi && o.lo < hi
        }
    }

    private static func lines(_ data: Data, _ ids: inout [Data: Int]) -> (Text, Bool) {
        var t = Text()
        if data.isEmpty { return (t, true) }
        let eol = data.last == newline
        var parts = data.split(separator: newline, omittingEmptySubsequences: false)
        if eol { parts.removeLast() }
        for part in parts {
            let line = Data(part) + [newline]
            let id = ids[line] ?? ids.count
            ids[line] = id
            t.s.append(line)
            t.id.append(id)
        }
        return (t, eol)
    }

    private static func hunks(_ base: Text, _ t: Text) -> [Hunk] {
        let m = match(base.id, t.id)
        var out: [Hunk] = []
        var i = 0, j = 0
        while true {
            var k = i
            while k < m.count, m[k] < 0 { k += 1 }
            let end = k < m.count ? m[k] : t.id.count
            if k > i || end > j {
                out.append(Hunk(lo: i, hi: k, text: Text(s: Array(t.s[j..<end]), id: Array(t.id[j..<end]))))
            }
            if k >= m.count { return out }
            i = k + 1
            j = end + 1
        }
    }

    private static func apply(_ base: Text, _ hunks: [Hunk], _ from: Int, _ hi: Int) -> Text {
        var t = Text(), lo = from
        for h in hunks {
            t.s += base.s[lo..<h.lo] + h.text.s
            t.id += base.id[lo..<h.lo] + h.text.id
            lo = h.hi
        }
        t.s += base.s[lo..<hi]
        t.id += base.id[lo..<hi]
        return t
    }

    private static func union(_ a: Text, _ b: Text) -> [Data] {
        let m = match(a.id, b.id)
        var out: [Data] = [], j = 0
        for i in a.id.indices {
            if m[i] >= 0 {
                out += b.s[j..<m[i]]
                j = m[i] + 1
            }
            out.append(a.s[i])
        }
        return out + b.s[j...]
    }

    // Longest common subsequence (Myers): for each line of a the line of b it pairs with, or -1.
    private static func match(_ fullA: [Int], _ fullB: [Int]) -> [Int] {
        var m = [Int](repeating: -1, count: fullA.count)
        var lo = 0
        while lo < fullA.count, lo < fullB.count, fullA[lo] == fullB[lo] {
            m[lo] = lo
            lo += 1
        }
        var endA = fullA.count, endB = fullB.count
        while endA > lo, endB > lo, fullA[endA - 1] == fullB[endB - 1] {
            endA -= 1
            endB -= 1
            m[endA] = endB
        }
        let a = Array(fullA[lo..<endA]), b = Array(fullB[lo..<endB])
        let n = a.count, nb = b.count
        if n == 0 || nb == 0 { return m }
        let most = min(n + nb, 1500), off = most + 1
        var v = [Int](repeating: 0, count: 2 * most + 3)
        var trace: [[Int]] = [], found = -1
        search: for d in 0...most {
            trace.append(Array(v[(off - d - 1)..<(off + d + 2)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x = k == -d || (k != d && v[off + k - 1] < v[off + k + 1]) ? v[off + k + 1] : v[off + k - 1] + 1
                var y = x - k
                while x < n, y < nb, a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[off + k] = x
                if x >= n, y >= nb {
                    found = d
                    break search
                }
            }
        }
        if found < 0 { return m }
        var x = n, y = nb
        for d in stride(from: found, to: 0, by: -1) {
            let prev = trace[d], k = x - y
            let pk = k == -d || (k != d && prev[k + d] < prev[k + d + 2]) ? k + 1 : k - 1
            let px = prev[pk + d + 1], py = px - pk
            while x > px, y > py {
                x -= 1
                y -= 1
                m[lo + x] = lo + y
            }
            x = px
            y = py
        }
        while x > 0, y > 0 {
            x -= 1
            y -= 1
            m[lo + x] = lo + y
        }
        return m
    }
}
