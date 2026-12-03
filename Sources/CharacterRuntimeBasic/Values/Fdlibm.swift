// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
//
// A faithful Swift translation of parts of fdlibm 5.3 (netlib, https://www.netlib.org/fdlibm/): s_sin.c, s_cos.c, s_tan.c, k_sin.c,
// k_cos.c, k_tan.c, e_rem_pio2.c (the paths without __kernel_rem_pio2: high word <= 0x413921fb, |x| < 1,647,100), s_atan.c,
// e_log.c, e_exp.c, e_pow.c, s_scalbn.c, s_copysign.c, s_fabs.c. The original notices, preserved as their licence requires:
//
// ====================================================
// Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
//
// Developed at SunSoft, a Sun Microsystems, Inc. business.
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.
// ====================================================
// (s_sin.c, s_cos.c, s_tan.c, k_sin.c, k_cos.c, e_rem_pio2.c, s_atan.c, e_log.c, s_scalbn.c, s_copysign.c, s_fabs.c)
//
// ====================================================
// Copyright (C) 2004 by Sun Microsystems, Inc. All rights reserved.
//
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.
// ====================================================
// (e_exp.c, e_pow.c; k_tan.c: "Copyright 2004 Sun Microsystems, Inc.  All Rights Reserved." with the same permission)
//
// Translation rules (CharacterScript.md §6.9, §11.4, decision D-14): every operation is an IEEE 754 binary64 operation with round
// to nearest in the order the C source states it, or exact bit manipulation of the high and low 32-bit words; no fused multiply-add,
// no extended precision, no platform mathematics except the correctly rounded `squareRoot()` (fdlibm's own sqrt is correctly rounded
// too). The Swift compiler never contracts `a * b + c` into a fused multiply-add (it emits no `contract` fast-math flag; checked on
// the Release arm64 code, which contains no fmadd/fmsub/fnmadd/fnmsub). 32-bit integer arithmetic on the words wraps (`&+`, `&<<`,
// …) as in C, so nothing here can trap. vectors/MathVectors.json of the conformance repository (made from the original C sources) is
// reproduced bit for bit by the tests.

/// The fdlibm 5.3 port (CharacterScript.md §11.4, decision D-14). Trigonometric arguments must satisfy a high word ≤ 0x413921fb, i.e.
/// |x| < 1,647,100 (about 2^20·π/2; the language limits them to 500,000); larger ones return NaN (the large-argument reduction
/// `__kernel_rem_pio2` is not part of the language).
enum FdlibmPort {
    // ── word access (fdlibm.h __HI / __LO) ───────────────────────────────────────────────────────────────────────────────────
    @inline(__always) static func hi(_ x: Double) -> Int32 { Int32(truncatingIfNeeded: Int64(bitPattern: x.bitPattern) >> 32) }
    @inline(__always) static func lo(_ x: Double) -> UInt32 { UInt32(truncatingIfNeeded: x.bitPattern) }
    @inline(__always) static func withHi(_ x: Double, _ hi: Int32) -> Double {
        Double(bitPattern: UInt64(UInt32(bitPattern: hi)) << 32 | UInt64(lo(x)))
    }
    @inline(__always) static func withLo(_ x: Double, _ lo: UInt32) -> Double {
        Double(bitPattern: x.bitPattern & 0xFFFF_FFFF_0000_0000 | UInt64(lo))
    }
    @inline(__always) static func fromWords(_ hi: Int32, _ lo: UInt32) -> Double {
        Double(bitPattern: UInt64(UInt32(bitPattern: hi)) << 32 | UInt64(lo))
    }
    @inline(__always) static func fabs(_ x: Double) -> Double { withHi(x, hi(x) & 0x7fffffff) }
    @inline(__always) static func copysign(_ x: Double, _ y: Double) -> Double {
        withHi(x, (hi(x) & 0x7fffffff) | (hi(y) & Int32(bitPattern: 0x80000000)))
    }
    /// C's (int) conversion of a double, on the values fdlibm converts (always within the Int32 range); NaN and out-of-range values
    /// (never reached) give Int32.min instead of trapping.
    @inline(__always) static func toInt32(_ x: Double) -> Int32 {
        x > -2147483649.0 && x < 2147483648.0 ? Int32(x) : Int32.min
    }

