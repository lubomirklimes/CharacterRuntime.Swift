// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): TypedValues.cs.

import Foundation
import CharacterRuntimeScript

/// Typed script values of the script suite (Conformance.md §12.3): `["Byte", n]`, `["Integer", n]`, `["Long", n]`, `["Boolean", b]`,
/// `["String", "…"]`, `["Single", "xxxxxxxx"]` and `["Double", "xxxxxxxxxxxxxxxx"]` (lowercase hexadecimal of the IEEE bits, so the
/// sign of zero is kept; never a lossy JSON number). A value in a fixture input that does not have this form is a fixture error.
package enum TypedValues {
    /// The canonical form of a script value.
    package static func toTyped(_ value: ScriptValue) -> CValue {
        let name = CValue.string(value.type.description)
        switch value.type {
        case .byte, .integer, .long: return .list([name, .int(value.exactInteger ?? 0)])
        case .boolean: return .list([name, .bool(value.booleanValue ?? false)])
        case .string: return .list([name, .string(value.stringValue ?? "")])
        case .single: return .list([name, .string(hex(UInt64((value.singleValue ?? 0).bitPattern), digits: 8))])
        case .double: return .list([name, .string(hex((value.doubleValue ?? 0).bitPattern, digits: 16))])
        }
    }

    /// The script value of a typed fixture value; a fixture error (`ConformanceError("fixture")`) for anything else.
    package static func fromTyped(_ typed: CValue) throws -> ScriptValue {
        guard let pair = typed.list, pair.count == 2, let type = pair[0].string else { throw invalid("a typed value is a list [type, value]") }
        let v = pair[1]
        switch type {
        case "Byte": if let n = v.int, let b = UInt8(exactly: n) { return .byte(b) }
        case "Integer": if let n = v.int, let i = Int16(exactly: n) { return .integer(i) }
        case "Long": if let n = v.int, let l = Int32(exactly: n) { return .long(l) }
        case "Boolean": if let b = v.bool { return .boolean(b) }
        case "String": if let s = v.string { return .string(s) }
        case "Single": if let bits = bits(v, digits: 8), let s = ScriptValue.single(Float(bitPattern: UInt32(truncatingIfNeeded: bits))) { return s }
        case "Double": if let bits = bits(v, digits: 16), let d = ScriptValue.double(Double(bitPattern: bits)) { return d }
        default: break
        }
        throw invalid("[\"\(type)\", \(Canonical.serialize(v))] is not a typed value of CF §12.3")
    }

    /// Exactly `digits` lowercase hexadecimal digits, or nil.
    static func bits(_ value: CValue, digits: Int) -> UInt64? {
        guard let s = value.string else { return nil }
        let u = Array(s.utf8)
        guard u.count == digits else { return nil }
        var result: UInt64 = 0
        for c in u {
            let d: UInt64
            switch c {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): d = UInt64(c - UInt8(ascii: "0"))
            case UInt8(ascii: "a")...UInt8(ascii: "f"): d = UInt64(c - UInt8(ascii: "a") + 10)
            default: return nil
            }
            result = result << 4 | d
        }
        return result
    }

    /// `bits` as exactly `digits` lowercase hexadecimal digits.
    static func hex(_ bits: UInt64, digits: Int) -> String {
        let table = Array("0123456789abcdef".utf8)
        var out = [UInt8](repeating: 0, count: digits)
        var v = bits
        for i in stride(from: digits - 1, through: 0, by: -1) { out[i] = table[Int(v & 15)]; v >>= 4 }
        return String(decoding: out, as: UTF8.self)
    }

    static func invalid(_ what: String) -> ConformanceError { ConformanceError("fixture", "Invalid typed script value: " + what + ".") }
}
