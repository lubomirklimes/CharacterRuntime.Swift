// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
import Foundation
import CryptoKit
import CharacterRuntimeTestSupport
import CharacterRuntimeScript
@testable import CharacterRuntimePack
@testable import CharacterRuntimeScriptPack

/// The pack bridge's script checker (CharacterPack.md §12.2, CharacterScript.md §14): parse at the `content` level, validate against the
/// package environment at the `deep` level, facts for the manifest comparisons, and the mapping the pack applies to the result.
@Suite struct ScriptPackCheckerTests {
    static let codeEditor = """
        {"interface": "CodeEditor", "members": [{"name": "HighlightLine", "kind": "sub", "parameters": [{"name": "Line", "type": "Long"}]}]}
        """

    static let entry = PackScriptEntry(id: "main", path: "scripts/main.charscript", size: 0, sha256: String(repeating: "0", count: 64), pointer: "/scripts/0",
                                       language: nil, entries: ["Main"], title: nil, hostCharacters: [], hostObjects: [])

    static func check(_ source: String, _ level: PackValidationLevel, _ environment: ScriptCheckEnvironment? = nil,
                      checker: ScriptPackChecker = ScriptPackChecker()) -> ScriptCheckResult {
        check(Array(source.utf8), level, environment, checker: checker)
    }
    static func check(_ bytes: [UInt8], _ level: PackValidationLevel, _ environment: ScriptCheckEnvironment? = nil,
                      checker: ScriptPackChecker = ScriptPackChecker()) -> ScriptCheckResult {
        checker.check(ScriptCheckRequest(bytes: bytes, text: String(decoding: bytes, as: UTF8.self), script: entry, level: level,
                                         environment: level == .deep ? environment ?? Self.environment() : nil))
    }
    static func environment(_ interfaces: String...) -> ScriptCheckEnvironment {
        ScriptCheckEnvironment(characters: [ScriptCheckCharacter(id: "guide", animations: ["Greet", "Wave"], states: ["Hearing"])],
                               resources: [ScriptCheckResource(id: "intro", language: "en", type: "text/plain", durationMs: nil)],
                               interfaceDescriptions: interfaces)
    }

    static let valid = """
        Version 1.0
        Dim Guide As Character
        Dim Tool As CodeEditor

        Public Sub Main(ByVal Count As Long, Optional Name As String = "x")
            Set Guide = LoadCharacter("guide")
            Guide.Play "Wave"
            RaiseEvent Said(LoadResString("intro"))
            Set Tool = HostObject("editor")
            Tool.HighlightLine Count
        End Sub

        Public Sub Second()
            Dim Host As Character
            Set Host = HostCharacter("helper")
            Host.Play "Anything"
        End Sub

        Event Said(ByVal Text As String)
        """

    @Test func theCheckerDeclaresTheImplementedVersionOrTheOneItIsGiven() {
        #expect(ScriptPackChecker().supportedVersion == PackVersion(major: CharacterScript.supportedMajor, minor: CharacterScript.supportedMinor))
        #expect(ScriptPackChecker(supportedVersion: PackVersion(major: 0, minor: 9)).supportedVersion == PackVersion(major: 0, minor: 9))
    }

