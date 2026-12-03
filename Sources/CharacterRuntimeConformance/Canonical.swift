// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// A canonical conformance value (conformance/specifications/Conformance.md §3): null, boolean, 64-bit integer, string, list or object.
/// There are no floating-point numbers.
public indirect enum CValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case string(String)
    case list([CValue])
    case object([String: CValue])

    public subscript(key: String) -> CValue? { if case .object(let o) = self { return o[key] }; return nil }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var int: Int64? { if case .int(let n) = self { return n }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var list: [CValue]? { if case .list(let l) = self { return l }; return nil }
    public var object: [String: CValue]? { if case .object(let o) = self { return o }; return nil }

    public static func == (a: CValue, b: CValue) -> Bool { Canonical.serialize(a) == Canonical.serialize(b) }
}

/// A problem of the conformance infrastructure itself (never an expected fixture outcome).
public struct ConformanceError: Error, CustomStringConvertible, Sendable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
    public var description: String { "\(code): \(message)" }
}

/// Canonical serialization, hashing and parsing.
public enum Canonical {
    /// Object members sorted by key in UTF-16 code unit order.
    static func sortedKeys(_ o: [String: CValue]) -> [String] { o.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) } }

    public static func serialize(_ value: CValue) -> String { var out = [UInt8](); write(&out, value); return String(decoding: out, as: UTF8.self) }
    public static func bytes(_ value: CValue) -> [UInt8] { var out = [UInt8](); write(&out, value); return out }
    /// SHA-256 of the canonical serialization, lowercase hexadecimal.
    public static func hash(_ value: CValue) -> String { SHA256.hex(bytes(value)) }

    static func write(_ out: inout [UInt8], _ value: CValue) {
        switch value {
        case .null: out.append(contentsOf: Array("null".utf8))
        case .bool(let b): out.append(contentsOf: Array((b ? "true" : "false").utf8))
        case .int(let n): out.append(contentsOf: Array(String(n).utf8))
        case .string(let s): writeString(&out, s)
        case .list(let l):
            out.append(UInt8(ascii: "["))
            for (i, item) in l.enumerated() { if i > 0 { out.append(UInt8(ascii: ",")) }; write(&out, item) }
            out.append(UInt8(ascii: "]"))
        case .object(let o):
            out.append(UInt8(ascii: "{"))
            for (i, key) in sortedKeys(o).enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                writeString(&out, key); out.append(UInt8(ascii: ":")); write(&out, o[key]!)
            }
            out.append(UInt8(ascii: "}"))
        }
    }
    static func writeString(_ out: inout [UInt8], _ s: String) {
        out.append(UInt8(ascii: "\""))
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append(contentsOf: [0x5C, 0x22])
            case 0x5C: out.append(contentsOf: [0x5C, 0x5C])
            case 0..<0x20:
                let hex = String(scalar.value, radix: 16)
                out.append(contentsOf: Array(("\\u" + String(repeating: "0", count: 4 - hex.count) + hex).utf8))
            default: out.append(contentsOf: Array(String(scalar).utf8))
            }
        }
        out.append(UInt8(ascii: "\""))
    }

    /// The canonical rounding ⌊x + 0.5⌋; non-finite values and values within 10⁻³ of a half are runner errors.
    public static func round(_ value: Double) throws -> Int64 {
        if !value.isFinite || abs(value) > 9.0e15 { throw ConformanceError("non-finite", "A trace quantity is not a finite number in the integer range.") }
        let fraction = value - value.rounded(.down)
        if abs(fraction - 0.5) < 1e-3 { throw ConformanceError("rounding-tie", "A trace quantity lies half-way between two integers.") }
        return Int64((value + 0.5).rounded(.down))
    }
    /// A real quantity in thousandths of its unit: ⌊x × 1000 + 0.5⌋.
    public static func milli(_ value: Double) throws -> Int64 { try round(value * 1000) }

    /// The path of the first difference between two values, or nil when they are equal.
    public static func firstDifference(_ expected: CValue, _ actual: CValue, _ path: String = "$") -> String? {
        if case .object(let a) = expected, case .object(let b) = actual {
            for key in Set(a.keys).union(b.keys).sorted(by: { $0.utf16.lexicographicallyPrecedes($1.utf16) }) {
                guard let x = a[key] else { return "\(path).\(key): unexpected member \(short(b[key]!))" }
                guard let y = b[key] else { return "\(path).\(key): missing member (expected \(short(x)))" }
                if let d = firstDifference(x, y, path + "." + key) { return d }
            }
            return nil
        }
        if case .list(let x) = expected, case .list(let y) = actual {
            for i in 0..<min(x.count, y.count) { if let d = firstDifference(x[i], y[i], "\(path)[\(i)]") { return d } }
            if x.count == y.count { return nil }
            return x.count > y.count ? "\(path)[\(y.count)]: missing item (expected \(short(x[y.count]))); \(x.count) expected, \(y.count) actual"
                : "\(path)[\(x.count)]: unexpected item \(short(y[x.count])); \(x.count) expected, \(y.count) actual"
        }
        return serialize(expected) == serialize(actual) ? nil : "\(path): expected \(short(expected)), actual \(short(actual))"
    }
    static func short(_ v: CValue) -> String { let s = serialize(v); return s.count <= 200 ? s : String(s.prefix(200)) + "…" }

    /// Parses JSON text into the value model. A number that is not an integer is refused.
    public static func parse(_ data: [UInt8]) throws -> CValue {
        var p = JSONParser(bytes: data)
        if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF { p.pos = 3 }
        let v = try p.value()
        p.skipSpace()
        if p.pos != data.count { throw ConformanceError("value-type", "Trailing data after the JSON value.") }
        return v
    }
}