    // ── s_sin.c, s_cos.c, s_tan.c ────────────────────────────────────────────────────────────────────────────────────────────
    static func sin(_ x: Double) -> Double {
        let ix = hi(x) & 0x7fffffff
        if ix <= 0x3fe921fb { return kernelSin(x, 0.0, 0) }
        if ix >= 0x7ff00000 { return x - x }
        guard let (n, y0, y1) = remPio2(x) else { return .nan }
        switch n & 3 {
        case 0: return kernelSin(y0, y1, 1)
        case 1: return kernelCos(y0, y1)
        case 2: return -kernelSin(y0, y1, 1)
        default: return -kernelCos(y0, y1)
        }
    }

    static func cos(_ x: Double) -> Double {
        let ix = hi(x) & 0x7fffffff
        if ix <= 0x3fe921fb { return kernelCos(x, 0.0) }
        if ix >= 0x7ff00000 { return x - x }
        guard let (n, y0, y1) = remPio2(x) else { return .nan }
        switch n & 3 {
        case 0: return kernelCos(y0, y1)
        case 1: return -kernelSin(y0, y1, 1)
        case 2: return -kernelCos(y0, y1)
        default: return kernelSin(y0, y1, 1)
        }
    }

    static func tan(_ x: Double) -> Double {
        let ix = hi(x) & 0x7fffffff
        if ix <= 0x3fe921fb { return kernelTan(x, 0.0, 1) }
        if ix >= 0x7ff00000 { return x - x }
        guard let (n, y0, y1) = remPio2(x) else { return .nan }
        return kernelTan(y0, y1, 1 &- ((n & 1) &<< 1))
    }

    // ── k_sin.c ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
    private static let half = 5.00000000000000000000e-01
    private static let S1 = -1.66666666666666324348e-01, S2 = 8.33333333332248946124e-03, S3 = -1.98412698298579493134e-04,
        S4 = 2.75573137070700676789e-06, S5 = -2.50507602534068634195e-08, S6 = 1.58969099521155010221e-10

    private static func kernelSin(_ x: Double, _ y: Double, _ iy: Int32) -> Double {
        let ix = hi(x) & 0x7fffffff
        if ix < 0x3e400000 { if toInt32(x) == 0 { return x } }
        let z = x * x
        let v = z * x
        let r = S2 + z * (S3 + z * (S4 + z * (S5 + z * S6)))
        if iy == 0 { return x + v * (S1 + z * r) }
        return x - ((z * (half * y - v * r) - y) - v * S1)
    }

    // ── k_cos.c ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
    private static let one = 1.00000000000000000000e+00
    private static let C1 = 4.16666666666666019037e-02, C2 = -1.38888888888741095749e-03, C3 = 2.48015872894767294178e-05,
        C4 = -2.75573143513906633035e-07, C5 = 2.08757232129817482790e-09, C6 = -1.13596475577881948265e-11

    private static func kernelCos(_ x: Double, _ y: Double) -> Double {
        let ix = hi(x) & 0x7fffffff
        if ix < 0x3e400000 { if toInt32(x) == 0 { return one } }
        let z = x * x
        let r = z * (C1 + z * (C2 + z * (C3 + z * (C4 + z * (C5 + z * C6)))))
        if ix < 0x3FD33333 { return one - (0.5 * z - (z * r - x * y)) }
        let qx = ix > 0x3fe90000 ? 0.28125 : fromWords(ix &- 0x00200000, 0)
        let hz = 0.5 * z - qx
        let a = one - qx
        return a - (hz - (z * r - x * y))
    }

