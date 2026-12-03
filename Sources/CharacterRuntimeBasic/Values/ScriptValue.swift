// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// The scalar types of CharacterScript (CharacterScript.md §6.1), in numeric rank order for the numeric ones.
public enum ScriptScalarType: UInt8, Sendable, Hashable, Comparable, CaseIterable, CustomStringConvertible {
    case byte, integer, long, single, double, boolean, string

    public static func < (a: ScriptScalarType, b: ScriptScalarType) -> Bool { a.rawValue < b.rawValue }
    public var isNumeric: Bool { self <= .double }
    public var isInteger: Bool { self <= .long }
    /// The language name (`Byte`, `Integer`, …).
    public var description: String {
        switch self {
        case .byte: "Byte"
        case .integer: "Integer"
        case .long: "Long"
        case .single: "Single"
        case .double: "Double"
        case .boolean: "Boolean"
        case .string: "String"
        }
    }
}

/// One scalar value with its language-level type (CharacterScript.md §6.1). Immutable.
///
/// Byte, Integer and Long keep their exact integer; Single keeps its binary32 value and Double its binary64 value; neither is ever NaN
/// or infinite. Strings are sequences of Unicode scalar values (a Swift `String` is always well-formed). **CharacterScript strings
/// have Unicode scalar semantics**: never use `String.==`, `<`, `count`, `Character` or `hasPrefix` on them (Swift compares them
/// by canonical equivalence and counts grapheme clusters). Use `unicodeScalars` (or `utf8`, whose byte order equals scalar order).
///
/// Arithmetic, conversion and formatting live in the Values operations; this type never converts implicitly.
public struct ScriptValue: Sendable, Hashable, CustomStringConvertible {
    @usableFromInline enum Storage: Sendable {
        case byte(UInt8), integer(Int16), long(Int32), single(Float), double(Double), boolean(Bool), string(String)
    }
    @usableFromInline let storage: Storage
    @inlinable init(_ storage: Storage) { self.storage = storage }

    public static func byte(_ value: UInt8) -> ScriptValue { ScriptValue(.byte(value)) }
    public static func integer(_ value: Int16) -> ScriptValue { ScriptValue(.integer(value)) }
    public static func long(_ value: Int32) -> ScriptValue { ScriptValue(.long(value)) }
    /// A Single; nil for NaN and infinities (they are never script values).
    public static func single(_ value: Float) -> ScriptValue? { value.isFinite ? ScriptValue(.single(value)) : nil }
    /// A Double; nil for NaN and infinities (they are never script values).
    public static func double(_ value: Double) -> ScriptValue? { value.isFinite ? ScriptValue(.double(value)) : nil }
    public static func boolean(_ value: Bool) -> ScriptValue { ScriptValue(.boolean(value)) }
    /// A String. The length limit (65,536 scalars) is checked by the interpreter (error 14), not here.
    public static func string(_ value: String) -> ScriptValue { ScriptValue(.string(value)) }

    /// The default value of a scalar type (§5.1): 0, False or "".
    public static func defaultValue(_ type: ScriptScalarType) -> ScriptValue {
        switch type {
        case .byte: .byte(0)
        case .integer: .integer(0)
        case .long: .long(0)
        case .single: ScriptValue(.single(0))
        case .double: ScriptValue(.double(0))
        case .boolean: .boolean(false)
        case .string: .string("")
        }
    }

    public var type: ScriptScalarType {
        switch storage {
        case .byte: .byte
        case .integer: .integer
        case .long: .long
        case .single: .single
        case .double: .double
        case .boolean: .boolean
        case .string: .string
        }
    }
    public var isNumeric: Bool { type.isNumeric }
    public var isInteger: Bool { type.isInteger }

    public var byteValue: UInt8? { if case .byte(let v) = storage { v } else { nil } }
    public var integerValue: Int16? { if case .integer(let v) = storage { v } else { nil } }
    public var longValue: Int32? { if case .long(let v) = storage { v } else { nil } }
    public var singleValue: Float? { if case .single(let v) = storage { v } else { nil } }
    public var doubleValue: Double? { if case .double(let v) = storage { v } else { nil } }
    public var booleanValue: Bool? { if case .boolean(let v) = storage { v } else { nil } }
    public var stringValue: String? { if case .string(let v) = storage { v } else { nil } }

    /// The exact integer of a Byte, Integer or Long value; nil otherwise.
    public var exactInteger: Int64? {
        switch storage {
        case .byte(let v): Int64(v)
        case .integer(let v): Int64(v)
        case .long(let v): Int64(v)
        default: nil
        }
    }
    /// The exact value of any numeric value as a Double (every Byte, Integer, Long and Single converts exactly, §6.5); nil otherwise.
    public var numericValue: Double? {
        switch storage {
        case .byte(let v): Double(v)
        case .integer(let v): Double(v)
        case .long(let v): Double(v)
        case .single(let v): Double(v)
        case .double(let v): v
        default: nil
        }
    }

    /// Identity of type and bits: Single and Double compare bit patterns (−0 differs from 0), strings compare scalar by scalar.
    /// This is not the language's `=`.
    public static func == (a: ScriptValue, b: ScriptValue) -> Bool {
        switch (a.storage, b.storage) {
        case let (.byte(x), .byte(y)): x == y
        case let (.integer(x), .integer(y)): x == y
        case let (.long(x), .long(y)): x == y
        case let (.single(x), .single(y)): x.bitPattern == y.bitPattern
        case let (.double(x), .double(y)): x.bitPattern == y.bitPattern
        case let (.boolean(x), .boolean(y)): x == y
        case let (.string(x), .string(y)): x.utf8.elementsEqual(y.utf8)
        default: false
        }
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(type)
        switch storage {
        case .byte(let v): hasher.combine(v)
        case .integer(let v): hasher.combine(v)
        case .long(let v): hasher.combine(v)
        case .single(let v): hasher.combine(v.bitPattern)
        case .double(let v): hasher.combine(v.bitPattern)
        case .boolean(let v): hasher.combine(v)
        case .string(let v): for b in v.utf8 { hasher.combine(b) }
        }
    }

    /// A diagnostic rendering (type and value). Not the language's `CStr`.
    public var description: String {
        switch storage {
        case .string(let v): "String \"\(v)\""
        case .boolean(let v): v ? "Boolean True" : "Boolean False"
        case .single(let v): "Single \(v)"
        case .double(let v): "Double \(v)"
        case .byte(let v): "Byte \(v)"
        case .integer(let v): "Integer \(v)"
        case .long(let v): "Long \(v)"
        }
    }
}
