// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// A minimal arbitrary-precision unsigned integer for the exact decimal/binary conversions of the value system (parsing §4.2/§11.2,
/// formatting §11.3, `Round` §11.4). Little-endian 32-bit limbs without trailing zero limbs (zero has no limbs). Every operation is
/// total on its documented domain; nothing here traps on script input.
struct BigUInt: Comparable, Hashable, CustomStringConvertible {
    private(set) var limbs: [UInt32]

    init() { limbs = [] }
    init(_ value: UInt64) {
        limbs = []
        if value != 0 {
            limbs.append(UInt32(truncatingIfNeeded: value))
            if value >> 32 != 0 { limbs.append(UInt32(truncatingIfNeeded: value >> 32)) }
        }
    }
    private init(limbs: [UInt32]) { self.limbs = limbs; normalize() }

    private mutating func normalize() { while let last = limbs.last, last == 0 { limbs.removeLast() } }

    static let zero = BigUInt()
    static let one = BigUInt(1)

    var isZero: Bool { limbs.isEmpty }
    var isEven: Bool { limbs.isEmpty || limbs[0] & 1 == 0 }
    /// The number of significant bits (0 for zero).
    var bitLength: Int { limbs.isEmpty ? 0 : limbs.count * 32 - limbs[limbs.count - 1].leadingZeroBitCount }
    /// The value when it fits 64 bits.
    var uint64Value: UInt64? {
        switch limbs.count {
        case 0: 0
        case 1: UInt64(limbs[0])
        case 2: UInt64(limbs[1]) << 32 | UInt64(limbs[0])
        default: nil
        }
    }

    // ── comparison ───────────────────────────────────────────────────────────────────────────────────────────────────────────

