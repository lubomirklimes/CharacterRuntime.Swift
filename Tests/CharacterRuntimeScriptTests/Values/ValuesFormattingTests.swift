// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeBasic

/// CharacterScript.md §11.3 (computed exactly; never platform formatting).
@Suite("Values: formatting") struct ValuesFormattingTests {
    private func fd(_ d: Double) -> String { ScriptFormatting.toText(VK.D(d)) }
    private func fs(_ f: Float) -> String { ScriptFormatting.toText(VK.S(f)) }

    @Test(arguments: [
        (0.0, "0"), (0.5, "0.5"), (3.25, "3.25"), (0.00001, "0.00001"), (0.000012345, "0.000012345"), (0.000001, "1E-06"),
        (123456789012345.0, "123456789012345"), (1E+15, "1E+15"), (1.5E-07, "1.5E-07"), (-2.5E+100, "-2.5E+100"), (100.0, "100"),
        (1e14, "100000000000000"), (0.30000000000000004, "0.3"), (1.0 / 3, "0.333333333333333"), (2.0 / 3, "0.666666666666667"),
        (-0.5, "-0.5"), (4.9406564584124654E-324, "4.94065645841247E-324"), (1.7976931348623157E308, "1.79769313486232E+308"),
        (1e-100, "1E-100"), (1e21, "1E+21"), (1234567.0, "1234567"), (0.1, "0.1"), (0.10000000149011612, "0.100000001490116"),
        (999999999999999.9, "1E+15"), (999999999999999.4, "999999999999999"), (9.999999999999999e-6, "0.00001"),
        (100000000000002.5, "100000000000002"), (100000000000003.5, "100000000000004"), (9007199254740992.0, "9.00719925474099E+15"),
        (-123.456, "-123.456"), (1.5e300, "1.5E+300"), (2.2250738585072014E-308, "2.2250738585072E-308"),
        (12345678901234.5, "12345678901234.5"), (9.99999999999999e-6, "9.99999999999999E-06"), (-0.0, "0"),
    ] as [(Double, String)])
    func doubles(_ value: Double, _ expected: String) { #expect(fd(value) == expected) }

    @Test(arguments: [
        (Float(0), "0"), (0.1, "0.1"), (1234567, "1234567"), (12345678, "1.234568E+07"), (16777215, "1.677722E+07"),
        (16777205, "1.67772E+07"), (123456.7, "123456.7"), (3.4028235E+38, "3.402823E+38"), (.leastNonzeroMagnitude, "1.401298E-45"),
        (-1.5, "-1.5"), (0.00001, "0.00001"), (0.000001, "1E-06"), (9999999, "9999999"), (100000000, "1E+08"),
        (.leastNormalMagnitude, "1.175494E-38"), (0.3, "0.3"), (2.5, "2.5"), (1e10, "1E+10"), (-0.0, "0"),
    ] as [(Float, String)])
    func singles(_ value: Float, _ expected: String) { #expect(fs(value) == expected) }

    @Test func specificationExamples() throws {
        #expect(ScriptFormatting.toText(try ScriptConversions.toNumeric(VK.D(0.1), .single)) == "0.1")
        #expect(ScriptFormatting.toText(try ScriptConversions.toNumeric(try ScriptConversions.toNumeric(VK.D(0.1), .single), .double)) == "0.100000001490116")
        #expect(ScriptFormatting.toText(VK.I(-32768)) == "-32768")
        #expect(ScriptFormatting.toText(VK.B(255)) == "255")
        #expect(ScriptFormatting.toText(VK.L(Int32.min)) == "-2147483648")
        #expect(ScriptFormatting.toText(VK.Bool_(true)) == "True")
        #expect(ScriptFormatting.toText(VK.Bool_(false)) == "False")
        #expect(ScriptFormatting.toText(VK.T("a\"b")) == "a\"b")
    }

    /// Rule 2 agrees with the platform's exact `%e` formatting (Apple's printf is exact; a test reference only) on random values that
    /// are not exact decimal ties; the switching rule is then checked on the exponent.
    @Test func significantDigitsAgreeWithAnExactReference() {
        var rng = VKRandom(11)
        for i in 0..<20000 {
            var d = Double(bitPattern: UInt64(rng.int(1..<0x7FEFFFFFFFFFFFFF)))
            if i % 3 == 0 { d = rng.unit() * Foundation.pow(10.0, Double(rng.int(-8..<18))) }
            if d == 0 { continue }
            let (num, den, _) = ExactReal.toRational(d)
            if isTie(num, den, 15) { continue }
            let reference = String(format: "%.14e", d)                     // d.dddddddddddddde±xx
            let parts = reference.split(separator: "e")
            let mantissa = String(parts[0].replacingOccurrences(of: ".", with: "").reversed().drop(while: { $0 == "0" }).reversed())
            let refExponent = Int(parts[1])!
            let (digits, exponent) = NumberText.roundToSignificantDigits(num, den, precision: 15)
            #expect(digits == mantissa, "\(d)")
            #expect(exponent == refExponent, "\(d)")
            let text = fd(d)
            if exponent >= -5 && exponent < 15 { #expect(!text.contains("E")) }
            else { #expect(text.contains(exponent < 0 ? "E-" : "E+")) }
            #expect(Swift.abs(d - Double(text)!) <= Swift.abs(d) * 1e-14, "\(text)")
        }
        for _ in 0..<20000 {
            let f = Float(bitPattern: UInt32(rng.int(1..<0x7F7FFFFF)))
            let (num, den, _) = ExactReal.toRational(Double(f))
            if isTie(num, den, 7) { continue }
            let reference = String(format: "%.6e", Double(f))
            let parts = reference.split(separator: "e")
            let mantissa = String(parts[0].replacingOccurrences(of: ".", with: "").reversed().drop(while: { $0 == "0" }).reversed())
            let (digits, exponent) = NumberText.roundToSignificantDigits(num, den, precision: 7)
            #expect(digits == mantissa, "\(f)")
            #expect(exponent == Int(parts[1])!, "\(f)")
        }
    }

    /// A tie at P digits: the exact decimal digits are P digits followed by exactly "5".
    private func isTie(_ num: BigUInt, _ den: BigUInt, _ precision: Int) -> Bool {
        let k = den.bitLength - 1                                          // den = 2^k
        var exact = Array((num * BigUInt.powerOfTen(k) >> k).description.utf8)
        while exact.count > 1, exact.last == UInt8(ascii: "0") { exact.removeLast() }
        return exact.count == precision + 1 && exact[precision] == UInt8(ascii: "5")
    }

    @Test func strAddsTheSignPosition() throws {
        #expect(try VK.str(.str, VK.I(5)) == " 5")
        #expect(try VK.str(.str, VK.L(-5)) == "-5")
        #expect(try VK.str(.str, VK.D(-0.0)) == " 0")
        #expect(try VK.str(.str, VK.S(0.1)) == " 0.1")
        #expect(try VK.str(.str, VK.D(-1.5e-7)) == "-1.5E-07")
        #expect(try VK.str(.str, VK.B(255)) == " 255")
    }

    @Test func hexAndOctAreThe32BitTwosComplement() throws {
        #expect(try VK.str(.hex, VK.L(-1)) == "FFFFFFFF")
        #expect(try VK.str(.hex, VK.L(0)) == "0")
        #expect(try VK.str(.hex, VK.L(255)) == "FF")
        #expect(try VK.str(.hex, VK.L(Int32.min)) == "80000000")
        #expect(try VK.str(.oct, VK.L(-1)) == "37777777777")
        #expect(try VK.str(.oct, VK.L(0)) == "0")
        #expect(try VK.str(.oct, VK.L(8)) == "10")
        #expect(try VK.str(.oct, VK.L(Int32.min)) == "20000000000")
    }

    /// Formatting then parsing returns a value within the precision, and integer-valued Doubles below 10^15 round-trip exactly.
    @Test func formattingRoundTrips() {
        var rng = VKRandom(99)
        for _ in 0..<5000 {
            let n = Double(rng.int(-999_999_999_999_999...999_999_999_999_999))
            #expect(ScriptConversions.parseNumberString(fd(n)) == n)
        }
    }
}
