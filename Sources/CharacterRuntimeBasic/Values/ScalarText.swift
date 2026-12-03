// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// Strings as sequences of Unicode scalar values (CharacterScript.md §6.1, §11.1). A Swift `String` is always a well-formed sequence
/// of scalars; these helpers work on `unicodeScalars` / `utf8` only — never on `Character`, `count`, `==` or `<` of `String`, which
/// follow grapheme clusters and canonical equivalence.
enum ScalarText {
    /// The maximum length of a String in scalar values (§6.1, error 14 above it).
    static let maxLength = 65536

    /// The number of scalar values.
    static func length(_ s: String) -> Int {
        // Every scalar has exactly one UTF-8 lead byte (a byte that is not 10xxxxxx).
        var n = 0
        for b in s.utf8 where b & 0xC0 != 0x80 { n += 1 }
        return n
    }

    /// The scalar values of a string as 32-bit code points.
    static func scalars(_ s: String) -> [UInt32] {
        var out = [UInt32]()
        out.reserveCapacity(s.utf8.count)
        for u in s.unicodeScalars { out.append(u.value) }
        return out
    }

    /// A String from code points that are known to be scalar values (others are skipped; never happens for values taken from
    /// strings or checked by `Chr`).
    static func string<C: Sequence>(_ codes: C) -> String where C.Element == UInt32 {
        var view = String.UnicodeScalarView()
        for c in codes { if let u = Unicode.Scalar(c) { view.append(u) } }
        return String(view)
    }

    /// The scalars from the 0-based index `start`, at most `count` of them.
    static func substring(_ s: String, _ start: Int, _ count: Int) -> String {
        if count <= 0 { return "" }
        var view = String.UnicodeScalarView()
        var i = 0
        for u in s.unicodeScalars {
            if i >= start {
                if i - start >= count { break }
                view.append(u)
            }
            i += 1
        }
        return String(view)
    }

    /// Binary comparison by Unicode scalar values, element by element; a proper prefix is smaller (§6.5). UTF-8 byte order is
    /// scalar-value order.
    static func compare(_ a: String, _ b: String) -> Int {
        var i = a.utf8.makeIterator(), j = b.utf8.makeIterator()
        while true {
            switch (i.next(), j.next()) {
            case (nil, nil): return 0
            case (nil, _): return -1
            case (_, nil): return 1
            case let (x?, y?): if x != y { return x < y ? -1 : 1 }
            }
        }
    }

    /// Exact scalar equality (not canonical equivalence).
    static func equal(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    /// Error 14 when a result would exceed `maxLength` scalar values.
    static func checkLength(_ scalars: Int) throws {
        if scalars > maxLength { throw ScriptRuntimeError(ScriptErrors.outOfStringSpace) }
    }

    // ── searching (Knuth–Morris–Pratt: linear time on every input) ───────────────────────────────────────────────────────────

    private static func failureTable(_ p: [UInt32]) -> [Int] {
        var f = [Int](repeating: 0, count: p.count)
        var k = 0
        var i = 1
        while i < p.count {
            while k > 0 && p[i] != p[k] { k = f[k - 1] }
            if p[i] == p[k] { k += 1 }
            f[i] = k
            i += 1
        }
        return f
    }

    /// The 0-based scalar index of the first occurrence of `find` (non-empty) in `s` at or after `from`, or nil.
    static func indexOf(_ s: [UInt32], _ find: [UInt32], from: Int) -> Int? {
        if find.isEmpty || from < 0 || from > s.count || s.count - from < find.count { return nil }
        let f = failureTable(find)
        var k = 0
        var i = from
        while i < s.count {
            while k > 0 && s[i] != find[k] { k = f[k - 1] }
            if s[i] == find[k] { k += 1 }
            if k == find.count { return i - find.count + 1 }
            i += 1
        }
        return nil
    }

    /// The 0-based start of the last occurrence of `find` (non-empty) lying entirely within the first `end` scalars of `s`, or nil.
    static func lastIndexOf(_ s: [UInt32], _ find: [UInt32], end: Int) -> Int? {
        let end = min(end, s.count)
        if find.isEmpty || end < find.count { return nil }
        let f = failureTable(find)
        var k = 0
        var last: Int?
        var i = 0
        while i < end {
            while k > 0 && s[i] != find[k] { k = f[k - 1] }
            if s[i] == find[k] { k += 1 }
            if k == find.count { last = i - find.count + 1; k = f[k - 1] }
            i += 1
        }
        return last
    }

    /// The 0-based starts of the first `limit` (−1: all) non-overlapping occurrences of `find` (non-empty), from left to right.
    static func occurrences(_ s: [UInt32], _ find: [UInt32], limit: Int) -> [Int] {
        var out = [Int]()
        if find.isEmpty || limit == 0 { return out }
        let f = failureTable(find)
        var k = 0
        var i = 0
        while i < s.count {
            while k > 0 && s[i] != find[k] { k = f[k - 1] }
            if s[i] == find[k] { k += 1 }
            if k == find.count {
                out.append(i - find.count + 1)
                if limit != -1 && out.count >= limit { break }
                k = 0                                                    // non-overlapping: restart after the match
            }
            i += 1
        }
        return out
    }
}
