// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A JSON value of the manifest profile (CharacterPack.md §5.1; the value model of Conformance.md §3.1): null, a boolean, an integer,
/// a string, a list or an object with unique keys in document order. Keys are compared ordinally (by Unicode scalars), never by
/// Swift's canonical equivalence.
indirect enum JValue: Sendable {
    case null
    case boolean(Bool)
    case integer(Int64)
    case string(String)
    case array([JValue])
    case object(JObject)

    var kindName: String {
        switch self {
        case .null: return "null"
        case .boolean: return "a boolean"
        case .integer: return "an integer"
        case .string: return "a string"
        case .array: return "an array"
        case .object: return "an object"
        }
    }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var object: JObject? { if case .object(let o) = self { return o }; return nil }
    var integer: Int64? { if case .integer(let n) = self { return n }; return nil }
    var array: [JValue]? { if case .array(let a) = self { return a }; return nil }
}

/// A JSON object: members in document order, looked up by ordinal key.
struct JObject: Sendable {
    let members: [(key: String, value: JValue)]
    private let lookup: [Ordinal: Int]
    init(_ members: [(key: String, value: JValue)]) {
        self.members = members
        var map = [Ordinal: Int](minimumCapacity: members.count)
        for (i, m) in members.enumerated() where map[Ordinal(m.key)] == nil { map[Ordinal(m.key)] = i }
        lookup = map
    }
    subscript(key: String) -> JValue? { lookup[Ordinal(key)].map { members[$0].value } }
}

/// Thrown by `StrictJson.parse` (becomes `manifest-syntax`).
struct JsonSyntaxError: Error { let message: String }

/// Strict UTF-8 validation (RFC 3629: no overlong forms, no surrogates, nothing above U+10FFFF).
enum Utf8Validation {
    static func isValid<C: Collection>(_ bytes: C) -> Bool where C.Element == UInt8, C.Index == Int {
        var i = bytes.startIndex
        let end = bytes.endIndex
        while i < end {
            let b0 = bytes[i]
            if b0 < 0x80 { i += 1; continue }
            var need = 0, minValue: UInt32 = 0, value: UInt32 = 0
            if b0 & 0xE0 == 0xC0 { need = 1; minValue = 0x80; value = UInt32(b0 & 0x1F) }
            else if b0 & 0xF0 == 0xE0 { need = 2; minValue = 0x800; value = UInt32(b0 & 0x0F) }
            else if b0 & 0xF8 == 0xF0 { need = 3; minValue = 0x10000; value = UInt32(b0 & 0x07) }
            else { return false }
            if end - i - 1 < need { return false }
            for k in 1...need {
                let b = bytes[i + k]
                if b & 0xC0 != 0x80 { return false }
                value = value << 6 | UInt32(b & 0x3F)
            }
            if value < minValue || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF) { return false }
            i += need + 1
        }
        return true
    }
}

/// The manifest's JSON reader (CharacterPack.md §5.1): RFC 8259 over strictly valid UTF-8 without a byte-order mark; nesting depth at
/// most `maxDepth` (an object or array at the top is depth 1); duplicate keys refused; numbers are integers in the 64-bit signed range
/// without fraction or exponent; `\u` escapes must form Unicode scalar values (no unpaired surrogate). Recursion is bounded by
/// `maxDepth` (at most 16).
struct StrictJson {
    private let text: [UInt8]
    private let maxDepth: Int
    private var pos = 0
    private init(_ text: [UInt8], _ maxDepth: Int) { self.text = text; self.maxDepth = maxDepth }

    static func parse(_ utf8: [UInt8], maxDepth: Int) throws -> JValue {
        if utf8.count >= 3 && utf8[0] == 0xEF && utf8[1] == 0xBB && utf8[2] == 0xBF { throw JsonSyntaxError(message: "The manifest starts with a byte-order mark.") }
        if !Utf8Validation.isValid(utf8) { throw JsonSyntaxError(message: "The manifest is not valid UTF-8.") }
        var parser = StrictJson(utf8, maxDepth)
        parser.skipWhitespace()
        let value = try parser.readValue(0)
        parser.skipWhitespace()
        if parser.pos != utf8.count { throw parser.error("Unexpected data after the JSON value") }
        return value
    }

    private func error(_ message: String) -> JsonSyntaxError { JsonSyntaxError(message: "\(message) at byte \(pos).") }
    private mutating func skipWhitespace() {
        while pos < text.count, text[pos] == 0x20 || text[pos] == 0x09 || text[pos] == 0x0A || text[pos] == 0x0D { pos += 1 }
    }
    private func peek() throws -> UInt8 {
        guard pos < text.count else { throw error("Unexpected end of the JSON text") }
        return text[pos]
    }

