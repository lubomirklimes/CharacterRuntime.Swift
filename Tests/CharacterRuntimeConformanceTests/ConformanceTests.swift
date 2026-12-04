// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeConformance

let suiteRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("conformance")
let readRepository = ConformanceRunner.fileReader(root: suiteRoot)

/// The published digests (Conformance.md §2, §2.1, §12.1); the manifests are authoritative, these pin them.
enum Published {
    static let runtime = "1ad305cb5a4676cfa3b58072afb8309862804fb7e0681cfb0e23b1b3816e8680"
    static let runtimeFixtures = 430
    static let runtimeBaseline = "9c0f5d4dda9b8fb821fe5c079517816471fc1d15201810abf4230e733b6cb320"
    static let runtimeBaselineFixtures = 371
    static let script = "361376a2ad4a4ae4456039568ae34ff101b192b91e26e2e2839b053c9f733517"
    static let scriptFixtures = 341
    static let pack = "dd720b4b6e38f531e5e5e5098d75d337c0d7c3d2d91fe4c00488d70c8f30cfd9"
    static let packFixtures = 259
}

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
    @Test func firstDifferenceNamesThePath() {
        #expect(Canonical.firstDifference(.object(["a": .list([.int(1)])]), .object(["a": .list([.int(2)])])) == "$.a[0]: expected 1, actual 2")
        #expect(Canonical.firstDifference(.list([.int(1), .int(2)]), .list([.int(1)])) == "$[1]: missing item (expected 2); 2 expected, 1 actual")
        #expect(Canonical.firstDifference(.object([:]), .object(["x": .null])) == "$.x: unexpected member null")
        #expect(Canonical.firstDifference(.int(1), .int(1)) == nil)
    }
}

@Suite struct SuiteAndManifestTests {
    @Test func suitesByNameAndFormat() {
        #expect(ConformanceSuite.named("runtime") == .runtime && ConformanceSuite.named("script/") == .script && ConformanceSuite.named("pack") == .pack)
        #expect(ConformanceSuite.named("other") == nil)
        #expect(ConformanceSuite.of(format: "characterscript-conformance/1") == .script)
        #expect(ConformanceSuite.of(format: "characterpack-conformance/1") == .pack)
        #expect(ConformanceSuite.script.manifestPath == "script/manifest.json" && ConformanceSuite.runtime.manifestPath == "manifest.json")
        #expect(throws: ConformanceError.self) { try SuiteBaseline.groupOf("S01-x") }
        #expect(try! SuiteBaseline.groupOf("C09-x") == "C9")
    }

    @Test func theManifestsCarryThePublishedDigests() throws {
        let runtime = try ConformanceManifest.parse(try readRepository("manifest.json"))
        #expect(runtime.fixtures.count == Published.runtimeFixtures && runtime.suiteSha256 == Published.runtime)
        #expect(runtime.baselines.map(\.name) == ["runtime-1.0"])
        #expect(runtime.baselines.first?.suiteSha256 == Published.runtimeBaseline && runtime.baselines.first?.fixtures == Published.runtimeBaselineFixtures)
        let script = try ConformanceManifest.parse(try readRepository("script/manifest.json"), suite: .script)
        #expect(script.fixtures.count == Published.scriptFixtures && script.suiteSha256 == Published.script && script.baselines.isEmpty)
        #expect(script.inputFile("runtime") == "script/inputs/runtime.b64")
        let pack = try ConformanceManifest.parse(try readRepository("pack/manifest.json"), suite: .pack)
        #expect(pack.fixtures.count == Published.packFixtures && pack.suiteSha256 == Published.pack)
        // Every named input of every manifest decodes to its listed hash and length.
        for m in [runtime, script, pack] { for input in m.inputs { _ = try m.readInput(input.name, readFile: readRepository) } }
        // A manifest of another suite is refused.
        #expect(throws: ConformanceError.self) { try ConformanceManifest.parse(try readRepository("script/manifest.json"), suite: .pack) }
    }