    // ── k_tan.c ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
    private static let T: [Double] = [
        3.33333333333334091986e-01, 1.33333333333201242699e-01, 5.39682539762260521377e-02, 2.18694882948595424599e-02,
        8.86323982359930005737e-03, 3.59207910759131235356e-03, 1.45620945432529025516e-03, 5.88041240820264096874e-04,
        2.46463134818469906812e-04, 7.81794442939557092300e-05, 7.14072491382608190305e-05, -1.85586374855275456654e-05,
        2.59073051863633712884e-05,
    ]
    private static let pio4 = 7.85398163397448278999e-01, pio4lo = 3.06161699786838301793e-17

    private static func kernelTan(_ xIn: Double, _ yIn: Double, _ iy: Int32) -> Double {
        var x = xIn, y = yIn
        var z: Double, r: Double, v: Double, w: Double, s: Double
        let hx = hi(x)
        let ix = hx & 0x7fffffff
        if ix < 0x3e300000 {
            if toInt32(x) == 0 {
                if ((ix | Int32(bitPattern: lo(x))) | (iy &+ 1)) == 0 { return one / fabs(x) }
                if iy == 1 { return x }
                var a0: Double, t0: Double
                w = x + y
                z = w
                z = withLo(z, 0)
                v = y - (z - x)
                a0 = -one / w
                t0 = a0
                t0 = withLo(t0, 0)
                s = one + t0 * z
                return t0 + a0 * (s + t0 * v)
            }
        }
        if ix >= 0x3FE59428 {
            if hx < 0 { x = -x; y = -y }
            z = pio4 - x
            w = pio4lo - y
            x = z + w
            y = 0.0
        }
        z = x * x
        w = z * z
        r = T[1] + w * (T[3] + w * (T[5] + w * (T[7] + w * (T[9] + w * T[11]))))
        v = z * (T[2] + w * (T[4] + w * (T[6] + w * (T[8] + w * (T[10] + w * T[12])))))
        s = z * x
        r = y + z * (s * (r + v) + y)
        r += T[0] * s
        w = x + r
        if ix >= 0x3FE59428 {
            v = Double(iy)
            return Double(1 &- ((hx >> 30) & 2)) * (v - 2.0 * (x - (w * w / (w + v) - r)))
        }
        if iy == 1 { return w }
        var a: Double, t: Double
        z = w
        z = withLo(z, 0)
        v = r - (z - x)
        a = -1.0 / w
        t = a
        t = withLo(t, 0)
        s = 1.0 + t * z
        return t + a * (s + t * v)
    }

    // ── e_rem_pio2.c (high word <= 0x413921fb: |x| < 1,647,100, about 2^20*pi/2; fdlibm 5.3's comment says 2^19*(pi/2)) ──────────
    private static let npio2hw: [Int32] = [
        0x3FF921FB, 0x400921FB, 0x4012D97C, 0x401921FB, 0x401F6A7A, 0x4022D97C, 0x4025FDBB, 0x402921FB, 0x402C463A, 0x402F6A7A,
        0x4031475C, 0x4032D97C, 0x40346B9C, 0x4035FDBB, 0x40378FDB, 0x403921FB, 0x403AB41B, 0x403C463A, 0x403DD85A, 0x403F6A7A,
        0x40407E4C, 0x4041475C, 0x4042106C, 0x4042D97C, 0x4043A28C, 0x40446B9C, 0x404534AC, 0x4045FDBB, 0x4046C6CB, 0x40478FDB,
        0x404858EB, 0x404921FB,
    ]
    private static let invpio2 = 6.36619772367581382433e-01, pio2_1 = 1.57079632673412561417e+00,
        pio2_1t = 6.07710050650619224932e-11, pio2_2 = 6.07710050630396597660e-11, pio2_2t = 2.02226624879595063154e-21,
        pio2_3 = 2.02226624871116645580e-21, pio2_3t = 8.47842766036889956997e-32