/// A small strict JSON parser (integers only).
struct JSONParser {
    let bytes: [UInt8]
    var pos = 0
    mutating func skipSpace() { while pos < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[pos]) { pos += 1 } }
    func fail(_ m: String) -> ConformanceError { ConformanceError("value-type", "JSON: \(m) at \(pos).") }
    mutating func value() throws -> CValue {
        skipSpace()
        guard pos < bytes.count else { throw fail("unexpected end") }
        switch bytes[pos] {
        case UInt8(ascii: "{"):
            pos += 1; var o = [String: CValue]()
            skipSpace()
            if pos < bytes.count && bytes[pos] == UInt8(ascii: "}") { pos += 1; return .object(o) }
            while true {
                skipSpace(); let key = try stringValue(); skipSpace()
                guard pos < bytes.count, bytes[pos] == UInt8(ascii: ":") else { throw fail("expected ':'") }
                pos += 1
                if o[key] != nil { throw ConformanceError("value-type", "Duplicate object member: " + key) }
                o[key] = try value(); skipSpace()
                guard pos < bytes.count else { throw fail("unexpected end") }
                if bytes[pos] == UInt8(ascii: ",") { pos += 1; continue }
                if bytes[pos] == UInt8(ascii: "}") { pos += 1; return .object(o) }
                throw fail("expected ',' or '}'")
            }
        case UInt8(ascii: "["):
            pos += 1; var l = [CValue]()
            skipSpace()
            if pos < bytes.count && bytes[pos] == UInt8(ascii: "]") { pos += 1; return .list(l) }
            while true {
                l.append(try value()); skipSpace()
                guard pos < bytes.count else { throw fail("unexpected end") }
                if bytes[pos] == UInt8(ascii: ",") { pos += 1; continue }
                if bytes[pos] == UInt8(ascii: "]") { pos += 1; return .list(l) }
                throw fail("expected ',' or ']'")
            }
        case UInt8(ascii: "\""): return .string(try stringValue())
        case UInt8(ascii: "t"): try literal("true"); return .bool(true)
        case UInt8(ascii: "f"): try literal("false"); return .bool(false)
        case UInt8(ascii: "n"): try literal("null"); return .null
        default:
            let start = pos
            if bytes[pos] == UInt8(ascii: "-") { pos += 1 }
            while pos < bytes.count, bytes[pos] >= 0x30 && bytes[pos] <= 0x39 { pos += 1 }
            if pos < bytes.count, [UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E")].contains(bytes[pos]) {
                throw ConformanceError("value-type", "Numbers in conformance files are integers.")
            }
            guard let n = Int64(String(decoding: bytes[start..<pos], as: UTF8.self)) else { throw fail("invalid number") }
            return .int(n)
        }
    }
    mutating func literal(_ text: String) throws {
        let t = Array(text.utf8)
        guard pos + t.count <= bytes.count, Array(bytes[pos..<(pos + t.count)]) == t else { throw fail("invalid literal") }
        pos += t.count
    }
    mutating func stringValue() throws -> String {
        guard pos < bytes.count, bytes[pos] == UInt8(ascii: "\"") else { throw fail("expected string") }
        pos += 1
        var units = [UInt16]()
        var raw = [UInt8]()
        func flush() { units.append(contentsOf: String(decoding: raw, as: UTF8.self).utf16); raw.removeAll() }
        while true {
            guard pos < bytes.count else { throw fail("unterminated string") }
            let b = bytes[pos]
            if b == UInt8(ascii: "\"") { pos += 1; break }
            if b == UInt8(ascii: "\\") {
                flush(); pos += 1
                guard pos < bytes.count else { throw fail("bad escape") }
                let e = bytes[pos]; pos += 1
                switch e {
                case UInt8(ascii: "\""): units.append(0x22)
                case UInt8(ascii: "\\"): units.append(0x5C)
                case UInt8(ascii: "/"): units.append(0x2F)
                case UInt8(ascii: "b"): units.append(0x08)
                case UInt8(ascii: "f"): units.append(0x0C)
                case UInt8(ascii: "n"): units.append(0x0A)
                case UInt8(ascii: "r"): units.append(0x0D)
                case UInt8(ascii: "t"): units.append(0x09)
                case UInt8(ascii: "u"):
                    guard pos + 4 <= bytes.count, let v = UInt16(String(decoding: bytes[pos..<(pos + 4)], as: UTF8.self), radix: 16) else { throw fail("bad \\u escape") }
                    units.append(v); pos += 4
                default: throw fail("bad escape")
                }
                continue
            }
            raw.append(b); pos += 1
        }
        flush()
        guard let s = UTF16Units.decode(units) else { throw ConformanceError("value-string", "A canonical string cannot contain an unpaired surrogate.") }
        return s
    }
}