    @Test func aChangedBaselineOrDigestInvalidatesTheManifest() throws {
        let text = String(decoding: try readRepository("manifest.json"), as: UTF8.self)
        let baseline = text.replacingOccurrences(of: Published.runtimeBaseline, with: String(repeating: "0", count: 64))
        #expect(throws: ConformanceError.self) { try ConformanceManifest.parse(Array(baseline.utf8)) }
        let digest = text.replacingOccurrences(of: Published.runtime, with: String(repeating: "0", count: 64))
        #expect(throws: ConformanceError.self) { try ConformanceManifest.parse(Array(digest.utf8)) }
    }

    @Test func aNamedInputMustHaveItsListedHash() throws {
        let script = try ConformanceManifest.parse(try readRepository("script/manifest.json"), suite: .script)
        let entry = try #require(script.input(named: "runtime"))
        let tampered = ConformanceManifest(suite: .script, fixtures: [], inputs: [ManifestInput(name: "runtime", file: entry.file, sha256: entry.sha256,
                                                                                                    length: entry.length + 1)],
                                           baselines: [], suiteSha256: SuiteResult.digest([]))
        #expect(throws: ConformanceError.self) { try tampered.readInput("runtime", readFile: readRepository) }
    }

    @Test func mutationsOutsideTheBytesAreFixtureErrors() throws {
        let bytes: [UInt8] = [1, 2, 3, 4]
        func m(_ o: [String: CValue]) -> [CValue] { [.object(o)] }
        #expect(try ConformanceRunner.mutate(bytes, m(["op": .string("set"), "offset": .int(2), "hex": .string("ffee")])) == [1, 2, 0xff, 0xee])
        #expect(try ConformanceRunner.mutate(bytes, m(["op": .string("u16"), "offset": .int(0), "value": .int(0x1234)])) == [0x34, 0x12, 3, 4])
        #expect(try ConformanceRunner.mutate(bytes, m(["op": .string("insert"), "offset": .int(4), "hex": .string("05")])) == [1, 2, 3, 4, 5])
        #expect(try ConformanceRunner.mutate(bytes, m(["op": .string("truncate"), "length": .int(1)])) == [1])
        for bad: [String: CValue] in [["op": .string("set"), "offset": .int(3), "hex": .string("ffee")], ["op": .string("u32"), "offset": .int(1), "value": .int(0)],
                                      ["op": .string("truncate"), "length": .int(5)], ["op": .string("insert"), "offset": .int(-1), "hex": .string("00")],
                                      ["op": .string("u16"), "offset": .int(Int64.max), "value": .int(0)]] {
            #expect(throws: ConformanceError.self) { try ConformanceRunner.mutate(bytes, m(bad)) }
        }
    }
}

@Suite struct RunnerTests {
    static func fixture(_ path: String) throws -> ConformanceFixture { try ConformanceFixture.parse(try readRepository(path)) }

    @Test func aChangedExpectationIsReported() throws {
        let fixture = try Self.fixture("fixtures/C09/C09-random-percent-seed-0.json")
        var input = fixture.input
        input["seed"] = .int(1)
        let changed = ConformanceFixture(id: fixture.id, group: fixture.group, kind: fixture.kind, title: fixture.title, label: fixture.label, input: input,
                                         expected: fixture.expected, expectedSha256: fixture.expectedSha256)
        let result = ConformanceRunner.run(changed, read: readRepository)
        #expect(!result.pass && result.difference != nil)
    }

    @Test func theStoredHashMustBeTheHashOfTheStoredExpectation() throws {
        let fixture = try Self.fixture("fixtures/C09/C09-random-percent-seed-0.json")
        let edited = ConformanceFixture(id: fixture.id, group: fixture.group, kind: fixture.kind, title: fixture.title, label: fixture.label,
                                        input: fixture.input, expected: .object(["edited": .bool(true)]), expectedSha256: fixture.expectedSha256)
        let result = ConformanceRunner.run(edited, readFile: readRepository, manifest: nil) { _, _, _ in .object(["edited": .bool(true)]) }
        #expect(!result.pass && result.difference == "$: expectedSha256 does not match the expected value of the fixture file")
    }

