// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import Testing
@testable import CharacterRuntimePack

/// A checker that accepts every script and records the deep environment's resources it was given.
private final class RecordingChecker: PackScriptChecker {
    let supportedVersion = PackVersion(major: 1, minor: 0)
    var environments = [[ScriptCheckResource]]()
    func check(_ request: ScriptCheckRequest) -> ScriptCheckResult {
        environments.append(request.environment?.resources ?? [])
        return ScriptCheckResult(diagnostics: [], facts: nil)
    }
}

/// A stored package with `scripts` scripts (languages cycling through `scriptLanguages`) and resource ids with one variant per entry of
/// `resourceLanguages` (nil is language-neutral).
private func languagePack(scripts: Int, scriptLanguages: [String?], resourceIds: Int, resourceLanguages: [String?]) -> [UInt8] {
    var zip = TestZip()
    var scriptItems = [String](), resourceItems = [String]()
    let script = TestPack.script, scriptHash = sha256Hex(script)
    for i in 0..<scripts {
        let language = scriptLanguages[i % scriptLanguages.count]
        let path = "scripts/\(language ?? "neutral")/s\(i).charscript"
        zip.add(path, script, deflate: false)
        scriptItems.append("{\"id\":\"s\(i)\",\(language.map { "\"language\":\"\($0)\"," } ?? "")\"path\":\"\(path)\",\"size\":\(script.count),\"sha256\":\"\(scriptHash)\",\"entries\":[\"Main\"]}")
    }
    for i in 0..<resourceIds {
        for language in resourceLanguages {
            let data = Array("r\(i) \(language ?? "-")".utf8)
            let path = "docs/\(language ?? "neutral")/r\(i).txt"
            zip.add(path, data, deflate: false)
            resourceItems.append("{\"id\":\"r\(i)\",\(language.map { "\"language\":\"\($0)\"," } ?? "")\"type\":\"text/plain\",\"path\":\"\(path)\",\"size\":\(data.count),\"sha256\":\"\(sha256Hex(data))\"}")
        }
    }
    let manifest = "{\"characterpack\":\"1.0\",\"id\":\"org.example.languages\",\"version\":\"1.0.0\",\"name\":\"Languages\",\"languages\":[\"en\",\"cs\",\"de\",\"en-gb\"],"
        + "\"requires\":{\"characterScript\":\"1.0\"},\"characters\":[],\"scripts\":[\(scriptItems.joined(separator: ","))],\"resources\":[\(resourceItems.joined(separator: ","))]}"
    zip.entries.insert(TestZip.Entry(name: "characterpack.json", data: Array(manifest.utf8), deflate: false), at: 0)
    return zip.build()
}

@Suite struct PackRegressionTests {
    /// §9 rule 1 compares with variants' languages: a malformed preferred tag ("-", "-cs") never matches the language-neutral variant.
    @Test func malformedPreferredTagDoesNotMatchNeutral() throws {
        #expect(LanguageTags.lookup("-", ["", "cs"]) == nil)
        #expect(LanguageTags.lookup("-cs", ["", "cs"]) == nil)
        #expect(LanguageTags.lookup("cs-CZ", ["", "cs"]) == 1)
        // §9: preferred tags are looked up as given; a range left empty matches nothing; only ASCII letters fold (§6.2).
        for malformed in ["", "--", "-x-cs", "-c-s", "cs_CZ", "c", "\u{10D}s", "C\u{160}", "\u{E9}n"] {
            #expect(LanguageTags.lookup(malformed, ["", "cs", "en"]) == nil)
        }
        #expect(LanguageTags.lookup("cs-", ["", "cs"]) == 1)
        #expect(LanguageTags.lookup("cs--", ["", "cs"]) == 1)
        #expect(LanguageTags.lookup("cs-abcdefghijklmnopqrstuvwxyz", ["", "cs"]) == 1)
        #expect(!LanguageTags.areEqual("\u{E9}n", "\u{C9}N"))
        #expect(LanguageTags.areEqual("\u{E9}n", "\u{E9}N"))
        let pack = try #require(try CharacterPack.open(languagePack(scripts: 1, scriptLanguages: [nil], resourceIds: 1, resourceLanguages: [nil, "cs"])).pack)
        defer { pack.close() }
        #expect(try pack.readResource("r0", languages: ["-", "cs"]).language == "cs")
        #expect(try pack.readResource("r0", languages: ["-cs", "cs"]).language == "cs")
        #expect(try pack.readResource("r0", languages: ["-"]).language == nil)   // rule 2
        #expect(try pack.readResource("r0", languages: ["--", "-x-cs", "", "cs"]).language == "cs")
        #expect(try pack.readResource("r0", languages: ["cs_CZ", "c", "\u{10D}s"]).language == nil)
    }

