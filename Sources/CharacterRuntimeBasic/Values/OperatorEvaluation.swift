// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// An operand or argument that does not have the type the binder guarantees (an internal error of the implementation, never a
/// script error: `On Error` does not catch it). Thrown instead of trapping so that a binder bug cannot crash the host.
package struct ScriptValueContractViolation: Error, Sendable, CustomStringConvertible {
    package let message: String
    package init(_ message: String) { self.message = message }
    package var description: String { "CharacterScript value contract violation: \(message)" }
}

extension ScriptValue {
    /// Single and Double values the value system has already checked to be finite.
    @inline(__always) static func finiteSingle(_ v: Float) -> ScriptValue { ScriptValue(.single(v)) }
    @inline(__always) static func finiteDouble(_ v: Double) -> ScriptValue { ScriptValue(.double(v)) }
}

/// The evaluation of `ScriptOperators` (CharacterScript.md §6.3–§6.6). Operands arrive with the operation type the binder chose.
enum OperatorEvaluation {
    static let contractViolation = ScriptValueContractViolation("The operands do not have the operation type the binder guarantees.")

    @inline(__always) static func error(_ number: Int32) -> ScriptRuntimeError { ScriptRuntimeError(number) }

    /// §6.3: `+ - * / \ Mod` on two operands of the operation type.
    static func arithmetic(_ op: ScriptBinaryOperator, _ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        switch (left.storage, right.storage) {
        case (.byte, .byte), (.integer, .integer), (.long, .long):
            return try integerArithmetic(op, left.type, left.exactInteger ?? 0, right.exactInteger ?? 0)
        case let (.single(a), .single(b)):
            // §6.3: the correctly rounded binary32 value of the exact result. A binary64 operation rounded once to binary32 is exactly
            // that for + - * / (53 >= 2 × 24 + 2: the double rounding is innocuous; verified by the tests).
            let x = Double(a), y = Double(b)
            try checkDivision(op, x, y)
            let result = Float(try floatOperation(op, x, y))
            guard result.isFinite else { throw error(ScriptErrors.overflow) }
            return .finiteSingle(result)
        case let (.double(a), .double(b)):
            try checkDivision(op, a, b)
            let result = try floatOperation(op, a, b)
            guard result.isFinite else { throw error(ScriptErrors.overflow) }
            return .finiteDouble(result)
        default:
            throw contractViolation
        }
    }

    private static func checkDivision(_ op: ScriptBinaryOperator, _ a: Double, _ b: Double) throws {
        // §6.3 "/": a zero divisor is error 11 when the dividend is non-zero, error 6 when it is also zero.
        if op == .divide && b == 0 { throw error(a == 0 ? ScriptErrors.overflow : ScriptErrors.divisionByZero) }
    }

    private static func floatOperation(_ op: ScriptBinaryOperator, _ a: Double, _ b: Double) throws -> Double {
        switch op {
        case .add: return a + b
        case .subtract: return a - b
        case .multiply: return a * b
        case .divide: return a / b
        default: throw ScriptValueContractViolation("\(op) is not an arithmetic operator of Single or Double operands.")
        }
    }

    private static func integerArithmetic(_ op: ScriptBinaryOperator, _ type: ScriptScalarType, _ a: Int64, _ b: Int64) throws -> ScriptValue {
        // |a|, |b| ≤ 2^31: every result below is exact in 64 bits (no Swift overflow trap is possible).
        let result: Int64
        switch op {
        case .add: result = a + b
        case .subtract: result = a - b
        case .multiply: result = a * b
        case .integerDivide:
            if b == 0 { throw error(ScriptErrors.divisionByZero) }
            result = a / b                                               // truncates toward zero (−2^31 \ −1 = 2^31: error 6 below)
        case .modulo:
            if b == 0 { throw error(ScriptErrors.divisionByZero) }
            result = a % b                                               // the sign of the dividend
        default: throw ScriptValueContractViolation("\(op) is not an arithmetic operator of integer operands.")
        }
        return try integerResult(type, result)
    }

    /// An exact integer as a value of an integer type, error 6 outside its range.
    static func integerResult(_ type: ScriptScalarType, _ value: Int64) throws -> ScriptValue {
        switch type {
        case .byte:
            guard value >= 0 && value <= Int64(UInt8.max) else { throw error(ScriptErrors.overflow) }
            return .byte(UInt8(value))
        case .integer:
            guard value >= Int64(Int16.min) && value <= Int64(Int16.max) else { throw error(ScriptErrors.overflow) }
            return .integer(Int16(value))
        case .long:
            guard value >= Int64(Int32.min) && value <= Int64(Int32.max) else { throw error(ScriptErrors.overflow) }
            return .long(Int32(value))
        default:
            throw ScriptValueContractViolation("Not an integer type.")
        }
    }

