// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
@testable import CharacterRuntimeBasic

fileprivate func B(_ v: UInt8) -> ScriptValue { VK.B(v) }
fileprivate func I(_ v: Int16) -> ScriptValue { VK.I(v) }
fileprivate func L(_ v: Int32) -> ScriptValue { VK.L(v) }
fileprivate func S(_ v: Float) -> ScriptValue { VK.S(v) }
fileprivate func D(_ v: Double) -> ScriptValue { VK.D(v) }
fileprivate func T(_ v: String) -> ScriptValue { VK.T(v) }
fileprivate func Bool_(_ v: Bool) -> ScriptValue { VK.Bool_(v) }
fileprivate func A(_ op: ScriptBinaryOperator, _ a: ScriptValue, _ b: ScriptValue) throws -> ScriptValue { try ScriptOperators.arithmetic(op, a, b) }
fileprivate func same(_ e: ScriptValue, _ sourceLocation: SourceLocation = #_sourceLocation, _ a: () throws -> ScriptValue) { VK.same(e, a, sourceLocation: sourceLocation) }
fileprivate func error(_ n: Int32, _ sourceLocation: SourceLocation = #_sourceLocation, _ a: () throws -> Any) { VK.error(n, a, sourceLocation: sourceLocation) }

/// CharacterScript.md §6.3–§6.6.
@Suite("Values: operators") struct ValuesOperatorTests {
    @Test func integerArithmeticIsExactAndRangeChecked() {
        same(I(32767)) { try A(.add, I(32766), I(1)) }
        error(6) { try A(.add, I(32767), I(1)) }
        error(6) { try A(.multiply, I(200), I(200)) }                    // §6.3: Integer × Integer is Integer (intermediate overflow)
        same(I(-32768)) { try A(.subtract, I(-32767), I(1)) }
        error(6) { try A(.subtract, I(-32768), I(1)) }
        same(L(Int32.max)) { try A(.add, L(Int32.max - 1), L(1)) }
        error(6) { try A(.add, L(Int32.max), L(1)) }
        error(6) { try A(.multiply, L(65536), L(32768)) }
        same(L(Int32.min)) { try A(.multiply, L(65536), L(-32768)) }
        error(6) { try A(.multiply, L(Int32.min), L(-1)) }
        error(6) { try A(.multiply, L(Int32.min), L(Int32.min)) }
        error(6) { try A(.subtract, L(Int32.min), L(Int32.max)) }
        same(B(255)) { try A(.add, B(254), B(1)) }
        error(6) { try A(.add, B(255), B(1)) }
        error(6) { try A(.subtract, B(1), B(2)) }                         // Byte arithmetic is unsigned
        same(B(0)) { try A(.subtract, B(2), B(2)) }
        error(6) { try A(.multiply, B(16), B(16)) }
    }

    @Test func integerDivisionTruncatesAndModTakesTheSignOfTheDividend() {
        same(I(3)) { try A(.integerDivide, I(7), I(2)) }
        same(I(-3)) { try A(.integerDivide, I(-7), I(2)) }
        same(I(-3)) { try A(.integerDivide, I(7), I(-2)) }
        same(I(-1)) { try A(.modulo, I(-7), I(3)) }
        same(I(1)) { try A(.modulo, I(7), I(-3)) }
        same(L(0)) { try A(.modulo, L(Int32.min), L(-1)) }
        error(6) { try A(.integerDivide, L(Int32.min), L(-1)) }
        error(6) { try A(.integerDivide, I(Int16.min), I(-1)) }
        error(11) { try A(.integerDivide, L(5), L(0)) }
        error(11) { try A(.modulo, B(5), B(0)) }
        error(11) { try A(.modulo, I(0), I(0)) }
        same(B(2)) { try A(.integerDivide, B(255), B(100)) }
        same(B(55)) { try A(.modulo, B(255), B(100)) }
        // 7.5 \ 2 = 4 and 19 Mod 6.7 = 5: the binder converts the operands with Banker's rounding first (§6.3).
        same(L(4)) { try A(.integerDivide, try ScriptConversions.toNumeric(D(7.5), .long), L(2)) }
        same(L(5)) { try A(.modulo, L(19), try ScriptConversions.toNumeric(D(6.7), .long)) }
    }

    @Test func divisionByZeroRules() {
        error(11) { try A(.divide, D(1), D(0)) }
        error(11) { try A(.divide, D(-1), D(-0.0)) }
        error(6) { try A(.divide, D(0), D(0)) }                           // 0 / 0 (VB6)
        error(6) { try A(.divide, D(-0.0), D(0)) }
        error(11) { try A(.divide, S(1), S(0)) }
        error(6) { try A(.divide, S(0), S(-0)) }
        same(D(3.5)) { try A(.divide, D(7), D(2)) }
        same(D(-0.0)) { try A(.divide, D(0), D(-5)) }
    }

    @Test func floatingResultsOverflowToErrorAndUnderflowSilently() {
        error(6) { try A(.multiply, D(1e308), D(10)) }
        error(6) { try A(.add, D(.greatestFiniteMagnitude), D(.greatestFiniteMagnitude)) }
        error(6) { try A(.divide, D(1e300), D(1e-300)) }
        error(6) { try A(.multiply, S(3e38), S(2)) }
        error(6) { try A(.divide, S(1), S(.leastNonzeroMagnitude)) }
        same(D(Double.leastNonzeroMagnitude)) { try A(.divide, D(.leastNonzeroMagnitude), D(1.5)) }   // rounds to the smallest subnormal
        same(D(0)) { try A(.multiply, D(1e-200), D(1e-200)) }
        same(D(-0.0)) { try A(.multiply, D(-1e-200), D(1e-200)) }
        same(S(0)) { try A(.multiply, S(1e-30), S(1e-30)) }
        same(S(.leastNonzeroMagnitude * 2)) { try A(.divide, S(.leastNonzeroMagnitude * 3), S(2)) }   // tie, to even
        same(D(-0.0)) { try A(.add, D(-0.0), D(-0.0)) }
        same(D(0.0)) { try A(.add, D(-0.0), D(0.0)) }
        same(D(0.30000000000000004)) { try A(.add, D(0.1), D(0.2)) }
        // The largest finite Single plus half an ulp rounds to infinity: error 6.
        error(6) { try A(.add, S(.greatestFiniteMagnitude), S(1.0141205e31)) }
        same(S(.greatestFiniteMagnitude)) { try A(.add, S(.greatestFiniteMagnitude), S(1e31)) }
    }

    /// §6.3 claim: rounding the binary64 result of + − × ÷ of two binary32 values once to binary32 gives the correctly rounded
    /// binary32 value of the exact result. Checked against exact rational arithmetic on random operands.
    @Test func singleArithmeticIsTheCorrectlyRoundedExactResult() throws {
        var rng = VKRandom(20261202)
        var checkedCount = 0
        for i in 0..<20000 {
            let a = randomSingle(&rng, i), b = randomSingle(&rng, i + 1)
            for op in [ScriptBinaryOperator.add, .subtract, .multiply, .divide] {
                if op == .divide && b == 0 { continue }
                let (an, ad, aNeg) = ExactReal.toRational(Double(a))
                let (bn, bd, bNeg) = ExactReal.toRational(Double(b))
                // Signed rationals as (magnitude, negative).
                var num: BigUInt, numNeg: Bool
                let den: BigUInt
                switch op {
                case .add, .subtract:
                    let x = an * bd, y = bn * ad
                    let yNeg = op == .add ? bNeg : !bNeg
                    if aNeg == yNeg { num = x + y; numNeg = aNeg }
                    else if x >= y { num = x - y; numNeg = aNeg } else { num = y - x; numNeg = yNeg }
                    den = ad * bd
                case .multiply: num = an * bn; numNeg = aNeg != bNeg; den = ad * bd
                default: num = an * bd; numNeg = aNeg != bNeg; den = ad * bn
                }
                if num.isZero { continue }                                // the sign of zero is IEEE's, not part of the claim
                let exact = ExactReal.toSingle(num, den, negative: numNeg)
                let viaDouble: Float
                switch op {
                case .add: viaDouble = Float(Double(a) + Double(b))
                case .subtract: viaDouble = Float(Double(a) - Double(b))
                case .multiply: viaDouble = Float(Double(a) * Double(b))
                default: viaDouble = Float(Double(a) / Double(b))
                }
                #expect(exact.bitPattern == viaDouble.bitPattern)
                if exact.isFinite { same(S(exact)) { try A(op, S(a), S(b)) } } else { error(6) { try A(op, S(a), S(b)) } }
                checkedCount += 1
            }
        }
        #expect(checkedCount > 50000)
    }

    private func randomSingle(_ rng: inout VKRandom, _ i: Int) -> Float {
        let sign: Float = rng.next() & 1 == 0 ? 1 : -1
        switch i % 5 {
        case 0: return Float(bitPattern: UInt32(truncatingIfNeeded: rng.next()) & 0x7F7FFFFF) * sign         // any finite
        case 1: return Float(bitPattern: UInt32(rng.int(0x00000001..<0x01000000))) * sign                  // tiny
        case 2: return Float(rng.int(-100000..<100000)) / Float(1 << rng.int(0..<20))
        case 3: return Float(bitPattern: 0x3F800000 + UInt32(rng.int(0..<(1 << 23))))                       // [1, 2)
        default: return Float(bitPattern: UInt32(rng.int(0x7E000000..<0x7F7FFFFF)))                        // huge
        }
    }

    @Test func powerFollowsTheSpecialCasesAndFdlibm() {
        func P(_ a: Double, _ b: Double) throws -> ScriptValue { try ScriptOperators.power(D(a), D(b)) }
        same(D(1)) { try P(0, 0) }
        same(D(1)) { try P(-5, -0.0) }
        same(D(0)) { try P(0, 3) }
        same(D(-0.0)) { try P(-0.0, 3) }                                  // fdlibm: −0 ^ odd integer = −0
        same(D(0)) { try P(-0.0, 2) }
        same(D(0)) { try P(0, 0.5) }
        error(5) { try P(0, -1) }
        error(5) { try P(-0.0, -2) }
        error(5) { try P(-8, 1.0 / 3) }
        error(5) { try P(-2, 0.5) }
        same(D(-8)) { try P(-2, 3) }
        same(D(16)) { try P(-2, 4) }
        same(D(-0.125)) { try P(-2, -3) }
        same(D(1024)) { try P(2, 10) }
        same(D(1E+15)) { try P(10, 15) }
        same(D(Double.leastNonzeroMagnitude)) { try P(2, -1074) }
        same(D(0)) { try P(2, -1076) }                                    // underflow: no error
        error(6) { try P(2, 1024) }
        error(6) { try P(-10, 309) }
        error(6) { try P(1e-300, -2) }
        same(D(Fdlibm.pow(1.5, 0.3))) { try P(1.5, 0.3) }
        same(D(3)) { try P(9, 0.5) }
    }

    @Test func negationKeepsTheTypeAndChecksTheMinimum() {
        same(I(-5)) { try ScriptOperators.negate(I(5)) }
        same(I(-32767)) { try ScriptOperators.negate(I(32767)) }
        error(6) { try ScriptOperators.negate(I(-32768)) }
        error(6) { try ScriptOperators.negate(L(Int32.min)) }
        same(L(-Int32.max)) { try ScriptOperators.negate(L(Int32.max)) }
        same(S(-0.0)) { try ScriptOperators.negate(S(0)) }
        same(D(-0.0)) { try ScriptOperators.negate(D(0)) }
        same(D(Double.leastNonzeroMagnitude)) { try ScriptOperators.negate(D(-Double.leastNonzeroMagnitude)) }
        VK.contract { try ScriptOperators.negate(B(1)) }                  // the binder widens Byte to Integer
    }

    @Test func concatenationIsLimitedTo65536Scalars() throws {
        same(T("ab")) { try ScriptOperators.concatenate(T("a"), T("b")) }
        let half = String(repeating: "x", count: 32768)
        #expect(ScalarText.length(try ScriptOperators.concatenate(T(half), T(half)).stringValue!) == 65536)
        error(14) { try ScriptOperators.concatenate(T(half), T(half + "y")) }
        // Scalars, not code units or bytes: 65,536 supplementary scalars still fit.
        let emoji = String(repeating: "\u{1F600}", count: 32768)
        #expect(try ScriptOperators.concatenate(T(emoji), T(emoji)).stringValue!.unicodeScalars.count == 65536)
        error(14) { try ScriptOperators.concatenate(T(emoji + "a"), T(emoji)) }
        // Concatenation keeps the scalars exactly (no normalization, even where Swift would see one grapheme).
        let joined = try ScriptOperators.concatenate(T("e"), T("\u{301}")).stringValue!
        #expect(Array(joined.unicodeScalars.map(\.value)) == [0x65, 0x301])
    }

    @Test func comparisonsAreExact() throws {
        func C(_ op: ScriptBinaryOperator, _ a: ScriptValue, _ b: ScriptValue) throws -> Bool { try ScriptOperators.compare(op, a, b).booleanValue! }
        #expect(try C(.equal, D(-0.0), D(0)))
        #expect(try !C(.less, D(-0.0), D(0)))
        let single01 = try ScriptConversions.toNumeric(D(0.1), .single).numericValue!
        #expect(try !C(.equal, D(single01), D(0.1)))                      // CSng(0.1) = 0.1 is False
        #expect(try C(.less, D(0.1), D(single01)))
        #expect(try C(.equal, L(16777217), D(16777217)))
        #expect(try C(.greater, D(5e-324), D(0)))
        #expect(try C(.lessOrEqual, D(-1.7976931348623157E308), D(-1.7976931348623157E308)))
        #expect(try C(.greaterOrEqual, D(2), D(1)))
        #expect(try C(.notEqual, D(1), D(2)))
        // Strings: by scalar value; a proper prefix is smaller; U+10000 > U+FFFF.
        #expect(try C(.less, T("ab"), T("abc")))
        #expect(try C(.less, T(""), T("a")))
        #expect(try C(.less, T("B"), T("a")))
        #expect(try C(.greater, T("\u{10000}"), T("\u{FFFF}")))
        #expect(try C(.greater, T("\u{10000}"), T("\u{E000}")))
        #expect(try C(.less, T(""), T("\u{1F600}")))
        #expect(try C(.equal, T("\u{1F600}x"), T("\u{1F600}x")))
        // Canonically equivalent but different scalars are different strings (Swift's String == would say equal).
        #expect(try !C(.equal, T("\u{E9}"), T("e\u{301}")))
        #expect(try C(.greater, T("\u{E9}"), T("e\u{301}")))
        #expect(try C(.equal, Bool_(true), Bool_(true)))
        #expect(try C(.notEqual, Bool_(true), Bool_(false)))
        VK.contract { try C(.less, Bool_(true), Bool_(false)) }
        VK.contract { try C(.equal, Bool_(true), L(-1)) }
    }

    @Test func logicalOperatorsAreBitwiseInTheOperandType() {
        func G(_ op: ScriptBinaryOperator, _ a: ScriptValue, _ b: ScriptValue) throws -> ScriptValue { try ScriptOperators.logical(op, a, b) }
        same(Bool_(false)) { try G(.and, Bool_(true), Bool_(false)) }
        same(Bool_(true)) { try G(.or, Bool_(true), Bool_(false)) }
        same(Bool_(true)) { try G(.xor, Bool_(true), Bool_(false)) }
        same(Bool_(false)) { try G(.eqv, Bool_(true), Bool_(false)) }
        same(Bool_(true)) { try G(.imp, Bool_(false), Bool_(false)) }
        same(Bool_(false)) { try G(.imp, Bool_(true), Bool_(false)) }
        same(B(0x0F)) { try G(.and, B(0xFF), B(0x0F)) }
        same(B(0x0F)) { try G(.eqv, B(0xFF), B(0x0F)) }                   // ~(a ^ b) within 8 bits
        same(B(0xFF)) { try G(.eqv, B(0x0F), B(0x0F)) }
        same(B(0x0F)) { try G(.imp, B(0xF0), B(0x0F)) }
        same(I(-1)) { try G(.or, I(-32768), I(32767)) }
        same(I(-6)) { try G(.eqv, I(5), I(0)) }
        same(L(Int32.min)) { try G(.and, L(Int32.min), L(-1)) }
        same(L(-1)) { try G(.imp, L(0), L(0)) }
        same(L(6)) { try G(.xor, L(5), L(3)) }
        VK.contract { try G(.and, L(1), I(1)) }
    }

    @Test func notFollowsVb6() {
        same(I(-11)) { try ScriptOperators.not(I(10)) }
        same(B(245)) { try ScriptOperators.not(B(10)) }
        same(B(0)) { try ScriptOperators.not(B(255)) }
        same(I(32767)) { try ScriptOperators.not(I(-32768)) }
        same(L(Int32.min)) { try ScriptOperators.not(L(Int32.max)) }
        same(Bool_(false)) { try ScriptOperators.not(Bool_(true)) }
    }

    @Test func operandsOfTheWrongTypeAreContractViolations() {
        VK.contract { try A(.add, I(1), L(1)) }
        VK.contract { try A(.divide, L(1), L(1)) }
        VK.contract { try A(.modulo, D(1), D(1)) }
        VK.contract { try ScriptOperators.power(L(2), D(1)) }
        VK.contract { try ScriptOperators.concatenate(T("a"), L(1)) }
        VK.contract { try ScriptOperators.not(T("a")) }
    }
}
