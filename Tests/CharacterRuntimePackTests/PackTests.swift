// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimePack

/// Bounded raw DEFLATE inflation with exact termination (CharacterPack.md §10.2 step 1), on synthetic streams.
@Suite struct PackInflaterTests {
    func inflate(_ compressed: [UInt8], declared: Int) -> String? {
        var output = [UInt8]()
        return try! EntryInflater.inflateDeflate(compressed.count, declared, &output) { offset, count, destination in
            compressed.withUnsafeBytes { destination.copyMemory(from: $0.baseAddress! + offset, byteCount: count) }
        }
    }

    let text = Array(String(repeating: "CharacterPack inflates with the system zlib. ", count: 200).utf8)

    @Test func validStreams() {
        #expect(inflate(TestDeflate.compress(text), declared: text.count) == nil)
        #expect(inflate(TestDeflate.compress(text, level: 0), declared: text.count) == nil)
        #expect(inflate([0x03, 0x00], declared: 0) == nil)                    // empty fixed-Huffman final block
        #expect(inflate([0x01, 0x00, 0x00, 0xFF, 0xFF], declared: 0) == nil)  // empty stored final block
        // A large entry spanning several input slices and output growths.
        var big = [UInt8](); for i in 0..<300_000 { big.append(UInt8(truncatingIfNeeded: i &* 2654435761 >> 13)) }
        #expect(inflate(TestDeflate.compress(big), declared: big.count) == nil)
    }

    @Test func truncation() {
        let c = TestDeflate.compress(text)
        #expect(inflate(Array(c.dropLast()), declared: text.count)?.contains("truncated") == true)
        #expect(inflate(Array(c.prefix(1)), declared: text.count) != nil)
        #expect(inflate([], declared: 0)?.contains("no compressed bytes") == true)
    }

    @Test func missingFinalBlock() {
        // A sync flush ends with an empty non-final stored block: the stream never ends.
        let c = TestDeflate.compress(text, finish: false)
        #expect(inflate(c, declared: text.count)?.contains("truncated") == true)
    }

    @Test func trailingData() {
        let c = TestDeflate.compress(text)
        #expect(inflate(c + [0x00], declared: text.count)?.contains("trailing") == true)
        #expect(inflate([0x03, 0x00, 0x03, 0x00], declared: 0)?.contains("trailing") == true)
        #expect(inflate(c + [UInt8](repeating: 0, count: 100_000), declared: text.count)?.contains("trailing") == true)
    }

    @Test func malformedStreams() {
        #expect(inflate([0x07, 0x00], declared: 0)?.contains("malformed") == true)                         // block type 3
        #expect(inflate([0x01, 0x05, 0x00, 0x00, 0x00], declared: 5)?.contains("malformed") == true)       // NLEN not ~LEN
        // Dynamic block whose code-length code has a single code of length 1 (incomplete).
        var w = DeflateBits()
        w.put(1, 1); w.put(2, 2); w.put(0, 5); w.put(0, 5); w.put(0, 4)
        w.put(1, 3); w.put(0, 3); w.put(0, 3); w.put(0, 3)
        w.put(0, 8)
        #expect(inflate(w.bytes, declared: 1)?.contains("malformed") == true)
        // Fixed block: length 3 at distance 1 before any output (a distance too far back).
        var d = DeflateBits()
        d.put(1, 1); d.put(1, 2)
        d.code(1, 7)          // symbol 257: length 3
        d.code(0, 5)          // distance code 0: distance 1
        d.code(0, 7)          // end of block
        #expect(inflate(d.bytes, declared: 3)?.contains("malformed") == true)
        // Literal/length symbol 286 (fixed code 11000110).
        var s = DeflateBits()
        s.put(1, 1); s.put(1, 2); s.code(0b11000110, 8); s.code(0, 7)
        #expect(inflate(s.bytes, declared: 0)?.contains("malformed") == true)
    }

    @Test func wrongDeclaredSizes() {
        let c = TestDeflate.compress(text)
        #expect(inflate(c, declared: text.count + 1)?.contains("smaller") == true)
        #expect(inflate(c, declared: text.count - 1)?.contains("exceed") == true)
        #expect(inflate(c, declared: 0)?.contains("exceed") == true)
    }

    @Test func bombStopsAtDeclaredSize() {
        let zeros = [UInt8](repeating: 0, count: 16 * 1024 * 1024)
        let c = TestDeflate.compress(zeros, level: 9)
        #expect(c.count < 100_000)
        #expect(inflate(c, declared: 1000)?.contains("exceed") == true)
        #expect(inflate(c, declared: zeros.count) == nil)
    }
}

