// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
import Foundation
import CryptoKit
import CharacterRuntimeTestSupport
import CharacterRuntimeScript
@testable import CharacterRuntimePack
@testable import CharacterRuntimeScriptPack

/// A synthetic package for the bridge's run path: stored ZIP entries, a manifest made here, hashes over the entries.
enum PackScriptsFixture {
    static let script = """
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

    /// The runtime character: Appear/Vanish for Show/Hide, a looping Talk with mouths for Speaking, Wave, a GREETINGS state; 100 ms frames.
    static let character: [UInt8] = {
        func frame(exit: Int16 = -1, branches: [(target: UInt16, percent: UInt16)] = [], mouths: [MouthOverlayRecord] = []) -> SyntheticFrame {
            SyntheticFrame(layers: [(0, 0, 0)], ticks: 10, exit: exit, branches: branches, mouths: mouths)
        }
        let mouths = (0..<7).map { t in MouthOverlayRecord(type: UInt8(t), replaceFlag: 0, imageIndex: UInt32(1 + t % 2), x: 2, y: 2, unknownX: 0, unknownY: 0) }
        var c = SyntheticAcs()
        c.width = 24; c.height = 20
        c.images = [.filled(8, 6, 1), .filled(4, 2, 2), .filled(4, 2, 3)]
        c.animations = ["Greet", "Wave", "Appear", "Vanish"].map { SyntheticAnimation($0, frames: [frame(), frame()]) }
            + [SyntheticAnimation("Talk", frames: [frame(exit: 1, branches: [(0, 100)], mouths: mouths), frame()])]
        c.states = [("SHOWING", ["Appear"]), ("HIDING", ["Vanish"]), ("SPEAKING", ["Talk"]), ("GREETINGS", ["Greet", "Wave"])]
        return c.build()
    }()

    /// MPEG-1 Layer III, 32 kHz, 32 kbit/s, mono: 144-byte frames of 36 ms (CP §8.1).
    static func mp3(_ frames: Int) -> [UInt8] { (0..<frames).flatMap { _ in [0xFF, 0xFB, 0x18, 0xC0] + [UInt8](repeating: 0, count: 140) } }

    static func sha(_ b: [UInt8]) -> String { SHA256.hash(data: b).map { String(format: "%02x", $0) }.joined() }

    static func json(_ s: String) -> String {
        "\"" + s.unicodeScalars.map { $0 == "\"" ? "\\\"" : $0 == "\\" ? "\\\\" : String($0) }.joined() + "\""
    }

    /// The package bytes. `tamper` replaces an entry's bytes after its hash was taken; `hostCharacter` is the manifest's requirement.
    static func package(requires: String = "1.0", script: String = script, hostCharacter: String = "helper",
                        tamper: (String, [UInt8]) -> [UInt8] = { $1 }) -> [UInt8] {
        var entries: [(kind: String, path: String, data: [UInt8], members: String)] = []
        func add(_ kind: String, _ path: String, _ data: [UInt8], _ members: String) { entries.append((kind, path, data, members)) }
        add("characters", "characters/guide.acs", character, "\"id\":\"guide\"")
        for (language, prefix) in [("en", "\"en:\""), ("cs", "\"cs:\"")] {
            add("scripts", "scripts/main.\(language).charscript", Array(script.replacingOccurrences(of: "PREFIX", with: prefix).utf8),
                "\"id\":\"main\",\"language\":\"\(language)\",\"entries\":[\"Main\"],\"hostCharacters\":[\(json(hostCharacter))]")
        }
        add("resources", "resources/greeting.en.txt", Array("Hello".utf8), "\"id\":\"greeting\",\"language\":\"en\",\"type\":\"text/plain\"")
        add("resources", "resources/greeting.cs.txt", [0xEF, 0xBB, 0xBF] + Array("Ahoj".utf8), "\"id\":\"greeting\",\"language\":\"cs\",\"type\":\"text/plain\"")
        add("resources", "resources/hi.wav", SyntheticAcs.pcm16(ms: 400), "\"id\":\"hi-wav\",\"type\":\"audio/wav\"")
        add("resources", "resources/hi.mp3", mp3(10), "\"id\":\"hi-mp3\",\"type\":\"audio/mpeg\",\"durationMs\":360")
        func items(_ kind: String) -> String {
            entries.filter { $0.kind == kind }.map { "{\($0.members),\"path\":\"\($0.path)\",\"size\":\($0.data.count),\"sha256\":\"\(sha($0.data))\"}" }
                .joined(separator: ",")
        }
        let manifest = "{\"characterpack\":\"1.0\",\"id\":\"org.example.complete\",\"version\":\"1.0.0\",\"name\":\"Complete\","
            + "\"languages\":[\"en\",\"cs\"],\"requires\":{\"characterScript\":\"\(requires)\"},"
            + "\"characters\":[\(items("characters"))],\"scripts\":[\(items("scripts"))],\"resources\":[\(items("resources"))]}"
        return storedZip([("characterpack.json", Array(manifest.utf8))] + entries.map { ($0.path, tamper($0.path, $0.data)) })
    }

    /// A ZIP of stored entries.
    static func storedZip(_ files: [(String, [UInt8])]) -> [UInt8] {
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

    static func open(_ bytes: [UInt8]) throws -> CharacterPack {
        let opened = try CharacterPack.open(bytes)
        #expect(opened.error == nil, "\(String(describing: opened.error))")
        return opened.pack!
    }
}

/// A reference that does not keep `object` alive (leak checks).
func weakReference(_ object: AnyObject) -> () -> AnyObject? { { [weak object] in object } }

/// A script host on a manual clock for the bridge tests.
final class PackRig {
    let clock = ManualClock()
    let agents: AgentHost
    let host: ScriptHost
    var said: [String] = []

    init() {
        agents = AgentHost(clock: clock)
        host = try! ScriptHost(agentHost: agents, clock: clock)
    }

    func agent(_ name: String) -> CharacterAgent {
        var o = AgentOptions(); o.name = name; o.initialVisibility = .visible; o.idle = IdleOptions(enabled: false)
        return try! agents.load(bytes: PackScriptsFixture.character, sourceName: name, options: o)
    }

    func listen(_ instance: ScriptHostInstance) {
        instance.onEventRaised = { [unowned self] e in said.append((e.arguments.first?.stringValue ?? e.name) + " @" + String(Int(host.processedTime))) }
    }

    func close() {
        try? host.dispose()
        for agent in agents.agents { agents.unload(agent) }
    }
}

/// The pack bridge's run path (CharacterPack.md §12.2, CharacterScript.md §8.1, §10.3): a complete synthetic package — a character, a
/// script in two languages, localized text, WAV and MP3 speech, manifest and hashes — opened, validated deep and run headless through
/// the Swift SDK on a manual clock; `script-unsupported` without parsing; the manifest's host requirements with exact names; resource
/// failures at first use.
@Suite struct PackScriptsTests {
    static func runHeadless(_ pack: CharacterPack, _ languages: [String]?) throws -> (said: [String], runtime: [AgentEvent], execution: ScriptHostExecution, rig: PackRig) {
        let loaded = try PackScripts.loadScript(pack, id: "main", languages: languages)
        #expect(loaded.succeeded, "\(String(describing: loaded.error))")
        let rig = PackRig()
        var bindings = ScriptBindings(); bindings.bindCharacter("helper", to: rig.agent("helper"))
        let created = try loaded.createInstance(on: rig.host, bindings: bindings)
        #expect(created.succeeded, "\(created.refusals) \(created.diagnostics)")
        let instance = try created.get()
        rig.listen(instance)
        let execution = try instance.run().get()
        let runtime = try rig.host.advance(to: 10_000).runtimeEvents
        return (rig.said, runtime, execution, rig)
    }

    static func speechEnds(_ events: [AgentEvent]) -> [Double] {
        events.compactMap { if case .speechEnded = $0.kind { $0.timeMs } else { nil } }
    }

    @Test func aCompletePackageValidatesDeepAndRunsHeadless() throws {
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package())
        defer { pack.close() }
        let report = try pack.validate(.deep, scriptChecker: ScriptPackChecker())
        #expect(report.result == .valid, "\(report.diagnostics)")

        let (said, runtime, execution, rig) = try Self.runHeadless(pack, nil)
        defer { rig.close() }
        #expect(execution.state == .completed, "\(String(describing: execution.error))")
        // Show (Appear: 2 frames) ends at 200; the WAV speech lasts its 400 ms of audio (200–600) and the request ends with the release
        // frame of the held Speaking animation (RT §4.1) at 700; the MP3 speech its declared 360 ms (700–1060), its request at 1160;
        // Wave has 2 frames.
        #expect(said == ["en:Hello @200", "done @1360"])
        #expect(Self.speechEnds(runtime) == [600, 1060])
        #expect(rig.agents.agents.count == 2)               // the host-bound helper and the script's guide
    }

    @Test func theVariantLanguageSelectsTheResources() throws {
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package())
        defer { pack.close() }
        do {
            let (said, _, execution, rig) = try Self.runHeadless(pack, ["cs-CZ"])
            defer { rig.close() }
            #expect(execution.state == .completed)
            #expect(said.first == "cs:Ahoj @200")             // the cs variant, its cs text, the byte-order mark removed
        }
        let loaded = try PackScripts.loadScript(pack, id: "main", languages: ["cs"])
        #expect(loaded.language == "cs")
        #expect(loaded.entry?.path == "scripts/main.cs.charscript")
        let resources = loaded.resolver!.resources!, characters = loaded.resolver!.characters!
        let greeting = try resources("greeting")
        #expect(greeting?.language == "cs" && greeting?.mediaType == "text/plain")
        #expect(try resources("hi-mp3")?.durationMs == 360)
        #expect(try resources("missing") == nil)
        #expect(try characters("missing") == nil)
        #expect(try characters("guide") != nil)
    }

    @Test func aPackageThatRequiresANewerLanguageIsUnsupportedWithoutParsing() throws {
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package(requires: "1.1"))
        defer { pack.close() }
        let loaded = try PackScripts.loadScript(pack, id: "main")
        #expect(!loaded.succeeded)
        #expect(loaded.error?.code == PackCodes.scriptUnsupported)
        #expect(loaded.entry == nil)
        #expect(loaded.diagnostics.isEmpty)
        #expect(throws: PackDiagnostic.self) { _ = try loaded.get() }
        let rig = PackRig()
        defer { rig.close() }
        do { _ = try loaded.createInstance(on: rig.host); Issue.record("no misuse") } catch let e as ScriptHostMisuseError {
            #expect(e.kind == .invalidOperation)
        }
    }

    @Test func readAndParseErrorsAreReported() throws {
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package())
        defer { pack.close() }
        #expect(try PackScripts.loadScript(pack, id: "other").error?.code == PackCodes.unknownId)

        let broken = try PackScriptsFixture.open(PackScriptsFixture.package(tamper: { path, data in path.hasSuffix(".charscript") ? data.dropLast() + [0x20] : data }))
        defer { broken.close() }
        // The entry's hash no longer matches: the read fails its integrity check before parsing.
        #expect(try PackScripts.loadScript(broken, id: "main").error?.code == PackCodes.integrity)

        let invalid = try PackScriptsFixture.open(PackScriptsFixture.package(script: "Version 1.0\nPublic Sub Main(\n"))
        defer { invalid.close() }
        let parsed = try PackScripts.loadScript(invalid, id: "main")
        #expect(parsed.error?.code == PackCodes.scriptInvalid)
        #expect(parsed.error?.path == "scripts/main.en.charscript")
        #expect(parsed.error?.detail == parsed.diagnostics.first { $0.isError }?.code)
        #expect(parsed.tree == nil)
        // invalid limits are SDK misuse
        var limits = ScriptLimits.default; limits.maxStringLength = 70_000
        #expect(throws: ScriptLimits.OutOfRange.self) { _ = try PackScripts.loadScript(pack, id: "main", limits: limits) }
        // a closed package is invalid package input
        pack.close()
        #expect(throws: (any Error).self) { _ = try PackScripts.loadScript(pack, id: "main") }
    }

    @Test func theManifestsHostRequirementsAreChecked() throws {
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package())
        defer { pack.close() }
        let loaded = try PackScripts.loadScript(pack, id: "main")
        let rig = PackRig()
        defer { rig.close() }
        let refused = try loaded.createInstance(on: rig.host)
        #expect(refused.refusals == [PackCodes.scriptRequirements])
        #expect(rig.host.instances.isEmpty)
    }

    /// Host binding names are data and match the manifest exactly (CS §4.2, §10.1; the 14D.1 correction): another ASCII case, another
    /// case of a non-ASCII letter or another normalization form is another name.
    @Test(arguments: [("helper", "Helper"), ("helper", "HELPER"), ("Sová", "sová"), ("Sová", "Sova\u{301}"), ("Sova\u{301}", "Sová")])
    func hostBindingNamesMustMatchTheManifestExactly(required: String, bound: String) throws {
        let script = PackScriptsFixture.script.replacingOccurrences(of: "HostCharacter(\"helper\")", with: "HostCharacter(\"\(required)\")")
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package(script: script, hostCharacter: required))
        defer { pack.close() }
        let loaded = try PackScripts.loadScript(pack, id: "main")
        #expect(loaded.succeeded, "\(String(describing: loaded.error))")
        let rig = PackRig()
        defer { rig.close() }
        var bindings = ScriptBindings(); bindings.bindCharacter(bound, to: rig.agent("x"))
        let refused = try loaded.createInstance(on: rig.host, bindings: bindings)
        #expect(refused.refusals == [PackCodes.scriptRequirements])
        #expect(rig.host.instances.isEmpty)
        // the exact name is accepted
        var exact = ScriptBindings(); exact.bindCharacter(required, to: rig.agent("y"))
        #expect(try loaded.createInstance(on: rig.host, bindings: exact).succeeded)
    }

    @Test func aResourceThatFailsItsCheckIs1042AtFirstUse() throws {
        // The WAV entry is replaced after hashing: the package opens (entries are read lazily), the script fails at the Speak.
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package(tamper: { path, data in path == "resources/hi.wav" ? data.dropLast(2) + [0xFF, 0xFF] : data }))
        defer { pack.close() }
        let (said, _, execution, rig) = try Self.runHeadless(pack, nil)
        defer { rig.close() }
        #expect(said == ["en:Hello @200"])
        #expect(execution.state == .failed)
        #expect(execution.error?.number == 1042)
    }

    @Test func entriesReadBeforeClosingStayValid() throws {
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package())
        let resolver = PackScripts.createResolver(pack, languages: ["en"])
        let early = try resolver.resources!("greeting")!
        let late = try resolver.resources!("greeting")!          // a separate, unread resource object
        let rig = PackRig()
        defer { rig.close() }
        let bindings = ScriptBindings(resolver: ScriptResolver(resources: { $0 == "a" ? early : late }))
        let tree = CharacterScript.parse("""
            Version 1.0
            Event Said(ByVal Text As String)
            Public Sub A()
                RaiseEvent Said(LoadResString("a"))
            End Sub
            Public Sub B()
                RaiseEvent Said(LoadResString("b"))
            End Sub
            """).tree!
        let instance = try rig.host.createInstance(tree, bindings: bindings).get()
        rig.listen(instance)
        _ = try instance.run("A").get()
        _ = try rig.host.advance(to: 0)
        pack.close()
        _ = try instance.run("A").get()
        _ = try rig.host.advance(to: 1)
        #expect(rig.said == ["Hello @0", "Hello @0"])            // each run is taken by the settle at T
        // A resource first used after closing cannot be read: 1042 (CS §10.3, CP §12).
        let execution = try instance.run("B").get()
        _ = try rig.host.advance(to: 2)
        #expect(execution.error?.number == 1042)
    }

    @Test(arguments: [
        ("Set G = LoadCharacter(\"robot\")", "character-unresolved"),
        ("Set G = LoadCharacter(\"guide\")\n    G.Play \"Dance\"", "unknown-animation"),
        ("Set G = LoadCharacter(\"guide\")\n    G.PlayState \"FLYING\"", "unknown-state"),
        ("Dim R As Resource\n    Set R = LoadResource(\"nothing\")", "resource-unresolved"),
        ("RaiseEvent Said(LoadResString(\"nothing\"))", "resource-unresolved"),
    ])
    func unresolvedPackageNamesRefuseTheInstance(statement: String, code: String) throws {
        // CS §9.7, §14: resolution failures at createInstance are diagnostics; no instance is created.
        let script = "Version 1.0\nEvent Said(ByVal Text As String)\nDim G As Character\nDim Host As Character\nPublic Sub Main()\n    "
            + "Set Host = HostCharacter(\"helper\")\n    " + statement + "\nEnd Sub\n"
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package(script: script))
        defer { pack.close() }
        let loaded = try PackScripts.loadScript(pack, id: "main")
        #expect(loaded.succeeded, "\(String(describing: loaded.error))")
        let rig = PackRig()
        defer { rig.close() }
        var bindings = ScriptBindings(); bindings.bindCharacter("helper", to: rig.agent("helper"))
        let created = try loaded.createInstance(on: rig.host, bindings: bindings)
        #expect(!created.succeeded)
        #expect(created.refusals.contains(code))
        #expect(created.diagnostics.contains { $0.code == code && $0.isError })
        #expect(rig.host.instances.isEmpty)
    }

    @Test func theEnvironmentDescribesThePackageForTheVariant() throws {
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package())
        defer { pack.close() }
        let en = try PackScripts.loadScript(pack, id: "main", languages: ["en"])
        let characters = en.characterDescriptions ?? []
        #expect(characters.count == 1)
        #expect(characters.first?.id == "guide")
        #expect(characters.first?.animations.contains("Wave") == true)
        #expect(characters.first?.states.contains("GREETINGS") == true)
        #expect(characters.first?.isInvalid == false)
        // The en variant sees the en greeting only; the neutral resources and the MP3's declared duration.
        #expect((en.resourceDescriptions ?? []).map { "\($0.id) \($0.language ?? "-")" } == ["greeting en", "hi-wav -", "hi-mp3 -"])
        #expect(en.resourceDescriptions?.first { $0.id == "hi-mp3" }?.durationMs == 360)
        let cs = try PackScripts.loadScript(pack, id: "main", languages: ["cs"])
        #expect(cs.resourceDescriptions?.first { $0.id == "greeting" }?.language == "cs")
    }

    @Test func anUnreadableCharacterIsDescribedAsInvalid() throws {
        let pack = try PackScriptsFixture.open(PackScriptsFixture.package(tamper: { path, data in
            path == "characters/guide.acs" ? data.dropLast() + [data[data.count - 1] ^ 0xFF] : data
        }))
        defer { pack.close() }
        let loaded = try PackScripts.loadScript(pack, id: "main")
        #expect(loaded.characterDescriptions?.count == 1 && loaded.characterDescriptions?.first?.isInvalid == true)
        let rig = PackRig()
        defer { rig.close() }
        var bindings = ScriptBindings(); bindings.bindCharacter("helper", to: rig.agent("helper"))
        #expect(try !loaded.createInstance(on: rig.host, bindings: bindings).succeeded)
    }

    /// Repeated load/create/run/dispose through the bridge: package, resolver, host and instance are released (no retain cycles; the
    /// resolver keeps the package alive only while it is referenced).
    @Test func repeatedPackRunsAreReleased() throws {
        var references = [() -> AnyObject?]()
        for _ in 0..<5 {
            do {
                let pack = try PackScriptsFixture.open(PackScriptsFixture.package())
                let (said, _, execution, rig) = try Self.runHeadless(pack, nil)
                #expect(said == ["en:Hello @200", "done @1360"])
                let instance = execution.instance
                rig.close()
                pack.close()
                references += ([pack, rig, rig.host, execution] as [AnyObject]).map(weakReference)
                if let instance { references.append(weakReference(instance)) }
            }
        }
        #expect(references.allSatisfy { $0() == nil })
    }
}

/// The resource language of a script running from a package (CharacterPack.md §9, *Scripts from a package*): a variant in language L
/// resolves `LoadResource` and `LoadResString` with `[L]` only (then the neutral variant, then the package's languages), whatever the host
/// prefers, and gets exactly the variants deep validation describes for it (§12.1); the language-neutral variant uses the host's
/// preferences, or the package's languages. The conformance fixtures P07 test the same through the conformance runner.
@Suite struct PackScriptResourceLanguageTests {
    static let script = "Version 1.0\nPublic Sub Main()\n    Dim T As String\n    T = LoadResString(\"greeting\")\nEnd Sub\n"

    /// A package with the given languages, one script variant per entry of `scripts` (id, language) and, for each language of `resources`
    /// (nil = neutral), a `greeting` text and a `voice` MP3 whose duration is 36 ms × (index + 1) × 5, so every variant has its own duration.
    static func package(_ languages: [String], _ scripts: [(id: String, language: String?)], _ resources: [String?]) throws -> CharacterPack {
        typealias F = PackScriptsFixture
        var files: [(String, [UInt8])] = []
        func item(_ path: String, _ data: [UInt8], _ members: String) -> String {
            files.append((path, data))
            return "{\(members),\"path\":\"\(path)\",\"size\":\(data.count),\"sha256\":\"\(F.sha(data))\"}"
        }
        func language(_ tag: String?) -> String { tag.map { ",\"language\":\(F.json($0))" } ?? "" }
        let characters = item("characters/guide.acs", F.character, "\"id\":\"guide\"")
        let scriptItems = scripts.map { s in
            item("scripts/\(s.id).\(s.language?.lowercased() ?? "neutral").charscript", Array(script.utf8),
                 "\"id\":\(F.json(s.id)),\"entries\":[\"Main\"]" + language(s.language))
        }
        var resourceItems: [String] = []
        for (i, tag) in resources.enumerated() {
            let name = tag?.lowercased() ?? "neutral"
            resourceItems.append(item("resources/greeting.\(name).txt", Array("greeting \(name)".utf8),
                                      "\"id\":\"greeting\",\"type\":\"text/plain\"" + language(tag)))
            resourceItems.append(item("resources/voice.\(name).mp3", F.mp3(5 * (i + 1)),
                                      "\"id\":\"voice\",\"type\":\"audio/mpeg\",\"durationMs\":\(36 * 5 * (i + 1))" + language(tag)))
        }
        let manifest = "{\"characterpack\":\"1.0\",\"id\":\"org.example.resource-languages\",\"version\":\"1.0.0\",\"name\":\"Resource languages\","
            + "\"languages\":[\(languages.map(F.json).joined(separator: ","))],\"requires\":{\"characterScript\":\"1.0\"},"
            + "\"characters\":[\(characters)],\"scripts\":[\(scriptItems.joined(separator: ","))],\"resources\":[\(resourceItems.joined(separator: ","))]}"
        return try F.open(F.storedZip([("characterpack.json", Array(manifest.utf8))] + files))
    }

    /// The languages the bridge's resolver selects for greeting and voice, the voice's duration, and the descriptions the binding
    /// validates against.
    static func resolve(_ pack: CharacterPack, _ script: String, _ languages: [String]?) throws
        -> (greeting: String?, voice: String?, durationMs: Int?, environment: [ScriptResourceDescription]) {
        let loaded = try PackScripts.loadScript(pack, id: script, languages: languages)
        #expect(loaded.succeeded, "\(String(describing: loaded.error))")
        let resources = try #require(loaded.resolver?.resources)
        let greeting = try #require(try resources("greeting"))
        let voice = try #require(try resources("voice"))
        return (greeting.language, voice.language, voice.durationMs, loaded.resourceDescriptions ?? [])
    }

    static func pairs(_ environment: [ScriptResourceDescription]) -> [String] {
        environment.map { "\($0.id) \($0.language ?? "-")" }.sorted()
    }

    @Test(arguments: [nil, ["cs"], ["cs", "en"], ["en"], ["de"], ["en", "cs"]] as [[String]?])
    func aLocalizedScriptUsesOnlyItsOwnLanguageThenTheNeutralVariant(host: [String]?) throws {
        // neutral and en resources, no cs: a cs script gets the neutral variants, never en (the host's or the package's first language)
        let pack = try Self.package(["en", "cs"], [("story", "cs")], [nil, "en"])
        defer { pack.close() }
        let r = try Self.resolve(pack, "story", host)
        #expect(r.greeting == nil && r.voice == nil)
        #expect(r.durationMs == 180)
        // validation and running agree (CP §9, §12.1)
        #expect(Self.pairs(r.environment) == ["greeting -", "voice -"])
        #expect(r.environment.first { $0.id == "voice" }?.durationMs == 180)
    }

    @Test func anExactMatchWins() throws {
        let pack = try Self.package(["en", "cs"], [("story", "cs")], [nil, "en", "cs"])
        defer { pack.close() }
        let r = try Self.resolve(pack, "story", ["en"])
        #expect(r.greeting == "cs" && r.voice == "cs" && r.durationMs == 540)
        #expect(r.environment.allSatisfy { $0.language == "cs" })
    }

    @Test func aRegionalVariantShortensItsOwnTagOnly() throws {
        // cs-CZ → cs (RFC 4647 lookup, step 1); the host's en takes no part
        let pack = try Self.package(["en", "cs", "cs-CZ"], [("story", "cs-CZ")], [nil, "en", "cs"])
        defer { pack.close() }
        let r = try Self.resolve(pack, "story", ["en"])
        #expect(r.greeting == "cs" && r.voice == "cs" && r.durationMs == 540)
    }

    @Test func withoutANeutralVariantThePackageLanguagesDecideNotTheHost() throws {
        // step 3: the first of the package's languages that has a variant (de), as validation describes, although the host prefers en
        let pack = try Self.package(["de", "en", "cs"], [("story", "cs")], ["de", "en"])
        defer { pack.close() }
        for host in [nil, ["en"]] as [[String]?] {
            let r = try Self.resolve(pack, "story", host)
            #expect(r.greeting == "de" && r.voice == "de" && r.durationMs == 180)
            #expect(r.environment.map(\.language) == ["de", "de"])
        }
    }

    @Test func aNeutralScriptUsesTheHostsPreferencesOrThePackagesLanguages() throws {
        let pack = try Self.package(["en", "cs"], [("story", nil)], [nil, "en", "cs"])
        defer { pack.close() }
        func pick(_ host: [String]?) throws -> String {
            let r = try Self.resolve(pack, "story", host)
            return "\(r.greeting ?? "-") \(r.voice ?? "-") \(r.durationMs ?? -1)"
        }
        #expect(try pick(nil) == "en en 360")                 // the package's languages: en first
        #expect(try pick(["cs"]) == "cs cs 540")
        #expect(try pick(["de"]) == "- - 180")
        #expect(try pick(["de", "cs-CZ"]) == "cs cs 540")
        // a neutral variant is validated against every resource variant (CP §12.1)
        #expect(try Self.resolve(pack, "story", ["cs"]).environment.count == 6)
    }

    /// For a localized variant every resolved resource equals the description of its id that the binding validates against (CF §14.5).
    @Test(arguments: [nil, ["en"], ["de", "cs"]] as [[String]?])
    func theResolverAgreesWithTheEnvironmentOfALocalizedScript(host: [String]?) throws {
        let pack = try Self.package(["de", "en", "cs"], [("story", "cs"), ("story", "en")], [nil, "de", "cs"])
        defer { pack.close() }
        let loaded = try PackScripts.loadScript(pack, id: "story", languages: host)
        #expect(loaded.language != nil)
        let resources = try #require(loaded.resolver?.resources)
        let environment = loaded.resourceDescriptions ?? []
        #expect(environment.count == 2)
        for description in environment {
            let resolved = try #require(try resources(description.id))
            #expect(resolved.language == description.language && resolved.mediaType == description.type && resolved.durationMs == description.durationMs)
        }
    }
}
