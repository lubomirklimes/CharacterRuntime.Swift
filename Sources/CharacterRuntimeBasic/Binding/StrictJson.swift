// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// A minimal strict JSON reader (RFC 8259) for host interface descriptions (CharacterScript.md §10.2): it keeps the members of an object
/// in order, refuses a key repeated in one object, keeps the spelling of numbers, refuses comments, trailing commas and unpaired
/// surrogate escapes, and limits nesting to 64 levels (as `System.Text.Json`'s default).
package indirect enum StrictJson {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([StrictJson])
    case object([(key: String, value: StrictJson)])

    package struct Failure: Error, CustomStringConvertible {
        package let message: String
        package let offset: Int
        package var description: String { "\(message) (at byte \(offset))" }
    }

    package static let maxDepth = 64

    package static func parse(_ text: String) throws -> StrictJson {
        var reader = Reader(bytes: Array(text.utf8))
        reader.skipWhitespace()
        let value = try reader.value(depth: 0)
        reader.skipWhitespace()
        if reader.position != reader.bytes.count { throw reader.fail("unexpected text after the JSON value") }
        return value
    }

    package subscript(key: String) -> StrictJson? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key.utf8.elementsEqual(key.utf8) }?.value
    }

    private struct Reader {
        let bytes: [UInt8]
        var position = 0

        func fail(_ message: String) -> Failure { Failure(message: message, offset: position) }

        mutating func skipWhitespace() {
            while position < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[position]) { position += 1 }
        }

        mutating func value(depth: Int) throws -> StrictJson {
            guard position < bytes.count else { throw fail("unexpected end of the text") }
            switch bytes[position] {
            case UInt8(ascii: "{"):
                if depth >= StrictJson.maxDepth { throw fail("the JSON nesting is too deep") }
                position += 1
                var members: [(key: String, value: StrictJson)] = []
                var keys = Set<[UInt8]>()
                skipWhitespace()
                if position < bytes.count && bytes[position] == UInt8(ascii: "}") { position += 1; return .object(members) }
                while true {
                    skipWhitespace()
                    guard position < bytes.count, bytes[position] == UInt8(ascii: "\"") else { throw fail("a property name is expected") }
                    let key = try string()
                    if !keys.insert(Array(key.utf8)).inserted { throw fail("the property '\(key)' is repeated") }
                    skipWhitespace()
                    guard position < bytes.count, bytes[position] == UInt8(ascii: ":") else { throw fail("':' is expected") }
                    position += 1
                    skipWhitespace()
                    members.append((key, try value(depth: depth + 1)))
                    skipWhitespace()
                    guard position < bytes.count else { throw fail("unexpected end of the text") }
                    if bytes[position] == UInt8(ascii: ",") { position += 1; continue }
                    if bytes[position] == UInt8(ascii: "}") { position += 1; return .object(members) }
                    throw fail("',' or '}' is expected")
                }
            case UInt8(ascii: "["):
                if depth >= StrictJson.maxDepth { throw fail("the JSON nesting is too deep") }
                position += 1
                var items: [StrictJson] = []
                skipWhitespace()
                if position < bytes.count && bytes[position] == UInt8(ascii: "]") { position += 1; return .array(items) }
                while true {
                    skipWhitespace()
                    items.append(try value(depth: depth + 1))
                    skipWhitespace()
                    guard position < bytes.count else { throw fail("unexpected end of the text") }
                    if bytes[position] == UInt8(ascii: ",") { position += 1; continue }
                    if bytes[position] == UInt8(ascii: "]") { position += 1; return .array(items) }
                    throw fail("',' or ']' is expected")
                }
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            default: return .number(try number())
            }
        }

        mutating func literal(_ word: String) throws {
            let w = Array(word.utf8)
            guard position + w.count <= bytes.count, Array(bytes[position..<position + w.count]) == w else { throw fail("invalid literal") }
            position += w.count
        }

        mutating func number() throws -> String {
            let start = position
            func digit(_ i: Int) -> Bool { i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x39 }
            if position < bytes.count && bytes[position] == UInt8(ascii: "-") { position += 1 }
            guard digit(position) else { throw fail("invalid value") }
            if bytes[position] == 0x30 { position += 1 } else { while digit(position) { position += 1 } }
            if position < bytes.count && bytes[position] == UInt8(ascii: ".") {
                position += 1
                guard digit(position) else { throw fail("invalid number") }
                while digit(position) { position += 1 }
            }
            if position < bytes.count && (bytes[position] == UInt8(ascii: "e") || bytes[position] == UInt8(ascii: "E")) {
                position += 1
                if position < bytes.count && (bytes[position] == UInt8(ascii: "+") || bytes[position] == UInt8(ascii: "-")) { position += 1 }
                guard digit(position) else { throw fail("invalid number") }
                while digit(position) { position += 1 }
            }
            return String(decoding: bytes[start..<position], as: UTF8.self)
        }

        mutating func hex4() throws -> UInt32 {
            guard position + 4 <= bytes.count else { throw fail("invalid escape") }
            var v: UInt32 = 0
            for _ in 0..<4 {
                let c = bytes[position]
                let d: UInt32
                switch c {
                case 0x30...0x39: d = UInt32(c - 0x30)
                case 0x41...0x46: d = UInt32(c - 0x41 + 10)
                case 0x61...0x66: d = UInt32(c - 0x61 + 10)
                default: throw fail("invalid escape")
                }
                v = v * 16 + d
                position += 1
            }
            return v
        }

        mutating func string() throws -> String {
            position += 1   // the opening quote
            var scalars = String.UnicodeScalarView()
            var raw: [UInt8] = []
            func flush() { if !raw.isEmpty { scalars.append(contentsOf: String(decoding: raw, as: UTF8.self).unicodeScalars); raw.removeAll() } }
            while true {
                guard position < bytes.count else { throw fail("unterminated string") }
                let c = bytes[position]
                if c == UInt8(ascii: "\"") { position += 1; break }
                if c < 0x20 { throw fail("a control character in a string") }
                if c != UInt8(ascii: "\\") { raw.append(c); position += 1; continue }
                flush()
                position += 1
                guard position < bytes.count else { throw fail("unterminated string") }
                let e = bytes[position]; position += 1
                switch e {
                case UInt8(ascii: "\""): scalars.append("\"")
                case UInt8(ascii: "\\"): scalars.append("\\")
                case UInt8(ascii: "/"): scalars.append("/")
                case UInt8(ascii: "b"): scalars.append("\u{08}")
                case UInt8(ascii: "f"): scalars.append("\u{0C}")
                case UInt8(ascii: "n"): scalars.append("\n")
                case UInt8(ascii: "r"): scalars.append("\r")
                case UInt8(ascii: "t"): scalars.append("\t")
                case UInt8(ascii: "u"):
                    var v = try hex4()
                    if v >= 0xD800 && v < 0xDC00 {
                        guard position + 1 < bytes.count, bytes[position] == UInt8(ascii: "\\"), bytes[position + 1] == UInt8(ascii: "u") else {
                            throw fail("an unpaired surrogate escape")
                        }
                        position += 2
                        let low = try hex4()
                        guard low >= 0xDC00 && low < 0xE000 else { throw fail("an unpaired surrogate escape") }
                        v = 0x10000 + ((v - 0xD800) << 10) + (low - 0xDC00)
                    } else if v >= 0xDC00 && v < 0xE000 { throw fail("an unpaired surrogate escape") }
                    guard let scalar = Unicode.Scalar(v) else { throw fail("an invalid escape") }
                    scalars.append(scalar)
                default: throw fail("invalid escape")
                }
            }
            flush()
            // invalid UTF-8 cannot occur: the input is a Swift string
            return String(scalars)
        }
    }
}