    private mutating func readValue(_ depth: Int) throws -> JValue {
        switch try peek() {
        case UInt8(ascii: "{"): return .object(try readObject(depth + 1))
        case UInt8(ascii: "["): return .array(try readArray(depth + 1))
        case UInt8(ascii: "\""): return .string(try readString())
        case UInt8(ascii: "t"): try literal("true"); return .boolean(true)
        case UInt8(ascii: "f"): try literal("false"); return .boolean(false)
        case UInt8(ascii: "n"): try literal("null"); return .null
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .integer(try readInteger())
        default: throw error("Unexpected character")
        }
    }

    private mutating func literal(_ word: String) throws {
        let w = Array(word.utf8)
        if text.count - pos < w.count || !text[pos..<(pos + w.count)].elementsEqual(w) { throw error("Invalid literal") }
        pos += w.count
    }

    private mutating func readObject(_ depth: Int) throws -> JObject {
        if depth > maxDepth { throw error("Nesting deeper than \(maxDepth)") }
        pos += 1
        var members = [(key: String, value: JValue)]()
        var keys = Set<Ordinal>()
        skipWhitespace()
        if try peek() == UInt8(ascii: "}") { pos += 1; return JObject(members) }
        while true {
            skipWhitespace()
            if try peek() != UInt8(ascii: "\"") { throw error("Expected a member name") }
            let keyAt = pos
            let key = try readString()
            if !keys.insert(Ordinal(key)).inserted { pos = keyAt; throw error("Duplicate key \"\(key)\"") }
            skipWhitespace()
            if try peek() != UInt8(ascii: ":") { throw error("Expected ':'") }
            pos += 1
            skipWhitespace()
            members.append((key, try readValue(depth)))
            skipWhitespace()
            let c = try peek(); pos += 1
            if c == UInt8(ascii: "}") { return JObject(members) }
            if c != UInt8(ascii: ",") { pos -= 1; throw error("Expected ',' or '}'") }
        }
    }

    private mutating func readArray(_ depth: Int) throws -> [JValue] {
        if depth > maxDepth { throw error("Nesting deeper than \(maxDepth)") }
        pos += 1
        var items = [JValue]()
        skipWhitespace()
        if try peek() == UInt8(ascii: "]") { pos += 1; return items }
        while true {
            skipWhitespace()
            items.append(try readValue(depth))
            skipWhitespace()
            let c = try peek(); pos += 1
            if c == UInt8(ascii: "]") { return items }
            if c != UInt8(ascii: ",") { pos -= 1; throw error("Expected ',' or ']'") }
        }
    }

    private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }

    private mutating func readInteger() throws -> Int64 {
        let start = pos
        let negative = text[pos] == UInt8(ascii: "-")
        if negative { pos += 1 }
        if pos >= text.count || !StrictJson.isDigit(text[pos]) { throw error("Invalid number") }
        if text[pos] == UInt8(ascii: "0") { pos += 1 }
        else { while pos < text.count && StrictJson.isDigit(text[pos]) { pos += 1 } }
        if pos < text.count, text[pos] == UInt8(ascii: ".") || text[pos] == UInt8(ascii: "e") || text[pos] == UInt8(ascii: "E") {
            throw error("A number has a fraction or exponent (manifest numbers are integers)")
        }
        if pos < text.count && StrictJson.isDigit(text[pos]) { throw error("A number has a leading zero") }
        // Accumulate negatively so that Int64.min is representable; any overflow is outside the 64-bit signed range.
        var value: Int64 = 0
        for i in (start + (negative ? 1 : 0))..<pos {
            let (m, o1) = value.multipliedReportingOverflow(by: 10)
            let (s, o2) = m.subtractingReportingOverflow(Int64(text[i] - 0x30))
            if o1 || o2 { throw error("An integer is outside the 64-bit signed range") }
            value = s
        }
        if !negative {
            if value == Int64.min { throw error("An integer is outside the 64-bit signed range") }
            value = -value
        }
        return value
    }

    private mutating func readString() throws -> String {
        pos += 1
        var result = String.UnicodeScalarView()
        while true {
            let c = try peek()
            if c == UInt8(ascii: "\"") { pos += 1; return String(result) }
            if c < 0x20 { throw error("A control character inside a string") }
            if c != UInt8(ascii: "\\") {
                let start = pos
                while pos < text.count && text[pos] != UInt8(ascii: "\"") && text[pos] != UInt8(ascii: "\\") && text[pos] >= 0x20 { pos += 1 }
                result.append(contentsOf: String(decoding: text[start..<pos], as: UTF8.self).unicodeScalars)
                continue
            }
            pos += 1
            let e = try peek(); pos += 1
            switch e {
            case UInt8(ascii: "\""): result.append("\"")
            case UInt8(ascii: "\\"): result.append("\\")
            case UInt8(ascii: "/"): result.append("/")
            case UInt8(ascii: "b"): result.append("\u{8}")
            case UInt8(ascii: "f"): result.append("\u{C}")
            case UInt8(ascii: "n"): result.append("\n")
            case UInt8(ascii: "r"): result.append("\r")
            case UInt8(ascii: "t"): result.append("\t")
            case UInt8(ascii: "u"):
                let unit = try readHex4()
                if unit >= 0xD800 && unit <= 0xDBFF {
                    if text.count - pos < 2 || text[pos] != UInt8(ascii: "\\") || text[pos + 1] != UInt8(ascii: "u") { throw error("An unpaired surrogate escape") }
                    pos += 2
                    let low = try readHex4()
                    if low < 0xDC00 || low > 0xDFFF { throw error("An unpaired surrogate escape") }
                    result.append(Unicode.Scalar(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00))!)
                } else if unit >= 0xDC00 && unit <= 0xDFFF {
                    throw error("An unpaired surrogate escape")
                } else {
                    result.append(Unicode.Scalar(unit)!)
                }
            default: pos -= 1; throw error("Invalid escape")
            }
        }
    }

    private mutating func readHex4() throws -> UInt32 {
        if pos + 4 > text.count { throw error("Truncated \\u escape") }
        var value: UInt32 = 0
        for i in 0..<4 {
            guard let d = StrictJson.hexDigit(text[pos + i]) else { throw error("Invalid \\u escape") }
            value = value * 16 + d
        }
        pos += 4
        return value
    }

    static func hexDigit(_ c: UInt8) -> UInt32? {
        switch c {
        case 0x30...0x39: return UInt32(c - 0x30)
        case 0x61...0x66: return UInt32(c - 0x61 + 10)
        case 0x41...0x46: return UInt32(c - 0x41 + 10)
        default: return nil
        }
    }
}