    /// __ieee754_rem_pio2 for |x| < 1,647,100 (the "medium size" test `ix <= 0x413921fb`): x − n·π/2 = y0 + y1. nil for larger
    /// arguments, which need __kernel_rem_pio2 (not part of the language; the callers limit arguments to 500,000).
    private static func remPio2(_ x: Double) -> (n: Int32, y0: Double, y1: Double)? {
        var z: Double, w: Double, t: Double, r: Double, fn: Double
        var y0: Double, y1: Double
        let hx = hi(x)
        let ix = hx & 0x7fffffff
        if ix <= 0x3fe921fb { return (0, x, 0) }
        if ix < 0x4002d97c {
            if hx > 0 {
                z = x - pio2_1
                if ix != 0x3ff921fb { y0 = z - pio2_1t; y1 = (z - y0) - pio2_1t }
                else { z -= pio2_2; y0 = z - pio2_2t; y1 = (z - y0) - pio2_2t }
                return (1, y0, y1)
            }
            z = x + pio2_1
            if ix != 0x3ff921fb { y0 = z + pio2_1t; y1 = (z - y0) + pio2_1t }
            else { z += pio2_2; y0 = z + pio2_2t; y1 = (z - y0) + pio2_2t }
            return (-1, y0, y1)
        }
        if ix > 0x413921fb { return nil }
        t = fabs(x)
        let n = toInt32(t * invpio2 + half)
        fn = Double(n)
        r = t - fn * pio2_1
        w = fn * pio2_1t
        if n >= 1 && n < 32 && ix != npio2hw[Int(n) - 1] {
            y0 = r - w
        } else {
            let j = ix >> 20
            y0 = r - w
            var i = j &- ((hi(y0) >> 20) & 0x7ff)
            if i > 16 {
                t = r
                w = fn * pio2_2
                r = t - w
                w = fn * pio2_2t - ((t - r) - w)
                y0 = r - w
                i = j &- ((hi(y0) >> 20) & 0x7ff)
                if i > 49 {
                    t = r
                    w = fn * pio2_3
                    r = t - w
                    w = fn * pio2_3t - ((t - r) - w)
                    y0 = r - w
                }
            }
        }
        y1 = (r - y0) - w
        if hx < 0 { return (0 &- n, -y0, -y1) }
        return (n, y0, y1)
    }

    // ── s_atan.c ─────────────────────────────────────────────────────────────────────────────────────────────────────────────
    private static let atanhi: [Double] = [4.63647609000806093515e-01, 7.85398163397448278999e-01, 9.82793723247329054082e-01, 1.57079632679489655800e+00]
    private static let atanlo: [Double] = [2.26987774529616870924e-17, 3.06161699786838301793e-17, 1.39033110312309984516e-17, 6.12323399573676603587e-17]
    private static let aT: [Double] = [
        3.33333333333329318027e-01, -1.99999999998764832476e-01, 1.42857142725034663711e-01, -1.11111104054623557880e-01,
        9.09088713343650656196e-02, -7.69187620504482999495e-02, 6.66107313738753120669e-02, -5.83357013379057348645e-02,
        4.97687799461593236017e-02, -3.65315727442169155270e-02, 1.62858201153657823623e-02,
    ]
    private static let huge = 1.0e300

