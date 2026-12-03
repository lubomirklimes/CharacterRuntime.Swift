// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeAcs
import CharacterRuntimeCore

/// The validation levels of CharacterPack.md §12.1 and the mapping of script checker results of §12.2.
final class PackValidator {
    private let pack: CharacterPack
    private let level: PackValidationLevel
    private let checker: PackScriptChecker?
    private let interfaces: [String]
    private var found = [PackDiagnostic]()
    /// Deep character findings, MP3 findings and script checker findings, reported after every entry's read findings in the order of the
    /// levels (§12.1). Diagnostics and facts are kept; entry bytes never are: each entry is read, checked and released before the next one
    /// is read (§13), so at most one entry's bytes are live at a time.
    private var deepCharacters = [PackDiagnostic](), deepResources = [PackDiagnostic](), checkedScripts = [PackDiagnostic]()
    private var uncheckedParts = false
    /// Animation and state names of the characters whose ACS opened (the deep script environment).
    private var opened = [ScriptCheckCharacter]()
    private var facts = [ObjectIdentifier: ScriptCheckFacts]()
    /// The resource variants grouped by id (manifest order), built once; and the deep environment's resources per distinct script
    /// language (ordinal), so deep validation is linear in scripts plus resources rather than scripts × resources².
    private lazy var resourceGroups = ManifestReader.groups(pack.resources, \.id)
    private var visibleResources = [Ordinal?: [ScriptCheckResource]]()

    init(pack: CharacterPack, level: PackValidationLevel, checker: PackScriptChecker?, interfaces: [String]) {
        self.pack = pack; self.level = level; self.checker = checker; self.interfaces = interfaces
    }

    func run() throws -> PackValidationReport {
        found.append(contentsOf: pack.warnings)
        if level >= .content {
            try characters()
            try scripts()
            try resources()
            found.append(contentsOf: deepCharacters)
            found.append(contentsOf: deepResources)
            found.append(contentsOf: checkedScripts)
            if level == .deep { variantParameters() }
        }
        return PackValidationReport.make(found, uncheckedParts: uncheckedParts)
    }

    /// Content: every character read as in §10.2 and opened with the existing readers under the host's decode limits, as `openCharacter`
    /// does, and its GUID compared. Deep: every animation decoded and composed as the runtime prepares it (§12.1); animations an ACS 1.5
    /// reader marks unavailable make the character invalid.
    private func characters() throws {
        for c in pack.characters {
            let result = try pack.openCharacterEntry(c)
            guard let source = result.source else { if let e = result.error { found.append(e) }; continue }
            let character = source.character
            opened.append(ScriptCheckCharacter(id: c.id, animations: character.animations.map(\.name), states: character.states.map(\.name)))
            if level != .deep { continue }
            do {
                if let legacy = source as? Acs15CharacterSource, let damaged = legacy.legacyDocument.unavailable.first {
                    throw AcsFormatError("legacy-" + damaged.category, "Animation '\(damaged.name)' (\(damaged.streamName)): \(damaged.message)")
                }
                for a in 0..<character.animations.count { _ = try AnimationCheck.check(source.document, a) }
            } catch let e as AcsFormatError {
                deepCharacters.append(CharacterPack.characterFailure(c, e))
            } catch {
                deepCharacters.append(CharacterPack.characterFailure(c, AcsFormatError("malformed", "\(error)")))
            }
        }
    }

    /// Content: every resource read as in §10.2 with the content check of its media type. Deep: the MP3 frame walk and the duration
    /// estimate (§8.1). Then the entries this reader can only verify (§14).
    private func resources() throws {
        for r in pack.resources {
            let bytes: [UInt8]
            switch try pack.readEntry(r, mediaType: r.type) {
            case .failure(let error): found.append(error); continue
            case .success(let b): bytes = b
            }
            if level != .deep || !r.type.same("audio/mpeg") { continue }
            switch ContentChecks.Mp3.walkFrames(bytes) {
            case .failure(let problem):
                deepResources.append(.make(PackCodes.contentTypeMismatch, r.path, "The MP3 frame walk fails: " + problem.message))
            case .success(let walk):
                let estimate = walk.estimateMs, duration = r.durationMs ?? 0
                if ContentChecks.Mp3.isDurationMismatch(estimate, duration) {
                    deepResources.append(.make(PackCodes.audioDurationMismatch, r.path, "The frame walk estimates \(estimate) ms; durationMs is \(duration)."))
                }
            }
        }
        // Resources of media types of a newer minor version: inflation, CRC-32 and SHA-256 only (§14).
        for r in pack.unavailableResources {
            if case .failure(let error) = try pack.readEntry(r, mediaType: nil) { found.append(error) }
        }
        // Undeclared entries of a newer minor version (§14): inflation and CRC-32 only. Directory entries have no data (both sizes 0).
        for zip in pack.undeclaredEntries {
            if case .failure(let error) = try pack.inflate(zip) { found.append(error) }
        }
    }

    /// Every script read as in §10.2, then the script steps of §12.1 through the checker port (§12.2), or `script-unchecked` without a
    /// usable checker. Characters are opened first, so the deep environment is complete.
    private func scripts() throws {
        let required = pack.manifest.requiredScriptVersion
        let usable: PackScriptChecker? = checker.flatMap { c in required.map { c.supportedVersion >= $0 } ?? true ? c : nil }
        for s in pack.scripts {
            let bytes: [UInt8]
            switch try pack.readEntry(s, mediaType: nil) {
            case .failure(let error): found.append(error); continue
            case .success(let b): bytes = b
            }
            guard let usable else {
                checkedScripts.append(.make(PackCodes.scriptUnchecked, s.path, checker.map {
                    "The script checker supports CharacterScript \($0.supportedVersion); the package requires \(required.map(\.description) ?? "")."
                } ?? "No script checker: the script was not parsed or validated."))
                continue
            }
            let request = ScriptCheckRequest(bytes: bytes, text: CharacterPack.decodeText(bytes), script: s, level: level == .deep ? .deep : .content,
                                             environment: level == .deep ? environment(s) : nil)
            map(s, usable.check(request))
        }
    }