    static func compare(_ a: BigUInt, _ b: BigUInt) -> Int {
        if a.limbs.count != b.limbs.count { return a.limbs.count < b.limbs.count ? -1 : 1 }
        var i = a.limbs.count - 1
        while i >= 0 {
            if a.limbs[i] != b.limbs[i] { return a.limbs[i] < b.limbs[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }
    static func < (a: BigUInt, b: BigUInt) -> Bool { compare(a, b) < 0 }
    static func == (a: BigUInt, b: BigUInt) -> Bool { a.limbs == b.limbs }

    // ── arithmetic ───────────────────────────────────────────────────────────────────────────────────────────────────────────

    static func + (a: BigUInt, b: BigUInt) -> BigUInt {
        let (long, short) = a.limbs.count >= b.limbs.count ? (a.limbs, b.limbs) : (b.limbs, a.limbs)
        var out = [UInt32](); out.reserveCapacity(long.count + 1)
        var carry: UInt64 = 0
        for i in 0..<long.count {
            let s = UInt64(long[i]) + (i < short.count ? UInt64(short[i]) : 0) + carry
            out.append(UInt32(truncatingIfNeeded: s)); carry = s >> 32
        }
        if carry != 0 { out.append(UInt32(carry)) }
        return BigUInt(limbs: out)
    }

    /// a − b for a ≥ b (a smaller a gives zero; never used that way).
    static func - (a: BigUInt, b: BigUInt) -> BigUInt {
        if compare(a, b) <= 0 { return .zero }
        var out = a.limbs
        var borrow: Int64 = 0
        for i in 0..<out.count {
            let t = Int64(out[i]) - (i < b.limbs.count ? Int64(b.limbs[i]) : 0) - borrow
            out[i] = UInt32(truncatingIfNeeded: t); borrow = t < 0 ? 1 : 0
            if borrow == 0 && i >= b.limbs.count { break }
        }
        return BigUInt(limbs: out)
    }

    static func * (a: BigUInt, b: BigUInt) -> BigUInt {
        if a.isZero || b.isZero { return .zero }
        if b.limbs.count == 1 { return a.multiplied(by: b.limbs[0]) }
        if a.limbs.count == 1 { return b.multiplied(by: a.limbs[0]) }
        var out = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count)
        for i in 0..<a.limbs.count {
            var carry: UInt64 = 0
            let x = UInt64(a.limbs[i])
            if x == 0 { continue }
            for j in 0..<b.limbs.count {
                let t = x * UInt64(b.limbs[j]) + UInt64(out[i + j]) + carry   // ≤ (2^32−1)^2 + 2(2^32−1) < 2^64
                out[i + j] = UInt32(truncatingIfNeeded: t); carry = t >> 32
            }
            out[i + b.limbs.count] = UInt32(carry)
        }
        return BigUInt(limbs: out)
    }

    func multiplied(by m: UInt32) -> BigUInt {
        if m == 0 || isZero { return .zero }
        var out = [UInt32](); out.reserveCapacity(limbs.count + 1)
        var carry: UInt64 = 0
        for l in limbs {
            let t = UInt64(l) * UInt64(m) + carry
            out.append(UInt32(truncatingIfNeeded: t)); carry = t >> 32
        }
        if carry != 0 { out.append(UInt32(carry)) }
        return BigUInt(limbs: out)
    }

    /// self × m + a (small values).
    func multipliedAdding(_ m: UInt32, _ a: UInt32) -> BigUInt {
        var out = [UInt32](); out.reserveCapacity(limbs.count + 1)
        var carry = UInt64(a)
        for l in limbs {
            let t = UInt64(l) * UInt64(m) + carry
            out.append(UInt32(truncatingIfNeeded: t)); carry = t >> 32
        }
        if carry != 0 { out.append(UInt32(carry)) }
        return BigUInt(limbs: out)
    }

    static func << (a: BigUInt, n: Int) -> BigUInt {
        if a.isZero || n <= 0 { return n < 0 ? a >> -n : a }
        let words = n / 32, bits = n % 32
        var out = [UInt32](repeating: 0, count: words)
        out.reserveCapacity(words + a.limbs.count + 1)
        if bits == 0 {
            out.append(contentsOf: a.limbs)
        } else {
            var carry: UInt32 = 0
            for l in a.limbs {
                out.append(l << UInt32(bits) | carry)
                carry = l >> UInt32(32 - bits)
            }
            if carry != 0 { out.append(carry) }
        }
        return BigUInt(limbs: out)
    }

    static func >> (a: BigUInt, n: Int) -> BigUInt {
        if n <= 0 { return n < 0 ? a << -n : a }
        let words = n / 32, bits = n % 32
        if words >= a.limbs.count { return .zero }
        var out = Array(a.limbs[words...])
        if bits != 0 {
            for i in 0..<out.count {
                let next = i + 1 < out.count ? out[i + 1] : 0
                out[i] = out[i] >> UInt32(bits) | next << UInt32(32 - bits)
            }
        }
        return BigUInt(limbs: out)
    }

    /// Quotient and remainder (Knuth, TAOCP vol. 2, 4.3.1, algorithm D). The divisor must be non-zero (a zero divisor gives (0, a)).
    static func divRem(_ u: BigUInt, _ v: BigUInt) -> (quotient: BigUInt, remainder: BigUInt) {
        if v.isZero { return (.zero, u) }
        if compare(u, v) < 0 { return (.zero, u) }
        if v.limbs.count == 1 {
            let d = UInt64(v.limbs[0])
            var q = [UInt32](repeating: 0, count: u.limbs.count)
            var r: UInt64 = 0
            var i = u.limbs.count - 1
            while i >= 0 {
                let cur = r << 32 | UInt64(u.limbs[i])
                q[i] = UInt32(truncatingIfNeeded: cur / d); r = cur % d
                i -= 1
            }
            return (BigUInt(limbs: q), BigUInt(r))
        }
        let s = v.limbs[v.limbs.count - 1].leadingZeroBitCount
        let vn = (v << s).limbs
        var un = (u << s).limbs
        if un.count == u.limbs.count { un.append(0) }
        let n = vn.count, m = u.limbs.count - n
        var q = [UInt32](repeating: 0, count: m + 1)
        let base: UInt64 = 1 << 32
        let vTop = UInt64(vn[n - 1]), vNext = UInt64(vn[n - 2])
        var j = m
        while j >= 0 {
            let num = UInt64(un[j + n]) << 32 | UInt64(un[j + n - 1])
            var qhat = num / vTop
            var rhat = num % vTop
            while qhat >= base || qhat * vNext > (rhat << 32 | UInt64(un[j + n - 2])) {
                qhat -= 1; rhat += vTop
                if rhat >= base { break }
            }
            var borrow: Int64 = 0
            var carry: UInt64 = 0
            for i in 0..<n {
                let p = qhat * UInt64(vn[i]) + carry
                carry = p >> 32
                let t = Int64(un[i + j]) - borrow - Int64(p & 0xFFFF_FFFF)
                un[i + j] = UInt32(truncatingIfNeeded: t)
                borrow = t < 0 ? 1 : 0
            }
            let t = Int64(un[j + n]) - borrow - Int64(carry)
            un[j + n] = UInt32(truncatingIfNeeded: t)
            q[j] = UInt32(truncatingIfNeeded: qhat)
            if t < 0 {
                q[j] = q[j] &- 1
                var c: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(un[i + j]) + UInt64(vn[i]) + c
                    un[i + j] = UInt32(truncatingIfNeeded: sum); c = sum >> 32
                }
                un[j + n] = un[j + n] &+ UInt32(truncatingIfNeeded: c)
            }
            j -= 1
        }
        let remainder = BigUInt(limbs: Array(un[0..<n])) >> s
        return (BigUInt(limbs: q), remainder)
    }

    // ── decimal ──────────────────────────────────────────────────────────────────────────────────────────────────────────────

    /// The value of ASCII decimal digits (bytes "0"…"9"; anything else is a contract violation and is read as its low digit value).
    init<C: Collection>(decimalDigits digits: C) where C.Element == UInt8 {
        var value = BigUInt()
        var chunk: UInt32 = 0, chunkLength = 0
        for b in digits {
            chunk = chunk * 10 + UInt32(b &- 48) % 10
            chunkLength += 1
            if chunkLength == 9 { value = value.multipliedAdding(1_000_000_000, chunk); chunk = 0; chunkLength = 0 }
        }
        if chunkLength > 0 { value = value.multipliedAdding(BigUInt.smallPowers[chunkLength], chunk) }
        self = value
    }

    private static let smallPowers: [UInt32] = [1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000]

    /// The decimal digits (no sign, "0" for zero).
    var description: String {
        if isZero { return "0" }
        var parts = [UInt32]()
        var v = self
        while !v.isZero {
            let (q, r) = BigUInt.divRem(v, BigUInt(1_000_000_000))
            parts.append(UInt32(r.uint64Value ?? 0)); v = q
        }
        var out = String(parts[parts.count - 1])
        for p in parts.dropLast().reversed() {
            let s = String(p)
            out += String(repeating: "0", count: 9 - s.utf8.count) + s
        }
        return out
    }

    private static let cachedPowersOfTen: [BigUInt] = {
        var out = [BigUInt.one]
        for _ in 1..<64 { out.append(out[out.count - 1].multiplied(by: 10)) }
        return out
    }()

    /// 10^n (n ≥ 0; a negative n gives 1).
    static func powerOfTen(_ n: Int) -> BigUInt {
        if n < cachedPowersOfTen.count { return n <= 0 ? .one : cachedPowersOfTen[n] }
        // Square and multiply.
        var result = BigUInt.one, base = BigUInt(10), e = n
        while e > 0 {
            if e & 1 == 1 { result = result * base }
            e >>= 1
            if e > 0 { base = base * base }
        }
        return result
    }
}
