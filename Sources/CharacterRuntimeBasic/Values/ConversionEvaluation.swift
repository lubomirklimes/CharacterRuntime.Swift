// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// The evaluation of `ScriptConversions` and `ScriptFormatting.toText` (CharacterScript.md §6.2, §11.2, §11.3).
enum ConversionEvaluation {
    /// §6.2 numeric conversion of a numeric value.
    static func toNumeric(_ value: ScriptValue, _ target: ScriptScalarType) throws -> ScriptValue {
        guard let numeric = value.numericValue else { throw ScriptValueContractViolation("Numeric conversion of a non-numeric value.") }
        switch target {
        case .byte, .integer, .long:
            if let exact = value.exactInteger { return try OperatorEvaluation.integerResult(target, exact) }
            return try OperatorEvaluation.integerResult(target, roundToInteger(numeric))
        case .single:
            switch value.storage {
            case .single: return value
            case .double(let d): return try fromDouble(d)
            default: return .finiteSingle(Float(value.exactInteger ?? 0))   // correctly rounded (a Long may round, never overflows)
            }
        case .double:
            return value.type == .double ? value : .finiteDouble(numeric)    // exact
        default:
            throw ScriptValueContractViolation("Not a numeric type.")
        }
    }

    /// Banker's rounding of a Single or Double to an integer, clamped far outside every integer range (the caller's range check then
    /// raises error 6).
    private static func roundToInteger(_ x: Double) -> Int64 {
        let r = x.rounded(.toNearestOrEven)                              // IEEE roundToIntegralTiesToEven: exact
        if !(r <= 4294967296.0) { return Int64.max }                    // also NaN (never a script value)
        if r < -4294967296.0 { return Int64.min }
        return Int64(r)
    }

    /// The Single nearest to a Double; error 6 when it rounds beyond the largest finite Single; underflow is silent.
    static func fromDouble(_ x: Double) throws -> ScriptValue {
        let f = Float(x)                                                 // IEEE conversion: round to nearest, ties to even
        guard f.isFinite else { throw ScriptRuntimeError(ScriptErrors.overflow) }
        return .finiteSingle(f)
    }

    /// §11.2 `CByte CInt CLng CSng CDbl CBool CStr` from any scalar.
    static func explicit(_ value: ScriptValue, _ target: ScriptScalarType) throws -> ScriptValue {
        if target == .string { return value.type == .string ? value : .string(toText(value)) }
        if target == .boolean {
            switch value.storage {
            case .boolean: return value
            case .string(let s): return .boolean(try stringToBoolean(s))
            default: return .boolean((value.numericValue ?? 0) != 0)
            }
        }
        switch value.storage {
        case .boolean(let b): return try toNumeric(.integer(b ? -1 : 0), target)
        case .string(let s): return try toNumeric(.finiteDouble(try parseNumberString(s)), target)
        default: return try toNumeric(value, target)
        }
    }

    /// A number string's Double value; error 13 when the text is not a number string, error 6 when its value is outside the Double
    /// range (or an octal value does not fit 32 bits).
    static func parseNumberString(_ text: String) throws -> Double {
        guard let v = NumberText.parseNumberString(text) else { throw ScriptRuntimeError(ScriptErrors.typeMismatch) }
        guard v.isFinite else { throw ScriptRuntimeError(ScriptErrors.overflow) }
        return v
    }

    /// §11.2 `CBool` of a String: "True"/"False" ignoring ASCII case, or a number string (≠ 0); blanks around the text are ignored as
    /// for number strings; error 13 otherwise.
    private static func stringToBoolean(_ text: String) throws -> Bool {
        let s = NumberText.trimmedBlanks(text)
        if asciiCaseInsensitiveEquals(s, "true") { return true }
        if asciiCaseInsensitiveEquals(s, "false") { return false }
        return try parseNumberString(text) != 0
    }

    private static func asciiCaseInsensitiveEquals(_ s: [UInt8], _ lowercase: StaticString) -> Bool {
        guard s.count == lowercase.utf8CodeUnitCount else { return false }
        let p = lowercase.utf8Start
        for i in 0..<s.count {
            var c = s[i]
            if c >= 0x41 && c <= 0x5A { c += 32 }
            if c != p[i] { return false }
        }
        return true
    }

    /// §11.2 `Val`.
    static func val(_ text: String) throws -> ScriptValue {
        let v = NumberText.val(text)
        guard v.isFinite else { throw ScriptRuntimeError(ScriptErrors.overflow) }
        return .finiteDouble(v)
    }

    /// `CStr` (§11.2, §11.3).
    static func toText(_ value: ScriptValue) -> String {
        switch value.storage {
        case .byte(let v): return String(v)
        case .integer(let v): return String(v)
        case .long(let v): return String(v)
        case .single(let v): return NumberText.formatSingle(v)
        case .double(let v): return NumberText.formatDouble(v)
        case .boolean(let v): return v ? "True" : "False"
        case .string(let v): return v
        }
    }
}