    private func environment(_ script: PackScriptEntry) -> ScriptCheckEnvironment {
        let key = script.language.map(Ordinal.init)
        let resources: [ScriptCheckResource]
        if let cached = visibleResources[key] { resources = cached } else {
            let visible: [PackResourceEntry]
            if let language = script.language {
                visible = resourceGroups.compactMap { pack.select($0, \.language, [language]) }
            } else { visible = pack.resources }
            resources = visible.map { ScriptCheckResource(id: $0.id, language: $0.language, type: $0.type, durationMs: $0.durationMs) }
            visibleResources[key] = resources
        }
        return ScriptCheckEnvironment(characters: opened, resources: resources, interfaceDescriptions: interfaces)
    }

    private func map(_ s: PackScriptEntry, _ result: ScriptCheckResult) {
        for d in result.diagnostics {
            if d.severity == .error {
                let code = d.code.same("character-unresolved") || d.code.same("resource-unresolved") ? PackCodes.scriptReference : PackCodes.scriptInvalid
                checkedScripts.append(.make(code, s.path, "CharacterScript \(d.code) at \(d.line):\(d.column): \(d.message)", detail: d.code, line: d.line, column: d.column))
            } else {
                checkedScripts.append(PackDiagnostic(code: d.code, severity: .warning, path: s.path, message: "CharacterScript warning at \(d.line):\(d.column): \(d.message)",
                                                     detail: d.code, line: d.line, column: d.column))
                if d.code.same("unchecked-member") || d.code.same("unchecked-name") { uncheckedParts = true }
            }
        }
        guard let f = result.facts else { return }
        facts[ObjectIdentifier(s)] = f
        if let v = f.version, let r = pack.manifest.requiredScriptVersion, v.major != r.major || v > r {
            checkedScripts.append(.make(PackCodes.scriptVersion, s.path, "The script's Version \(v) is not at most requires.characterScript \(r) with the same major."))
        }
        let declared = Set(s.entries.map(\.asciiLowercased)), actual = Set(f.publicSubs.map { $0.name.asciiLowercased })
        if declared != actual {
            checkedScripts.append(.make(PackCodes.scriptEntries, s.path,
                "The script's Public Sub procedures (\(list(f.publicSubs.map(\.name)))) differ from the declared entries (\(list(s.entries)))."))
        }
        if level != .deep { return }
        let hostCharacters = Set(s.hostCharacters.map(Ordinal.init)) == Set(f.hostCharacters.map(Ordinal.init))
        let hostObjects = Set(s.hostObjects.map { Ordinal($0.key) }) == Set(f.hostObjects.map { Ordinal($0.key) })
        if !hostCharacters {
            checkedScripts.append(.make(PackCodes.scriptRequirements, s.path, "The script uses the host characters (\(list(f.hostCharacters))); the entry declares (\(list(s.hostCharacters)))."))
        }
        if !hostObjects {
            checkedScripts.append(.make(PackCodes.scriptRequirements, s.path,
                "The script uses the host objects (\(list(f.hostObjects.map { $0.name + " As " + $0.interface }))); the entry declares (\(list(s.hostObjects.map { $0.name + " As " + $0.interface })))."))
        }
    }

    /// `script-variant-mismatch`: the parameters of each entry differ between variants of one script id (§5.4).
    private func variantParameters() {
        for group in ManifestReader.groups(pack.scripts.filter { facts[ObjectIdentifier($0)] != nil }, \.id) {
            let first = group[0]
            let reference = signatures(facts[ObjectIdentifier(first)]!)
            for s in group.dropFirst() {
                let other = signatures(facts[ObjectIdentifier(s)]!)
                var differing = [String]()
                for (key, value) in reference.entries {
                    if let o = other.map[key], !value.same(o) { differing.append(key) }
                }
                if !differing.isEmpty {
                    let names = differing.map { reference.spelling[$0] ?? $0 }.sorted { $0.asciiLowercased.ordinalPrecedes($1.asciiLowercased) }
                    found.append(.make(PackCodes.scriptVariantMismatch, s.path, "The parameters of \(names.joined(separator: ", ")) differ from the variant \(first.path)."))
                }
            }
        }
    }

    /// Signatures by lowercase procedure name (first declaration wins), with the declared spelling.
    private func signatures(_ facts: ScriptCheckFacts) -> (map: [String: String], entries: [(String, String)], spelling: [String: String]) {
        var map = [String: String](), entries = [(String, String)](), spelling = [String: String]()
        for p in facts.publicSubs {
            let key = p.name.asciiLowercased
            if map[key] != nil { continue }
            let signature = p.parameters.map {
                "\($0.name.asciiLowercased):\($0.type.asciiLowercased):\($0.byRef ? "ref" : "val"):\($0.optional ? "opt" : "req"):\($0.isArray ? "array" : "scalar")"
            }.joined(separator: ",")
            map[key] = signature; entries.append((key, signature)); spelling[key] = p.name
        }
        return (map, entries, spelling)
    }

    private func list(_ items: [String]) -> String { items.sorted { $0.ordinalPrecedes($1) }.joined(separator: ", ") }
}