    static func atan(_ xIn: Double) -> Double {
        var x = xIn
        var w: Double, s1: Double, s2: Double, z: Double
        let id: Int
        let hx = hi(x)
        let ix = hx & 0x7fffffff
        if ix >= 0x44100000 {
            if ix > 0x7ff00000 || (ix == 0x7ff00000 && lo(x) != 0) { return x + x }
            return hx > 0 ? atanhi[3] + atanlo[3] : -atanhi[3] - atanlo[3]
        }
        if ix < 0x3fdc0000 {
            if ix < 0x3e200000 { if huge + x > one { return x } }
            id = -1
        } else {
            x = fabs(x)
            if ix < 0x3ff30000 {
                if ix < 0x3fe60000 { id = 0; x = (2.0 * x - one) / (2.0 + x) }
                else { id = 1; x = (x - one) / (x + one) }
            } else {
                if ix < 0x40038000 { id = 2; x = (x - 1.5) / (one + 1.5 * x) }
                else { id = 3; x = -1.0 / x }
            }
        }
        z = x * x
        w = z * z
        s1 = z * (aT[0] + w * (aT[2] + w * (aT[4] + w * (aT[6] + w * (aT[8] + w * aT[10])))))
        s2 = w * (aT[1] + w * (aT[3] + w * (aT[5] + w * (aT[7] + w * aT[9]))))
        if id < 0 { return x - x * (s1 + s2) }
        z = atanhi[id] - ((x * (s1 + s2) - atanlo[id]) - x)
        return hx < 0 ? -z : z
    }

    // ── e_log.c ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
    private static let ln2_hi = 6.93147180369123816490e-01, ln2_lo = 1.90821492927058770002e-10, two54 = 1.80143985094819840000e+16,
        Lg1 = 6.666666666666735130e-01, Lg2 = 3.999999999940941908e-01, Lg3 = 2.857142874366239149e-01, Lg4 = 2.222219843214978396e-01,
        Lg5 = 1.818357216161805012e-01, Lg6 = 1.531383769920937332e-01, Lg7 = 1.479819860511658591e-01
    private static let zero = 0.0

    static func log(_ xIn: Double) -> Double {
        var x = xIn
        var hfsq: Double, f: Double, s: Double, z: Double, R: Double, w: Double, t1: Double, t2: Double, dk: Double
        var k: Int32, hx: Int32, i: Int32, j: Int32
        let lx: UInt32
        hx = hi(x)
        lx = lo(x)
        k = 0
        if hx < 0x00100000 {
            if (UInt32(bitPattern: hx & 0x7fffffff) | lx) == 0 { return -two54 / zero }
            if hx < 0 { return (x - x) / zero }
            k &-= 54; x *= two54
            hx = hi(x)
        }
        if hx >= 0x7ff00000 { return x + x }
        k &+= (hx >> 20) &- 1023
        hx &= 0x000fffff
        i = (hx &+ 0x95f64) & 0x100000
        x = withHi(x, hx | (i ^ 0x3ff00000))
        k &+= i >> 20
        f = x - 1.0
        if (0x000fffff & (2 &+ hx)) < 3 {
            if f == zero {
                if k == 0 { return zero }
                dk = Double(k)
                return dk * ln2_hi + dk * ln2_lo
            }
            R = f * f * (0.5 - 0.33333333333333333 * f)
            if k == 0 { return f - R }
            dk = Double(k)
            return dk * ln2_hi - ((R - dk * ln2_lo) - f)
        }
        s = f / (2.0 + f)
        dk = Double(k)
        z = s * s
        i = hx &- 0x6147a
        w = z * z
        j = 0x6b851 &- hx
        t1 = w * (Lg2 + w * (Lg4 + w * Lg6))
        t2 = z * (Lg1 + w * (Lg3 + w * (Lg5 + w * Lg7)))
        i |= j
        R = t2 + t1
        if i > 0 {
            hfsq = 0.5 * f * f
            if k == 0 { return f - (hfsq - s * (hfsq + R)) }
            return dk * ln2_hi - ((hfsq - (s * (hfsq + R) + dk * ln2_lo)) - f)
        }
        if k == 0 { return f - s * (f - R) }
        return dk * ln2_hi - ((s * (f - R) - dk * ln2_lo) - f)
    }

    // ── e_exp.c ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
    private static let halF: [Double] = [0.5, -0.5]
    private static let ln2HI: [Double] = [6.93147180369123816490e-01, -6.93147180369123816490e-01]
    private static let ln2LO: [Double] = [1.90821492927058770002e-10, -1.90821492927058770002e-10]
    private static let twom1000 = 9.33263618503218878990e-302, o_threshold = 7.09782712893383973096e+02,
        u_threshold = -7.45133219101941108420e+02, invln2 = 1.44269504088896338700e+00, P1 = 1.66666666666666019037e-01,
        P2 = -2.77777777770155933842e-03, P3 = 6.61375632143793436117e-05, P4 = -1.65339022054652515390e-06,
        P5 = 4.13813679705723846039e-08

