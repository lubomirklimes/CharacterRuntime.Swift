// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): the reference runner of CharacterRuntime.Conformance, executed natively in Swift.

import Foundation
import CharacterRuntimeAcs
import CharacterRuntimeCore

/// One conformance fixture of any suite (Conformance.md §4, §12.2); its `format` selects the suite.
public struct ConformanceFixture: Sendable {
    /// The runtime suite's fixture format.
    public static let format = ConformanceSuite.runtime.fixtureFormat
    /// The runtime suite's result file format.
    public static let resultFormat = ConformanceSuite.runtime.resultFormat
    public let id, group, kind, title, label: String
    public let rules: [String]
    public let input: [String: CValue]
    public let expected: CValue
    public let expectedSha256: String
    /// The suite the fixture's `format` names.
    public let suite: ConformanceSuite

    public init(id: String, group: String, kind: String, title: String, rules: [String] = [], label: String, input: [String: CValue],
                expected: CValue, expectedSha256: String, suite: ConformanceSuite = .runtime) {
        self.id = id; self.group = group; self.kind = kind; self.title = title; self.rules = rules; self.label = label
        self.input = input; self.expected = expected; self.expectedSha256 = expectedSha256; self.suite = suite
    }

    public static func parse(_ bytes: [UInt8]) throws -> ConformanceFixture {
        guard case .object(let o) = try Canonical.parse(bytes) else { throw ConformanceError("fixture", "A fixture is a JSON object.") }
        func text(_ key: String) throws -> String { guard let s = o[key]?.string else { throw ConformanceError("fixture", "Fixture member '\(key)' is missing.") }; return s }
        let format = try text("format")
        guard let suite = ConformanceSuite.of(format: format) else { throw ConformanceError("fixture-format", "Unsupported fixture format '\(format)'.") }
        let rules = try (o["rules"]?.list ?? []).map { r -> String in
            guard let s = r.string else { throw ConformanceError("fixture", "Fixture member 'rules' is a list of strings.") }
            return s
        }
        guard let input = o["input"]?.object else { throw ConformanceError("fixture", "Fixture member 'input' is missing.") }
        guard let expected = o["expected"] else { throw ConformanceError("fixture", "Fixture member 'expected' is missing.") }
        return ConformanceFixture(id: try text("id"), group: try text("group"), kind: try text("kind"), title: try text("title"), rules: rules,
                                  label: try text("label"), input: input, expected: expected, expectedSha256: try text("expectedSha256"), suite: suite)
    }
}

/// The outcome of one fixture.
public struct FixtureResult: Sendable {
    public let id: String
    public let group: String
    public let pass: Bool
    public let expectedSha256: String
    public let actualSha256: String
    public let actual: CValue
    /// Where the actual result first differs from the expected one (nil when it passes).
    public let difference: String?

    func failing(_ difference: String) -> FixtureResult {
        FixtureResult(id: id, group: group, pass: false, expectedSha256: expectedSha256, actualSha256: actualSha256, actual: actual, difference: difference)
    }
}

/// The digests and counts of one baseline in a run (Conformance.md §8).
public struct BaselineResult: Sendable {
    public let baseline: SuiteBaseline
    public let passed: Int
    public let total: Int
    /// The digest over the actual hashes of the baseline's fixtures that were run.
    public let suiteSha256: String
    /// The digest over their expected hashes.
    public let expectedSuiteSha256: String
    /// Every fixture of the baseline was run.
    public var complete: Bool { total == baseline.fixtures }
    /// The implementation conforms to the baseline: both digests equal the manifest's baseline digest.
    public var conforms: Bool { suiteSha256 == baseline.suiteSha256 && expectedSuiteSha256 == baseline.suiteSha256 }
}

/// The outcome of a suite: per-fixture hashes, one digest over all of them, and one per baseline of the manifest.
public struct SuiteResult: Sendable {
    public let fixtures: [FixtureResult]
    public let implementation: String
    public let platform: String
    /// The suite that was run: it names the result file's format; only the runtime suite has baselines (§12.4).
    public var suite: ConformanceSuite = .runtime
    /// The baselines of the manifest (§2.1).
    public var baselines: [SuiteBaseline] = []

