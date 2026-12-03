// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// The evaluation of the pure built-in functions (CharacterScript.md §11.1–§11.4). Arguments arrive with the parameter types
/// documented on `BuiltinFunction`; a violation is an internal error (`ScriptValueContractViolation`).
enum BuiltinEvaluation {
    /// The trigonometric argument limit of §11.4 (decision D-14).
    static let trigonometricLimit = 500000.0

    private static var invalidCall: ScriptRuntimeError { ScriptRuntimeError(ScriptErrors.invalidProcedureCall) }

    static func evaluate(_ function: BuiltinFunction, _ a: [ScriptValue]) throws -> ScriptValue {
        switch function {
        // §11.1 Strings
        case .len: try count(a, 1); return .long(Int32(clamping: ScalarText.length(try str(a[0]))))
        case .left: try count(a, 2); return .string(try left(try str(a[0]), try lng(a[1])))
        case .right: try count(a, 2); return .string(try right(try str(a[0]), try lng(a[1])))
        case .mid:
            guard a.count == 2 || a.count == 3 else { throw ScriptValueContractViolation("Mid takes 2 or 3 arguments.") }
            return .string(try mid(try str(a[0]), try lng(a[1]), a.count == 3 ? try lng(a[2]) : nil))
        case .inStr: try count(a, 3); return .long(try inStr(try lng(a[0]), try str(a[1]), try str(a[2])))
        case .inStrRev: try count(a, 3); return .long(try inStrRev(try str(a[0]), try str(a[1]), try lng(a[2])))
        case .uCase: try count(a, 1); return .string(mapCase(try str(a[0]), upper: true))
        case .lCase: try count(a, 1); return .string(mapCase(try str(a[0]), upper: false))
        case .trim: try count(a, 1); return .string(trim(try str(a[0]), leading: true, trailing: true))
        case .lTrim: try count(a, 1); return .string(trim(try str(a[0]), leading: true, trailing: false))
        case .rTrim: try count(a, 1); return .string(trim(try str(a[0]), leading: false, trailing: true))
        case .space: try count(a, 1); return .string(try repeated(Int(try lng(a[0])), " "))
        case .stringOfString:
            try count(a, 2)
            let n = try lng(a[0])
            let c = try str(a[1])
            guard n >= 0, let first = c.unicodeScalars.first else { throw invalidCall }
            return .string(try repeated(Int(n), first))
        case .stringOfCode:
            try count(a, 2)
            let n = try lng(a[0])
            let code = try lng(a[1])
            if n < 0 { throw invalidCall }
            return .string(try repeated(Int(n), try chr(code)))
        case .replace:
            try count(a, 5)
            return .string(try replace(try str(a[0]), try str(a[1]), try str(a[2]), try lng(a[3]), try lng(a[4])))
        case .asc:
            try count(a, 1)
            guard let first = try str(a[0]).unicodeScalars.first else { throw invalidCall }
            return .long(Int32(first.value))
        case .chr: try count(a, 1); return .string(String(String.UnicodeScalarView([try chr(try lng(a[0]))])))

        // §11.2 Conversion and parsing
        case .str:
            try count(a, 1)
            guard let v = a[0].numericValue else { throw ScriptValueContractViolation("Str takes a numeric argument.") }
            let text = ConversionEvaluation.toText(a[0])
            return .string(v >= 0 ? " " + text : text)
        case .val: try count(a, 1); return try ConversionEvaluation.val(try str(a[0]))
        case .hex: try count(a, 1); return .string(String(UInt32(bitPattern: try lng(a[0])), radix: 16, uppercase: true))
        case .oct: try count(a, 1); return .string(String(UInt32(bitPattern: try lng(a[0])), radix: 8))

        // §11.4 Mathematics
        case .abs: try count(a, 1); return try abs(a[0])
        case .sgn:
            try count(a, 1)
            guard let v = a[0].numericValue else { throw ScriptValueContractViolation("Sgn takes a numeric argument.") }
            return .integer(v > 0 ? 1 : v < 0 ? -1 : 0)
        case .int: try count(a, 1); return try integral(a[0], floor: true)
        case .fix: try count(a, 1); return try integral(a[0], floor: false)
        case .round: try count(a, 2); return try round(a[0], try lng(a[1]))
        case .sqr:
            try count(a, 1)
            let x = try dbl(a[0])
            if x < 0 { throw invalidCall }
            return .finiteDouble(x.squareRoot())                          // IEEE 754 square root, correctly rounded (−0 → −0)
        case .sin: try count(a, 1); return .finiteDouble(FdlibmPort.sin(try trigonometricArgument(a[0])))
        case .cos: try count(a, 1); return .finiteDouble(FdlibmPort.cos(try trigonometricArgument(a[0])))
        case .tan:
            try count(a, 1)
            let r = FdlibmPort.tan(try trigonometricArgument(a[0]))
            guard r.isFinite else { throw ScriptRuntimeError(ScriptErrors.overflow) }   // never happens for |x| ≤ 500,000 (V-7)
            return .finiteDouble(r)
        case .atn: try count(a, 1); return .finiteDouble(FdlibmPort.atan(try dbl(a[0])))
        case .log:
            try count(a, 1)
            let x = try dbl(a[0])
            if x <= 0 { throw invalidCall }
            return .finiteDouble(FdlibmPort.log(x))
        case .exp:
            try count(a, 1)
            let r = FdlibmPort.exp(try dbl(a[0]))
            guard r.isFinite else { throw ScriptRuntimeError(ScriptErrors.overflow) }
            return .finiteDouble(r)
        }
    }