    static func exp(_ xIn: Double) -> Double {
        var x = xIn
        var y: Double, hi_ = 0.0, lo_ = 0.0, c: Double, t: Double
        var k: Int32 = 0
        let xsb: Int
        var hx = UInt32(bitPattern: hi(x))
        xsb = Int((hx >> 31) & 1)
        hx &= 0x7fffffff
        if hx >= 0x40862E42 {
            if hx >= 0x7ff00000 {
                if ((hx & 0xfffff) | lo(x)) != 0 { return x + x }
                return xsb == 0 ? x : 0.0
            }
            if x > o_threshold { return huge * huge }
            if x < u_threshold { return twom1000 * twom1000 }
        }
        if hx > 0x3fd62e42 {
            if hx < 0x3FF0A2B2 {
                hi_ = x - ln2HI[xsb]; lo_ = ln2LO[xsb]; k = 1 &- Int32(xsb) &- Int32(xsb)
            } else {
                k = toInt32(invln2 * x + halF[xsb])
                t = Double(k)
                hi_ = x - t * ln2HI[0]
                lo_ = t * ln2LO[0]
            }
            x = hi_ - lo_
        } else if hx < 0x3e300000 {
            if huge + x > one { return one + x }
        } else {
            k = 0
        }
        t = x * x
        c = x - t * (P1 + t * (P2 + t * (P3 + t * (P4 + t * P5))))
        if k == 0 { return one - ((x * c) / (c - 2.0) - x) }
        y = one - ((lo_ - (x * c) / (2.0 - c)) - hi_)
        if k >= -1021 { return withHi(y, hi(y) &+ (k &<< 20)) }
        y = withHi(y, hi(y) &+ ((k &+ 1000) &<< 20))
        return y * twom1000
    }

    // ── e_pow.c ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
    private static let bp: [Double] = [1.0, 1.5]
    private static let dp_h: [Double] = [0.0, 5.84962487220764160156e-01]
    private static let dp_l: [Double] = [0.0, 1.35003920212974897128e-08]
    private static let two = 2.0, two53 = 9007199254740992.0, tiny = 1.0e-300,
        L1 = 5.99999999999994648725e-01, L2 = 4.28571428578550184252e-01, L3 = 3.33333329818377432918e-01,
        L4 = 2.72728123808534006489e-01, L5 = 2.30660745775561754067e-01, L6 = 2.06975017800338417784e-01,
        lg2 = 6.93147180559945286227e-01, lg2_h = 6.93147182464599609375e-01, lg2_l = -1.90465429995776804525e-09,
        ovt = 8.0085662595372944372e-0017, cp = 9.61796693925975554329e-01, cp_h = 9.61796700954437255859e-01,
        cp_l = -7.02846165095275826516e-09, ivln2 = 1.44269504088896338700e+00, ivln2_h = 1.44269502162933349609e+00,
        ivln2_l = 1.92596299112661746887e-08