    @Test func theManifestMayNotListAnotherHash() throws {
        // A one-fixture repository in memory whose manifest lists another expected hash for a fixture that passes.
        let file = "fixtures/C09/C09-random-percent-seed-0.json"
        let fixture = try Self.fixture(file)
        let other = String(repeating: "1", count: 64)
        let manifest = CValue.object(["format": .string(ConformanceFixture.format), "inputs": .list([]),
                                      "fixtures": .list([.object(["id": .string(fixture.id), "file": .string(file), "sha256": .string(other)])]),
                                      "suiteSha256": .string(SuiteResult.digest([(fixture.id, other)]))])
        let read: (String) throws -> [UInt8] = { $0 == "manifest.json" ? Canonical.bytes(manifest) : try readRepository($0) }
        let result = try ConformanceRunner.runSuite(readFile: read)
        #expect(result.fixtures.count == 1 && result.passed == 0)
        #expect(result.fixtures.first?.difference == "$: the manifest lists another expected hash for this fixture")
    }

    @Test func unexpectedErrorsAndRunnerErrorsNeverMatch() throws {
        struct Defect: Error {}
        let fixture = try Self.fixture("script/fixtures/S01/S01-block-mismatch.json")
        #expect(fixture.suite == .script && fixture.rules.isEmpty == false)
        let thrown = ConformanceRunner.run(fixture, readFile: readRepository, manifest: nil) { _, _, _ in throw Defect() }
        #expect(!thrown.pass && thrown.actual["runnerError"] == .string("exception") && thrown.actual["exception"]?.string?.contains("Defect") == true)
        #expect(thrown.difference?.hasPrefix("$: runner error exception") == true)
        #expect(try ConformanceRunner.executeGuarded("no-such-kind", [:], named: { _ in [] }) == .object(["runnerError": .string("fixture-kind")]))
    }

    @Test func aGranularityFailureReportsTheVariantAndTheAsWrittenResult() throws {
        let fixture = try Self.fixture("script/fixtures/S01/S01-block-mismatch.json")
        let asWritten = CValue.object(["script": .null])
        let result = ConformanceRunner.run(fixture, readFile: readRepository, manifest: nil) { _, _, _ in
            throw GranularityError(result: asWritten, difference: "oracle:$.end: expected 1, actual 2")
        }
        #expect(!result.pass && result.difference == "oracle:$.end: expected 1, actual 2" && result.actual == asWritten)
        #expect(result.actualSha256 == Canonical.hash(asWritten))
    }

    @Test func theResultFilesFollowTheirSuites() throws {
        let f = FixtureResult(id: "S01-x", group: "S01", pass: true, expectedSha256: "a", actualSha256: "a", actual: .null, difference: nil)
        let script = SuiteResult(fixtures: [f], implementation: "i", platform: "p", suite: .script)
        let parsed = try Canonical.parse(Array(script.json().utf8))
        #expect(parsed["format"] == .string("characterscript-conformance-result/1") && parsed["baselines"] == nil)
        #expect(parsed["groups"] == .object(["S01": .object(["passed": .int(1), "total": .int(1)])]))
        let baseline = SuiteBaseline(name: "b", groups: ["C1"], fixtures: 1, suiteSha256: SuiteResult.digest([("C01-x", "a")]))
        let c = FixtureResult(id: "C01-x", group: "C1", pass: true, expectedSha256: "a", actualSha256: "a", actual: .null, difference: nil)
        let runtime = SuiteResult(fixtures: [c], implementation: "i", platform: "p", suite: .runtime, baselines: [baseline])
        let r = try Canonical.parse(Array(runtime.json().utf8))
        #expect(r["format"] == .string("characterruntime-conformance-result/1"))
        #expect(r["baselines"]?["b"]?["suiteSha256"] == .string(baseline.suiteSha256) && runtime.baselineResults.first?.conforms == true)
    }
}

