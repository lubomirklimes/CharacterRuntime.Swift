// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Entry paths (CharacterPack.md §6.1).
enum PackPaths {
    /// The manifest's fixed name (§2.2).
    static let manifest = "characterpack.json"
    /// The reserved root directory for detached signatures (§6.1, §11.3).
    static let signaturesPrefix = "signatures/"
    static let maxBytes = 200, maxSegments = 8, maxSegmentLength = 64

    static func isValid(_ path: String) -> Bool { isValid(Array(path.utf8)) }

    /// True when `path` is a valid entry path: ASCII, 1–8 segments separated by `/`, at most 200 bytes, each segment matching
    /// `[a-z0-9_-]([a-z0-9._-]{0,62}[a-z0-9_-])?`, and no segment whose part before its first `.` is a Windows device name.
    static func isValid(_ path: [UInt8]) -> Bool {
        if path.isEmpty || path.count > maxBytes { return false }
        var segments = 0
        for segment in path.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false) {
            segments += 1
            if segments > maxSegments || !isValidSegment(segment) { return false }
        }
        return true
    }

    private static func isValidSegment(_ s: ArraySlice<UInt8>) -> Bool {
        if s.isEmpty || s.count > maxSegmentLength { return false }
        let first = s.startIndex, last = s.endIndex - 1
        for i in s.indices {
            let c = s[i]
            let edge = (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c == UInt8(ascii: "_") || c == UInt8(ascii: "-")
            if !(edge || (c == UInt8(ascii: ".") && i > first && i < last)) { return false }
        }
        let stem = s.firstIndex(of: UInt8(ascii: ".")).map { s[first..<$0] } ?? s
        return !isDeviceName(Array(stem))
    }

    private static func isDeviceName(_ stem: [UInt8]) -> Bool {
        for name in ["con", "prn", "aux", "nul"] where stem.elementsEqual(name.utf8) { return true }
        if stem.count == 4 && (stem[0..<3].elementsEqual("com".utf8) || stem[0..<3].elementsEqual("lpt".utf8)) {
            return stem[3] >= UInt8(ascii: "1") && stem[3] <= UInt8(ascii: "9")
        }
        return false
    }

    /// True for a path under the reserved `signatures/` directory (including the directory entry itself).
    static func isReserved(_ path: String) -> Bool { path.utf8.starts(with: signaturesPrefix.utf8) }
}

/// Ordinal string identity (UTF-8 bytes, hence the Unicode scalar sequence): Swift's `String ==` compares by canonical equivalence,
/// which would merge names the specification keeps distinct.
struct Ordinal: Hashable, Sendable {
    let text: String
    init(_ text: String) { self.text = text }
    static func == (a: Ordinal, b: Ordinal) -> Bool { a.text.utf8.elementsEqual(b.text.utf8) }
    func hash(into hasher: inout Hasher) { for b in text.utf8 { hasher.combine(b) }; hasher.combine(0xFF as UInt8) }
}

extension String {
    /// Ordinal equality (same Unicode scalars).
    package func same(_ other: String) -> Bool { utf8.elementsEqual(other.utf8) }
    /// Ordinal comparison by UTF-16 code units (the order of .NET `StringComparer.Ordinal`).
    package func ordinalPrecedes(_ other: String) -> Bool { utf16.lexicographicallyPrecedes(other.utf16) }
    /// ASCII lowercase (other scalars unchanged).
    var asciiLowercased: String {
        String(decoding: utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 }, as: UTF8.self)
    }
    /// Equality ignoring ASCII case (language tags, procedure and interface names).
    func sameIgnoringAsciiCase(_ other: String) -> Bool {
        utf8.elementsEqual(other.utf8) { a, b in
            (a >= 0x41 && a <= 0x5A ? a + 32 : a) == (b >= 0x41 && b <= 0x5A ? b + 32 : b)
        }
    }
}

/// Stable sort (Swift's `sort` is not stable; .NET `OrderBy` is).
extension Array {
    package func stableSorted(by precedes: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { a, b in
            if precedes(a.element, b.element) { return true }
            if precedes(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }
}