    static func pow(_ x: Double, _ y: Double) -> Double {
        var z: Double, ax: Double, z_h: Double, z_l: Double, p_h: Double, p_l: Double
        var y1: Double, t1: Double, t2: Double, r: Double, s: Double, t: Double, u: Double, v: Double, w: Double
        var i: Int32, j: Int32, k: Int32, yisint: Int32, n: Int32
        let hx: Int32, hy: Int32
        var ix: Int32, iy: Int32
        let lx: UInt32, ly: UInt32

        hx = hi(x); lx = lo(x)
        hy = hi(y); ly = lo(y)
        ix = hx & 0x7fffffff; iy = hy & 0x7fffffff

        if (UInt32(bitPattern: iy) | ly) == 0 { return one }

        if ix > 0x7ff00000 || ((ix == 0x7ff00000) && (lx != 0)) || iy > 0x7ff00000 || ((iy == 0x7ff00000) && (ly != 0)) {
            return x + y
        }

        yisint = 0
        if hx < 0 {
            if iy >= 0x43400000 { yisint = 2 }
            else if iy >= 0x3ff00000 {
                k = (iy >> 20) &- 0x3ff
                if k > 20 {
                    j = Int32(bitPattern: ly &>> UInt32(truncatingIfNeeded: 52 &- k))
                    if (UInt32(bitPattern: j) &<< UInt32(truncatingIfNeeded: 52 &- k)) == ly { yisint = 2 &- (j & 1) }
                } else if ly == 0 {
                    j = iy &>> (20 &- k)
                    if (j &<< (20 &- k)) == iy { yisint = 2 &- (j & 1) }
                }
            }
        }

        if ly == 0 {
            if iy == 0x7ff00000 {
                if ((ix &- 0x3ff00000) | Int32(bitPattern: lx)) == 0 { return y - y }
                if ix >= 0x3ff00000 { return hy >= 0 ? y : zero }
                return hy < 0 ? -y : zero
            }
            if iy == 0x3ff00000 { return hy < 0 ? one / x : x }
            if hy == 0x40000000 { return x * x }
            if hy == 0x3fe00000 {
                if hx >= 0 { return x.squareRoot() }
            }
        }

        ax = fabs(x)
        if lx == 0 {
            if ix == 0x7ff00000 || ix == 0 || ix == 0x3ff00000 {
                z = ax
                if hy < 0 { z = one / z }
                if hx < 0 {
                    if ((ix &- 0x3ff00000) | yisint) == 0 { z = (z - z) / (z - z) }
                    else if yisint == 1 { z = -z }
                }
                return z
            }
        }

        n = (hx >> 31) &+ 1

        if (n | yisint) == 0 { return (x - x) / (x - x) }

        s = one
        if (n | (yisint &- 1)) == 0 { s = -one }

        if iy > 0x41e00000 {
            if iy > 0x43f00000 {
                if ix <= 0x3fefffff { return hy < 0 ? huge * huge : tiny * tiny }
                if ix >= 0x3ff00000 { return hy > 0 ? huge * huge : tiny * tiny }
            }
            if ix < 0x3fefffff { return hy < 0 ? s * huge * huge : s * tiny * tiny }
            if ix > 0x3ff00000 { return hy > 0 ? s * huge * huge : s * tiny * tiny }
            t = ax - one
            w = (t * t) * (0.5 - t * (0.3333333333333333333333 - t * 0.25))
            u = ivln2_h * t
            v = t * ivln2_l - w * ivln2
            t1 = u + v
            t1 = withLo(t1, 0)
            t2 = v - (t1 - u)
        } else {
            var ss: Double, s2: Double, s_h: Double, s_l: Double, t_h: Double, t_l: Double
            n = 0
            if ix < 0x00100000 { ax *= two53; n &-= 53; ix = hi(ax) }
            n &+= (ix >> 20) &- 0x3ff
            j = ix & 0x000fffff
            ix = j | 0x3ff00000
            if j <= 0x3988E { k = 0 }
            else if j < 0xBB67A { k = 1 }
            else { k = 0; n &+= 1; ix &-= 0x00100000 }
            ax = withHi(ax, ix)

            let kk = Int(k)
            u = ax - bp[kk]
            v = one / (ax + bp[kk])
            ss = u * v
            s_h = ss
            s_h = withLo(s_h, 0)
            t_h = fromWords(((ix >> 1) | 0x20000000) &+ 0x00080000 &+ (k &<< 18), 0)
            t_l = ax - (t_h - bp[kk])
            s_l = v * ((u - s_h * t_h) - s_h * t_l)
            s2 = ss * ss
            r = s2 * s2 * (L1 + s2 * (L2 + s2 * (L3 + s2 * (L4 + s2 * (L5 + s2 * L6)))))
            r += s_l * (s_h + ss)
            s2 = s_h * s_h
            t_h = 3.0 + s2 + r
            t_h = withLo(t_h, 0)
            t_l = r - ((t_h - 3.0) - s2)
            u = s_h * t_h
            v = s_l * t_h + t_l * ss
            p_h = u + v
            p_h = withLo(p_h, 0)
            p_l = v - (p_h - u)
            z_h = cp_h * p_h
            z_l = cp_l * p_h + p_l * cp + dp_l[kk]
            t = Double(n)
            t1 = ((z_h + z_l) + dp_h[kk]) + t
            t1 = withLo(t1, 0)
            t2 = z_l - (((t1 - t) - dp_h[kk]) - z_h)
        }

        y1 = y
        y1 = withLo(y1, 0)
        p_l = (y - y1) * t1 + y * t2
        p_h = y1 * t1
        z = p_l + p_h
        j = hi(z)
        i = Int32(bitPattern: lo(z))
        if j >= 0x40900000 {
            if ((j &- 0x40900000) | i) != 0 { return s * huge * huge }
            if p_l + ovt > z - p_h { return s * huge * huge }
        } else if (j & 0x7fffffff) >= 0x4090cc00 {
            if ((j &- Int32(bitPattern: 0xc090cc00)) | i) != 0 { return s * tiny * tiny }
            if p_l <= z - p_h { return s * tiny * tiny }
        }

        i = j & 0x7fffffff
        k = (i >> 20) &- 0x3ff
        n = 0
        if i > 0x3fe00000 {
            n = j &+ (0x00100000 &>> (k &+ 1))
            k = ((n & 0x7fffffff) >> 20) &- 0x3ff
            t = fromWords(n & ~(0x000fffff &>> k), 0)
            n = ((n & 0x000fffff) | 0x00100000) &>> (20 &- k)
            if j < 0 { n = 0 &- n }
            p_h -= t
        }
        t = p_l + p_h
        t = withLo(t, 0)
        u = t * lg2_h
        v = (p_l - (t - p_h)) * lg2 + t * lg2_l
        z = u + v
        w = v - (z - u)
        t = z * z
        t1 = z - t * (P1 + t * (P2 + t * (P3 + t * (P4 + t * P5))))
        r = (z * t1) / (t1 - two) - (w + z * w)
        z = one - (r - z)
        j = hi(z)
        j &+= n &<< 20
        if (j >> 20) <= 0 { z = scalbn(z, n) }
        else { z = withHi(z, hi(z) &+ (n &<< 20)) }
        return s * z
    }

    // ── s_scalbn.c ───────────────────────────────────────────────────────────────────────────────────────────────────────────
    private static let twom54 = 5.55111512312578270212e-17

    private static func scalbn(_ xIn: Double, _ n: Int32) -> Double {
        var x = xIn
        var k: Int32, hx: Int32
        let lx: Int32
        hx = hi(x)
        lx = Int32(bitPattern: lo(x))
        k = (hx & 0x7ff00000) >> 20
        if k == 0 {
            if (lx | (hx & 0x7fffffff)) == 0 { return x }
            x *= two54
            hx = hi(x)
            k = ((hx & 0x7ff00000) >> 20) &- 54
            if n < -50000 { return tiny * x }
        }
        if k == 0x7ff { return x + x }
        k &+= n
        if k > 0x7fe { return huge * copysign(huge, x) }
        if k > 0 { return withHi(x, (hx & Int32(bitPattern: 0x800fffff)) | (k &<< 20)) }
        if k <= -54 {
            if n > 50000 { return huge * copysign(huge, x) }
            return tiny * copysign(tiny, x)
        }
        k &+= 54
        x = withHi(x, (hx & Int32(bitPattern: 0x800fffff)) | (k &<< 20))
        return x * twom54
    }
}