    /// §6.4: `a ^ b` on two Doubles.
    static func power(_ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        guard let a = left.doubleValue, let b = right.doubleValue else { throw contractViolation }
        if b == 0 { return .finiteDouble(1.0) }                          // also 0 ^ 0
        if a == 0 && b < 0 { throw error(ScriptErrors.invalidProcedureCall) }
        if a < 0 && b.rounded(.towardZero) != b { throw error(ScriptErrors.invalidProcedureCall) }
        let result = FdlibmPort.pow(a, b)                                // a = 0, b > 0 gives ±0 (−0 ^ odd = −0)
        guard result.isFinite else { throw error(ScriptErrors.overflow) }
        return .finiteDouble(result)
    }

    /// Unary minus (§6.3): Integer, Long, Single or Double; error 6 for the minimum Integer and Long.
    static func negate(_ operand: ScriptValue) throws -> ScriptValue {
        switch operand.storage {
        case .integer(let v): return try integerResult(.integer, -Int64(v))
        case .long(let v): return try integerResult(.long, -Int64(v))
        case .single(let v): return .finiteSingle(-v)
        case .double(let v): return .finiteDouble(-v)
        default: throw contractViolation
        }
    }

    /// §6.6: two Strings joined; error 14 above 65,536 scalar values.
    static func concatenate(_ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        guard let a = left.stringValue, let b = right.stringValue else { throw contractViolation }
        try ScalarText.checkLength(ScalarText.length(a) + ScalarText.length(b))
        var result = a
        result.unicodeScalars.append(contentsOf: b.unicodeScalars)
        return .string(result)
    }

    /// §6.5: numeric comparison on the exact values (−0 = 0), scalar-value order for Strings, `=`/`<>` for Booleans. Numeric
    /// operands of any numeric types are accepted (widening to Double is exact).
    static func compare(_ op: ScriptBinaryOperator, _ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        let c: Int
        if let a = left.numericValue, let b = right.numericValue {
            c = a < b ? -1 : a > b ? 1 : 0
        } else if let a = left.stringValue, let b = right.stringValue {
            c = ScalarText.compare(a, b)
        } else if let a = left.booleanValue, let b = right.booleanValue, op == .equal || op == .notEqual {
            c = a == b ? 0 : 1
        } else {
            throw contractViolation
        }
        switch op {
        case .equal: return .boolean(c == 0)
        case .notEqual: return .boolean(c != 0)
        case .less: return .boolean(c < 0)
        case .greater: return .boolean(c > 0)
        case .lessOrEqual: return .boolean(c <= 0)
        case .greaterOrEqual: return .boolean(c >= 0)
        default: throw ScriptValueContractViolation("\(op) is not a comparison operator.")
        }
    }

    /// §6.5: `And Or Xor Eqv Imp` on two Booleans (logical) or two values of one integer type (bitwise on the two's complement
    /// representation of that type).
    static func logical(_ op: ScriptBinaryOperator, _ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        guard left.type == right.type else { throw contractViolation }
        if let a = left.booleanValue, let b = right.booleanValue {
            switch op {
            case .and: return .boolean(a && b)
            case .or: return .boolean(a || b)
            case .xor: return .boolean(a != b)
            case .eqv: return .boolean(a == b)
            case .imp: return .boolean(!a || b)
            default: throw ScriptValueContractViolation("\(op) is not a logical operator.")
            }
        }
        guard let x = left.exactInteger, let y = right.exactInteger else { throw contractViolation }
        let bits: Int64
        switch op {
        case .and: bits = x & y
        case .or: bits = x | y
        case .xor: bits = x ^ y
        case .eqv: bits = ~(x ^ y)
        case .imp: bits = ~x | y
        default: throw ScriptValueContractViolation("\(op) is not a logical operator.")
        }
        switch left.type {
        case .byte: return .byte(UInt8(truncatingIfNeeded: bits))
        case .integer: return .integer(Int16(truncatingIfNeeded: bits))
        default: return .long(Int32(truncatingIfNeeded: bits))
        }
    }

    /// §6.5 `Not`: Boolean; Byte 255 − b; Integer and Long −1 − x.
    static func not(_ operand: ScriptValue) throws -> ScriptValue {
        switch operand.storage {
        case .boolean(let v): return .boolean(!v)
        case .byte(let v): return .byte(255 - v)
        case .integer(let v): return .integer(~v)
        case .long(let v): return .long(~v)
        default: throw contractViolation
        }
    }
}
