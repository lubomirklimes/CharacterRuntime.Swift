// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

// ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
// Shared contract between the binder (static typing) and the value system (evaluation). The binder decides every static type
// (CharacterScript.md §6.3 result-type tables, §6.5, §6.6, §11) and inserts explicit conversion nodes, so every operation below
// receives operands that ALREADY have the operation type stated in its comment. The value system evaluates exactly, with the
// run-time errors of §12.3, thrown as ScriptRuntimeError. Signatures in this file are fixed for the parallel implementation;
// bodies belong to the value system. Constant folding in the binder calls the same functions (§5.1 Const: "evaluated by the
// binder with the run-time rules").
// ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

/// A catchable CharacterScript run-time error (CharacterScript.md §12.3): the VB6-style number and the non-normative description.
/// Thrown by value operations and built-ins; the interpreter turns it into `Err`. Never used for cancellation.
package struct ScriptRuntimeError: Error, Sendable, CustomStringConvertible {
    package let number: Int32
    package let errorDescription: String
    package let source: String?
    package init(_ number: Int32, description: String? = nil, source: String? = nil) {
        self.number = number; self.errorDescription = description ?? ScriptErrors.describe(number); self.source = source
    }
    package var description: String { "CharacterScript error \(number): \(errorDescription)" }
}

/// Error numbers and their non-normative descriptions (§12.3).
package enum ScriptErrors {
    package static let invalidProcedureCall: Int32 = 5, overflow: Int32 = 6, outOfMemory: Int32 = 7, subscriptOutOfRange: Int32 = 9,
        arrayLocked: Int32 = 10, divisionByZero: Int32 = 11, typeMismatch: Int32 = 13, outOfStringSpace: Int32 = 14,
        resumeWithoutError: Int32 = 20, outOfStackSpace: Int32 = 28, objectNotSet: Int32 = 91, notSupportedMember: Int32 = 438,
        requestCancelled: Int32 = 1020, objectBusy: Int32 = 1030, characterUnavailable: Int32 = 1031, storageInUse: Int32 = 1032,
        resourceNotFound: Int32 = 1040, resourceTypeMismatch: Int32 = 1041, resourceInvalid: Int32 = 1042, limitExceeded: Int32 = 1050,
        hostCallFailed: Int32 = 1060

    package static func describe(_ number: Int32) -> String {
        switch number {
        case 5: "Invalid procedure call or argument"
        case 6: "Overflow"
        case 7: "Out of memory"
        case 9: "Subscript out of range"
        case 10: "This array is fixed or temporarily locked"
        case 11: "Division by zero"
        case 13: "Type mismatch"
        case 14: "Out of string space"
        case 20: "Resume without error"
        case 28: "Out of stack space"
        case 91: "Object variable not set"
        case 438: "Object doesn't support this property or method"
        case 1001: "Animation not found"
        case 1002: "Animation unavailable"
        case 1003: "Animation invalid"
        case 1004: "State not found"
        case 1005: "State unusable"
        case 1006: "Resource failure"
        case 1007: "Queue full"
        case 1008: "Update limit"
        case 1009: "Transition limit"
        case 1010: "Effect duration"
        case 1011: "Random sample"
        case 1012: "Request refused"
        case 1020: "Request cancelled"
        case 1030: "Object busy"
        case 1031: "Character unavailable"
        case 1032: "Storage in use by another branch"
        case 1040: "Resource not found"
        case 1041: "Resource type mismatch"
        case 1042: "Resource invalid"
        case 1050: "Limit exceeded"
        case 1060: "Host call failed"
        default: "Application-defined or object-defined error"
        }
    }
}

/// Binary operators of §6.3–§6.6 (the binder maps the syntax to these after typing).
package enum ScriptBinaryOperator: Sendable, Hashable {
    case add, subtract, multiply, divide, integerDivide, modulo, power, concatenate
    case equal, notEqual, less, greater, lessOrEqual, greaterOrEqual
    case and, or, xor, eqv, imp
}

