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
fileprivate func same(_ e: ScriptValue, _ sourceLocation: SourceLocation = #_sourceLocation, _ a: () throws -> ScriptValue) { VK.same(e, a, sourceLocation: sourceLocation) }
fileprivate func error(_ n: Int32, _ sourceLocation: SourceLocation = #_sourceLocation, _ a: () throws -> Any) { VK.error(n, a, sourceLocation: sourceLocation) }
fileprivate func call(_ f: BuiltinFunction, _ a: ScriptValue...) throws -> ScriptValue { try Builtins.evaluate(f, a) }
fileprivate func str(_ f: BuiltinFunction, _ a: ScriptValue...) throws -> String { try Builtins.evaluate(f, a).stringValue ?? "<not a String>" }
fileprivate func lng(_ f: BuiltinFunction, _ a: ScriptValue...) throws -> Int32 { try Builtins.evaluate(f, a).longValue ?? Int32.min }
/// Scalar-exact string equality (Swift's `==` would accept canonically equivalent strings).
fileprivate func scalars(_ s: String) -> [UInt32] { s.unicodeScalars.map(\.value) }

/// CharacterScript.md §11.1, §11.4, §11.5.
@Suite("Values: built-ins") struct ValuesBuiltinTests {
    let smile = "\u{1F600}"

    @Test func lengthsAndSubstringsCountScalarValues() throws {
        #expect(try lng(.len, T("")) == 0)
        #expect(try lng(.len, T("a" + smile + "b")) == 3)
        #expect(try lng(.len, T("e\u{301}")) == 2)                          // one grapheme, two scalars
        #expect(try lng(.len, T("\u{1F1E8}\u{1F1FF}")) == 2)
        #expect(try str(.left, T("a" + smile + "b"), L(2)) == "a" + smile)
        #expect(try str(.left, T("abc"), L(5)) == "abc")
        #expect(try str(.left, T("abc"), L(0)) == "")
        #expect(try scalars(str(.left, T("e\u{301}x"), L(1))) == [0x65])  // splits a grapheme cluster
        error(5) { try call(.left, T("abc"), L(-1)) }
        #expect(try str(.right, T("a" + smile + "b"), L(2)) == smile + "b")
        #expect(try str(.right, T("abc"), L(10)) == "abc")
        #expect(try str(.right, T("abc"), L(0)) == "")
        #expect(try scalars(str(.right, T("e\u{301}"), L(1))) == [0x301])
        error(5) { try call(.right, T("abc"), L(-1)) }
        #expect(try str(.mid, T("a" + smile + "bc"), L(2), L(2)) == smile + "b")
        #expect(try str(.mid, T("abc"), L(2)) == "bc")
        #expect(try str(.mid, T("abc"), L(4)) == "")
        #expect(try str(.mid, T("abc"), L(2), L(0)) == "")
        #expect(try str(.mid, T("abc"), L(2), L(100)) == "bc")
        #expect(try str(.mid, T("abc"), L(Int32.max), L(Int32.max)) == "")
        #expect(try str(.mid, T("abc"), L(1), L(Int32.max)) == "abc")
        error(5) { try call(.mid, T("abc"), L(0)) }
        error(5) { try call(.mid, T("abc"), L(1), L(-1)) }
        error(5) { try call(.mid, T(""), L(0), L(1)) }
        error(5) { try call(.mid, T(""), L(Int32.min)) }
    }

    @Test func inStrAndInStrRev() throws {
        #expect(try lng(.inStr, L(1), T("abcabc"), T("c")) == 3)
        #expect(try lng(.inStr, L(4), T("abcabc"), T("c")) == 6)
        #expect(try lng(.inStr, L(1), T("abcabc"), T("C")) == 0)          // binary comparison
        #expect(try lng(.inStr, L(1), T(""), T("")) == 0)
        #expect(try lng(.inStr, L(5), T("abc"), T("")) == 0)
        #expect(try lng(.inStr, L(2), T("abc"), T("")) == 2)
        #expect(try lng(.inStr, L(Int32.max), T("abc"), T("a")) == 0)
        #expect(try lng(.inStr, L(1), T(smile + "x" + smile + "x"), T("x")) == 2)
        #expect(try lng(.inStr, L(3), T(smile + "x" + smile + "x"), T("x")) == 4)
        #expect(try lng(.inStr, L(2), T(smile + "x" + smile + "x"), T(smile)) == 3)
        #expect(try lng(.inStr, L(1), T("e\u{301}"), T("e")) == 1)        // no canonical equivalence or grapheme matching
        #expect(try lng(.inStr, L(1), T("\u{E9}"), T("e")) == 0)
        #expect(try lng(.inStr, L(1), T("aaaab"), T("aab")) == 3)
        #expect(try lng(.inStr, L(1), T("abc"), T("abcd")) == 0)
        error(5) { try call(.inStr, L(0), T("abc"), T("a")) }
        error(5) { try call(.inStr, L(0), T(""), T("a")) }
        #expect(try lng(.inStrRev, T("abcabc"), T("c"), L(-1)) == 6)
        #expect(try lng(.inStrRev, T("abcabc"), T("c"), L(5)) == 3)
        #expect(try lng(.inStrRev, T("abcabc"), T("bc"), L(2)) == 0)
        #expect(try lng(.inStrRev, T("abcabc"), T("bc"), L(3)) == 2)
        #expect(try lng(.inStrRev, T("abc"), T(""), L(-1)) == 3)
        #expect(try lng(.inStrRev, T("abc"), T(""), L(2)) == 2)
        #expect(try lng(.inStrRev, T(""), T("a"), L(-1)) == 0)
        #expect(try lng(.inStrRev, T("abc"), T("a"), L(4)) == 0)
        #expect(try lng(.inStrRev, T("aaaa"), T("aa"), L(-1)) == 3)         // overlapping candidates: the largest position
        #expect(try lng(.inStrRev, T(smile + "x" + smile + "x"), T(smile), L(-1)) == 3)
        #expect(try lng(.inStrRev, T(smile + "x" + smile + "x"), T(smile), L(2)) == 1)
        error(5) { try call(.inStrRev, T("abc"), T("a"), L(0)) }
        error(5) { try call(.inStrRev, T("abc"), T("a"), L(-2)) }
        // Adversarial inputs stay linear.
        let a = String(repeating: "a", count: 65536)
        #expect(try lng(.inStr, L(1), T(a), T(String(repeating: "a", count: 32768) + "b")) == 0)
        #expect(try lng(.inStrRev, T(a), T("b" + String(repeating: "a", count: 32768)), L(-1)) == 0)
    }

    @Test func caseMappingIsUnicodeSimpleCaseMapping() throws {
        #expect(UnicodeCaseMapping.unicodeVersion == "15.1.0")
        func up(_ s: String) throws -> [UInt32] { scalars(try str(.uCase, T(s))) }
        func low(_ s: String) throws -> [UInt32] { scalars(try str(.lCase, T(s))) }
        #expect(try up("abcSS") == scalars("ABCSS"))
        #expect(try up("abc\u{DF}") == scalars("ABC\u{DF}"))               // no simple uppercase for ß
        #expect(try low("\u{1E9E}") == [0xDF])                              // capital sharp s → ß
        #expect(try up("\u{1C5}") == [0x1C4])                               // titlecase digraph Dž
        #expect(try low("\u{1C5}") == [0x1C6])
        #expect(try up("\u{131}") == [0x49])                                // dotless i
        #expect(try low("\u{130}") == [0x69])                               // simple mapping of İ is i
        #expect(try up("i") == [0x49])                                      // never locale-dependent
        #expect(try up("\u{3C3}\u{3C2}") == [0x3A3, 0x3A3])                 // σ and final ς
        #expect(try low("\u{3A3}") == [0x3C3])                              // no final-sigma context
        #expect(try up("\u{345}") == [0x399])
        #expect(try up("\u{1F80}") == [0x1F88])
        #expect(try low("\u{1F88}") == [0x1F80])
        #expect(try up("\u{AB70}") == [0x13A0])                             // Cherokee
        #expect(try low("\u{13A0}") == [0xAB70])
        #expect(try up("\u{10D0}") == [0x1C90])                             // Georgian Mtavruli (Unicode 11)
        #expect(try low("\u{A7C0}") == [0xA7C1])                            // Unicode 14
        #expect(try up("\u{FB00}\u{149}") == [0xFB00, 0x149])              // only full (special) mappings: unchanged
        #expect(try up("\u{10428}") == [0x10400])                           // Deseret, non-BMP
        #expect(try low("\u{10400}") == [0x10428])
        #expect(try up("\u{1E922}") == [0x1E900])                           // Adlam
        #expect(try low("X" + smile + "Y1") == scalars("x" + smile + "y1"))
        #expect(try up("\u{E0}\u{E9}\u{EE}\u{F5}\u{FC}") == [0xC0, 0xC9, 0xCE, 0xD5, 0xDC])
        #expect(try low("\u{178}") == [0xFF])
        #expect(try up("\u{FF}") == [0x178])
        #expect(try up("\u{FFFF}\u{10FFFF}") == [0xFFFF, 0x10FFFF])
        #expect(try up("e\u{301}") == [0x45, 0x301])                         // no normalization
        // Every scalar maps to exactly one scalar; the table has the specified numbers of mappings.
        var upper = 0, lower = 0
        for c in UInt32(0)...0x10FFFF where !(0xD800...0xDFFF).contains(c) {
            if UnicodeCaseMapping.toUpper(c) != c { upper += 1 }
            if UnicodeCaseMapping.toLower(c) != c { lower += 1 }
        }
        // 1,450 and 1,433 mappings, minus those that map a scalar to itself (none in UnicodeData.txt).
        #expect(upper == 1450)
        #expect(lower == 1433)
    }

    @Test func trimSpaceStringAndLimits() throws {
        #expect(try str(.trim, T("  a b  ")) == "a b")
        #expect(try str(.trim, T("\ta\t")) == "\ta\t")                      // U+0020 only
        #expect(try str(.trim, T("\u{A0}a\u{3000}")) == "\u{A0}a\u{3000}")
        #expect(try str(.lTrim, T("  a  ")) == "a  ")
        #expect(try str(.rTrim, T("  a  ")) == "  a")
        #expect(try str(.trim, T("   ")) == "")
        #expect(try str(.space, L(3)) == "   ")
        #expect(try str(.space, L(0)) == "")
        #expect(try ScalarText.length(str(.space, L(65536))) == 65536)
        error(14) { try call(.space, L(65537)) }
        error(14) { try call(.space, L(Int32.max)) }
        error(5) { try call(.space, L(-1)) }
        #expect(try str(.stringOfString, L(3), T("ab")) == "aaa")
        #expect(try str(.stringOfString, L(2), T(smile + "x")) == smile + smile)
        #expect(try scalars(str(.stringOfString, L(2), T("e\u{301}"))) == [0x65, 0x65])   // the first scalar, not grapheme
        #expect(try lng(.len, T(str(.stringOfString, L(65536), T(smile)))) == 65536)
        error(14) { try call(.stringOfString, L(65537), T("a")) }
        error(5) { try call(.stringOfString, L(1), T("")) }
        error(5) { try call(.stringOfString, L(-1), T("a")) }
        error(5) { try call(.stringOfString, L(Int32.max), T("")) }       // argument checks before the length check
        #expect(try str(.stringOfCode, L(2), L(65)) == "AA")
        #expect(try str(.stringOfCode, L(2), L(0x1F600)) == smile + smile)
        #expect(try str(.stringOfCode, L(0), L(65)) == "")
        error(5) { try call(.stringOfCode, L(1), L(0xD800)) }
        error(5) { try call(.stringOfCode, L(1), L(0x110000)) }
        error(5) { try call(.stringOfCode, L(-1), L(65)) }
        error(5) { try call(.stringOfCode, L(70000), L(-1)) }
    }

    @Test func replaceFollowsVb6() throws {
        func R(_ s: String, _ f: String, _ r: String, _ start: Int32, _ count: Int32) throws -> String {
            try str(.replace, T(s), T(f), T(r), L(start), L(count))
        }
        #expect(try R("abcabc", "b", "X", 1, -1) == "aXcaXc")
        #expect(try R("abcabc", "b", "X", 3, -1) == "caXc")                // the result begins at start
        #expect(try R("abcabc", "b", "X", 1, 1) == "aXcabc")
        #expect(try R("abcabc", "", "X", 2, -1) == "bcabc")
        #expect(try R("abcabc", "b", "X", 1, 0) == "abcabc")
        #expect(try R("abc", "b", "X", 4, -1) == "")
        #expect(try R("aaa", "aa", "b", 1, -1) == "ba")                     // non-overlapping, left to right
        #expect(try R("aaaa", "aa", "b", 1, -1) == "bb")
        #expect(try R("abc", "b", smile, 1, -1) == "a" + smile + "c")
        #expect(try R(smile + "x", smile, "", 1, -1) == "x")
        #expect(try scalars(R("e\u{301}", "e", "E", 1, -1)) == [0x45, 0x301])
        error(5) { try call(.replace, T("abc"), T("b"), T("X"), L(0), L(-1)) }
        error(5) { try call(.replace, T("abc"), T("b"), T("X"), L(1), L(-2)) }
        error(5) { try call(.replace, T("abc"), T(""), T("X"), L(9), L(-2)) }
        error(14) { try call(.replace, T(String(repeating: "a", count: 40000)), T("a"), T("bb"), L(1), L(-1)) }
        #expect(try ScalarText.length(R(String(repeating: "a", count: 32768), "a", "bb", 1, -1)) == 65536)
    }

    @Test func ascAndChrUseCodePoints() throws {
        #expect(try lng(.asc, T("ABC")) == 65)
        #expect(try lng(.asc, T(smile + "a")) == 0x1F600)
        #expect(try lng(.asc, T("\0")) == 0)
        #expect(try lng(.asc, T("e\u{301}")) == 0x65)
        error(5) { try call(.asc, T("")) }
        #expect(try str(.chr, L(65)) == "A")
        #expect(try scalars(str(.chr, L(0))) == [0])
        #expect(try scalars(str(.chr, L(0x10FFFF))) == [0x10FFFF])
        #expect(try scalars(str(.chr, L(0xFFFE))) == [0xFFFE])
        error(5) { try call(.chr, L(-1)) }
        error(5) { try call(.chr, L(0xDC00)) }
        error(5) { try call(.chr, L(0x110000)) }
        error(5) { try call(.chr, L(Int32.min)) }
    }

    @Test func absSgnIntFixKeepTheirTypes() {
        error(6) { try call(.abs, I(-32768)) }
        error(6) { try call(.abs, L(Int32.min)) }
        same(I(32767)) { try call(.abs, I(-32767)) }
        same(B(5)) { try call(.abs, B(5)) }
        same(D(0.0)) { try call(.abs, D(-0.0)) }
        same(S(1.5)) { try call(.abs, S(-1.5)) }
        same(I(0)) { try call(.sgn, D(-0.0)) }
        same(I(-1)) { try call(.sgn, L(-5)) }
        same(I(1)) { try call(.sgn, S(.leastNonzeroMagnitude)) }
        same(I(0)) { try call(.sgn, B(0)) }
        same(D(-100)) { try call(.int, D(-99.8)) }
        same(D(-99)) { try call(.fix, D(-99.8)) }
        same(S(-1)) { try call(.int, S(-0.5)) }
        same(D(-0.0)) { try call(.fix, D(-0.5)) }
        same(D(-0.0)) { try call(.int, D(-0.0)) }
        same(I(5)) { try call(.int, I(5)) }
        same(L(-7)) { try call(.fix, L(-7)) }
        same(D(1e300)) { try call(.int, D(1e300)) }
        same(D(4503599627370495)) { try call(.int, D(4503599627370495.5)) }
        same(D(-1)) { try call(.int, D(-Double.leastNonzeroMagnitude)) }
    }

    @Test func roundIsExactOnTheBinaryValue() {
        same(D(2)) { try call(.round, D(2.5), L(0)) }
        same(D(4)) { try call(.round, D(3.5), L(0)) }
        same(D(-2)) { try call(.round, D(-2.5), L(0)) }
        same(D(0.12)) { try call(.round, D(0.125), L(2)) }
        same(D(2.67)) { try call(.round, D(2.675), L(2)) }                 // 2.675 is stored as 2.67499…
        same(D(1)) { try call(.round, D(1.005), L(2)) }
        same(D(0.28)) { try call(.round, D(0.285), L(2)) }
        same(D(0.3)) { try call(.round, D(0.1 + 0.2), L(15)) }
        same(D(-0.0)) { try call(.round, D(-0.4), L(0)) }                  // a zero result keeps the sign of x
        same(D(-0.0)) { try call(.round, D(-0.0), L(3)) }
        same(D(0.0)) { try call(.round, D(Double.leastNonzeroMagnitude), L(15)) }
        same(D(.greatestFiniteMagnitude)) { try call(.round, D(.greatestFiniteMagnitude), L(15)) }
        same(D(1e300)) { try call(.round, D(1e300), L(15)) }
        same(D(123456.123457)) { try call(.round, D(123456.1234567), L(6)) }
        same(I(7)) { try call(.round, I(7), L(3)) }
        same(S(2)) { try call(.round, S(2.5), L(0)) }
        same(S(0.12)) { try call(.round, S(0.125), L(2)) }
        same(S(0.1)) { try call(.round, S(0.1), L(7)) }
        same(S(.greatestFiniteMagnitude)) { try call(.round, S(.greatestFiniteMagnitude), L(15)) }
        error(5) { try call(.round, D(1), L(16)) }
        error(5) { try call(.round, D(1), L(-1)) }
        error(5) { try call(.round, L(1), L(16)) }
    }

    @Test func argumentCountsAndTypesAreContracts() {
        VK.contract { try call(.len) }
        VK.contract { try call(.mid, T("a")) }
        VK.contract { try call(.len, L(1)) }
        VK.contract { try call(.sqr, L(1)) }
        VK.contract { try call(.str, T("1")) }
    }

    // ── §11.5 ────────────────────────────────────────────────────────────────────────────────────────────────────────────────

    @Test func theGeneratorIsTheRuntimeGenerator() throws {
        let root = try VK.vectorFile("RandomVectors.json")
        let v = try #require(root["random"] as? [String: Any])
        var state: UInt64 = 0
        for expected in try #require(v["splitmix64FromZero"] as? [String]) {
            #expect(UInt64(expected) == ScriptRandom.splitMix64(&state))
        }
        let seeds = try #require(v["seeds"] as? [[String: Any]])
        #expect(seeds.count >= 2)
        for seed in seeds {
            let seedText = try #require(seed["seed"] as? String)
            let s = try #require(Int64(seedText))
            let g = ScriptRandom(seed: s)
            let st = try #require(seed["state"] as? [NSNumber]).map { $0.uint32Value }
            #expect([g.state.0, g.state.1, g.state.2, g.state.3] == st)
            let words = try #require(seed["nextUInt32"] as? [NSNumber]).map { $0.uint32Value }
            #expect(words.map { _ in g.nextUInt32() } == words)
            g.reseed(s)                                                    // Randomize seed restarts the same sequence
            for u in words { same(S(Float(u >> 8) / 16777216)) { g.nextSingle() } }
        }
    }

    /// §11.5 `Int(Rnd * n)`: the Single product never reaches n; the counterexample to "never crosses an integer boundary".
    @Test func intOfRndTimesSmallIntegers() {
        for n: Float in [1, 2, 3, 6, 7, 10, 37, 100] {
            #expect(Float(Double(Float(16777215) / 16777216) * Double(n)) < n)
        }
        same(S(5)) { try ScriptOperators.arithmetic(.multiply, S(Float(13981013) / 16777216), S(6)) }
        same(S(5.9999995)) { try ScriptOperators.arithmetic(.multiply, S(Float(16777215) / 16777216), S(6)) }
    }

    @Test func rndIsASingleInTheUnitIntervalWith24Bits() {
        let g = ScriptRandom(seed: 0)
        // seed 0: first words 3737715805, 2584255861 (Runtime.md §3)
        same(S(Float(UInt32(3737715805) >> 8) / 16777216)) { g.nextSingle() }
        same(S(Float(UInt32(2584255861) >> 8) / 16777216)) { g.nextSingle() }
        for _ in 0..<10000 {
            let r = g.nextSingle().singleValue!
            #expect(r >= 0 && r < 1)
            #expect(r == Float((Double(r) * 16777216).rounded()) / 16777216)
        }
        let a = ScriptRandom(seed: -1)
        let b = ScriptRandom(seed: 42)
        b.reseed(-1)
        for _ in 0..<100 { #expect(a.nextSingle() == b.nextSingle()) }
        let c = ScriptRandom(seed: Int64.min)
        _ = c.nextUInt32()
    }
}