    @Test func contentParsesAndReportsTheFacts() throws {
        let result = Self.check(Self.valid, .content)
        #expect(result.diagnostics.isEmpty)   // parsing only: host members are not looked at
        let facts = try #require(result.facts)
        #expect(facts.version == PackVersion(major: 1, minor: 0))
        #expect(facts.publicSubs.map(\.name) == ["Main", "Second"])
        #expect(facts.publicSubs[0].parameters == [
            ScriptCheckParameter(name: "Count", type: "Long", byRef: false, optional: false, isArray: false),
            ScriptCheckParameter(name: "Name", type: "String", byRef: true, optional: true, isArray: false),
        ])
        #expect(facts.publicSubs[1].parameters.isEmpty)
        #expect(facts.loadCharacterIds == ["guide"])
        #expect(facts.loadResourceIds.isEmpty)
        #expect(facts.loadResStringIds == ["intro"])
        #expect(facts.hostCharacters == ["helper"])
        #expect(facts.hostObjects == [PackHostObject(name: "editor", interface: "CodeEditor")])
    }

    @Test func aScriptWithoutVersionHeaderIsAParseError() {
        // CS §3.1: the first line must be the Version header; without it there are no facts.
        let result = Self.check("Public Sub Main()\nEnd Sub\n", .content)
        #expect(result.diagnostics.map(\.code) == ["missing-version"])
        #expect(result.facts == nil)
    }

    @Test func aParseErrorHasNoFacts() throws {
        let result = Self.check("Version 1.0\nPublic Sub Main()\n    x = = 1\nEnd Sub\n", .content)
        #expect(result.facts == nil)
        #expect(result.diagnostics.count == 1)
        let d = try #require(result.diagnostics.first)
        #expect(d.code == "unexpected-token" && d.severity == .error && d.line == 3)
        // The bytes decide the encoding (CS §4.1): invalid UTF-8 is invalid-encoding at the first invalid byte.
        let encoding = Self.check(Array("Version 1.0\n'".utf8) + [0xFF], .content).diagnostics
        #expect(encoding.count == 1)
        #expect(encoding.first.map { [$0.code, String($0.line), String($0.column)] } == ["invalid-encoding", "2", "2"])
        // A version the parser refuses is a CharacterScript error; the pack maps it to script-invalid.
        let version = Self.check("Version 2.0\nPublic Sub Main()\nEnd Sub\n", .content)
        #expect(version.diagnostics.map(\.code) == ["unsupported-version"])
        #expect(version.facts == nil)
    }

    @Test func aByteOrderMarkIsIgnored() {
        let result = Self.check([0xEF, 0xBB, 0xBF] + Array("Version 1.0\nPublic Sub Main()\nEnd Sub\n".utf8), .content)
        #expect(result.diagnostics.isEmpty)
        #expect(result.facts?.version == PackVersion(major: 1, minor: 0))
    }

    @Test func deepValidatesAgainstThePackageEnvironment() {
        // Without interface descriptions host members are unchecked (a warning, never valid).
        let withoutInterfaces = Self.check(Self.valid, .deep)
        #expect(withoutInterfaces.diagnostics.map(\.code) == ["unchecked-member"])
        #expect(withoutInterfaces.diagnostics.map(\.severity) == [.warning])
        #expect(withoutInterfaces.facts != nil)
        // With the description the member is checked and the script is clean.
        #expect(Self.check(Self.valid, .deep, Self.environment(Self.codeEditor)).diagnostics.isEmpty)

        let bad = """
            Version 1.0
            Public Sub Main()
                Dim G As Character
                Set G = LoadCharacter("nobody")
                Set G = LoadCharacter("guide")
                G.Play "Dance"
                RaiseEvent Said(LoadResString("outro"))
            End Sub

            Event Said(ByVal Text As String)
            """
        let result = Self.check(bad, .deep, Self.environment(Self.codeEditor))
        #expect(result.diagnostics.map(\.code) == ["character-unresolved", "unknown-animation", "resource-unresolved"])
        #expect(result.diagnostics.map(\.line) == [4, 6, 7])
        #expect(result.diagnostics.allSatisfy { $0.severity == .error })
    }

    @Test func contentDoesNotResolveNames() {
        // The content level parses only: unresolved package names are a deep-level concern.
        let result = Self.check("Version 1.0\nPublic Sub Main()\n    Dim G As Character\n    Set G = LoadCharacter(\"nobody\")\nEnd Sub\n", .content)
        #expect(result.diagnostics.isEmpty)
        #expect(result.facts?.loadCharacterIds == ["nobody"])
    }

    @Test func anInvalidInterfaceDescriptionIsAHostDiagnostic() {
        let result = Self.check(Self.valid, .deep, Self.environment(#"{"interface": "CodeEditor", "members": [{"name": "X", "kind": "macro"}]}"#))
        #expect(result.diagnostics.contains { $0.code == "interface-invalid" && $0.severity == .error })
    }

    // MARK: Through CharacterPack.validate (the mapping of CP §12.2)

    static func sha(_ b: [UInt8]) -> String {
        let hex = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        for byte in SHA256.hash(data: b) { out.append(hex[Int(byte >> 4)]); out.append(hex[Int(byte & 15)]) }
        return String(decoding: out, as: UTF8.self)
    }

    /// A stored (uncompressed) ZIP of the given entries.
    static func zip(_ files: [(path: String, data: [UInt8])]) -> [UInt8] {
        var out = [UInt8](), central = [UInt8]()
        func u16(_ v: Int, _ to: inout [UInt8]) { to.append(UInt8(v & 0xFF)); to.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: UInt32, _ to: inout [UInt8]) { for i in 0..<4 { to.append(UInt8(truncatingIfNeeded: v >> (8 * UInt32(i)))) } }
        for (path, data) in files {
            let name = Array(path.utf8), crc = Crc32.compute(data), offset = UInt32(out.count)
            u32(0x04034b50, &out); u16(20, &out); u16(0, &out); u16(0, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(UInt32(data.count), &out); u32(UInt32(data.count), &out); u16(name.count, &out); u16(0, &out)
            out += name; out += data
            u32(0x02014b50, &central); u16(20, &central); u16(20, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
            u32(crc, &central); u32(UInt32(data.count), &central); u32(UInt32(data.count), &central); u16(name.count, &central)
            u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central); u32(0, &central); u32(offset, &central); central += name
        }
        let centralOffset = UInt32(out.count)
        out += central
        u32(0x06054b50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
        u32(UInt32(central.count), &out); u32(centralOffset, &out); u16(0, &out)
        return out
    }

    static func json(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    struct Item { var kind: String; var path: String; var data: [UInt8]; var members: String }

    static func package(_ items: [Item], languages: [String]? = nil, requires: String = "1.0") -> [UInt8] {
        func list(_ kind: String) -> String {
            "[" + items.filter { $0.kind == kind }.map { "{\($0.members),\"path\":\(json($0.path)),\"size\":\($0.data.count),\"sha256\":\"\(sha($0.data))\"}" }
                .joined(separator: ",") + "]"
        }
        let langs = languages.map { ",\"languages\":[" + $0.map(json).joined(separator: ",") + "]" } ?? ""
        let manifest = "{\"characterpack\":\"1.0\",\"id\":\"org.example.bridge\",\"version\":\"1.0.0\",\"name\":\"Bridge\"\(langs),"
            + "\"requires\":{\"characterScript\":\"\(requires)\"},\"characters\":\(list("characters")),\"scripts\":\(list("scripts")),\"resources\":\(list("resources"))}"
        return zip([("characterpack.json", Array(manifest.utf8))] + items.map { ($0.path, $0.data) })
    }

    static let character = Item(kind: "characters", path: "characters/guide.acs", data: SyntheticAcs.runtime().build(), members: "\"id\":\"guide\"")

    static func script(_ id: String, _ path: String, _ source: String, _ entries: [String]) -> Item {
        Item(kind: "scripts", path: path, data: Array(source.utf8), members: "\"id\":\(json(id)),\"entries\":[" + entries.map(json).joined(separator: ",") + "]")
    }

    static func open(_ bytes: [UInt8]) throws -> CharacterPack {
        let opened = try CharacterPack.open(bytes)
        return try #require(opened.pack, "\(String(describing: opened.error))")
    }

    @Test func thePackMapsTheCheckerResult() throws {
        let pack = try Self.open(Self.package([
            Self.character,
            Self.script("good", "scripts/good.charscript", "Version 1.0\nPublic Sub Main()\n    Dim G As Character\n    Set G = LoadCharacter(\"guide\")\n    G.Play \"Wave\"\nEnd Sub\n", ["Main"]),
            Self.script("ref", "scripts/ref.charscript", "Version 1.0\nPublic Sub Main()\n    Dim G As Character\n    Set G = LoadCharacter(\"robot\")\nEnd Sub\n", ["Main"]),
            Self.script("static", "scripts/static.charscript", "Version 1.0\nPublic Sub Main()\n    Dim N As Long\n    N = \"text\"\nEnd Sub\n", ["Main"]),
            Self.script("entries", "scripts/entries.charscript", "Version 1.0\nPublic Sub Start()\nEnd Sub\n", ["Main"]),
        ]))
        defer { pack.close() }

        let content = try pack.validate(.content, scriptChecker: ScriptPackChecker())
        #expect(content.result == .invalid)
        #expect(content.diagnostics.map { [$0.code, $0.path] } == [["script-entries", "scripts/entries.charscript"]])

        let deep = try pack.validate(.deep, scriptChecker: ScriptPackChecker())
        let rows = deep.diagnostics.filter { $0.path.utf8.starts(with: "scripts/".utf8) }
            .map { [$0.code, $0.path, $0.detail ?? "-"] }
            .sorted { a, b in a[1] != b[1] ? Array(a[1].utf8).lexicographicallyPrecedes(Array(b[1].utf8)) : Array(a[0].utf8).lexicographicallyPrecedes(Array(b[0].utf8)) }
        #expect(rows == [["script-entries", "scripts/entries.charscript", "-"], ["script-reference", "scripts/ref.charscript", "character-unresolved"],
                         ["script-invalid", "scripts/static.charscript", "type-mismatch"]])

        // An older checker (or none) leaves the scripts unchecked: at best valid-unchecked.
        let older = try pack.validate(.content, scriptChecker: ScriptPackChecker(supportedVersion: PackVersion(major: 0, minor: 9)))
        #expect(older.diagnostics.filter { $0.code == PackCodes.scriptUnchecked }.count == 4)
        #expect(older.result == .validUnchecked)
    }

    /// MPEG-1 Layer III, 32 kHz, 32 kbit/s, mono: 144-byte frames of 36 ms (CP §8.1).
    static func mp3(_ frames: Int) -> [UInt8] { (0..<frames).flatMap { _ in [0xFF, 0xFB, 0x18, 0xC0] + [UInt8](repeating: 0, count: 140) } }

    @Test func aCompletePackageValidatesDeep() throws {
        let source = """
            Version 1.0
            Event Said(ByVal Text As String)
            Dim G As Character
            Dim Host As Character
            Public Sub Main()
                Set Host = HostCharacter("helper")
                Set G = LoadCharacter("guide")
                G.Show
                RaiseEvent Said(PREFIX & LoadResString("greeting"))
                G.Speak "Hi", Audio:=LoadResource("hi-wav")
                G.Speak "Hi", Audio:=LoadResource("hi-mp3")
                G.Play "Wave"
                RaiseEvent Said("done")
            End Sub
            """
        var items = [Self.character]
        for language in ["en", "cs"] {
            items.append(Item(kind: "scripts", path: "scripts/main.\(language).charscript",
                              data: Array(source.replacingOccurrences(of: "PREFIX", with: "\"\(language):\"").utf8),
                              members: "\"id\":\"main\",\"language\":\"\(language)\",\"entries\":[\"Main\"],\"hostCharacters\":[\"helper\"]"))
        }
        items.append(Item(kind: "resources", path: "resources/greeting.en.txt", data: Array("Hello".utf8), members: "\"id\":\"greeting\",\"language\":\"en\",\"type\":\"text/plain\""))
        items.append(Item(kind: "resources", path: "resources/greeting.cs.txt", data: [0xEF, 0xBB, 0xBF] + Array("Ahoj".utf8), members: "\"id\":\"greeting\",\"language\":\"cs\",\"type\":\"text/plain\""))
        items.append(Item(kind: "resources", path: "resources/hi.wav", data: SyntheticAcs.pcm16(ms: 400), members: "\"id\":\"hi-wav\",\"type\":\"audio/wav\""))
        items.append(Item(kind: "resources", path: "resources/hi.mp3", data: Self.mp3(10), members: "\"id\":\"hi-mp3\",\"type\":\"audio/mpeg\",\"durationMs\":360"))
        let pack = try Self.open(Self.package(items, languages: ["en", "cs"]))
        defer { pack.close() }
        let report = try pack.validate(.deep, scriptChecker: ScriptPackChecker())
        #expect(report.result == .valid, "\(report.diagnostics)")

        // A newer required language than the checker supports: the scripts stay unchecked.
        let newer = try Self.open(Self.package(items, languages: ["en", "cs"], requires: "1.1"))
        defer { newer.close() }
        let unchecked = try newer.validate(.deep, scriptChecker: ScriptPackChecker())
        #expect(unchecked.result != .valid)
    }
}