/// The content check of `application/json` resources (CharacterPack.md §8): valid UTF-8 and the RFC 8259 grammar, nothing more (any
/// number form, duplicate keys and surrogate escapes are grammatical; no byte-order mark). Iterative, so any nesting depth is checked in
/// bounded stack space.
enum Rfc8259 {
    static func isValid(_ s: [UInt8]) -> Bool {
        if s.count >= 3 && s[0] == 0xEF && s[1] == 0xBB && s[2] == 0xBF { return false }
        if !Utf8Validation.isValid(s) { return false }
        var stack = [Bool]()   // true = object
        var p = 0
        ws(s, &p)
        while true {
            var opened = false
            if !value(s, &p, &stack, &opened) { return false }
            if opened {
                ws(s, &p)
                let obj = stack[stack.count - 1]
                if p < s.count && s[p] == (obj ? UInt8(ascii: "}") : UInt8(ascii: "]")) { p += 1; stack.removeLast() }
                else {
                    if obj && !key(s, &p) { return false }
                    continue
                }
            }
            // After a complete value: close containers or continue with ','.
            while true {
                ws(s, &p)
                if stack.isEmpty { return p == s.count }
                if p >= s.count { return false }
                let obj = stack[stack.count - 1]
                if s[p] == UInt8(ascii: ",") { p += 1; if obj && !key(s, &p) { return false }; break }
                if s[p] == (obj ? UInt8(ascii: "}") : UInt8(ascii: "]")) { p += 1; stack.removeLast(); continue }
                return false
            }
        }
    }

    private static func ws(_ s: [UInt8], _ p: inout Int) {
        while p < s.count, s[p] == 0x20 || s[p] == 0x09 || s[p] == 0x0A || s[p] == 0x0D { p += 1 }
    }

    private static func key(_ s: [UInt8], _ p: inout Int) -> Bool {
        ws(s, &p)
        if p >= s.count || s[p] != UInt8(ascii: "\"") || !string(s, &p) { return false }
        ws(s, &p)
        if p >= s.count || s[p] != UInt8(ascii: ":") { return false }
        p += 1
        return true
    }

    /// Reads one scalar value, or the opening bracket of a container (pushed; `opened`).
    private static func value(_ s: [UInt8], _ p: inout Int, _ stack: inout [Bool], _ opened: inout Bool) -> Bool {
        opened = false
        ws(s, &p)
        if p >= s.count { return false }
        switch s[p] {
        case UInt8(ascii: "{"): p += 1; stack.append(true); opened = true; return true
        case UInt8(ascii: "["): p += 1; stack.append(false); opened = true; return true
        case UInt8(ascii: "\""): return string(s, &p)
        case UInt8(ascii: "t"): return word(s, &p, "true")
        case UInt8(ascii: "f"): return word(s, &p, "false")
        case UInt8(ascii: "n"): return word(s, &p, "null")
        default: return number(s, &p)
        }
    }

