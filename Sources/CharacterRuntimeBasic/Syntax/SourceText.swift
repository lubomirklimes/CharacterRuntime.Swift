// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A source range (CharacterScript.md §16.1, coordinator decision B.5): offsets are 0-based UTF-16 code units of the decoded text
/// (without a byte-order mark); lines and columns are 1-based, columns counting UTF-16 code units. `end` is exclusive, and
/// `endLine`/`endColumn` give the position of `end`.
public struct SourceSpan: Sendable, Hashable, CustomStringConvertible {
    public let start: Int
    public let end: Int
    public let startLine: Int
    public let startColumn: Int
    public let endLine: Int
    public let endColumn: Int

    public init(start: Int, end: Int, startLine: Int, startColumn: Int, endLine: Int, endColumn: Int) {
        self.start = start; self.end = end; self.startLine = startLine; self.startColumn = startColumn
        self.endLine = endLine; self.endColumn = endColumn
    }

    /// The span at the very start of a text (1:1).
    public static let origin = SourceSpan(start: 0, end: 0, startLine: 1, startColumn: 1, endLine: 1, endColumn: 1)

    /// The number of UTF-16 code units covered.
    public var length: Int { end - start }
    public var description: String { "\(startLine):\(startColumn)-\(endLine):\(endColumn)" }
}

/// The decoded script text as UTF-16 code units (the offsets of §16.1) with its line table.
package final class SourceText {
    /// The UTF-16 code units of the text (always well-formed: the text is a Swift string).
    package let units: [UInt16]
    let lineStarts: [Int]
    package let text: String

    package init(_ text: String) {
        self.text = text
        units = Array(text.utf16)
        var starts = [0]
        for (i, u) in units.enumerated() where u == 0x0A { starts.append(i + 1) }
        lineStarts = starts
    }

    package var length: Int { units.count }
    package var lineCount: Int { lineStarts.count }
    package func lineStart(_ line: Int) -> Int { lineStarts[line - 1] }

    /// The text of the code units `start ..< end`.
    package func slice(_ start: Int, _ end: Int) -> String {
        String(decoding: units[start..<end], as: UTF16.self)
    }

    /// The 1-based line and column of an offset (an offset at a line end belongs to that line).
    package func position(_ offset: Int) -> (line: Int, column: Int) {
        // the last line start ≤ offset
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return (lo + 1, offset - lineStarts[lo] + 1)
    }

    package func span(_ start: Int, _ end: Int) -> SourceSpan {
        let s = position(start)
        let e = end == start ? s : position(end)
        return SourceSpan(start: start, end: end, startLine: s.line, startColumn: s.column, endLine: e.line, endColumn: e.column)
    }
}

// ───────────────────────────── ASCII helpers (identifiers are ASCII, §4.2) ─────────────────────────────

package enum ASCII {
    /// ASCII lower case of a string; other scalars unchanged.
    package static func lower(_ s: String) -> String {
        var bytes = Array(s.utf8)
        for i in bytes.indices where bytes[i] >= 0x41 && bytes[i] <= 0x5A { bytes[i] += 0x20 }
        return String(decoding: bytes, as: UTF8.self)
    }
    /// ASCII upper case of a string; other scalars unchanged.
    package static func upper(_ s: String) -> String {
        var bytes = Array(s.utf8)
        for i in bytes.indices where bytes[i] >= 0x61 && bytes[i] <= 0x7A { bytes[i] -= 0x20 }
        return String(decoding: bytes, as: UTF8.self)
    }
    /// Equality ignoring ASCII case (scalar by scalar otherwise).
    package static func equalsIgnoringCase(_ a: String, _ b: String) -> Bool {
        let x = a.utf8, y = b.utf8
        guard x.count == y.count else { return false }
        for (p, q) in zip(x, y) where p != q {
            let lp = p >= 0x41 && p <= 0x5A ? p + 0x20 : p
            let lq = q >= 0x41 && q <= 0x5A ? q + 0x20 : q
            if lp != lq { return false }
        }
        return true
    }
    /// Ordinal (UTF-16 code unit) comparison, as .NET `StringComparer.Ordinal`.
    package static func ordinalLess(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }
    /// Scalar-exact equality (never canonical equivalence).
    package static func exactEquals(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
}

/// A dictionary key that compares strings ignoring ASCII case (`StringComparer.OrdinalIgnoreCase` for identifiers).
package struct CaseInsensitiveKey: Hashable, Sendable {
    package let folded: String
    package init(_ name: String) { folded = ASCII.lower(name) }
    package static func == (a: CaseInsensitiveKey, b: CaseInsensitiveKey) -> Bool { a.folded.utf8.elementsEqual(b.folded.utf8) }
    package func hash(into hasher: inout Hasher) { for b in folded.utf8 { hasher.combine(b) } }
}