    /// CharacterPack.md §10.1 row 10: at a local header offset inside the central directory or the end record, or past the archive,
    /// there is no local header (archive-structure; row 12's overlapping-entries is never reached). Data running into the central
    /// directory without a descriptor is row 12.
    @Test func localOffsetOutsideTheEntryRangesIsArchiveStructure() throws {
        let valid = TestPack.basic()
        func u16(_ b: [UInt8], _ at: Int) -> Int { Int(b[at]) | Int(b[at + 1]) << 8 }
        func u32(_ b: [UInt8], _ at: Int) -> Int { u16(b, at) | u16(b, at + 2) << 16 }
        func set32(_ b: inout [UInt8], _ at: Int, _ v: Int) { for i in 0..<4 { b[at + i] = UInt8(truncatingIfNeeded: v >> (8 * i)) } }
        let end = valid.count - 22, cdStart = u32(valid, end + 16)
        var records = [Int](), p = cdStart
        while p < end { records.append(p); p += 46 + u16(valid, p + 28) + u16(valid, p + 30) + u16(valid, p + 32) }
        let last = try #require(records.last)
        let offsets: [Int] = [cdStart, cdStart + 4, last, end, cdStart - 10, valid.count - 10, valid.count, 0xFFFF_FF00, 0xFFFF_FFFF]
        for offset in offsets {
            var b = valid
            set32(&b, last + 42, offset)
            #expect(try CharacterPack.open(b).error?.code == "archive-structure")
        }
        let local = u32(valid, last + 42)
        var b = valid
        set32(&b, last + 20, 0x7FFF_FF00)
        set32(&b, local + 18, 0x7FFF_FF00)
        #expect(try CharacterPack.open(b).error?.code == "overlapping-entries")
    }

    /// The deep environment lists, per script, the variant §9 selects for the script's language, in manifest id order (cached per
    /// language, identical to selecting each id).
    @Test func deepEnvironmentMatchesPerIdSelection() throws {
        let pack = try #require(try CharacterPack.open(languagePack(scripts: 6, scriptLanguages: ["en", "cs", nil, "de", "en-gb"],
                                                                    resourceIds: 5, resourceLanguages: ["cs", nil, "en"])).pack)
        defer { pack.close() }
        let checker = RecordingChecker()
        _ = try pack.validate(.deep, scriptChecker: checker)
        #expect(checker.environments.count == 6)
        for (script, environment) in zip(pack.scripts, checker.environments) {
            let expected: [PackResourceEntry]
            if let language = script.language {
                expected = (0..<5).compactMap { pack.selectResource("r\($0)", languages: [language]) }
            } else { expected = pack.resources }
            #expect(environment == expected.map { ScriptCheckResource(id: $0.id, language: $0.language, type: $0.type, durationMs: $0.durationMs) })
        }
    }

    /// Deep validation is linear: 700 scripts and 1,347 resources (2,048 entries) validate quickly.
    @Test func deepValidationScales() throws {
        let pack = try #require(try CharacterPack.open(languagePack(scripts: 700, scriptLanguages: ["en"], resourceIds: 449, resourceLanguages: ["en", "cs", nil])).pack)
        defer { pack.close() }
        let checker = RecordingChecker()
        let start = Date()
        let report = try pack.validate(.deep, scriptChecker: checker)
        let elapsed = Date().timeIntervalSince(start)
        #expect(report.result == .valid)
        #expect(checker.environments.count == 700 && checker.environments.allSatisfy { $0.count == 449 })
        #expect(elapsed < 5, "deep validation took \(elapsed) s")
    }

    /// A FIFO is refused as not a regular file instead of blocking in open(2) for a writer.
    @Test func fifoIsRefusedWithoutBlocking() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("pack-\(UUID().uuidString).fifo").path
        #expect(mkfifo(path, 0o600) == 0)
        defer { unlink(path) }
        #expect(throws: PackInputError.self) { try CharacterPack.open(contentsOf: URL(fileURLWithPath: path)) }
    }

    /// With `closeOnDispose`, the handle is closed even when the limits are invalid. The closure is observed through the pipe's write end,
    /// which this test keeps open: once the only read end is closed, a write fails with EPIPE. (Probing the read end's descriptor number
    /// is unreliable: tests running in parallel may already have reused it for a file of their own.)
    @Test func invalidLimitsCloseAnOwnedHandle() throws {
        let pipe = Pipe()
        let writer = pipe.fileHandleForWriting.fileDescriptor
        #expect(fcntl(writer, F_SETNOSIGPIPE, 1) == 0)
        var limits = PackLimits.default
        limits.maxEntries = 0
        #expect(throws: (any Error).self) { try CharacterPack.open(pipe.fileHandleForReading, options: PackOptions(limits: limits), closeOnDispose: true) }
        var byte: UInt8 = 0
        let written = write(writer, &byte, 1), error = errno
        #expect(written == -1 && error == EPIPE, "the read end is still open: write returned \(written), errno \(error)")
    }
}
