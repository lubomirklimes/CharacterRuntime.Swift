// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): the reference runner of CharacterRuntime.Conformance, executed natively in Swift.

import Foundation
import CharacterRuntimeAcs
import CharacterRuntimeCore

/// One conformance fixture.
public struct ConformanceFixture: Sendable {
    public static let format = "characterruntime-conformance/1"
    public static let resultFormat = "characterruntime-conformance-result/1"
    public let id, group, kind, title, label: String
    public let input: [String: CValue]
    public let expected: CValue
    public let expectedSha256: String

    public static func parse(_ bytes: [UInt8]) throws -> ConformanceFixture {
        guard case .object(let o) = try Canonical.parse(bytes) else { throw ConformanceError("fixture", "A fixture is a JSON object.") }
        func text(_ key: String) throws -> String { guard let s = o[key]?.string else { throw ConformanceError("fixture", "Fixture member '\(key)' is missing.") }; return s }
        if try text("format") != format { throw ConformanceError("fixture-format", "Unsupported fixture format.") }
        guard let input = o["input"]?.object else { throw ConformanceError("fixture", "Fixture member 'input' is missing.") }
        guard let expected = o["expected"] else { throw ConformanceError("fixture", "Fixture member 'expected' is missing.") }
        return ConformanceFixture(id: try text("id"), group: try text("group"), kind: try text("kind"), title: try text("title"), label: try text("label"),
                                  input: input, expected: expected, expectedSha256: try text("expectedSha256"))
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
    public let difference: String?
}

/// The outcome of a suite: per-fixture hashes and the digest over all of them.
public struct SuiteResult: Sendable {
    public let fixtures: [FixtureResult]
    public let implementation: String
    public let platform: String
    public var passed: Int { fixtures.filter { $0.pass }.count }
    public var failed: Int { fixtures.count - passed }
    static func digest(_ lines: [(String, String)]) -> String {
        SHA256.hex(Array(lines.sorted { $0.0.utf16.lexicographicallyPrecedes($1.0.utf16) }.map { "\($0.0) \($0.1)\n" }.joined().utf8))
    }
    /// SHA-256 over the lines "<id> <actual sha256>\n" in ordinal id order.
    public var suiteSha256: String { SuiteResult.digest(fixtures.map { ($0.id, $0.actualSha256) }) }
    /// The same digest over the expected hashes.
    public var expectedSuiteSha256: String { SuiteResult.digest(fixtures.map { ($0.id, $0.expectedSha256) }) }

    /// The result file (Conformance.md §8).
    public func json(full: Bool = false) -> String {
        var groups = [String: CValue]()
        for f in fixtures {
            let p = groups[f.group]?["passed"]?.int ?? 0, t = groups[f.group]?["total"]?.int ?? 0
            groups[f.group] = .object(["passed": .int(p + (f.pass ? 1 : 0)), "total": .int(t + 1)])
        }
        let list: [CValue] = fixtures.sorted { $0.id.utf16.lexicographicallyPrecedes($1.id.utf16) }.map { f in
            var o: [String: CValue] = ["id": .string(f.id), "pass": .bool(f.pass), "sha256": .string(f.actualSha256)]
            if !f.pass { o["expectedSha256"] = .string(f.expectedSha256); o["difference"] = f.difference.map(CValue.string) ?? .null }
            if full || !f.pass { o["actual"] = f.actual }
            return .object(o)
        }
        return Canonical.serialize(.object([
            "format": .string(ConformanceFixture.resultFormat), "implementation": .string(implementation), "platform": .string(platform),
            "total": .int(Int64(fixtures.count)), "passed": .int(Int64(passed)), "failed": .int(Int64(failed)),
            "suiteSha256": .string(suiteSha256), "expectedSuiteSha256": .string(expectedSuiteSha256), "groups": .object(groups), "fixtures": .list(list),
        ]))
    }
}

/// The committed fixture set (`manifest.json`).
public struct ConformanceManifest: Sendable {
    public let fixtures: [(id: String, file: String, sha256: String)]
    public let suiteSha256: String
    public static func parse(_ bytes: [UInt8]) throws -> ConformanceManifest {
        guard case .object(let o) = try Canonical.parse(bytes), o["format"]?.string == ConformanceFixture.format, let list = o["fixtures"]?.list else {
            throw ConformanceError("manifest", "Not a conformance manifest.")
        }
        let fixtures = try list.map { v -> (id: String, file: String, sha256: String) in
            guard let id = v["id"]?.string, let file = v["file"]?.string, let sha = v["sha256"]?.string else { throw ConformanceError("manifest", "Malformed fixture entry.") }
            return (id, file, sha)
        }
        let suite = SuiteResult.digest(fixtures.map { ($0.id, $0.sha256) })
        if o["suiteSha256"]?.string != suite { throw ConformanceError("manifest", "The manifest's suiteSha256 does not match its fixture list.") }
        return ConformanceManifest(fixtures: fixtures, suiteSha256: suite)
    }
}

/// The Swift conformance runner: executes fixtures through the public CharacterRuntime API and produces canonical results. It contains no
/// behavior of its own; it only drives the runtime and writes down what it observes.
public enum ConformanceRunner {
    public static let implementationName = "CharacterRuntime.Swift"
    public static var platformDescription: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return "Swift \(ProcessInfo.processInfo.operatingSystemVersionString) \(v.majorVersion).\(v.minorVersion) \(arch)"
    }

