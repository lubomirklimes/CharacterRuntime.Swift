// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeConformance

let suiteRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("conformance")

@Suite struct CanonicalTests {
    @Test func checkVectorsOfTheSpecification() throws {
        #expect(Canonical.hash(.object([:])) == "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a")
        #expect(Canonical.hash(.null) == "74234e98afe7498fb5daf1f36ac2d78acc339464f950703b8c019892f982b90b")
        #expect(Canonical.hash(.list([])) == "4f53cda18c2baa0c0354bb5f9a3ecbe5ed12ab4d8e11ba873c2f11161202b945")
        let value = CValue.object(["b": .list([.int(1), .int(-2), .null, .bool(true), .bool(false)]),
                                   "a": .string("x\"y\\z\n\u{1}é−😀"), "A": .object([:]), "aa": .int(0)])
        #expect(Canonical.serialize(value) == "{\"A\":{},\"a\":\"x\\\"y\\\\z\\u000a\\u0001é−😀\",\"aa\":0,\"b\":[1,-2,null,true,false]}")
        #expect(Canonical.hash(value) == "50a61e5aa2cb3571489c8cd8cb0423626044929fe4925d001c5e708569ab0679")
    }
    @Test func sha256KnownAnswers() {
        #expect(SHA256.hex([]) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hex(Array("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SHA256.hex(Array(repeating: 0x61, count: 1_000)) == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }
    @Test func roundingRules() throws {
        #expect(try Canonical.milli(0.0016) == 2)
        #expect(try Canonical.milli(199.16666) == 199_167)
        #expect(try Canonical.round(2.4) == 2 && Canonical.round(-2.6) == -3)
        #expect(throws: ConformanceError.self) { try Canonical.round(2.5) }
        #expect(throws: ConformanceError.self) { try Canonical.round(.infinity) }
    }
    @Test func parserRefusesFractions() {
        #expect(throws: ConformanceError.self) { try Canonical.parse(Array("{\"a\": 1.5}".utf8)) }
        #expect(throws: ConformanceError.self) { try Canonical.parse(Array("{\"a\": 1, \"a\": 2}".utf8)) }
        #expect(try! Canonical.parse(Array("[1, \"\\u00e9\", null]".utf8)) == .list([.int(1), .string("é"), .null]))
    }
}

@Suite struct SharedSuiteTests {
    @Test func everyFixturePassesAndTheDigestMatches() throws {
        let result = try ConformanceRunner.runSuite(root: suiteRoot)
        for f in result.fixtures where !f.pass { Issue.record("\(f.id): \(f.difference ?? "")") }
        #expect(result.fixtures.count == 371)
        #expect(result.passed == 371)
        #expect(result.suiteSha256 == "a4a3d5af393b5b75080afd2358dee28be5d812adb16122c7ada3376acd0e7510")
        #expect(result.suiteSha256 == result.expectedSuiteSha256)
    }
    @Test func aChangedExpectationIsReported() throws {
        let bytes = [UInt8](try Data(contentsOf: suiteRoot.appendingPathComponent("fixtures/C09/C09-random-percent-seed-0.json")))
        let fixture = try ConformanceFixture.parse(bytes)
        var input = fixture.input
        input["seed"] = .int(1)
        let changed = ConformanceFixture(id: fixture.id, group: fixture.group, kind: fixture.kind, title: fixture.title, label: fixture.label, input: input,
                                         expected: fixture.expected, expectedSha256: fixture.expectedSha256)
        let result = ConformanceRunner.run(changed) { [UInt8](try Data(contentsOf: suiteRoot.appendingPathComponent($0))) }
        #expect(!result.pass && result.difference != nil)
    }
}
