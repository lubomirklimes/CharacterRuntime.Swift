// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// Little-endian reads from byte arrays. Callers check bounds first.
@usableFromInline
enum LE {
    @inlinable static func u16(_ b: [UInt8], _ at: Int) -> UInt16 { UInt16(b[at]) | UInt16(b[at + 1]) << 8 }
    @inlinable static func i16(_ b: [UInt8], _ at: Int) -> Int16 { Int16(bitPattern: u16(b, at)) }
    @inlinable static func u32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }
    @inlinable static func i32(_ b: [UInt8], _ at: Int) -> Int32 { Int32(bitPattern: u32(b, at)) }
    @inlinable static func u64(_ b: [UInt8], _ at: Int) -> UInt64 { UInt64(u32(b, at)) | UInt64(u32(b, at + 4)) << 32 }
    @inlinable static func u32BE(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
    }
    static func put16(_ b: inout [UInt8], _ at: Int, _ v: UInt16) { b[at] = UInt8(truncatingIfNeeded: v); b[at + 1] = UInt8(truncatingIfNeeded: v >> 8) }
    static func put32(_ b: inout [UInt8], _ at: Int, _ v: UInt32) {
        for i in 0..<4 { b[at + i] = UInt8(truncatingIfNeeded: v >> (8 * UInt32(i))) }
    }
}

/// Appends little-endian values to a byte array.
struct ByteWriter {
    var bytes: [UInt8] = []
    mutating func u8(_ v: UInt8) { bytes.append(v) }
    mutating func u16(_ v: UInt16) { bytes.append(UInt8(truncatingIfNeeded: v)); bytes.append(UInt8(truncatingIfNeeded: v >> 8)) }
    mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
    mutating func u32(_ v: UInt32) { for i in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: v >> (8 * UInt32(i)))) } }
    mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    mutating func append(_ b: [UInt8]) { bytes.append(contentsOf: b) }
    mutating func ascii(_ s: String) { bytes.append(contentsOf: Array(s.utf8)) }
}

/// Strict UTF-16 (little-endian) decoding: unpaired surrogates are refused (they cannot be represented losslessly).
enum UTF16Text {
    /// Decodes `count` units at `offset`, or nil when the units contain an unpaired surrogate.
    static func decode(_ bytes: [UInt8], _ offset: Int, units count: Int) -> String? {
        var units = [UInt16](); units.reserveCapacity(count)
        for i in 0..<count { units.append(LE.u16(bytes, offset + 2 * i)) }
        return decode(units)
    }
    static func decode(_ units: [UInt16]) -> String? {
        var i = 0
        while i < units.count {
            let u = units[i]
            if u >= 0xD800 && u <= 0xDBFF {
                guard i + 1 < units.count, units[i + 1] >= 0xDC00 && units[i + 1] <= 0xDFFF else { return nil }
                i += 2; continue
            }
            if u >= 0xDC00 && u <= 0xDFFF { return nil }
            i += 1
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// .NET-compatible ordinal comparisons of names: ordinal (UTF-16 code unit order) and ordinal ignoring case (invariant simple upper
/// case mapping per UTF-16 unit).
public enum OrdinalText {
    /// Ordinal comparison by UTF-16 code units.
    public static func less(_ a: String, _ b: String) -> Bool {
        var ia = a.utf16.makeIterator(), ib = b.utf16.makeIterator()
        while true {
            switch (ia.next(), ib.next()) {
            case (nil, nil): return false
            case (nil, _): return true
            case (_, nil): return false
            case let (x?, y?): if x != y { return x < y }
            }
        }
    }
    /// Ordinal equality (same UTF-16 code units; no Unicode normalization).
    public static func equals(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }
    /// The invariant upper-case mapping of one UTF-16 unit (surrogates and characters without a one-unit mapping are unchanged).
    public static func upper(_ unit: UInt16) -> UInt16 {
        if unit < 0x80 { return unit >= 0x61 && unit <= 0x7A ? unit - 0x20 : unit }
        guard let scalar = Unicode.Scalar(unit) else { return unit }
        let mapped = scalar.properties.uppercaseMapping.unicodeScalars
        // Only one-to-one mappings; special casing (for example ß → SS) keeps the unit, as the simple mapping does.
        guard mapped.count == 1, let first = mapped.first, first.value <= 0xFFFF else { return unit }
        return UInt16(first.value)
    }
    /// The key used for case-insensitive lookups.
    public static func foldKey(_ s: String) -> [UInt16] { s.utf16.map(upper) }
    public static func equalsIgnoringCase(_ a: String, _ b: String) -> Bool {
        if a.utf16.count != b.utf16.count { return false }
        for (x, y) in zip(a.utf16, b.utf16) where x != y { if upper(x) != upper(y) { return false } }
        return true
    }
}

/// A 128-bit identifier in Windows memory order (the first three fields little-endian), as stored in ACS files.
public struct AcsGuid: Hashable, Sendable, CustomStringConvertible {
    public let bytes: [UInt8]
    public init(bytes: [UInt8]) { precondition(bytes.count == 16); self.bytes = bytes }
    public static let empty = AcsGuid(bytes: [UInt8](repeating: 0, count: 16))
    /// Lower-case `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx` (the standard text form).
    public var description: String {
        func hex(_ b: UInt8) -> String { let s = String(b, radix: 16); return s.count == 1 ? "0" + s : s }
        let b = bytes
        let d1 = [b[3], b[2], b[1], b[0]].map(hex).joined()
        let d2 = [b[5], b[4]].map(hex).joined()
        let d3 = [b[7], b[6]].map(hex).joined()
        let d4 = [b[8], b[9]].map(hex).joined()
        let d5 = b[10..<16].map(hex).joined()
        return "\(d1)-\(d2)-\(d3)-\(d4)-\(d5)"
    }
}