/// The ZIP profile (§10.1) and entry reads (§10.2) on synthetic archives.
@Suite struct PackArchiveTests {
    func code(_ bytes: [UInt8], limits: PackLimits = .default) throws -> String? {
        try CharacterPack.open(bytes, options: PackOptions(limits: limits)).error?.code
    }

    @Test func validArchiveOpensLazily() throws {
        let result = try CharacterPack.open(TestPack.basic())
        let pack = try #require(result.pack)
        #expect(result.error == nil)
        #expect(pack.inflatedEntries == 1)
        let r = try pack.readResource("note")
        #expect(r.succeeded && r.bytes == TestPack.note.data && r.type == "text/plain")
        #expect(pack.inflatedEntries == 2)
        let s = try pack.readScript("main")
        #expect(s.text == String(decoding: TestPack.script, as: UTF8.self))
        #expect(try pack.readResource("absent").error?.code == "unknown-id")
        #expect(pack.digest.count == 64)
        // Stored entries read the same.
        let stored = try #require(try CharacterPack.open(TestPack.zip([TestPack.note], deflate: false).build()).pack)
        #expect(try stored.readResource("note").bytes == TestPack.note.data)
        #expect(stored.digest == pack.digest)   // the digest does not depend on the ZIP layout
    }

    @Test func endRecordAndTrailingData() throws {
        let valid = TestPack.basic()
        #expect(try code(valid + [0]) == "archive-structure")
        #expect(try code(Array(valid.dropLast())) == "archive-structure")
        #expect(try code([]) == "archive-structure")
        #expect(try code([UInt8](repeating: 0x50, count: 21)) == "archive-structure")
        var z = TestPack.zip([TestPack.note]); z.comment = Array("a comment".utf8)
        #expect(try code(z.build()) == nil)
        z.comment = [0x50, 0x4B, 0x05, 0x06]
        #expect(try code(z.build()) == "archive-structure")
        #expect(try code([0x99] + valid) == "archive-structure")   // prepended data: offsets no longer match
    }

    @Test func unsupportedFeatures() throws {
        var z = TestPack.zip([TestPack.note])
        z.entries[2].flags = 1
        #expect(try code(z.build()) == "unsupported-archive-feature")
        z = TestPack.zip([TestPack.note]); z.entries[2].method = 12
        #expect(try code(z.build()) == "unsupported-archive-feature")
        z = TestPack.zip([TestPack.note]); z.entries[2].extra = [0x01, 0x00, 0x00, 0x00]
        #expect(try code(z.build()) == "unsupported-archive-feature")
    }

    @Test func namesAndTypes() throws {
        for bad in ["../x.txt", "/abs.txt", "Docs/a.txt", "a\\b.txt", "con.txt", ".hidden", "a//b", "trailing.", "é.txt"] {
            var z = TestPack.zip([TestPack.note]); z.add(bad, [1])
            #expect(try code(z.build()) == "invalid-path", "\(bad)")
        }
        var z = TestPack.zip([TestPack.note]); z.entries[2].versionMadeBy = 0x0314; z.entries[2].externalAttributes = 0xA1FF_0000
        #expect(try code(z.build()) == "symlink")
        z = TestPack.zip([TestPack.note]); z.entries[2].versionMadeBy = 0x0314; z.entries[2].externalAttributes = 0x1000_0000
        #expect(try code(z.build()) == "invalid-entry")
        z = TestPack.zip([TestPack.note]); z.add("docs/note.txt", TestPack.note.data)
        #expect(try code(z.build()) == "duplicate-entry")
        z = TestPack.zip([TestPack.note]); z.add("docs/note.txt/inner", [1])
        #expect(try code(z.build()) == "path-collision")
        z = TestPack.zip([TestPack.note]); z.add("extra.txt", [1])
        #expect(try code(z.build()) == "undeclared-entry")
        z = TestPack.zip([TestPack.note]); z.add("__MACOSX/", [])
        #expect(try code(z.build()) == "invalid-path")
        z = TestPack.zip([TestPack.note]); z.add("docs/", [], deflate: false)
        #expect(try code(z.build()) == nil)
    }

    @Test func limits() throws {
        let valid = TestPack.basic()
        var l = PackLimits(); l.maxEntries = 2
        #expect(try code(valid, limits: l) == "entry-limit")
        l = PackLimits(); l.maxEntryBytes = 10
        #expect(try code(valid, limits: l) == "size-limit")
        l = PackLimits(); l.maxPackageBytes = 100
        #expect(try code(valid, limits: l) == "size-limit")
        l = PackLimits(); l.maxEntries = 5000
        #expect(throws: InvalidArgumentError.self) { try CharacterPack.open(valid, options: PackOptions(limits: l)) }
    }

