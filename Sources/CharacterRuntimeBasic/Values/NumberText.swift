// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// Exact decimal formatting (CharacterScript.md §11.3) and correctly rounded parsing of floating literals (§4.2) and number strings
/// (§11.2). Everything is computed with integer arithmetic on the exact binary value; platform formatting and parsing are never used.
enum NumberText {
    // ── formatting (§11.3) ───────────────────────────────────────────────────────────────────────────────────────────────────

    /// A Double with 15 significant digits by the rules of §11.3.
    static func formatDouble(_ value: Double) -> String { format(value, precision: 15) }

    /// A Single with 7 significant digits by the rules of §11.3 (the exact binary32 value, not its Double rendering).
    static func formatSingle(_ value: Float) -> String { format(Double(value), precision: 7) }

    private static func format(_ value: Double, precision: Int) -> String {
        if value == 0 || !value.isFinite { return "0" }                  // rule 1: 0 and −0 (non-finite values are never script values)
        let (num, den, negative) = ExactReal.toRational(value)
        let (digits, exponent) = roundToSignificantDigits(num, den, precision: precision)
        var out = negative ? "-" : ""                                    // rule 5
        let k = digits.utf8.count
        if exponent >= -5 && exponent < precision {                     // rule 3: plain notation
            if exponent < 0 {
                out += "0." + String(repeating: "0", count: -exponent - 1) + digits
            } else if k <= exponent + 1 {
                out += digits + String(repeating: "0", count: exponent + 1 - k)
            } else {
                let bytes = Array(digits.utf8)
                out += String(decoding: bytes[0...exponent], as: UTF8.self) + "." + String(decoding: bytes[(exponent + 1)...], as: UTF8.self)
            }
        } else {                                                         // rule 4: scientific notation
            let bytes = Array(digits.utf8)
            out += String(decoding: bytes[0..<1], as: UTF8.self)
            if k > 1 { out += "." + String(decoding: bytes[1...], as: UTF8.self) }
            out += exponent < 0 ? "E-" : "E+"
            let magnitude = exponent.magnitude
            if magnitude < 10 { out += "0" }
            out += String(magnitude)
        }
        return out
    }

    /// Rule 2: the exact positive value num/den rounded to `precision` significant decimal digits, half to even: the digits without
    /// trailing zeros and the decimal exponent e of the first digit (value = d₁.d₂… × 10^e).
    static func roundToSignificantDigits(_ num: BigUInt, _ den: BigUInt, precision: Int) -> (digits: String, exponent: Int) {
        var k = decimalExponent(num, den)
        let shift = precision - 1 - k
        var n = num, d = den
        if shift >= 0 { n = n * BigUInt.powerOfTen(shift) } else { d = d * BigUInt.powerOfTen(-shift) }
        var (q, r) = BigUInt.divRem(n, d)
        let half = BigUInt.compare(r << 1, d)
        if half > 0 || (half == 0 && !q.isEven) { q = q + .one }
        if q == BigUInt.powerOfTen(precision) { q = BigUInt.powerOfTen(precision - 1); k += 1 }
        var digits = Array(q.description.utf8)
        while digits.count > 1, digits[digits.count - 1] == UInt8(ascii: "0") { digits.removeLast() }
        return (String(decoding: digits, as: UTF8.self), k)
    }

    /// floor(log10(num/den)) for a positive rational, exactly.
    private static func decimalExponent(_ num: BigUInt, _ den: BigUInt) -> Int {
        let binary = num.bitLength - den.bitLength                      // value in [2^(binary−1), 2^(binary+1))
        var k = Int((Double(binary - 1) * 0.30102999566398119521).rounded(.down))
        while !atLeastPowerOfTen(num, den, k) { k -= 1 }
        while atLeastPowerOfTen(num, den, k + 1) { k += 1 }
        return k
    }

    private static func atLeastPowerOfTen(_ num: BigUInt, _ den: BigUInt, _ k: Int) -> Bool {
        k >= 0 ? num >= den * BigUInt.powerOfTen(k) : num * BigUInt.powerOfTen(-k) >= den
    }

    // ── parsing ──────────────────────────────────────────────────────────────────────────────────────────────────────────────

    /// The scanned form of a number: decimal (digits, a decimal point position, an exponent) or a 32-bit hex/octal value. Indexes are
    /// byte offsets into the UTF-8 text (number syntax is ASCII, so a non-ASCII byte simply ends the number).
    struct NumberSyntax {
        var length = 0, negative = false, radix = false, radixValue: Int64 = 0
        var mantissaStart = 0, mantissaEnd = 0, pointIndex = -1, exponentStart = 0, exponentEnd = 0
    }

    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