enum UTF16Units {
    static func decode(_ units: [UInt16]) -> String? {
        var i = 0
        while i < units.count {
            let u = units[i]
            if u >= 0xD800 && u <= 0xDBFF { guard i + 1 < units.count, units[i + 1] >= 0xDC00 && units[i + 1] <= 0xDFFF else { return nil }; i += 2; continue }
            if u >= 0xDC00 && u <= 0xDFFF { return nil }
            i += 1
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// A portable SHA-256 (FIPS 180-4).
public enum SHA256 {
    static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

    public static func digest(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for i in (0..<8).reversed() { data.append(UInt8(truncatingIfNeeded: bitLength >> (UInt64(i) * 8))) }
        var w = [UInt32](repeating: 0, count: 64)
        @inline(__always) func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        data.withUnsafeBufferPointer { d in
            var chunk = 0
            while chunk < d.count {
                for i in 0..<16 {
                    let b = chunk + i * 4
                    w[i] = UInt32(d[b]) << 24 | UInt32(d[b + 1]) << 16 | UInt32(d[b + 2]) << 8 | UInt32(d[b + 3])
                }
                for i in 16..<64 {
                    let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                    let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                    w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
                }
                var a = h[0], b = h[1], c = h[2], dd = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
                for i in 0..<64 {
                    let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                    let ch = (e & f) ^ (~e & g)
                    let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                    let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                    let maj = (a & b) ^ (a & c) ^ (b & c)
                    let t2 = s0 &+ maj
                    hh = g; g = f; f = e; e = dd &+ t1; dd = c; c = b; b = a; a = t1 &+ t2
                }
                h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= dd; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
                chunk += 64
            }
        }
        var out = [UInt8]()
        for v in h { out.append(contentsOf: [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]) }
        return out
    }
    /// SHA-256 of bytes as 64 lowercase hexadecimal digits.
    public static func hex(_ message: [UInt8]) -> String {
        let table = Array("0123456789abcdef".utf8)
        var out = [UInt8](); out.reserveCapacity(64)
        for b in digest(message) { out.append(table[Int(b >> 4)]); out.append(table[Int(b & 15)]) }
        return String(decoding: out, as: UTF8.self)
    }
}
