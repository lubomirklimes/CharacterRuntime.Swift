// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The random source of the runtime: branch selection draws `nextPercent()`, state and idle selection draw `nextInt(_:)`.
/// Implementations must be deterministic for a given construction.
public protocol RandomSource: AnyObject {
    /// A sample in [0, 100). A value outside that range fails the request that drew it (`random-sample`).
    func nextPercent() -> Int
    /// A uniformly distributed sample in [0, bound).
    func nextInt(_ bound: Int) -> Int
}

extension RandomSource {
    /// The documented rejection over percent samples (bounds 1…100), for scripted sources that implement `nextPercent` only: draw
    /// samples until one is below 100 − 100 mod bound, return it mod bound. A sample outside [0, 100) yields −1.
    public func percentRejection(_ bound: Int) -> Int {
        precondition(bound >= 1 && bound <= 100, "Scripted sources support bounds 1...100.")
        if bound == 1 { return 0 }
        let limit = 100 - 100 % bound
        while true {
            let sample = nextPercent()
            if sample < 0 || sample >= 100 { return -1 }
            if sample < limit { return sample % bound }
        }
    }
}

/// The specified CharacterRuntime pseudo-random generator, version 1: xoshiro128** (Blackman and Vigna, 2018) on four 32-bit words,
/// seeded by two outputs of SplitMix64 (Steele, Lea and Flood, 2014). All arithmetic wraps modulo 2^32 (xoshiro) or 2^64 (SplitMix64).
/// Vectors: conformance/vectors/RandomVectors.json.
public final class AgentRandom: RandomSource {
    private var s0: UInt32, s1: UInt32, s2: UInt32, s3: UInt32

    /// Seeds from the 64-bit two's-complement value of `seed`.
    public init(seed: Int64) {
        var state = UInt64(bitPattern: seed)
        let a = AgentRandom.splitMix64(&state), b = AgentRandom.splitMix64(&state)
        s0 = UInt32(truncatingIfNeeded: a); s1 = UInt32(truncatingIfNeeded: a >> 32)
        s2 = UInt32(truncatingIfNeeded: b); s3 = UInt32(truncatingIfNeeded: b >> 32)
        if s0 | s1 | s2 | s3 == 0 { s0 = 1 }
    }

    /// The generator state (s0, s1, s2, s3).
    public var state: (UInt32, UInt32, UInt32, UInt32) { (s0, s1, s2, s3) }

    /// One SplitMix64 step: state += 0x9E3779B97F4A7C15, then the variant-13 mix.
    public static func splitMix64(_ state: inout UInt64) -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    @inline(__always) private static func rotl(_ x: UInt32, _ k: UInt32) -> UInt32 { (x << k) | (x >> (32 - k)) }

    /// The next 32-bit output of xoshiro128**.
    public func nextUInt32() -> UInt32 {
        let result = AgentRandom.rotl(s1 &* 5, 7) &* 9
        let t = s1 << 9
        s2 ^= s0; s3 ^= s1; s1 ^= s2; s0 ^= s3
        s2 ^= t
        s3 = AgentRandom.rotl(s3, 11)
        return result
    }

    /// A uniformly distributed sample in [0, bound): threshold = 2^32 mod bound; draw words until one is ≥ threshold.
    public func nextInt(_ bound: Int) -> Int {
        precondition(bound >= 1, "The bound must be positive.")
        let b = UInt64(bound)
        let threshold = UInt32((UInt64(1) << 32) % b)
        while true {
            let r = nextUInt32()
            if r >= threshold { return Int(UInt64(r) % b) }
        }
    }

    public func nextPercent() -> Int { nextInt(100) }
}