@Suite struct GranularityTests {
    static let input: [String: CValue] = ["steps": .list([.object(["op": .string("advance")])])]
    static func result(_ events: [CValue], frames: Int64 = 0) -> CValue {
        .object(["script": .null, "executions": .list([]), "requests": .list([]), "calls": .list([]), "final": .object([:]), "end": .int(10),
                 "events": .list(events), "audio": .list([]), "frames": .list([.int(frames)]), "images": .object([:])])
    }
    static let a1 = CValue.object(["agent": .string("a"), "t": .int(1)]), b1 = CValue.object(["agent": .string("b"), "t": .int(1)])

    @Test func theVariantsMayInterleaveAgentsAndDifferInFrames() throws {
        var runs = [String]()
        let result = try ScriptGranularity.run(Self.input) { variant in
            runs.append(variant)
            return variant == "as-written" ? Self.result([Self.a1, Self.b1]) : Self.result([Self.b1, Self.a1], frames: 7)
        }
        #expect(runs == ["as-written", "step10", "step70", "oracle"])
        #expect(result == Self.result([Self.a1, Self.b1]))
    }

    @Test func aDifferentAgentSubsequenceFailsWithTheVariant() {
        do {
            _ = try ScriptGranularity.run(Self.input) { variant in
                variant == "step70" ? Self.result([Self.a1]) : Self.result([Self.a1, Self.b1])
            }
            Issue.record("no granularity error")
        } catch let e as GranularityError {
            #expect(e.difference.hasPrefix("step70:$.events.b"))
            #expect(e.result == Self.result([Self.a1, Self.b1]))
        } catch { Issue.record("\(error)") }
    }

    @Test func hostInputRunsAsWrittenOnly() throws {
        var runs = 0
        let input: [String: CValue] = ["steps": .list([.object(["op": .string("hostEvent")])])]
        _ = try ScriptGranularity.run(input) { _ in runs += 1; return Self.result([]) }
        #expect(runs == 1 && ScriptGranularity.hasHostInput(input) && !ScriptGranularity.hasHostInput(Self.input))
    }
}

@Suite struct TypedValueTests {
    @Test func typedValuesKeepTheirBits() throws {
        let cases: [CValue] = [
            .list([.string("Byte"), .int(255)]), .list([.string("Integer"), .int(-32768)]), .list([.string("Long"), .int(2_147_483_647)]),
            .list([.string("Boolean"), .bool(false)]), .list([.string("String"), .string("Ahoj, 😀")]),
            .list([.string("Single"), .string("3dcccccd")]), .list([.string("Single"), .string("80000000")]),
            .list([.string("Double"), .string("3fb999999999999a")]), .list([.string("Double"), .string("8000000000000000")]),
        ]
        for c in cases { #expect(TypedValues.toTyped(try TypedValues.fromTyped(c)) == c) }
        #expect(try TypedValues.fromTyped(.list([.string("Single"), .string("3dcccccd")])).singleValue == Float(0.1))
        #expect(try TypedValues.fromTyped(.list([.string("Double"), .string("8000000000000000")])).doubleValue?.sign == .minus)
        #expect(TypedValues.toTyped(.double(0.1)!) == .list([.string("Double"), .string("3fb999999999999a")]))
        #expect(TypedValues.toTyped(.integer(-1)) == .list([.string("Integer"), .int(-1)]))
    }

    @Test func malformedTypedValuesAreFixtureErrors() {
        let bad: [CValue] = [
            .list([.string("Byte"), .int(256)]), .list([.string("Byte"), .int(-1)]), .list([.string("Integer"), .int(32768)]),
            .list([.string("Long"), .int(2_147_483_648)]), .list([.string("Boolean"), .int(1)]), .list([.string("String"), .null]),
            .list([.string("Single"), .string("3DCCCCCD")]), .list([.string("Single"), .string("3dcccc")]), .list([.string("Single"), .string("7f800000")]),
            .list([.string("Single"), .string("7fc00000")]), .list([.string("Double"), .string("7ff0000000000000")]), .list([.string("Double"), .int(1)]),
            .list([.string("Variant"), .int(1)]), .list([.string("Long")]), .string("Long"), .list([.int(1), .int(1)]),
        ]
        for b in bad {
            #expect(throws: ConformanceError.self, "\(Canonical.serialize(b))") { try TypedValues.fromTyped(b) }
        }
    }
}

@Suite struct SharedSuiteTests {
    /// The baseline runtime-1.0 (C1–C14) is reproduced exactly: every one of its 371 per-fixture hashes is the expected one.
    @Test func theRuntimeBaselineConforms() throws {
        let result = try ConformanceRunner.runSuite(root: suiteRoot)
        #expect(result.fixtures.count == Published.runtimeFixtures)
        let baseline = try #require(result.baselineResults.first)
        for f in result.fixtures where !f.pass && baseline.baseline.groups.contains(f.group) { Issue.record("\(f.id): \(f.difference ?? "")") }
        #expect(baseline.total == Published.runtimeBaselineFixtures && baseline.passed == Published.runtimeBaselineFixtures)
        #expect(baseline.suiteSha256 == Published.runtimeBaseline && baseline.conforms)
        #expect(result.expectedSuiteSha256 == Published.runtime)
    }