    private static func digitValue(_ c: UInt8, _ radix: Int) -> Int {
        let d: Int
        switch c {
        case 0x30...0x39: d = Int(c) - 0x30
        case 0x41...0x46: d = Int(c) - 0x41 + 10
        case 0x61...0x66: d = Int(c) - 0x61 + 10
        default: return -1
        }
        return d < radix ? d : -1
    }

    /// The longest prefix of `s` that is a number string of §11.2 without surrounding blanks: `[+|-] digits [. [digits]] | [+|-] .
    /// digits`, then optionally `E|e [+|-] digits`; or `&H` with 1–8 hexadecimal digits; or `&O` with 1–11 octal digits (letters
    /// in either case). Length 0 when no prefix is a number.
    static func scan(_ s: [UInt8], allowSign: Bool) -> NumberSyntax {
        var i = 0
        if s.count >= 2 && s[0] == UInt8(ascii: "&") && [UInt8(ascii: "H"), UInt8(ascii: "h"), UInt8(ascii: "O"), UInt8(ascii: "o")].contains(s[1]) {
            let hex = s[1] == UInt8(ascii: "H") || s[1] == UInt8(ascii: "h")
            let radix = hex ? 16 : 8, maxDigits = hex ? 8 : 11
            var j = 2
            var v: Int64 = 0
            while j < s.count && j - 2 < maxDigits {
                let d = digitValue(s[j], radix)
                if d < 0 { break }
                v = v * Int64(radix) + Int64(d); j += 1
            }
            if j == 2 { return NumberSyntax() }
            var n = NumberSyntax(); n.length = j; n.radix = true; n.radixValue = v
            return n
        }
        var negative = false
        if allowSign && i < s.count && (s[i] == UInt8(ascii: "+") || s[i] == UInt8(ascii: "-")) { negative = s[i] == UInt8(ascii: "-"); i += 1 }
        let mantissaStart = i
        while i < s.count && isDigit(s[i]) { i += 1 }
        let intDigits = i - mantissaStart
        var point = -1, fractionDigits = 0
        if i < s.count && s[i] == UInt8(ascii: ".") {
            let afterPoint = i + 1
            var j = afterPoint
            while j < s.count && isDigit(s[j]) { j += 1 }
            fractionDigits = j - afterPoint
            if intDigits + fractionDigits > 0 { point = i; i = j }
        }
        if intDigits + fractionDigits == 0 { return NumberSyntax() }
        let mantissaEnd = i
        var exponentStart = 0, exponentEnd = 0
        if i < s.count && (s[i] == UInt8(ascii: "E") || s[i] == UInt8(ascii: "e")) {
            var j = i + 1
            if j < s.count && (s[j] == UInt8(ascii: "+") || s[j] == UInt8(ascii: "-")) { j += 1 }
            let digitsStart = j
            while j < s.count && isDigit(s[j]) { j += 1 }
            if j > digitsStart { exponentStart = i + 1; exponentEnd = j; i = j }
        }
        return NumberSyntax(length: i, negative: negative, radix: false, radixValue: 0, mantissaStart: mantissaStart,
                            mantissaEnd: mantissaEnd, pointIndex: point, exponentStart: exponentStart, exponentEnd: exponentEnd)
    }

    /// The number of significant decimal digits a conversion keeps (the rest only contributes a sticky bit); see `value`.
    static let maxSignificantDigits = 800