/// Evaluation of operators. Every function documents the operand types the binder guarantees.
package enum ScriptOperators {
    /// `+ - * /`, `\`, `Mod`: both operands have the operation type T chosen by the binder (§6.3): for `+ - *` T = R (Single with Long
    /// → Double); for `/` T = Single or Double; for `\` and `Mod` T = Byte, Integer or Long (operands already converted with Banker's
    /// rounding by an inserted conversion). The result has type T. Errors 6, 11.
    package static func arithmetic(_ op: ScriptBinaryOperator, _ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        try OperatorEvaluation.arithmetic(op, left, right)
    }
    /// `^` (§6.4): both operands Double; result Double, with the special cases and errors 5 and 6 of §6.4, using `Fdlibm.pow` for the
    /// general case.
    package static func power(_ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue { try OperatorEvaluation.power(left, right) }
    /// Unary minus: the operand has the result type (Byte was widened to Integer by the binder). Error 6 for the minimum Integer/Long.
    package static func negate(_ operand: ScriptValue) throws -> ScriptValue { try OperatorEvaluation.negate(operand) }
    /// `&` and String `+`: two Strings (the binder inserted `CStr` conversions for `&`). Error 14 above 65,536 scalars.
    package static func concatenate(_ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue { try OperatorEvaluation.concatenate(left, right) }
    /// `= <> < > <= >=` (§6.5): both operands Double (numbers widened exactly), both String (scalar-value order) or both Boolean
    /// (`=`, `<>` only). Result Boolean.
    package static func compare(_ op: ScriptBinaryOperator, _ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        try OperatorEvaluation.compare(op, left, right)
    }
    /// `And Or Xor Eqv Imp`: both Boolean (logical), or both of one integer type Byte, Integer or Long (bitwise on two's complement;
    /// Single/Double operands were converted to Long by the binder). Result in the operand type.
    package static func logical(_ op: ScriptBinaryOperator, _ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        try OperatorEvaluation.logical(op, left, right)
    }
    /// `Not`: Boolean, or Byte (255 − b), Integer, Long (−1 − x).
    package static func not(_ operand: ScriptValue) throws -> ScriptValue { try OperatorEvaluation.not(operand) }
}

/// Conversions (§6.2, §11.2).
package enum ScriptConversions {
    /// Numeric conversion of a numeric value to a numeric type (assignment, ByVal arguments, indexes, CByte…CDbl of numbers): exact or
    /// Banker's rounding then range check (error 6); Single rounding with overflow error 6 and silent underflow.
    package static func toNumeric(_ value: ScriptValue, _ target: ScriptScalarType) throws -> ScriptValue {
        try ConversionEvaluation.toNumeric(value, target)
    }
    /// The explicit conversion functions `CByte CInt CLng CSng CDbl CBool CStr` from any scalar (§11.2): numbers, Booleans (True → −1)
    /// and number strings (error 13 otherwise). `target` selects the function.
    package static func explicit(_ value: ScriptValue, _ target: ScriptScalarType) throws -> ScriptValue {
        try ConversionEvaluation.explicit(value, target)
    }
    /// Parses a number string (§11.2) to the nearest Double, or nil. Hex and octal forms are 32-bit two's complement. A number string
    /// whose value rounds beyond the Double range (or an octal value above 32 bits) gives ±∞: callers raise error 6.
    package static func parseNumberString(_ text: String) -> Double? { NumberText.parseNumberString(text) }
    /// `Val(s)` (§11.2): Double.
    package static func val(_ text: String) throws -> ScriptValue { try ConversionEvaluation.val(text) }
}

/// Culture-invariant formatting (§11.3) and parsing of literals (§4.2).
package enum ScriptFormatting {
    /// `CStr` of any scalar: integers in decimal, Single with 7 and Double with 15 significant digits by the exact rules of §11.3,
    /// Booleans "True"/"False", Strings unchanged.
    package static func toText(_ value: ScriptValue) -> String { ConversionEvaluation.toText(value) }
    /// A decimal floating literal's text (§4.2, e.g. "1.5E-3", ".5", "2.") to the correctly rounded Double; nil when it rounds to
    /// infinity (`invalid-number`).
    package static func parseFloatLiteral(_ text: String) -> Double? { NumberText.parseFloatLiteral(text) }
}

/// Pure built-in functions (§11.1–§11.4). The binder resolves names, `$` forms and argument counts, checks argument types statically,
/// converts numeric arguments to the parameter types listed below (§6.2 assignment rules) and fills documented defaults, so
/// `Builtins.evaluate` receives exactly the listed arguments. Optional trailing arguments without a default are passed only when written.
package enum BuiltinFunction: Sendable, Hashable, CaseIterable {
    // §11.1 Strings
    case len            // (String) → Long
    case left           // (String, Long n) → String
    case right          // (String, Long n) → String
    case mid            // (String, Long start[, Long length]) → String
    case inStr          // (Long start, String s, String find) → Long   (binder fills start = 1 when omitted)
    case inStrRev       // (String s, String find, Long start) → Long   (binder fills start = -1 when omitted)
    case uCase, lCase   // (String) → String
    case trim, lTrim, rTrim // (String) → String
    case space          // (Long n) → String
    case stringOfString // String$(Long n, String c) → String
    case stringOfCode   // String$(Long n, Long code) → String
    case replace        // (String s, String find, String repl, Long start, Long count) → String (binder fills start = 1, count = -1)
    case asc            // (String) → Long
    case chr            // (Long) → String
    // §11.2 Conversion and parsing (CByte…CStr are ScriptConversions.explicit)
    case str            // (numeric, any numeric type) → String
    case val            // (String) → Double
    case hex, oct       // (Long) → String
    // §11.4 Mathematics
    case abs            // (numeric T) → T
    case sgn            // (numeric) → Integer
    case int, fix       // (numeric T) → T
    case round          // (numeric T, Long digits) → T   (binder fills digits = 0)
    case sqr, sin, cos, tan, atn, log, exp // (Double) → Double
}

package enum Builtins {
    /// Evaluates a pure built-in (errors 5, 6, 13, 14 as §11 states).
    package static func evaluate(_ function: BuiltinFunction, _ arguments: [ScriptValue]) throws -> ScriptValue {
        try BuiltinEvaluation.evaluate(function, arguments)
    }
}

/// The instance's random generator (§11.5): xoshiro128** seeded through SplitMix64 exactly as Runtime.md §3.
package final class ScriptRandom {
    package private(set) var state: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
    package init(seed: Int64) { reseed(seed) }
    /// `Rnd`: (u >> 8) ÷ 2^24 as a Single.
    package func nextSingle() -> ScriptValue {
        ScriptValue(.single(Float(nextUInt32() >> 8) / 16777216))      // exact: 24 bits times 2^-24
    }
    /// `Randomize seed` / `Randomize` (with the instance seed): reseed.
    package func reseed(_ seed: Int64) {
        // Runtime.md §3: the seed's 64-bit two's complement is the SplitMix64 state; two outputs give s0, s1 (low, high) and s2, s3.
        var splitMix = UInt64(bitPattern: seed)
        let a = ScriptRandom.splitMix64(&splitMix), b = ScriptRandom.splitMix64(&splitMix)
        state = (UInt32(truncatingIfNeeded: a), UInt32(truncatingIfNeeded: a >> 32), UInt32(truncatingIfNeeded: b), UInt32(truncatingIfNeeded: b >> 32))
        if (state.0 | state.1 | state.2 | state.3) == 0 { state.0 = 1 }
    }
    /// Runtime.md §3 xoshiro128** step.
    package func nextUInt32() -> UInt32 {
        var (s0, s1, s2, s3) = state
        let result = ScriptRandom.rotl(s1 &* 5, 7) &* 9
        let t = s1 << 9
        s2 ^= s0; s3 ^= s1; s1 ^= s2; s0 ^= s3; s2 ^= t
        s3 = ScriptRandom.rotl(s3, 11)
        state = (s0, s1, s2, s3)
        return result
    }
    /// Runtime.md §3 SplitMix64 step (for the seeding and the tests against vectors/RandomVectors.json).
    package static func splitMix64(_ state: inout UInt64) -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    @inline(__always) private static func rotl(_ x: UInt32, _ k: UInt32) -> UInt32 { x << k | x >> (32 - k) }
}

/// The fdlibm 5.3 port (§11.4, D-14): binary64, no fused multiply-add, no extended precision, never platform libm functions (except
/// the correctly rounded square root). Domain errors are decided by the callers (§6.4, §11.4), not here.
package enum Fdlibm {
    package static func sin(_ x: Double) -> Double { FdlibmPort.sin(x) }
    package static func cos(_ x: Double) -> Double { FdlibmPort.cos(x) }
    package static func tan(_ x: Double) -> Double { FdlibmPort.tan(x) }
    package static func atan(_ x: Double) -> Double { FdlibmPort.atan(x) }
    package static func log(_ x: Double) -> Double { FdlibmPort.log(x) }
    package static func exp(_ x: Double) -> Double { FdlibmPort.exp(x) }
    package static func pow(_ x: Double, _ y: Double) -> Double { FdlibmPort.pow(x, y) }
}
