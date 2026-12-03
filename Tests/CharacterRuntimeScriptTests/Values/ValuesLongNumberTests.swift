// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeBasic

/// Number-string parsing is bounded in the digit count (at most 800 significant digits plus a sticky digit, NumberText.value) and
/// stays bit-identical to the exact conversion of every digit.
@Suite("Values: long number strings") struct ValuesLongNumberTests {
    /// The exact conversion of all digits (the former algorithm): `digits` (first digit non-zero) × 10^exponent.
    private func exact(_ digits: String, _ exponent: Int, negative: Bool = false) -> Double {
        let m = BigUInt(decimalDigits: Array(digits.utf8))
        return exponent >= 0
            ? ExactReal.toDouble(m * BigUInt.powerOfTen(exponent), .one, negative: negative)
            : ExactReal.toDouble(m, BigUInt.powerOfTen(-exponent), negative: negative)
    }

    private func randomDigits(_ rng: inout VKRandom, _ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count { bytes[i] = UInt8(ascii: "0") + UInt8(rng.int(0..<10)) }
        if bytes[0] == UInt8(ascii: "0") { bytes[0] = UInt8(ascii: "1") }
        return String(decoding: bytes, as: UTF8.self)
    }

    @Test func randomLongStringsMatchTheExactConversion() {
        var rng = VKRandom(20261203)
        var failures = 0
        for i in 0..<400 {
            let count = rng.int(790..<2600)
            var digits = randomDigits(&rng, count)
            // Some texts have only zeros after the 800th digit, some a single non-zero digit far beyond it.
            if i % 5 == 1 { digits = String(digits.prefix(800)) + String(repeating: "0", count: count - 800 > 0 ? count - 800 : 0) }
            if i % 5 == 2 && count > 802 { digits = String(digits.prefix(800)) + String(repeating: "0", count: count - 801) + "3" }
            let exponent = rng.int(-330 - count ..< 309 - count)
            let text = digits + "E" + String(exponent)
            let expected = exact(digits, exponent)
            let v = ScriptConversions.parseNumberString(text)
            if v?.bitPattern != expected.bitPattern { failures += 1; if failures <= 3 { Issue.record("\(text.prefix(40))… E\(exponent)") } }
        }
        #expect(failures == 0)
    }

    /// Exact midpoints between adjacent doubles (≤ 768 significant digits), padded beyond digit 800 and perturbed there: just
    /// below, exactly at and just above the tie, also for subnormals and huge values.
    @Test func midpointsPerturbedBeyondDigit800() {
        var rng = VKRandom(77)
        var failures = 0
        for i in 0..<300 {
            let d: Double
            switch i % 3 {
            case 0: d = Double(bitPattern: UInt64(rng.int(1..<0x0010000000000000)))               // subnormal
            case 1: d = Double(bitPattern: UInt64(rng.int(0x0010000000000000..<0x7FEFFFFFFFFFFFFF)))
            default: d = Double(bitPattern: UInt64(rng.int(0x3C00000000000000..<0x4400000000000000)))
            }
            let (num, den, _) = ExactReal.toRational(d)
            let (num2, den2, _) = ExactReal.toRational(d.nextUp)
            let mid = num * den2 + num2 * den
            let midDen = (den * den2) << 1
            let k = midDen.bitLength - 1
            // mid = midDigits × 10^−k exactly; without trailing zeros it has at most 768 significant digits.
            var text = Array((mid * BigUInt.powerOfTen(k) >> k).description.utf8)
            var scale = -k
            while text.count > 1, text.last == UInt8(ascii: "0") { text.removeLast(); scale += 1 }
            let digitCount = text.count
            #expect(digitCount <= 768)
            let midDigits = BigUInt(decimalDigits: text)
            let pad = 801 - digitCount + rng.int(0..<1200)                  // the perturbation lands beyond digit 800
            let padded = midDigits * BigUInt.powerOfTen(pad)
            let exponent = scale - pad
            let evenSide = d.bitPattern & 1 == 0 ? d : d.nextUp
            let cases: [(BigUInt, Double)] = [(padded - .one, d), (padded, evenSide), (padded + .one, d.nextUp.isFinite ? d.nextUp : .infinity)]
            for (digits, expected) in cases {
                let text = digits.description + "E" + String(exponent)
                let v = ScriptConversions.parseNumberString(text)
                let old = exact(digits.description, exponent)
                if v?.bitPattern != expected.bitPattern || old.bitPattern != expected.bitPattern {
                    failures += 1
                    if failures <= 3 { Issue.record("d=\(d) case digits=\(digits.description.utf8.count)") }
                }
            }
        }
        #expect(failures == 0)
    }

    /// The cost is bounded independently of the digit count: 65,000-digit strings parse in well under a millisecond (Release).
    @Test func longStringsParseInBoundedTime() throws {
        let sevens = String(repeating: "7", count: 65000)
        let texts = [
            "0." + sevens, sevens, "1" + String(repeating: "0", count: 64999) + "1", "." + sevens + "E-200",
            String(repeating: "9", count: 300) + "." + String(repeating: "9", count: 64700), sevens + "E-65200",
        ]
        #if DEBUG
        let limit = Duration.milliseconds(30)
        #else
        let limit = Duration.milliseconds(1)
        #endif
        let clock = ContinuousClock()
        for text in texts {
            var best = Duration.seconds(1000)
            for _ in 0..<20 {
                let elapsed = clock.measure {
                    _ = ScriptConversions.parseNumberString(text)
                    _ = try? ScriptConversions.val(text)
                    _ = try? ScriptConversions.explicit(.string(text), .long)
                }
                best = min(best, elapsed)
            }
            print("long number string (\(text.utf8.count) bytes): parse + Val + CLng in \(best)")
            #expect(best < limit * 3, "\(text.prefix(20))… took \(best)")
        }
        #expect(ScriptConversions.parseNumberString("0." + sevens) == 7.0 / 9.0)
        #expect(ScriptConversions.parseNumberString(sevens) == .infinity)
    }
}
