// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// Exact arithmetic on binary floating-point values (CharacterScript.md §6.9 class 1): decomposition of a binary32/binary64 value into
/// an integer times a power of two, and correctly rounded conversion of an exact non-negative rational to binary32 or binary64 (round
/// to nearest, ties to even, with gradual underflow). Used by parsing (§4.2, §11.2), formatting (§11.3) and `Round` (§11.4); never
/// platform formatting or parsing.
enum ExactReal {
    /// The IEEE formats: precision in bits, the exponent of the smallest subnormal ulp, the largest ulp exponent of a finite value.
    struct Format {
        let precision: Int, minUlpExponent: Int, maxUlpExponent: Int
        static let binary64 = Format(precision: 53, minUlpExponent: -1074, maxUlpExponent: 971)
        static let binary32 = Format(precision: 24, minUlpExponent: -149, maxUlpExponent: 104)
    }

    /// |x| = mantissa × 2^exponent for a finite double (mantissa 0 for ±0). Non-finite input is read as its raw fields (never a
    /// script value).
    static func decompose(_ x: Double) -> (mantissa: UInt64, exponent: Int, negative: Bool) {
        let bits = x.bitPattern
        let biased = Int((bits >> 52) & 0x7FF)
        let fraction = bits & 0xF_FFFF_FFFF_FFFF
        let negative = bits >> 63 != 0
        return biased == 0 ? (fraction, -1074, negative) : (fraction | (1 << 52), biased - 1075, negative)
    }

    /// The exact value of a finite double as numerator / denominator (the denominator a power of two).
    static func toRational(_ x: Double) -> (numerator: BigUInt, denominator: BigUInt, negative: Bool) {
        let (m, e, negative) = decompose(x)
        return e >= 0 ? (BigUInt(m) << e, .one, negative) : (BigUInt(m), BigUInt.one << -e, negative)
    }

    /// Rounds numerator / denominator (denominator > 0) to the format: the integer significand q (< 2^precision) and exponent e with
    /// the rounded value q × 2^e, or `overflow` when the rounded value exceeds the largest finite value.
    static func round(_ numerator: BigUInt, _ denominator: BigUInt, _ format: Format) -> (significand: BigUInt, exponent: Int, overflow: Bool) {
        if numerator.isZero { return (.zero, 0, false) }
        let p = format.precision
        var estimate = numerator.bitLength - denominator.bitLength - p
        if estimate > format.maxUlpExponent + 2 { return (.zero, 0, true) }
        if estimate < format.minUlpExponent - 2 { estimate = format.minUlpExponent - 2 }
        var e = estimate
        let limit = BigUInt.one << p
        var (q, _) = quotient(numerator, denominator, e)
        if q >= limit { e += 1 } else if q < (limit >> 1) && e > format.minUlpExponent { e -= 1 }
        if e < format.minUlpExponent { e = format.minUlpExponent }
        let comparison: Int
        (q, comparison) = quotient(numerator, denominator, e)
        if comparison > 0 || (comparison == 0 && !q.isEven) { q = q + .one }
        if q == limit { q = q >> 1; e += 1 }
        if e > format.maxUlpExponent { return (.zero, 0, true) }
        return (q, e, false)
    }

    /// floor(n / (d × 2^e)) and the comparison of the remainder with half the divisor (−1, 0, 1).
    private static func quotient(_ n: BigUInt, _ d: BigUInt, _ e: Int) -> (BigUInt, Int) {
        var n = n, d = d
        if e >= 0 { d = d << e } else { n = n << -e }
        let (q, r) = BigUInt.divRem(n, d)
        return (q, BigUInt.compare(r << 1, d))
    }

    /// The double nearest to ± numerator / denominator (ties to even); infinite when it rounds beyond the largest finite double.
    /// A zero result keeps the sign.
    static func toDouble(_ numerator: BigUInt, _ denominator: BigUInt, negative: Bool) -> Double {
        let (q, e, overflow) = round(numerator, denominator, .binary64)
        let magnitude: Double
        if overflow { magnitude = .infinity }
        else if q.isZero { magnitude = 0 }
        else {
            let significand = q.uint64Value ?? 0
            magnitude = significand < (1 << 52)
                ? Double(bitPattern: significand)                                            // subnormal: e = −1074
                : Double(bitPattern: UInt64(e + 1075) << 52 | (significand & 0xF_FFFF_FFFF_FFFF))
        }
        return negative ? -magnitude : magnitude
    }

    /// The binary32 value nearest to ± numerator / denominator (ties to even); infinite when it rounds beyond the largest finite
    /// Single. A zero result keeps the sign.
    static func toSingle(_ numerator: BigUInt, _ denominator: BigUInt, negative: Bool) -> Float {
        let (q, e, overflow) = round(numerator, denominator, .binary32)
        let magnitude: Float
        if overflow { magnitude = .infinity }
        else if q.isZero { magnitude = 0 }
        else {
            let significand = UInt32(truncatingIfNeeded: q.uint64Value ?? 0)
            magnitude = significand < (1 << 23)
                ? Float(bitPattern: significand)
                : Float(bitPattern: UInt32(truncatingIfNeeded: e + 150) << 23 | (significand & 0x7F_FFFF))
        }
        return negative ? -magnitude : magnitude
    }
}