    public init(fixtures: [FixtureResult], implementation: String, platform: String, suite: ConformanceSuite = .runtime, baselines: [SuiteBaseline] = []) {
        self.fixtures = fixtures; self.implementation = implementation; self.platform = platform; self.suite = suite; self.baselines = baselines
    }

    public var passed: Int { fixtures.filter { $0.pass }.count }
    public var failed: Int { fixtures.count - passed }
    /// SHA-256 over the lines "<id> <hash>\n" in ordinal id order (the suite digest form, Conformance.md §8).
    static func digest(_ lines: [(String, String)]) -> String {
        SHA256.hex(Array(lines.sorted { $0.0.utf16.lexicographicallyPrecedes($1.0.utf16) }.map { "\($0.0) \($0.1)\n" }.joined().utf8))
    }
    /// SHA-256 over the lines "<id> <actual sha256>\n" in ordinal id order.
    public var suiteSha256: String { SuiteResult.digest(fixtures.map { ($0.id, $0.actualSha256) }) }
    /// The same digest over the expected hashes.
    public var expectedSuiteSha256: String { SuiteResult.digest(fixtures.map { ($0.id, $0.expectedSha256) }) }

    /// Per group (the fixtures' `group`): passed and total, in ordinal group order.
    public var byGroup: [(group: String, passed: Int, total: Int)] {
        var map = [String: (Int, Int)]()
        for f in fixtures { let c = map[f.group] ?? (0, 0); map[f.group] = (c.0 + (f.pass ? 1 : 0), c.1 + 1) }
        return map.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }.map { ($0, map[$0]!.0, map[$0]!.1) }
    }

    /// Every baseline over the fixtures of its groups that were run.
    public var baselineResults: [BaselineResult] {
        baselines.map { b in
            let members = fixtures.filter { b.groups.contains($0.group) }
            return BaselineResult(baseline: b, passed: members.filter { $0.pass }.count, total: members.count,
                                  suiteSha256: SuiteResult.digest(members.map { ($0.id, $0.actualSha256) }),
                                  expectedSuiteSha256: SuiteResult.digest(members.map { ($0.id, $0.expectedSha256) }))
        }
    }

    /// The result file (Conformance.md §8, §12.4); `full` adds every actual result. The script and pack result files have no baselines.
    public func json(full: Bool = false) -> String {
        var groups = [String: CValue]()
        for g in byGroup { groups[g.group] = .object(["passed": .int(Int64(g.passed)), "total": .int(Int64(g.total))]) }
        let list: [CValue] = fixtures.sorted { $0.id.utf16.lexicographicallyPrecedes($1.id.utf16) }.map { f in
            var o: [String: CValue] = ["id": .string(f.id), "pass": .bool(f.pass), "sha256": .string(f.actualSha256)]
            if !f.pass { o["expectedSha256"] = .string(f.expectedSha256); o["difference"] = f.difference.map(CValue.string) ?? .null }
            if full || !f.pass { o["actual"] = f.actual }
            return .object(o)
        }
        var result: [String: CValue] = [
            "format": .string(suite.resultFormat), "implementation": .string(implementation), "platform": .string(platform),
            "total": .int(Int64(fixtures.count)), "passed": .int(Int64(passed)), "failed": .int(Int64(failed)),
            "suiteSha256": .string(suiteSha256), "expectedSuiteSha256": .string(expectedSuiteSha256), "groups": .object(groups), "fixtures": .list(list),
        ]
        if suite == .runtime {
            var b = [String: CValue]()
            for r in baselineResults {
                b[r.baseline.name] = .object(["suiteSha256": .string(r.suiteSha256), "expectedSuiteSha256": .string(r.expectedSuiteSha256),
                                              "passed": .int(Int64(r.passed)), "total": .int(Int64(r.total))])
            }
            result["baselines"] = .object(b)
        }
        return Canonical.serialize(.object(result))
    }
}