    @Test func integrityAndInvalidEntries() throws {
        // A declared hash that differs: integrity; the rest of the package stays usable.
        let other = (id: "other", path: "docs/other.txt", type: "text/plain", data: Array("other".utf8))
        var z = TestPack.zip([TestPack.note, other])
        z.entries[2].data = Array("Hello, CharacterPacK.".utf8)   // same size, other bytes (CRC is recomputed)
        let pack = try #require(try CharacterPack.open(z.build()).pack)
        #expect(try pack.readResource("note").error?.code == "integrity")
        #expect(try pack.readResource("other").succeeded)
        // A CRC-32 that differs: decompression.
        var bytes = TestPack.zip([TestPack.note], deflate: false).build()
        let at = try #require(find(bytes, Array("Hello, CharacterPack.".utf8)))
        bytes[at] ^= 1
        let damaged = try #require(try CharacterPack.open(bytes).pack)
        #expect(try damaged.readResource("note").error?.code == "decompression")
        // Content check on every read.
        let png = (id: "img", path: "images/a.png", type: "image/png", data: Array("not a png".utf8))
        let p = try #require(try CharacterPack.open(TestPack.zip([png]).build()).pack)
        #expect(try p.readResource("img").error?.code == "content-type-mismatch")
        let report = try p.validate(.content)
        #expect(report.result == .invalid)
        // Malformed DEFLATE in one entry: only that entry is unavailable.
        z = TestPack.zip([TestPack.note, other]); z.entries[2].rawCompressed = TestDeflate.compress(TestPack.note.data) + [0]
        let t = try #require(try CharacterPack.open(z.build()).pack)
        #expect(try t.readResource("note").error?.code == "decompression")
        #expect(try t.readResource("other").succeeded)
    }

    @Test func validationLevels() throws {
        let pack = try #require(try CharacterPack.open(TestPack.basic()).pack)
        #expect(try pack.validate(.structure).result == .valid)
        let content = try pack.validate(.content)
        #expect(content.result == .validUnchecked)
        #expect(content.diagnostics.map(\.code) == ["script-unchecked"])
    }

    func find(_ haystack: [UInt8], _ needle: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        for i in 0...(haystack.count - needle.count) where haystack[i..<(i + needle.count)].elementsEqual(needle) { return i }
        return nil
    }
}

/// Inputs, ownership and lifetime (§12).
@Suite struct PackLifetimeTests {
    @Test func readsAfterCloseThrowAndResultsStayValid() throws {
        let pack = try #require(try CharacterPack.open(TestPack.basic()).pack)
        let r = try pack.readResource("note")
        pack.close()
        pack.close()
        #expect(r.bytes == TestPack.note.data)
        #expect(pack.manifest.id == "org.example.test")
        #expect(throws: PackInputError.self) { try pack.readResource("note") }
        #expect(throws: PackInputError.self) { try pack.validate(.content) }
    }

    @Test func repeatedOpenAndDispose() throws {
        let bytes = TestPack.basic()
        let data = Data(bytes)
        for _ in 0..<500 {
            let a = try #require(try CharacterPack.open(bytes).pack)
            _ = try a.readResource("note")
            a.close()
            let b = try #require(try CharacterPack.open(data).pack)
            _ = try b.readScript("main")
        }
    }

    @Test func fileAndHandleInputs() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pack-\(UUID().uuidString).charpack")
        try Data(TestPack.basic()).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let fromFile = try #require(try CharacterPack.open(contentsOf: url).pack)
        #expect(try fromFile.readResource("note").bytes == TestPack.note.data)
        fromFile.close()
        // A seekable handle from its current offset; it stays open unless the pack owns it.
        let handle = try FileHandle(forReadingFrom: url)
        let fromHandle = try #require(try CharacterPack.open(handle).pack)
        #expect(try fromHandle.readResource("note").bytes == TestPack.note.data)
        fromHandle.close()
        _ = try handle.seek(toOffset: 0)
        try handle.close()
        // A pipe is buffered up to the package limit.
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(Data(TestPack.basic()))
        try pipe.fileHandleForWriting.close()
        let fromPipe = try #require(try CharacterPack.open(pipe.fileHandleForReading, closeOnDispose: true).pack)
        #expect(try fromPipe.readResource("note").bytes == TestPack.note.data)
        // Missing files throw.
        #expect(throws: PackInputError.self) { try CharacterPack.open(contentsOf: url.appendingPathExtension("missing")) }
    }

    @Test func concurrentReads() throws {
        let pack = try #require(try CharacterPack.open(TestPack.basic()).pack)
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            #expect((try? pack.readResource("note").bytes) == TestPack.note.data)
        }
    }

    @Test func charactersThroughTheAcsReaders() throws {
        let pack = try #require(try CharacterPack.open(FixtureArchives.load("pack-basic")).pack)
        let c = try pack.openCharacter("guide")
        #expect(c.succeeded && c.format == .acs2)
        #expect(c.source?.character.id.description == "a5b2c3d4-0000-4000-8000-00000000ca5e")
        #expect(try pack.readScript("intro", languages: ["cs-CZ"]).language == "cs")
        #expect(try pack.readResource("hello", languages: ["de"]).language == "en")
        #expect(pack.manifest.name.resolve(["cs"]) == "Balíček pro shodu")
        #expect(try pack.validate(.deep).result == .validUnchecked)
    }
}