    // ── argument access (contract checks) ────────────────────────────────────────────────────────────────────────────────────

    private static func count(_ a: [ScriptValue], _ n: Int) throws {
        if a.count != n { throw ScriptValueContractViolation("The built-in takes \(n) argument(s), not \(a.count).") }
    }
    private static func str(_ v: ScriptValue) throws -> String {
        guard let s = v.stringValue else { throw ScriptValueContractViolation("A String argument is required, not \(v.type).") }
        return s
    }
    private static func lng(_ v: ScriptValue) throws -> Int32 {
        guard let n = v.longValue else { throw ScriptValueContractViolation("A Long argument is required, not \(v.type).") }
        return n
    }
    private static func dbl(_ v: ScriptValue) throws -> Double {
        guard let d = v.doubleValue else { throw ScriptValueContractViolation("A Double argument is required, not \(v.type).") }
        return d
    }

    // ── §11.1 ────────────────────────────────────────────────────────────────────────────────────────────────────────────────

    private static func left(_ s: String, _ n: Int32) throws -> String {
        if n < 0 { throw invalidCall }
        return ScalarText.substring(s, 0, Int(n))
    }

    private static func right(_ s: String, _ n: Int32) throws -> String {
        if n < 0 { throw invalidCall }
        let length = ScalarText.length(s)
        return Int(n) >= length ? s : ScalarText.substring(s, length - Int(n), Int(n))
    }

    private static func mid(_ s: String, _ start: Int32, _ length: Int32?) throws -> String {
        if start < 1 || (length ?? 0) < 0 { throw invalidCall }
        let total = ScalarText.length(s)
        if Int(start) > total { return "" }
        return ScalarText.substring(s, Int(start) - 1, length.map { Int($0) } ?? total)
    }

    private static func inStr(_ start: Int32, _ s: String, _ find: String) throws -> Int32 {
        if start < 1 { throw invalidCall }
        if s.utf8.isEmpty { return 0 }
        let scalars = ScalarText.scalars(s)
        if Int(start) > scalars.count { return 0 }
        if find.utf8.isEmpty { return start }
        guard let index = ScalarText.indexOf(scalars, ScalarText.scalars(find), from: Int(start) - 1) else { return 0 }
        return Int32(clamping: index + 1)
    }

    private static func inStrRev(_ s: String, _ find: String, _ start: Int32) throws -> Int32 {
        if start != -1 && start < 1 { throw invalidCall }
        if s.utf8.isEmpty { return 0 }
        let scalars = ScalarText.scalars(s)
        let start = start == -1 ? Int32(clamping: scalars.count) : start
        if Int(start) > scalars.count { return 0 }
        if find.utf8.isEmpty { return start }
        // The occurrence must end at or before the scalar `start`: search in the first `start` scalars.
        guard let index = ScalarText.lastIndexOf(scalars, ScalarText.scalars(find), end: Int(start)) else { return 0 }
        return Int32(clamping: index + 1)
    }