    /// Runs every fixture of the set at `root` (its `manifest.json`), optionally only those whose id passes `filter`.
    public static func runSuite(root: URL, filter: ((String) -> Bool)? = nil) throws -> SuiteResult {
        func read(_ path: String) throws -> [UInt8] { [UInt8](try Data(contentsOf: root.appendingPathComponent(path))) }
        let manifest = try ConformanceManifest.parse(try read("manifest.json"))
        var results = [FixtureResult]()
        for entry in manifest.fixtures {
            if let filter, !filter(entry.id) { continue }
            let fixture = try ConformanceFixture.parse(try read(entry.file))
            var result = run(fixture, read: read)
            if result.pass && fixture.expectedSha256 != entry.sha256 {
                result = FixtureResult(id: result.id, group: result.group, pass: false, expectedSha256: result.expectedSha256, actualSha256: result.actualSha256,
                                       actual: result.actual, difference: "$: the manifest lists another expected hash for this fixture")
            }
            results.append(result)
        }
        return SuiteResult(fixtures: results, implementation: implementationName, platform: platformDescription)
    }

    /// Runs one fixture and compares its canonical result with the expected one.
    public static func run(_ fixture: ConformanceFixture, read: @escaping (String) throws -> [UInt8]) -> FixtureResult {
        var actual: CValue
        do { actual = try execute(fixture.kind, fixture.input) { name in try inputBytes(read, name) } }
        catch let e as ConformanceError { actual = .object(["runnerError": .string(e.code)]) }
        catch { actual = .object(["runnerError": .string("fixture")]) }
        let hash = Canonical.hash(actual)
        var difference = Canonical.firstDifference(fixture.expected, actual)
        if difference == nil && Canonical.hash(fixture.expected) != fixture.expectedSha256 { difference = "$: expectedSha256 does not match the expected value of the fixture file" }
        return FixtureResult(id: fixture.id, group: fixture.group, pass: difference == nil, expectedSha256: fixture.expectedSha256, actualSha256: hash,
                             actual: actual, difference: difference)
    }

    /// Executes one fixture input. Expected failures are results (`{"error": code}`), never thrown; a `ConformanceError` means the fixture
    /// itself is unusable.
    public static func execute(_ kind: String, _ input: [String: CValue], character: @escaping (String) throws -> [UInt8]) throws -> CValue {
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

    static func inputBytes(_ read: (String) throws -> [UInt8], _ name: String) throws -> [UInt8] { try base64(String(decoding: try read("inputs/" + name + ".b64"), as: UTF8.self)) }
    static func base64(_ text: String) throws -> [UInt8] {
        let clean = String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        guard let data = Data(base64Encoded: clean) else { throw ConformanceError("fixture", "Invalid base64.") }
        return [UInt8](data)
    }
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
    /// Applies the mutation list of a malformed-input fixture, in order (Conformance.md §4).
    static func mutate(_ source: [UInt8], _ mutations: [CValue]?) throws -> [UInt8] {
        guard let mutations else { return source }
        var bytes = source
        for m in mutations {
            let op = try In.text(m, "op"); let offset = Int(In.int(m, "offset", 0))
            switch op {
            case "truncate": bytes.removeSubrange(Int(try In.int(m, "length"))...)
            case "set": for (i, v) in try hexBytes(try In.text(m, "hex")).enumerated() { bytes[offset + i] = v }
            case "u16": let v = try In.int(m, "value"); bytes[offset] = UInt8(truncatingIfNeeded: v); bytes[offset + 1] = UInt8(truncatingIfNeeded: v >> 8)
            case "u32": let v = try In.int(m, "value"); for i in 0..<4 { bytes[offset + i] = UInt8(truncatingIfNeeded: v >> (8 * Int64(i))) }
            case "append": bytes.append(contentsOf: try hexBytes(try In.text(m, "hex")))
            case "insert": bytes.insert(contentsOf: try hexBytes(try In.text(m, "hex")), at: offset)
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
