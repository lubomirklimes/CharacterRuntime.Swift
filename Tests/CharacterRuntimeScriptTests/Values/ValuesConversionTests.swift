// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeBasic

fileprivate func B(_ v: UInt8) -> ScriptValue { VK.B(v) }
fileprivate func I(_ v: Int16) -> ScriptValue { VK.I(v) }
fileprivate func L(_ v: Int32) -> ScriptValue { VK.L(v) }
fileprivate func S(_ v: Float) -> ScriptValue { VK.S(v) }
fileprivate func D(_ v: Double) -> ScriptValue { VK.D(v) }
fileprivate func T(_ v: String) -> ScriptValue { VK.T(v) }
fileprivate func Bool_(_ v: Bool) -> ScriptValue { VK.Bool_(v) }
fileprivate func N(_ v: ScriptValue, _ t: ScriptScalarType) throws -> ScriptValue { try ScriptConversions.toNumeric(v, t) }
fileprivate func X(_ v: ScriptValue, _ t: ScriptScalarType) throws -> ScriptValue { try ScriptConversions.explicit(v, t) }
fileprivate func same(_ e: ScriptValue, _ sourceLocation: SourceLocation = #_sourceLocation, _ a: () throws -> ScriptValue) { VK.same(e, a, sourceLocation: sourceLocation) }
fileprivate func error(_ n: Int32, _ sourceLocation: SourceLocation = #_sourceLocation, _ a: () throws -> Any) { VK.error(n, a, sourceLocation: sourceLocation) }

/// CharacterScript.md §6.2, §11.2 and the floating literals of §4.2.
@Suite("Values: conversions") struct ValuesConversionTests {
    @Test func integerTargetsUseBankersRoundingThenTheRangeCheck() {
        same(I(2)) { try N(D(2.5), .integer) }
        same(I(4)) { try N(D(3.5), .integer) }
        same(I(-2)) { try N(D(-2.5), .integer) }
        same(B(0)) { try N(D(-0.5), .byte) }
        same(B(0)) { try N(D(-0.0), .byte) }
        same(B(254)) { try N(D(254.5), .byte) }
        error(6) { try N(D(255.5), .byte) }
        error(6) { try N(D(-0.5000000000000001), .byte) }
        same(I(-32768)) { try N(D(-32768.5), .integer) }
        error(6) { try N(D(-32769.5), .integer) }
        same(I(32767)) { try N(D(32767.49999999999), .integer) }
        error(6) { try N(D(32767.5), .integer) }
        same(L(Int32.min)) { try N(D(-2147483648.5), .long) }
        error(6) { try N(D(2147483647.5), .long) }
        error(6) { try N(D(1e300), .long) }
        error(6) { try N(D(-1e300), .long) }
        error(6) { try N(D(-1.7976931348623157E308), .byte) }
        error(6) { try N(S(.greatestFiniteMagnitude), .long) }
        same(L(0)) { try N(D(Double.leastNonzeroMagnitude), .long) }
        same(I(2)) { try N(S(2.5), .integer) }
        same(B(255)) { try N(I(255), .byte) }
        error(6) { try N(I(256), .byte) }
        error(6) { try N(I(-1), .byte) }
        error(6) { try N(L(32768), .integer) }
        same(I(-32768)) { try N(L(-32768), .integer) }
        same(L(255)) { try N(B(255), .long) }
    }

    @Test func singleTargetsRoundOnceWithOverflowErrorAndSilentUnderflow() {
        same(S(16777216)) { try N(L(16777217), .single) }                 // ties to even
        same(S(16777220)) { try N(L(16777219), .single) }
        same(S(-2147483648)) { try N(L(Int32.min), .single) }
        same(S(0.1)) { try N(D(0.1), .single) }
        same(S(.greatestFiniteMagnitude)) { try N(D(3.4028235677973362e38), .single) }   // just below the midpoint to 2^128
        error(6) { try N(D(3.4028235677973366e38), .single) }             // the midpoint itself rounds to 2^128 (even)
        error(6) { try N(D(-1e39), .single) }
        same(S(0)) { try N(D(1e-50), .single) }
        same(S(-0.0)) { try N(D(-1e-50), .single) }
        same(S(.leastNonzeroMagnitude)) { try N(D(1.0e-45), .single) }    // subnormal
        same(S(0)) { try N(D(7.006492321624085e-46), .single) }           // exactly half the smallest subnormal: to even (0)
        same(S(-3)) { try N(I(-3), .single) }
    }

    @Test func doubleTargetsAreExact() {
        same(D(0.10000000149011612)) { try N(S(0.1), .double) }
        same(D(-2147483648)) { try N(L(Int32.min), .double) }
        same(D(-0.0)) { try N(S(-0.0), .double) }
        same(D(255)) { try N(B(255), .double) }
        VK.contract { try N(T("1"), .double) }
        VK.contract { try N(D(1), .string) }
    }

    @Test func explicitConversionsOfBooleansAndStrings() {
        same(I(-1)) { try X(Bool_(true), .integer) }
        same(L(0)) { try X(Bool_(false), .long) }
        error(6) { try X(Bool_(true), .byte) }
        same(B(0)) { try X(Bool_(false), .byte) }
        same(S(-1)) { try X(Bool_(true), .single) }
        same(D(-1)) { try X(Bool_(true), .double) }
        same(T("True")) { try X(Bool_(true), .string) }
        same(T("False")) { try X(Bool_(false), .string) }
        same(I(2)) { try X(T("2.5"), .integer) }
        same(I(4)) { try X(T(" 3.5\t"), .integer) }
        same(B(0)) { try X(T("-0.5"), .byte) }
        same(L(65535)) { try X(T("&HFFFF"), .long) }
        same(L(-1)) { try X(T("&HFFFFFFFF"), .long) }
        same(D(-1)) { try X(T("&HFFFFFFFF"), .double) }
        error(6) { try X(T("&HFFFFFFFF"), .byte) }
        error(13) { try X(T("abc"), .long) }
        error(13) { try X(T(""), .double) }
        error(13) { try X(T("1,5"), .double) }
        error(13) { try X(T("1 000"), .double) }
        error(13) { try X(T("True"), .integer) }
        error(13) { try X(T("\u{0661}"), .integer) }                       // Arabic-Indic digit one: not a number string
        error(6) { try X(T("1e400"), .double) }
        error(6) { try X(T("&O77777777777"), .long) }                    // 11 octal digits above 32 bits
        same(L(-1)) { try X(T("&O37777777777"), .long) }
        error(6) { try X(T("1e39"), .single) }
        same(S(0)) { try X(T("1e-50"), .single) }
        same(D(-0.0)) { try X(T("-0"), .double) }
        same(D(-0.0)) { try X(T("-1e-400"), .double) }
        // CSng of a string rounds twice (nearest Double, then nearest Single): 1 + 2^-24 + tiny → Double 1 + 2^-24 → Single 1.
        same(S(1)) { try X(T("1.0000000596046448"), .single) }
        same(S(Float(1).nextUp)) { try N(D(1.0000000596046450), .single) }
        same(T("x")) { try X(T("x"), .string) }
        same(T("-5")) { try X(I(-5), .string) }
        same(T("0.1")) { try X(S(0.1), .string) }
    }

    @Test func cBoolRules() {
        same(Bool_(true)) { try X(T("true"), .boolean) }
        same(Bool_(false)) { try X(T(" FALSE "), .boolean) }
        same(Bool_(false)) { try X(T("\tFalse\t"), .boolean) }
        same(Bool_(true)) { try X(T("TrUe"), .boolean) }
        same(Bool_(false)) { try X(T("0"), .boolean) }
        same(Bool_(false)) { try X(T("-0.0e5"), .boolean) }
        same(Bool_(true)) { try X(T("-0.5"), .boolean) }
        same(Bool_(true)) { try X(T("&H8"), .boolean) }
        error(13) { try X(T("yes"), .boolean) }
        error(13) { try X(T("Truely"), .boolean) }
        error(13) { try X(T("fal\u{17F}e"), .boolean) }                    // ASCII case only (long s is not "s")
        error(13) { try X(T("TRUE\n"), .boolean) }
        error(6) { try X(T("1e999"), .boolean) }
        same(Bool_(false)) { try X(D(-0.0), .boolean) }
        same(Bool_(true)) { try X(D(Double.leastNonzeroMagnitude), .boolean) }
        same(Bool_(true)) { try X(B(1), .boolean) }
        same(Bool_(false)) { try X(S(0), .boolean) }
        same(Bool_(true)) { try X(Bool_(true), .boolean) }
    }

    @Test(arguments: [
        ("12", 12.0), (" 12 ", 12.0), ("\t-3.5e2\t", -350.0), ("5.", 5.0), (".5", 0.5), ("+.5", 0.5), ("-.5E+1", -5.0), ("1e0", 1.0),
        ("007", 7.0), ("0.000", 0.0), ("&HFFFF", 65535.0), ("&hffff", 65535.0), ("&H7FFFFFFF", 2147483647.0), ("&H80000000", -2147483648.0),
        ("&O17", 15.0), ("&o37777777777", -1.0), ("&H0", 0.0), ("4.9406564584124654E-324", 4.9406564584124654E-324),
        ("2.4703282292062328E-324", 4.9406564584124654E-324), ("2.4703282292062327E-324", 0.0), ("1.7976931348623157E308", 1.7976931348623157E308),
        ("1.7976931348623158E308", 1.7976931348623157E308), ("0.1", 0.1), ("9007199254740993", 9007199254740992.0),
        ("9007199254740995", 9007199254740996.0), ("1e-400", 0.0), ("-0", -0.0),
    ] as [(String, Double)])
    func numberStringsAreParsedToTheNearestDouble(_ text: String, _ expected: Double) {
        let v = ScriptConversions.parseNumberString(text)
        #expect(v?.bitPattern == expected.bitPattern, "\(text)")
    }

    @Test(arguments: [
        "", " ", ".", "-", "+", "1e", "1e+", "e5", "&H", "&H123456789", "&O123456701234", "-&H1", "&HG", "&O8", "1.2.3", "1d2", "0x10",
        "1 2", "\u{0661}", "\u{FF11}", "Infinity", "NaN", "--1", "1\n", "&", "1E5.0", "1\u{00A0}", "\u{2007}1",
    ])
    func otherTextIsNotANumberString(_ text: String) {
        #expect(ScriptConversions.parseNumberString(text) == nil, "\(text)")
    }

    @Test func overflowingNumberStringsAreInfinite() {
        #expect(ScriptConversions.parseNumberString("1.7976931348623159E308") == .infinity)
        #expect(ScriptConversions.parseNumberString("-1e99999999999") == -.infinity)
        #expect(ScriptConversions.parseNumberString("0e99999999999") == 0.0)
        #expect(ScriptConversions.parseNumberString("&O40000000000") == .infinity)
    }

    @Test(arguments: [
        ("12 34abc", 1234.0), ("&HFFFF", 65535.0), ("  -1.5e3xyz", -1500.0), ("abc", 0.0), ("1.5E", 1.5), ("1.5E+", 1.5),
        ("&H123456789", 305419896.0), ("-", 0.0), ("\r\n42\t", 42.0), ("1d2", 1.0), ("", 0.0), (".5.5", 0.5), ("1 E 5", 100000.0),
        ("&H F", 15.0), ("-&H10", 0.0), ("&O78", 7.0), ("+3", 3.0), ("12,5", 12.0), ("&HFFFFFFFF", -1.0), ("\u{1F600}5", 0.0),
    ] as [(String, Double)])
    func valConvertsTheLongestNumberPrefix(_ text: String, _ expected: Double) {
        same(D(expected)) { try ScriptConversions.val(text) }
    }

    @Test func valOverflowIsError6() {
        error(6) { try ScriptConversions.val("1e999") }
        error(6) { try ScriptConversions.val("&O77777777777") }
        same(D(-0.0)) { try ScriptConversions.val("-0") }
        same(D(0.0)) { try ScriptConversions.val("1e-999") }
    }

    @Test(arguments: [
        ("1.5", 1.5), (".5", 0.5), ("2.", 2.0), ("1E3", 1000.0), ("1.5E-3", 0.0015), ("1e3", 1000.0), ("2147483648", 2147483648.0),
        ("1E308", 1E308), ("1E-400", 0.0), ("0.1", 0.1), ("123456789012345678901234567890", 1.2345678901234568E+29),
    ] as [(String, Double)])
    func floatLiteralsAreCorrectlyRounded(_ text: String, _ expected: Double) {
        #expect(ScriptFormatting.parseFloatLiteral(text)?.bitPattern == expected.bitPattern, "\(text)")
    }

    @Test(arguments: ["1E309", "1.7976931348623159E308", "+1", "-1", "&H10", "1_0", "", ".", "1E", " 1"])
    func invalidOrInfiniteFloatLiteralsAreRejected(_ text: String) {
        #expect(ScriptFormatting.parseFloatLiteral(text) == nil, "\(text)")
    }

    /// Very long texts (many digits, huge exponents) parse correctly and quickly.
    @Test func longTextsParse() {
        let many = String(repeating: "1", count: 60000)
        #expect(ScriptConversions.parseNumberString(many) == .infinity)
        #expect(ScriptConversions.parseNumberString("0." + many) == 1.0 / 9.0)
        #expect(ScriptConversions.parseNumberString(String(repeating: "0", count: 60000) + "1.5") == 1.5)
        #expect(ScriptConversions.parseNumberString("1" + String(repeating: "0", count: 300) + "e-300") == 1.0)
        #expect(ScriptConversions.parseNumberString("1e-99999999999999999999999") == 0.0)
    }

    /// Correct rounding on random decimal texts: exact decimal expansions of midpoints between adjacent doubles (checked against
    /// the exact answer: below, tie to even, above) and short random texts with subnormal and huge exponents (checked against the
    /// platform's strtod via `Double(String)`, a test reference only: it is NOT correctly rounded for very long ties, which is why
    /// the midpoint cases use the exact answer).
    @Test func parsingAgreesWithACorrectlyRoundingReferenceOnRandomTexts() {
        var rng = VKRandom(7)
        var failures = 0
        for i in 0..<20000 {
            let text: String
            let expected: Double?
            if i % 4 == 0 {
                let d = Double(bitPattern: UInt64(rng.int(1..<0x7FEFFFFFFFFFFFFF)))
                let (num, den, _) = ExactReal.toRational(d)
                let (num2, den2, _) = ExactReal.toRational(d.nextUp)
                let mid = num * den2 + num2 * den
                let midDen = (den * den2) << 1
                let k = midDen.bitLength - 1
                var digits = mid * BigUInt.powerOfTen(k) >> k              // mid · 5^k: the exact decimal digits of the midpoint
                switch rng.int(0..<3) {
                case 0: digits = digits - .one; expected = d
                case 1: expected = d.bitPattern & 1 == 0 ? d : d.nextUp
                default: digits = digits + .one; expected = d.nextUp.isFinite ? d.nextUp : .infinity
                }
                text = digits.description + "E-" + String(k)
            } else {
                var chars = (0..<rng.int(1..<30)).map { _ in Character(String(rng.int(0..<10))) }
                if rng.int(0..<2) == 0 { chars.insert(".", at: rng.int(0...chars.count)) }
                var t = String(chars)
                if t == "." { t += "5" }
                t += "E" + String(rng.int(-360..<330))
                text = t
                expected = Double(text)
            }
            let v = ScriptConversions.parseNumberString(text)
            if v == nil || expected == nil || v!.bitPattern != expected!.bitPattern {
                failures += 1
                if failures <= 3 { Issue.record("\(text): \(String(describing: v)) vs \(String(describing: expected))") }
            }
        }
        #expect(failures == 0)
    }
}