    private static func word(_ s: [UInt8], _ p: inout Int, _ word: String) -> Bool {
        let w = Array(word.utf8)
        if s.count - p < w.count || !s[p..<(p + w.count)].elementsEqual(w) { return false }
        p += w.count
        return true
    }

    private static func digits(_ s: [UInt8], _ p: inout Int) -> Bool {
        let start = p
        while p < s.count && s[p] >= 0x30 && s[p] <= 0x39 { p += 1 }
        return p > start
    }

    private static func number(_ s: [UInt8], _ p: inout Int) -> Bool {
        if p < s.count && s[p] == UInt8(ascii: "-") { p += 1 }
        if p >= s.count { return false }
        if s[p] == UInt8(ascii: "0") { p += 1 }
        else if s[p] >= 0x31 && s[p] <= 0x39 { _ = digits(s, &p) }
        else { return false }
        if p < s.count && s[p] == UInt8(ascii: ".") { p += 1; if !digits(s, &p) { return false } }
        if p < s.count && (s[p] == UInt8(ascii: "e") || s[p] == UInt8(ascii: "E")) {
            p += 1
            if p < s.count && (s[p] == UInt8(ascii: "+") || s[p] == UInt8(ascii: "-")) { p += 1 }
            if !digits(s, &p) { return false }
        }
        return true
    }

    private static func string(_ s: [UInt8], _ p: inout Int) -> Bool {
        p += 1
        while p < s.count {
            let c = s[p]; p += 1
            if c == UInt8(ascii: "\"") { return true }
            if c < 0x20 { return false }
            if c != UInt8(ascii: "\\") { continue }
            if p >= s.count { return false }
            let e = s[p]; p += 1
            if [UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"), UInt8(ascii: "b"), UInt8(ascii: "f"), UInt8(ascii: "n"),
                UInt8(ascii: "r"), UInt8(ascii: "t")].contains(e) { continue }
            if e != UInt8(ascii: "u") || p + 4 > s.count { return false }
            for i in 0..<4 where StrictJson.hexDigit(s[p + i]) == nil { return false }
            p += 4
        }
        return false
    }
}

/// The canonical serialization of Conformance.md §3.2 (UTF-8, no whitespace, members sorted by ordinal UTF-16 key order, integers in
/// plain decimal, only the mandatory string escapes with `\u00xx` in lowercase) and the package digest of CharacterPack.md §11.2.
enum CanonicalJson {
    static func serialize(_ value: JValue) -> [UInt8] {
        var out = [UInt8]()
        write(&out, value)
        return out
    }

    /// SHA-256 of the canonical serialization, 64 lowercase hexadecimal digits.
    static func digest(_ value: JValue) -> String { Sha256.hex(serialize(value)) }

    private static func write(_ out: inout [UInt8], _ value: JValue) {
        switch value {
        case .null: out.append(contentsOf: Array("null".utf8))
        case .boolean(let b): out.append(contentsOf: Array((b ? "true" : "false").utf8))
        case .integer(let n): out.append(contentsOf: Array(String(n).utf8))
        case .string(let s): writeString(&out, s)
        case .array(let a):
            out.append(UInt8(ascii: "["))
            for (k, item) in a.enumerated() { if k > 0 { out.append(UInt8(ascii: ",")) }; write(&out, item) }
            out.append(UInt8(ascii: "]"))
        case .object(let o):
            out.append(UInt8(ascii: "{"))
            let sorted = o.members.stableSorted { $0.key.ordinalPrecedes($1.key) }
            for (k, member) in sorted.enumerated() {
                if k > 0 { out.append(UInt8(ascii: ",")) }
                writeString(&out, member.key)
                out.append(UInt8(ascii: ":"))
                write(&out, member.value)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static func writeString(_ out: inout [UInt8], _ value: String) {
        let hex = Array("0123456789abcdef".utf8)
        out.append(UInt8(ascii: "\""))
        for b in value.utf8 {
            if b == UInt8(ascii: "\"") { out.append(contentsOf: [0x5C, 0x22]) }
            else if b == UInt8(ascii: "\\") { out.append(contentsOf: [0x5C, 0x5C]) }
            else if b < 0x20 { out.append(contentsOf: [0x5C, UInt8(ascii: "u"), 0x30, 0x30, hex[Int(b >> 4)], hex[Int(b & 15)]]) }
            else { out.append(b) }
        }
        out.append(UInt8(ascii: "\""))
    }
}