/// The manifest JSON profile (§5.1).
@Suite struct PackJsonTests {
    func parse(_ s: String, depth: Int = 16) -> JValue? { try? StrictJson.parse(Array(s.utf8), maxDepth: depth) }

    @Test func strictProfile() {
        #expect(parse("{\"a\":1,\"a\":2}") == nil)
        #expect(parse("{\"a\":1.0}") == nil)
        #expect(parse("{\"a\":1e3}") == nil)
        #expect(parse("{\"a\":01}") == nil)
        #expect(parse("{\"a\":\"\\ud800\"}") == nil)
        #expect(parse("{\"a\":\"\\udc00\\ud800\"}") == nil)
        #expect(parse("{\"a\":9223372036854775808}") == nil)
        #expect(parse("{\"a\":-9223372036854775808}")?.object?["a"]?.integer == Int64.min)
        #expect(parse("{\"a\":[1,]}") == nil)
        #expect(parse("[[[[1]]]]", depth: 4) != nil)
        #expect(parse("[[[[[1]]]]]", depth: 4) == nil)
        #expect(parse(String(repeating: "[", count: 100_000)) == nil)
        #expect(parse("{\"\\ud83d\\ude00\":true}")?.object?["😀"] != nil)
        // Canonically equivalent but different keys are distinct (ordinal), not duplicates.
        #expect(parse("{\"\\u00e9\":1,\"e\\u0301\":2}")?.object?.members.count == 2)
        #expect((try? StrictJson.parse([0xEF, 0xBB, 0xBF] + Array("{}".utf8), maxDepth: 16)) == nil)
        #expect((try? StrictJson.parse([0x22, 0xC0, 0x80, 0x22], maxDepth: 16)) == nil)
    }

    @Test func rfc8259ContentCheck() {
        #expect(Rfc8259.isValid(Array("{\"a\":[1.5e-3,true,null,\"x\"],\"a\":2}".utf8)))
        #expect(Rfc8259.isValid(Array((String(repeating: "[", count: 50_000) + String(repeating: "]", count: 50_000)).utf8)))
        #expect(!Rfc8259.isValid(Array("{\"a\":}".utf8)))
        #expect(!Rfc8259.isValid(Array("[1,]".utf8)))
        #expect(!Rfc8259.isValid(Array("".utf8)))
    }

    @Test func canonicalDigest() throws {
        let a = try #require(parse("{ \"b\" : [1, \"\\u0001\"], \"a\": null }"))
        #expect(String(decoding: CanonicalJson.serialize(a), as: UTF8.self) == "{\"a\":null,\"b\":[1,\"\\u0001\"]}")
    }

    @Test func syntaxHelpers() {
        #expect(LanguageTags.isWellFormed("zh-Hant-TW"))
        #expect(!LanguageTags.isWellFormed("x-private"))
        #expect(!LanguageTags.isWellFormed("art-lojban"))
        #expect(!LanguageTags.isWellFormed("de-1996-1996"))
        #expect(LanguageTags.lookup("de-CH-x-a", ["en", "DE"]) == 1)
        #expect(ManifestSyntax.isSemVer("1.2.0-beta.1+build.7"))
        #expect(!ManifestSyntax.isSemVer("1.02.0"))
        #expect(ManifestSyntax.isSpdxExpression("(MIT OR Apache-2.0) AND LicenseRef-x"))
        #expect(!ManifestSyntax.isSpdxExpression("MIT OR"))
        #expect(PackPaths.isValid("a/b.c/d-e_f"))
        #expect(!PackPaths.isValid("lpt9.txt"))
        #expect(PackVersion("1.0") == PackVersion(major: 1, minor: 0))
        #expect(PackVersion("1.00") == nil && PackVersion("01.0") == nil && PackVersion("1000.0") == nil)
    }
}
