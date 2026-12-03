// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeBasic

/// D-14 / V-2 for Swift: the fdlibm port reproduces vectors/MathVectors.json (made from the original fdlibm 5.3 C sources by
/// tools/math-vectors in the conformance repository) bit for bit, which also shows that the compiler contracts nothing into FMA.
@Suite("Values: math vectors") struct ValuesMathVectorTests {
    static let functions = ["sin", "cos", "tan", "atan", "log", "exp", "pow"]

    private static func hex(_ s: Substring) -> Double { Double(bitPattern: UInt64(s, radix: 16) ?? 0) }

    @Test(arguments: functions)
    func thePortReproducesEveryVectorBitForBit(_ function: String) throws {
        let root = try VK.vectorFile("MathVectors.json")
        let vectors = try #require((root["functions"] as? [String: Any])?[function] as? [String])
        #expect(vectors.count > 300)
        var mismatches = [String]()
        for line in vectors {
            let v = line.split(separator: " ")
            let x = Self.hex(v[0])
            let r: Double
            switch function {
            case "sin": r = Fdlibm.sin(x)
            case "cos": r = Fdlibm.cos(x)
            case "tan": r = Fdlibm.tan(x)
            case "atan": r = Fdlibm.atan(x)
            case "log": r = Fdlibm.log(x)
            case "exp": r = Fdlibm.exp(x)
            default: r = Fdlibm.pow(x, Self.hex(v[1]))
            }
            if r.bitPattern != Self.hex(v[v.count - 1]).bitPattern { mismatches.append(line + " got " + String(r.bitPattern, radix: 16)) }
        }
        #expect(mismatches.isEmpty, "\(mismatches.prefix(10))")
        print("math vectors \(function): \(vectors.count) compared, \(mismatches.count) mismatches")
    }

    @Test func theVectorsNameTheirPinnedSources() throws {
        let root = try VK.vectorFile("MathVectors.json")
        #expect(root["format"] as? String == "characterscript-math-vectors/1")
        #expect((root["sources"] as? [String: String])?["e_pow.c"] == "763b86baa63eb3518b43f7f3e44e5ed10992b62650f4a45c3a2ea6015e6d5122")
        #expect((root["algorithm"] as? String)?.contains("fdlibm 5.3") == true)
    }

    @Test func builtinsUseThePortAndMapItsResultsToErrors() throws {
        #expect(try VK.call(.sin, VK.D(1.0)).doubleValue == Fdlibm.sin(1.0))
        #expect(try VK.call(.sin, VK.D(1.0)).doubleValue?.bitPattern == 0x3feaed548f090cee)
        #expect(try VK.call(.sin, VK.D(500000.0)).doubleValue == Fdlibm.sin(500000.0))
        VK.error(5) { try VK.call(.sin, VK.D(500000.00000000006)) }
        VK.error(5) { try VK.call(.cos, VK.D(-500001)) }
        VK.error(5) { try VK.call(.tan, VK.D(1e300)) }
        VK.error(5) { try VK.call(.log, VK.D(0.0)) }
        VK.error(5) { try VK.call(.log, VK.D(-0.0)) }
        VK.error(5) { try VK.call(.log, VK.D(-1)) }
        VK.error(5) { try VK.call(.sqr, VK.D(-1e-300)) }
        VK.same(VK.D(-0.0)) { try VK.call(.sqr, VK.D(-0.0)) }
        #expect(try VK.call(.sqr, VK.D(9)).doubleValue == 3.0)
        // Exp: finite up to the fdlibm overflow threshold, error 6 above it; underflow gives a subnormal or 0.
        let threshold = 7.09782712893383973096e+02
        #expect(try VK.call(.exp, VK.D(threshold)).doubleValue == 1.7976931348622732e308)
        VK.error(6) { try VK.call(.exp, VK.D(threshold.nextUp)) }
        VK.error(6) { try VK.call(.exp, VK.D(.greatestFiniteMagnitude)) }
        #expect(try VK.call(.exp, VK.D(-746)).doubleValue == 0.0)
        let e740 = try VK.call(.exp, VK.D(-740)).doubleValue!
        #expect(e740 > 0 && e740 < 2.2250738585072014E-308)
        #expect(try VK.call(.exp, VK.D(0)).doubleValue == 1.0)
        #expect(try VK.call(.atn, VK.D(1e300)).doubleValue == Fdlibm.atan(1e300))
        #expect(try VK.call(.atn, VK.D(-0.0)).doubleValue?.bitPattern == (-0.0).bitPattern)
    }

    @Test func tanNeverOverflowsAtTheClosestApproachToAMultipleOfHalfPi() throws {
        // The double nearest 29·π/2 is the closest approach for |x| ≤ 500,000 (|x − 29·π/2| ≈ 6.19e−19).
        let t = try VK.call(.tan, VK.D(45.553093477052)).doubleValue!
        #expect(t.isFinite && Swift.abs(t) > 1e18)
    }

    @Test func largeArgumentsOutsideTheMediumRangeAreNotPartOfThePort() {
        // fdlibm's medium-range test is "high word <= 0x413921fb", i.e. |x| < 1,647,100 ≈ 2^20·π/2.
        #expect(Fdlibm.sin(1647099.9999999998).isFinite)
        #expect(Fdlibm.sin(1647100.0).isNaN)                              // never reached by the language (|x| ≤ 500,000)
        #expect(Fdlibm.cos(-1e300).isNaN)
        #expect(Fdlibm.tan(.greatestFiniteMagnitude).isNaN)
        #expect(Fdlibm.sin(.infinity).isNaN && Fdlibm.cos(.nan).isNaN)
    }

    /// Integral powers whose exact result is representable are exact (§6.4, V-6; a sample of the exhaustive C check).
    @Test func integralPowersAreExact() {
        for a in -64...64 where a != 0 {
            var exact = 1.0
            for b in 0...60 {
                if !exact.isFinite || Swift.abs(exact) >= 9007199254740992 { break }
                #expect(Fdlibm.pow(Double(a), Double(b)) == exact, "\(a)^\(b)")
                exact *= Double(a)
            }
        }
        var p = 1.0
        for b in 0...22 { #expect(Fdlibm.pow(10, Double(b)) == p); p *= 10 }
        for t in -1074...1023 { #expect(Fdlibm.pow(2, Double(t)) == Double(sign: .plus, exponent: t, significand: 1)) }
    }
}