/// The Swift conformance runner: executes fixtures through the public CharacterRuntime API (and the CharacterScript and CharacterPack
/// modules) and produces canonical results. It contains no behavior of its own; it only drives the implementation and writes down what
/// it observes.
public enum ConformanceRunner {
    public static let implementationName = "CharacterRuntime.Swift"
    public static var platformDescription: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        #if os(iOS)
        let os = "iOS"
        #else
        let os = "macOS"
        #endif
        return "Swift on \(os) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) \(arch)"
    }

    /// Reads files of the repository at `root` by their path relative to it.
    public static func fileReader(root: URL) -> (String) throws -> [UInt8] {
        { path in [UInt8](try Data(contentsOf: root.appendingPathComponent(path))) }
    }

    /// Runs every fixture of `suite` in the conformance repository at `root` (its manifest: `manifest.json`, `script/manifest.json` or
    /// `pack/manifest.json`), optionally only those whose id passes `filter`.
    public static func runSuite(root: URL, suite: ConformanceSuite = .runtime, filter: ((String) -> Bool)? = nil) throws -> SuiteResult {
        try runSuite(readFile: fileReader(root: root), suite: suite, filter: filter)
    }

    /// Runs a suite; `readFile` reads a file by its path relative to the repository root.
    public static func runSuite(readFile: @escaping (String) throws -> [UInt8], suite: ConformanceSuite = .runtime,
                                filter: ((String) -> Bool)? = nil) throws -> SuiteResult {
        let manifest = try ConformanceManifest.parse(try readFile(suite.manifestPath), suite: suite)
        var results = [FixtureResult]()
        for entry in manifest.fixtures {
            if let filter, !filter(entry.id) { continue }
            let fixture = try ConformanceFixture.parse(try readFile(entry.file))
            if fixture.suite != suite { throw ConformanceError("fixture-format", "\(entry.file) is not a fixture of the \(suite.name) suite.") }
            if fixture.id != entry.id { throw ConformanceError("manifest", "\(entry.file) has the id '\(fixture.id)', the manifest lists '\(entry.id)'.") }
            var result = run(fixture, readFile: readFile, manifest: manifest)
            if result.pass && fixture.expectedSha256 != entry.sha256 { result = result.failing("$: the manifest lists another expected hash for this fixture") }
            results.append(result)
        }
        return SuiteResult(fixtures: results, implementation: implementationName, platform: platformDescription, suite: suite, baselines: manifest.baselines)
    }

    /// Runs one fixture and compares its canonical result with the expected one. Named inputs are read from the files `manifest` lists
    /// (Conformance.md §12.1), or from `inputs/<name>.b64` without a manifest; `read` reads a file by its path relative to the
    /// repository root.
    public static func run(_ fixture: ConformanceFixture, manifest: ConformanceManifest? = nil, read: @escaping (String) throws -> [UInt8]) -> FixtureResult {
        run(fixture, readFile: read, manifest: manifest)
    }

    /// `executor` is the guarded execution (replaceable in the runner's own tests).
    static func run(_ fixture: ConformanceFixture, readFile: @escaping (String) throws -> [UInt8], manifest: ConformanceManifest?,
                    executor: (String, [String: CValue], @escaping (String) throws -> [UInt8]) throws -> CValue = { try executeGuarded($0, $1, named: $2) }) -> FixtureResult {
        let named: (String) throws -> [UInt8] = manifest.map { m in { name in try m.readInput(name, readFile: readFile) } }
            ?? { name in try FixtureInputs.base64(String(decoding: try readFile(FixtureInputs.pathOf(name)), as: UTF8.self)) }
        var actual: CValue
        var granularity: String?
        // A script-run fixture that fails the four-granularity rule fails with "<variant>:<path>" (Conformance.md §12.4, §13.6).
        do { actual = try executor(fixture.kind, fixture.input, named) }
        catch let g as GranularityError { actual = g.result; granularity = g.difference }
        catch { actual = exceptionResult(error) }
        let hash = Canonical.hash(actual)
        var difference = granularity ?? Canonical.firstDifference(fixture.expected, actual)
        // A runner error never matches; name it instead of the first member it lacks.
        if granularity == nil, difference != nil, let code = actual["runnerError"]?.string, fixture.expected["runnerError"] == nil {
            difference = "$: runner error \(code)" + (actual["exception"]?.string.map { " (\($0))" } ?? "")
        }
        // The stored hash must be the hash of the stored expected value: a fixture edited by hand without its hash is reported.
        if difference == nil && Canonical.hash(fixture.expected) != fixture.expectedSha256 { difference = "$: expectedSha256 does not match the expected value of the fixture file" }
        return FixtureResult(id: fixture.id, group: fixture.group, pass: difference == nil, expectedSha256: fixture.expectedSha256, actualSha256: hash,
                             actual: actual, difference: difference)
    }

    /// Executes a fixture input and never fails except by the four-granularity rule: a runner error is `{"runnerError": code}`
    /// (Conformance.md §7) and an unexpected error of the implementation is reported as
    /// `{"runnerError": "exception", "exception": "<type>: <message>"}` — a defect that never matches an expectation. Only a
    /// `GranularityError` is thrown (it carries the as-written result).
    public static func executeGuarded(_ kind: String, _ input: [String: CValue], named: @escaping (String) throws -> [UInt8]) throws -> CValue {
        do { return try execute(kind, input, character: named) }
        catch let e as ConformanceError { return .object(["runnerError": .string(e.code)]) }
        catch let g as GranularityError { throw g }
        catch { return exceptionResult(error) }
    }

    static func exceptionResult(_ error: Error) -> CValue {
        .object(["runnerError": .string("exception"), "exception": .string("\(String(reflecting: type(of: error))): \(error)")])
    }

    /// Executes one fixture input. Expected failures are results (`{"error": code}`), never thrown; a `ConformanceError` means the fixture
    /// itself is unusable.
    public static func execute(_ kind: String, _ input: [String: CValue], character: @escaping (String) throws -> [UInt8]) throws -> CValue {
        // The script and pack kinds map their implementations' own outcomes (diagnostics, refusals, pack error codes) themselves; an
        // error that escapes them is a defect and is never folded into an expected error code.
        if ScriptKinds.handles(kind) { return try ScriptKinds.execute(kind, input, named: character) }
        if PackKinds.handles(kind) { return try PackKinds.execute(kind, input, named: character) }
        do {
            switch kind {
            case "parse": return try CharacterDescription.describe(try open(input, character))
            case "lz": return try lz(input)
            case "image": return try image(input, character)
            case "frame": return try frame(input, character)
            case "mouth": return try mouth(input, character)
            case "audio": return try audio(input, character)
            case "random": return try randomDraws(input)
            case "script": return try ScriptSession(input: input, character: character).run()
            default: throw ConformanceError("fixture-kind", "Unknown fixture kind: " + kind)
            }
        } catch let e as ConformanceError { throw e }
        catch {
            if let code = errorCode(error) { return .object(["error": .string(code)]) }
            throw error
        }
    }

    /// The canonical error code of a runtime error (Conformance.md §7), or nil for anything else.
    public static func errorCode(_ error: Error) -> String? {
        switch error {
        case let f as AcsFormatError: return f.code
        case is UnsupportedError: return "not-supported"
        case is InvalidArgumentError: return "invalid-argument"
        default: return nil
        }
    }

    // MARK: Inputs

    static func base64(_ text: String) throws -> [UInt8] { try FixtureInputs.base64(text) }
    static func hexBytes(_ text: String) throws -> [UInt8] {
        let u = Array(text.utf8)
        guard u.count % 2 == 0 else { throw ConformanceError("fixture", "Invalid hex.") }
        return try stride(from: 0, to: u.count, by: 2).map { i in
            guard let b = UInt8(String(decoding: u[i..<(i + 2)], as: UTF8.self), radix: 16) else { throw ConformanceError("fixture", "Invalid hex.") }
            return b
        }
    }
    static func bytes(_ input: [String: CValue], _ character: (String) throws -> [UInt8]) throws -> [UInt8] {
        var bytes: [UInt8]
        if let name = input["character"]?.string {
            bytes = try character(name)
            if let sha = input["characterSha256"]?.string, SHA256.hex(bytes) != sha { throw ConformanceError("input-hash", "Input '\(name)' does not have the SHA-256 the fixture names.") }
        } else if let inline = input["bytes"]?.string { bytes = try base64(inline) }
        else { throw ConformanceError("fixture", "The fixture names no input.") }
        return try mutate(bytes, input["mutations"]?.list)
    }
    /// Applies the mutation list of a malformed-input fixture, in order (Conformance.md §4). A mutation outside the bytes is a fixture
    /// error (never a trap).
    package static func mutate(_ source: [UInt8], _ mutations: [CValue]?) throws -> [UInt8] {
        guard let mutations else { return source }
        var bytes = source
        func range(_ offset: Int64, _ count: Int, insert: Bool = false) throws -> Int {
            guard offset >= 0, offset <= Int64(bytes.count), Int64(count) <= Int64(bytes.count) - offset || (insert && count == 0) else {
                throw ConformanceError("fixture", "A mutation lies outside the input bytes.")
            }
            return Int(offset)
        }
        for m in mutations {
            let op = try In.text(m, "op"); let rawOffset = In.int(m, "offset", 0)
            switch op {
            case "truncate": let length = try range(try In.int(m, "length"), 0); bytes.removeSubrange(length...)
            case "set": let v = try hexBytes(try In.text(m, "hex")); let o = try range(rawOffset, v.count); bytes.replaceSubrange(o..<(o + v.count), with: v)
            case "u16": let v = try In.int(m, "value"); let o = try range(rawOffset, 2); bytes[o] = UInt8(truncatingIfNeeded: v); bytes[o + 1] = UInt8(truncatingIfNeeded: v >> 8)
            case "u32": let v = try In.int(m, "value"); let o = try range(rawOffset, 4); for i in 0..<4 { bytes[o + i] = UInt8(truncatingIfNeeded: v >> (8 * Int64(i))) }
            case "append": bytes.append(contentsOf: try hexBytes(try In.text(m, "hex")))
            case "insert": let v = try hexBytes(try In.text(m, "hex")); bytes.insert(contentsOf: v, at: try range(rawOffset, 0, insert: true))
            default: throw ConformanceError("fixture", "Unknown mutation: " + op)
            }
        }
        return bytes
    }
    static func open(_ input: [String: CValue], _ character: (String) throws -> [UInt8]) throws -> CharacterSource {
        try CharacterFile.open(try bytes(input, character), sourceName: "fixture")
    }

    // MARK: Kinds

    static func lz(_ input: [String: CValue]) throws -> CValue {
        let stream = try base64(try In.text(.object(input), "stream"))
        let output = try ImageCompression.decode(stream, targetSize: Int(try In.int(.object(input), "size")), requireCompleteStream: In.flag(.object(input), "complete"))
        return .object(["length": .int(Int64(output.count)), "sha256": .string(SHA256.hex(output))])
    }
    static func image(_ input: [String: CValue], _ character: (String) throws -> [UInt8]) throws -> CValue {
        let document = try open(input, character).document
        let index = UInt32(truncatingIfNeeded: try In.int(.object(input), "image"))
        let indexed = try document.decodeIndexedImage(index)
        let rgba = try document.decodeImage(index)
        return .object(["width": .int(Int64(indexed.width)), "height": .int(Int64(indexed.height)), "indices": .string(SHA256.hex(indexed.visibleIndices())),
                        "rgba": .string(SHA256.hex(rgba.pixels))])
    }
    static func frameOf(_ c: Character, _ input: [String: CValue]) throws -> (Int, Int) {
        let name = try In.text(.object(input), "animation")
        guard let a = c.animations.firstIndex(where: { OrdinalText.equalsIgnoringCase($0.name, name) }) else { throw AcsFormatError("animation-index", "Missing animation.") }
        let f = Int(try In.int(.object(input), "frame"))
        if f < 0 || f >= c.animations[a].frames.count { throw AcsFormatError("frame-index", "Missing frame.") }
        return (a, f)
    }
    static func frame(_ input: [String: CValue], _ character: (String) throws -> [UInt8]) throws -> CValue {
        let source = try open(input, character)
        let (a, f) = try frameOf(source.character, input)
        let bitmap = try CharacterResources(source: source).composeFrame(a, f)
        return .object(["width": .int(Int64(bitmap.width)), "height": .int(Int64(bitmap.height)), "rgba": .string(SHA256.hex(bitmap.pixels))])
    }
    static func mouth(_ input: [String: CValue], _ character: (String) throws -> [UInt8]) throws -> CValue {
        let source = try open(input, character)
        let (a, f) = try frameOf(source.character, input)
        let shape = Int(try In.int(.object(input), "shape"))
        let frame = source.character.animations[a].frames[f]
        let check = MouthEligibility.check(try MouthOverlayRecord.read(frame.mouthOverlayBytes), shape: shape, layerCount: frame.layers.count,
                                           imageCount: source.character.images.count)
        if let refusal = check.refusal { return .object(["refusal": .string(refusal)]) }
        let bitmap = try CharacterResources(source: source).composeMouthFrame(a, f, MouthShape(rawValue: shape)!)
        let r = check.record!
        return .object(["width": .int(Int64(bitmap.width)), "height": .int(Int64(bitmap.height)), "rgba": .string(SHA256.hex(bitmap.pixels)),
                        "replace": .bool(r.replaceFlag == 1), "image": .int(Int64(r.imageIndex)), "x": .int(Int64(r.x)), "y": .int(Int64(r.y))])
    }
    static func audio(_ input: [String: CValue], _ character: (String) throws -> [UInt8]) throws -> CValue {
        let wave: WaveAudio
        if let inline = input["wave"]?.string { wave = try WaveAudio.read(try base64(inline)) }
        else {
            let source = try open(input, character); let index = Int(try In.int(.object(input), "sound"))
            if index < 0 || index >= source.character.sounds.count { throw AcsFormatError("sound-index", "Missing sound.") }
            wave = try source.readSound(index)
        }
        return try Pcm.describe(wave)
    }
    static func randomDraws(_ input: [String: CValue]) throws -> CValue {
        let random = AgentRandom(seed: try In.int(.object(input), "seed"))
        let s = random.state
        var values = [CValue]()
        for draw in try In.list(.object(input), "draws") {
            guard let bound = draw.int else { throw ConformanceError("fixture", "A draw is an integer bound.") }
            values.append(.int(bound == 0 ? Int64(random.nextUInt32()) : Int64(random.nextInt(Int(bound)))))
        }
        return .object(["state": .list([.int(Int64(s.0)), .int(Int64(s.1)), .int(Int64(s.2)), .int(Int64(s.3))]), "values": .list(values)])
    }
}