    /// The whole runtime suite (C1–C17) needs the extensions R1–R3 of the runtime script session.
    @Test
    func theRuntimeSuiteConforms() throws {
        let result = try ConformanceRunner.runSuite(root: suiteRoot)
        for f in result.fixtures where !f.pass { Issue.record("\(f.id): \(f.difference ?? "")") }
        #expect(result.passed == Published.runtimeFixtures && result.suiteSha256 == Published.runtime)
    }

    /// The script and pack suites run end to end with correct counting, whatever their pass state.
    @Test(arguments: [(ConformanceSuite.script, Published.scriptFixtures, Published.script), (ConformanceSuite.pack, Published.packFixtures, Published.pack)])
    func theSuitesRunEndToEnd(suite: ConformanceSuite, count: Int, digest: String) throws {
        let result = try ConformanceRunner.runSuite(root: suiteRoot, suite: suite)
        #expect(result.fixtures.count == count && result.expectedSuiteSha256 == digest && result.suite == suite)
        #expect(result.byGroup.reduce(0) { $0 + $1.total } == count)
        let parsed = try Canonical.parse(Array(result.json().utf8))
        #expect(parsed["format"] == .string(suite.resultFormat) && parsed["total"] == .int(Int64(count)) && parsed["baselines"] == nil)
    }

    @Test
    func theScriptSuiteConforms() throws {
        let result = try ConformanceRunner.runSuite(root: suiteRoot, suite: .script)
        for f in result.fixtures where !f.pass { Issue.record("\(f.id): \(f.difference ?? "")") }
        #expect(result.passed == Published.scriptFixtures && result.suiteSha256 == Published.script)
    }

    @Test
    func thePackSuiteConforms() throws {
        let result = try ConformanceRunner.runSuite(root: suiteRoot, suite: .pack)
        for f in result.fixtures where !f.pass { Issue.record("\(f.id): \(f.difference ?? "")") }
        #expect(result.passed == Published.packFixtures && result.suiteSha256 == Published.pack)
    }
}

@Suite struct VectorTests {
    @Test func theRuntimeGeneratorReproducesTheRandomVectors() throws {
        var report = ValueVectors.Report()
        try ValueVectors.runtimeRandom(root: suiteRoot, into: &report)
        #expect(report.mismatches.isEmpty, "\(report.mismatches)")
        #expect(report.lines.count == 1)
    }

    @Test
    func theScriptGeneratorReproducesTheRandomVectors() throws {
        var report = ValueVectors.Report()
        try ValueVectors.scriptRandom(root: suiteRoot, into: &report)
        #expect(report.mismatches.isEmpty, "\(report.mismatches)")
    }

    /// Conformance.md §12.5: every vector of vectors/MathVectors.json bit for bit through Fdlibm, Builtins and `^`.
    @Test
    func theFdlibmPortReproducesTheMathVectors() throws {
        var report = ValueVectors.Report()
        try ValueVectors.math(root: suiteRoot, into: &report)
        #expect(report.mismatches.isEmpty, "\(report.mismatches)")
        #expect(report.lines.count == 14)
    }
}