    private static func mapCase(_ s: String, upper: Bool) -> String {
        var view = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            let m = upper ? UnicodeCaseMapping.toUpper(u.value) : UnicodeCaseMapping.toLower(u.value)
            view.append(Unicode.Scalar(m) ?? u)
        }
        return String(view)
    }

    private static func trim(_ s: String, leading: Bool, trailing: Bool) -> String {
        let bytes = Array(s.utf8)
        var start = 0, end = bytes.count
        if leading { while start < end && bytes[start] == 0x20 { start += 1 } }
        if trailing { while end > start && bytes[end - 1] == 0x20 { end -= 1 } }
        return String(decoding: bytes[start..<end], as: UTF8.self)       // cut at ASCII bytes: always whole scalars
    }

    /// `n` copies of one scalar; error 5 for n < 0, error 14 above 65,536 scalars.
    private static func repeated(_ n: Int, _ scalar: Unicode.Scalar) throws -> String {
        if n < 0 { throw invalidCall }
        try ScalarText.checkLength(n)
        return String(repeating: String(String.UnicodeScalarView([scalar])), count: n)
    }

    private static func chr(_ code: Int32) throws -> Unicode.Scalar {
        guard code >= 0, let scalar = Unicode.Scalar(UInt32(code)) else { throw invalidCall }   // nil for surrogates and > U+10FFFF
        return scalar
    }

    private static func replace(_ s: String, _ find: String, _ replacement: String, _ start: Int32, _ count: Int32) throws -> String {
        if start < 1 || count < -1 { throw invalidCall }
        let scalars = ScalarText.scalars(s)
        if Int(start) > scalars.count { return "" }
        let rest = Array(scalars[(Int(start) - 1)...])
        let findScalars = ScalarText.scalars(find)
        if findScalars.isEmpty || count == 0 { return ScalarText.string(rest) }
        let replacementScalars = ScalarText.scalars(replacement)
        let hits = ScalarText.occurrences(rest, findScalars, limit: Int(count))
        try ScalarText.checkLength(rest.count + hits.count * (replacementScalars.count - findScalars.count))
        var out = [UInt32]()
        out.reserveCapacity(rest.count + hits.count * max(0, replacementScalars.count - findScalars.count))
        var position = 0
        for hit in hits {
            out.append(contentsOf: rest[position..<hit])
            out.append(contentsOf: replacementScalars)
            position = hit + findScalars.count
        }
        out.append(contentsOf: rest[position...])
        return ScalarText.string(out)
    }

    // ── §11.4 ────────────────────────────────────────────────────────────────────────────────────────────────────────────────

    private static func abs(_ x: ScriptValue) throws -> ScriptValue {
        switch x.storage {
        case .byte: return x
        case .integer(let v): return try OperatorEvaluation.integerResult(.integer, Swift.abs(Int64(v)))
        case .long(let v): return try OperatorEvaluation.integerResult(.long, Swift.abs(Int64(v)))
        case .single(let v): return .finiteSingle(v.magnitude)
        case .double(let v): return .finiteDouble(v.magnitude)
        default: throw ScriptValueContractViolation("Abs takes a numeric argument.")
        }
    }

    private static func integral(_ x: ScriptValue, floor: Bool) throws -> ScriptValue {
        switch x.storage {
        case .byte, .integer, .long: return x
        case .single(let v): return .finiteSingle(v.rounded(floor ? .down : .towardZero))
        case .double(let v): return .finiteDouble(v.rounded(floor ? .down : .towardZero))
        default: throw ScriptValueContractViolation("Int and Fix take a numeric argument.")
        }
    }

    /// §11.4 `Round(x, digits)`: the exact x × 10^digits rounded half to even, then the value of the result type nearest to that
    /// integer ÷ 10^digits. A zero result keeps the sign of x (as `Int` and `Fix` do).
    private static func round(_ x: ScriptValue, _ digits: Int32) throws -> ScriptValue {
        if digits < 0 || digits > 15 { throw invalidCall }
        if x.isInteger { return x }
        guard let v = x.numericValue else { throw ScriptValueContractViolation("Round takes a numeric argument.") }
        if v == 0 { return x }
        let (num, den, negative) = ExactReal.toRational(v)
        let scale = BigUInt.powerOfTen(Int(digits))
        var (q, r) = BigUInt.divRem(num * scale, den)
        let half = BigUInt.compare(r << 1, den)
        if half > 0 || (half == 0 && !q.isEven) { q = q + .one }
        // The nearest value of the result type never exceeds |x| rounded up within the format, so it is finite; checked anyway.
        if x.type == .single {
            let f = ExactReal.toSingle(q, scale, negative: negative)
            guard f.isFinite else { throw ScriptRuntimeError(ScriptErrors.overflow) }
            return .finiteSingle(f)
        }
        let d = ExactReal.toDouble(q, scale, negative: negative)
        guard d.isFinite else { throw ScriptRuntimeError(ScriptErrors.overflow) }
        return .finiteDouble(d)
    }

    private static func trigonometricArgument(_ x: ScriptValue) throws -> Double {
        let v = try dbl(x)
        guard v.magnitude <= trigonometricLimit else { throw invalidCall }
        return v
    }
}