    /// The value of a scanned number: decimal text correctly rounded to the nearest Double (ties to even; ±∞ when it rounds beyond
    /// the largest finite Double; a zero keeps the written sign); hexadecimal and octal as 32-bit two's complement (+∞ for an octal
    /// value above &O37777777777, which does not fit 32 bits).
    static func value(_ s: [UInt8], _ n: NumberSyntax) -> Double {
        if n.radix {
            return n.radixValue > Int64(UInt32.max) ? .infinity : Double(Int32(bitPattern: UInt32(truncatingIfNeeded: n.radixValue)))
        }
        // Significant digits and the decimal exponent of value = M × 10^E. At most `maxSignificantDigits` digits are kept, plus one
        // sticky digit 1 when any later digit is non-zero, so the cost is bounded independently of the text length (see below).
        var digits = [UInt8]()
        digits.reserveCapacity(min(n.mantissaEnd - n.mantissaStart, maxSignificantDigits + 1))
        var significant = 0                                              // all significant digits, kept or not
        var sticky = false
        var fractionDigits = 0
        var afterPoint = false
        for i in n.mantissaStart..<n.mantissaEnd {
            let c = s[i]
            if c == UInt8(ascii: ".") { afterPoint = true; continue }
            if significant == 0 && c == UInt8(ascii: "0") { if afterPoint { fractionDigits += 1 }; continue }   // leading zeros
            if significant < maxSignificantDigits { digits.append(c) } else if c != UInt8(ascii: "0") { sticky = true }
            significant += 1
            if afterPoint { fractionDigits += 1 }
        }
        var exponent = 0
        if n.exponentEnd > n.exponentStart {
            var i = n.exponentStart
            let negativeExponent = s[i] == UInt8(ascii: "-")
            if s[i] == UInt8(ascii: "+") || s[i] == UInt8(ascii: "-") { i += 1 }
            while i < n.exponentEnd { exponent = min(exponent * 10 + Int(s[i] - 0x30), 100_000_000); i += 1 }   // saturates
            if negativeExponent { exponent = -exponent }
        }
        if significant == 0 { return n.negative ? -0.0 : 0.0 }
        let magnitude = exponent - fractionDigits + significant         // value in [10^(magnitude−1), 10^magnitude)
        if magnitude > 310 { return n.negative ? -.infinity : .infinity }
        if magnitude < -330 { return n.negative ? -0.0 : 0.0 }
        // Truncation with a sticky digit. Every binary64 value and every midpoint between adjacent binary64 values (subnormals and
        // the midpoint above the largest finite value included) has at most 768 significant decimal digits: a midpoint is
        // k × 2^q with k < 2^54 and q ≥ −1075, i.e. k × 5^−q × 10^q, and k × 5^1075 < 2^54 × 5^1075 < 10^768; for q ≥ 0 it is an
        // integer below 2^1025 (309 digits). (binary32 values and midpoints have fewer.) Let T be the text's value truncated to
        // 800 significant digits and G the unit of its 800th digit. A double or midpoint m in the same decade is a multiple of G
        // (768 ≤ 800 digits), one in a lower decade is below T, one in a higher decade is at least T + G; so no such m lies strictly
        // inside (T, T + G). When the dropped digits are not all zero, the exact value x lies strictly inside (T, T + G), and so does
        // T' = T + G/10 (the sticky digit 1 at position 801): x and T' are on the same side of every midpoint and neither equals one,
        // so they round to the same double. When the dropped digits are all zero, T = x. Hence the result is bit-identical to the
        // exact conversion of all digits, while the work is bounded by ~801 digits.
        if sticky { digits.append(UInt8(ascii: "1")) }
        let e = magnitude - digits.count
        let m = BigUInt(decimalDigits: digits)
        return e >= 0
            ? ExactReal.toDouble(m * BigUInt.powerOfTen(e), .one, negative: n.negative)
            : ExactReal.toDouble(m, BigUInt.powerOfTen(-e), negative: n.negative)
    }

    private static func isBlank(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 }

    /// The UTF-8 bytes of `text` without leading and trailing spaces and tabs.
    static func trimmedBlanks(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        var start = 0, end = bytes.count
        while start < end && isBlank(bytes[start]) { start += 1 }
        while end > start && isBlank(bytes[end - 1]) { end -= 1 }
        return Array(bytes[start..<end])
    }

    /// A whole number string (§11.2: leading and trailing spaces and tabs removed first); nil when the text is not one.
    static func parseNumberString(_ text: String) -> Double? {
        let s = trimmedBlanks(text)
        let n = scan(s, allowSign: true)
        if n.length == 0 || n.length != s.count { return nil }
        return value(s, n)
    }

    /// `Val` (§11.2): spaces, tabs, CR and LF are removed, then the longest number-string prefix is converted (0 when there is none).
    static func val(_ text: String) -> Double {
        let compact = text.utf8.filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }
        let n = scan(compact, allowSign: true)
        return n.length == 0 ? 0.0 : value(compact, n)
    }

    /// A floating literal's text (§4.2): digits with a `.` and/or an exponent, no sign; plain digits are accepted too (decimal
    /// integer literals above the Long range). nil when the text is not such a literal or rounds to infinity.
    static func parseFloatLiteral(_ text: String) -> Double? {
        let s = Array(text.utf8)
        let n = scan(s, allowSign: false)
        if n.length == 0 || n.length != s.count || n.radix { return nil }
        let v = value(s, n)
        return v.isFinite ? v : nil
    }
}