/// Typed access to fixture input members.
enum In {
    static func text(_ o: CValue, _ key: String) throws -> String {
        guard let s = o[key]?.string else { throw ConformanceError("fixture", "Input member '\(key)' (text) is missing.") }
        return s
    }
    static func textOrNil(_ o: CValue, _ key: String) -> String? { o[key]?.string }
    static func int(_ o: CValue, _ key: String) throws -> Int64 {
        guard let n = o[key]?.int else { throw ConformanceError("fixture", "Input member '\(key)' (integer) is missing.") }
        return n
    }
    static func int(_ o: CValue, _ key: String, _ fallback: Int64) -> Int64 { o[key]?.int ?? fallback }
    static func flag(_ o: CValue, _ key: String, _ fallback: Bool = false) -> Bool { o[key]?.bool ?? fallback }
    static func flagOrNil(_ o: CValue, _ key: String) -> Bool? { o[key]?.bool }
    static func list(_ o: CValue, _ key: String) throws -> [CValue] {
        guard let l = o[key]?.list else { throw ConformanceError("fixture", "Input member '\(key)' (list) is missing.") }
        return l
    }
    static func listOrEmpty(_ o: CValue, _ key: String) -> [CValue] { o[key]?.list ?? [] }
    static func map(_ o: CValue, _ key: String) -> [String: CValue]? { o[key]?.object }
    /// Refuses input members the kind does not define (a fixture error, Conformance.md §12.2).
    static func members(_ input: [String: CValue], _ kind: String, _ allowed: String...) throws {
        for key in input.keys where !allowed.contains(key) { throw ConformanceError("fixture", "'\(key)' is not an input member of \(kind).") }
    }
}

/// The portable description of decoded audio (Conformance.md §5.5).
enum Pcm {
    static func describe(_ wave: WaveAudio) throws -> CValue {
        if wave.playableFormat != .pcmWave {
            return .object(["codec": .int(Int64(wave.sourceCodec)), "sampleRate": .int(Int64(wave.sampleRate)), "channels": .int(Int64(wave.channels)),
                            "frames": .int(try Canonical.round(wave.durationMs * Double(wave.sampleRate) / 1000)), "pcm16": .null])
        }
        guard let samples = wave.pcm16Samples() else { throw ConformanceError("audio", "The playable PCM has no data chunk.") }
        return .object(["codec": .int(Int64(wave.sourceCodec)), "sampleRate": .int(Int64(wave.sampleRate)), "channels": .int(Int64(wave.channels)),
                        "frames": .int(Int64(samples.count / 2 / wave.channels)), "pcm16": .string(SHA256.hex(samples))])
    }
    static func hash(_ wave: WaveAudio) -> CValue { wave.pcm16Samples().map { .string(SHA256.hex($0)) } ?? .null }
}

/// The canonical description of a parsed character (fixture kind `parse`, Conformance.md §5.1).
enum CharacterDescription {
    static func describe(_ source: CharacterSource) throws -> CValue {
        let c = source.character
        let tts = CharacterMetadataCodec.tts(c), balloon = CharacterMetadataCodec.balloon(c)
        var paletteBytes = [UInt8]()
        for w in c.palette { for i in 0..<4 { paletteBytes.append(UInt8(truncatingIfNeeded: w >> (8 * UInt32(i)))) } }
        func i(_ v: some BinaryInteger) -> CValue { .int(Int64(v)) }
        let states: [CValue] = c.states.sorted { $0.name.utf16.lexicographicallyPrecedes($1.name.utf16) }.map {
            .object(["name": .string($0.name), "animations": .list($0.animations.map(CValue.string))])
        }
        let animations: [CValue] = try c.animations.map { a in
            .object(["name": .string(a.name), "storedName": .string(a.storedName), "returnType": i(a.returnType), "returnName": .string(a.returnName),
                     "trailingBytes": i(a.uninterpretedTrailingBytes), "frames": .list(try a.frames.map(frame))])
        }
        var ttsValue = CValue.null
        if let t = tts.value {
            let voice: CValue = t.voice.map { v in .object(["language": i(v.language), "languageText": .string(v.languageText), "gender": i(v.gender),
                                                            "age": i(v.age), "style": .string(v.style)]) } ?? .null
            ttsValue = .object(["engine": .string(t.engine.description), "mode": .string(t.mode.description), "speed": i(t.speed), "pitch": i(t.pitch), "voice": voice])
        }
        var balloonValue = CValue.null
        if let b = balloon.value {
            balloonValue = .object(["lines": i(b.lines), "charsPerLine": i(b.charsPerLine), "foreColor": i(b.foreColor), "backColor": i(b.backColor),
                                    "borderColor": i(b.borderColor), "fontName": .string(b.fontName), "fontHeight": i(b.fontHeight), "fontWeight": i(b.fontWeight),
                                    "unknownWord1": i(b.unknownWord1), "unknownWord2": i(b.unknownWord2)])
        }
        return .object([
            "format": .string(source.format == .acs15 ? "acs15" : "acs2"),
            "version": .list([i(c.major), i(c.minor)]),
            "guid": .string(c.id.description),
            "width": i(c.width), "height": i(c.height), "transparentIndex": i(c.transparentIndex), "style": i(c.style), "headerWord": i(c.unknownHeader),
            "names": .list(c.names.map { .object(["language": i($0.language), "name": .string($0.name), "description": .string($0.description),
                                                  "extra": .string($0.extraDescription)]) }),
            "palette": .object(["count": i(c.palette.count), "sha256": .string(SHA256.hex(paletteBytes))]),
            "states": .list(states),
            "animations": .list(animations),
            "imageCount": i(c.images.count), "soundCount": i(c.sounds.count),
            "tts": ttsValue, "ttsMalformed": .bool(tts.problem != nil),
            "balloon": balloonValue, "balloonMalformed": .bool(balloon.problem != nil),
            "retained": .list(c.retainedBlocks.map { .object(["kind": .string($0.kind), "length": i($0.bytes.count), "sha256": .string(SHA256.hex($0.bytes))]) }),
            "unavailable": .list(source.unavailableAnimations.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }.map(CValue.string)),
        ])
    }
    static func frame(_ f: Frame) throws -> CValue {
        let mouths = try MouthOverlayRecord.read(f.mouthOverlayBytes)
        return .object([
            "ms": .int(Int64(f.durationTicks) * 10), "sound": .int(Int64(f.sound)), "exit": .int(Int64(f.exitFrame)),
            "layers": .list(f.layers.map { .list([.int(Int64($0.image)), .int(Int64($0.x)), .int(Int64($0.y))]) }),
            "branches": .list(f.branches.map { .list([.int(Int64($0 & 0xffff)), .int(Int64($0 >> 16))]) }),
            "mouths": .list(mouths.map { m in .list([.int(Int64(m.type)), .int(Int64(m.replaceFlag)), .int(Int64(m.imageIndex)), .int(Int64(m.x)), .int(Int64(m.y)),
                                                     .int(Int64(m.unknownX)), .int(Int64(m.unknownY))]) }),
        ])
    }
}
