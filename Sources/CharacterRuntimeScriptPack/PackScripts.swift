// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeScript
import CharacterRuntimePack

/// Running scripts from an opened package (CharacterPack.md §12.2): the bridge reads a script variant, refuses a package that requires a
/// newer CharacterScript level (`script-unsupported`, CP §14, without parsing), parses the verified text and builds the CharacterScript
/// resolver (CharacterScript.md §8.1, §10.3) over the package: `LoadCharacter` opens the package's characters
/// (`CharacterPack.openCharacter`), `LoadResource` and `LoadResString` read its resources (`CharacterPack.readResource`) with the
/// language selection of CP §9 for the running variant's language.
public enum PackScripts {
    /// The CharacterScript level this bridge runs (CS §3.1).
    public static let supportedVersion = PackVersion(major: CharacterScript.supportedMajor, minor: CharacterScript.supportedMinor)

    /// The resolver of a script running from `pack` (CP §12.2). `languages` is the language preference list of the running variant (CP §9,
    /// *Scripts from a package*): for a variant in language L, `[L]` only; for the language-neutral variant, the host's preferences (nil:
    /// the package's `languages`).
    /// An unknown or unopenable character resolves to nothing (CS §8.1: error 1031); an unknown resource, or one of a media type this
    /// reader does not support, to nothing (CS §10.3: error 1040). A resource's bytes are read and verified at its first use; an entry that
    /// fails its integrity or content check is error 1042 then (CP §10.2). The resolver keeps the package alive.
    public static func createResolver(_ pack: CharacterPack, languages: [String]? = nil) -> ScriptResolver {
        ScriptResolver(
            characters: { id in
                guard let result = try? pack.openCharacter(id), result.error == nil else { return nil }
                return result.source
            },
            resources: { id in
                guard let entry = pack.selectResource(id, languages: languages) else { return nil }
                return try ScriptResource(id: entry.id, mediaType: entry.type, language: entry.language,
                                          durationMs: isMpeg(entry.type) ? entry.durationMs ?? 0 : nil) {
                    try read(pack, id, languages)
                }
            })
    }

    static func isMpeg(_ type: String) -> Bool {
        let a = Array(type.utf8), b = Array("audio/mpeg".utf8)
        return a.count == b.count && zip(a, b).allSatisfy { ($0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0) == $1 }
    }

    static func read(_ pack: CharacterPack, _ id: String, _ languages: [String]?) throws -> [UInt8] {
        let result: PackResourceResult
        // CP §12: entries already returned stay valid after close; a resource first used after close cannot be read (CS §10.3: 1042).
        do { result = try pack.readResource(id, languages: languages) }
        catch { throw ScriptResourceError("Resource \"\(id)\" was first used after its package was closed.") }
        if let error = result.error { throw ScriptResourceError(error.description) }
        return result.bytes
    }

    /// Reads, checks and parses the variant of script `id` that CP §9 selects for `languages`, and builds its resolver. Errors
    /// (`PackScriptLoadResult.error`): `script-unsupported` (the package requires a CharacterScript level above `supportedVersion`; the
    /// script is not read or parsed), the read errors of `CharacterPack.readScript` (`unknown-id`, `decompression`, `integrity`), and
    /// `script-invalid` carrying the first CharacterScript parse error (CP §12.2), whose diagnostics are in `diagnostics`.
    /// - Throws: `PackInputError.closed` when the package is closed (invalid package input of the SDK); `ScriptLimits.OutOfRange` for
    ///   invalid `limits` (SDK misuse).
    public static func loadScript(_ pack: CharacterPack, id: String, languages: [String]? = nil, limits: ScriptLimits? = nil) throws -> PackScriptLoadResult {
        try loadScript(pack, id, languages, limits, supportedVersion)
    }

    package static func loadScript(_ pack: CharacterPack, _ id: String, _ languages: [String]?, _ limits: ScriptLimits?, _ supported: PackVersion) throws
        -> PackScriptLoadResult {
        if let unsupported = pack.checkScriptSupport(supported) {
            return PackScriptLoadResult(entry: nil, language: nil, tree: nil, resolver: nil, diagnostics: [], error: unsupported)
        }
        let read = try pack.readScript(id, languages: languages)
        guard read.error == nil, let entry = read.entry else {
            return PackScriptLoadResult(entry: read.entry, language: read.language, tree: nil, resolver: nil, diagnostics: [], error: read.error)
        }
        let parsed = try CharacterScript.parse(utf8: read.bytes, limits: limits ?? .default)
        guard parsed.success, let tree = parsed.tree else {
            let first = parsed.diagnostics.first { $0.isError }
            let error = PackDiagnostic(code: PackCodes.scriptInvalid, severity: PackCodes.severity(of: PackCodes.scriptInvalid), path: entry.path,
                                       message: first?.message ?? "The script does not parse.", detail: first?.code,
                                       line: first?.span.startLine ?? 0, column: first?.span.startColumn ?? 0)
            return PackScriptLoadResult(entry: entry, language: read.language, tree: nil, resolver: nil, diagnostics: parsed.diagnostics, error: error)
        }
        // CP §9, Scripts from a package: a variant in language L resolves with [L] only, so it gets the variants deep validation describes
        // for it (CP §12.1); the language-neutral variant uses the host's preferences (nil: the package's languages).
        let preferences: [String]? = read.language.map { [$0] } ?? languages
        var result = PackScriptLoadResult(entry: entry, language: read.language, tree: tree, resolver: createResolver(pack, languages: preferences),
                                          diagnostics: parsed.diagnostics, error: nil)
        result.characterDescriptions = describeCharacters(pack)
        result.resourceDescriptions = describeResources(pack, read.language)
        return result
    }

    /// The package's characters as CP §12.1 describes them to the validator: ids with animation and state names.
    static func describeCharacters(_ pack: CharacterPack) -> [ScriptCharacterDescription] {
        pack.characters.map { c in
            if let result = try? pack.openCharacter(c.id), result.error == nil, let source = result.source {
                return ScriptCharacterDescription(id: c.id, animations: source.character.animations.map(\.name), states: source.character.states.map(\.name))
            }
            return ScriptCharacterDescription(id: c.id, animations: [], states: [], isInvalid: true)
        }
    }

    /// The resources visible to a script variant (CP §12.1).
    static func describeResources(_ pack: CharacterPack, _ language: String?) -> [ScriptResourceDescription] {
        let visible: [PackResourceEntry]
        if let language {
            var seen = Set<[UInt8]>(), ids = [String]()
            for r in pack.resources where seen.insert(Array(r.id.utf8)).inserted { ids.append(r.id) }
            visible = ids.compactMap { pack.selectResource($0, languages: [language]) }
        } else {
            visible = pack.resources
        }
        return visible.map { ScriptResourceDescription(id: $0.id, type: $0.type, language: $0.language, durationMs: $0.durationMs) }
    }
}

/// A script variant loaded from a package by `PackScripts.loadScript`.
public struct PackScriptLoadResult {
    /// The selected variant's manifest entry (nil when no script has the id or the package was refused).
    public let entry: PackScriptEntry?
    /// The variant's language, or nil for the language-neutral variant.
    public let language: String?
    /// The parsed script (nil on error).
    public let tree: ScriptSyntaxTree?
    /// The resolver over the package for this variant (nil on error).
    public let resolver: ScriptResolver?
    /// The CharacterScript parse diagnostics (warnings when the load succeeded).
    public let diagnostics: [ScriptDiagnostic]
    /// The CharacterPack diagnostic that refused the load, or nil.
    public let error: PackDiagnostic?
    /// The package's characters with their animation and state names from the ACS headers (CP §12.1); a character that cannot be opened
    /// is described as invalid.
    public internal(set) var characterDescriptions: [ScriptCharacterDescription]?
    /// The resources visible to this variant (CP §12.1): for a variant in language L the variant of each id that CP §9 selects for L; for
    /// the language-neutral variant every resource variant.
    public internal(set) var resourceDescriptions: [ScriptResourceDescription]?

    init(entry: PackScriptEntry?, language: String?, tree: ScriptSyntaxTree?, resolver: ScriptResolver?, diagnostics: [ScriptDiagnostic], error: PackDiagnostic?) {
        self.entry = entry; self.language = language; self.tree = tree; self.resolver = resolver; self.diagnostics = diagnostics; self.error = error
    }

    public var succeeded: Bool { error == nil && tree != nil }

    /// The parsed script; throws the refusing `PackDiagnostic` (invalid package input) when the load failed.
    public func get() throws -> ScriptSyntaxTree {
        if let error { throw error }
        guard let tree else { throw PackDiagnostic(code: PackCodes.scriptInvalid, severity: .error, path: entry?.path ?? "", message: "The script was not loaded.") }
        return tree
    }

    /// Creates an instance of the loaded script on `host` with the host's `bindings` and this variant's resolver (any resolver in
    /// `bindings` is replaced). The manifest's host requirements (CP §5.4 `hostCharacters`, `hostObjects`) are checked first: a name the
    /// host does not bind — names are data and match exactly (CS §4.2, §10.1) — or a host object bound with another interface (interface
    /// names compare ignoring ASCII case), refuses the instance with `script-requirements` (CP §15). The binding then validates the script
    /// against an environment made of the package (its characters with animations and states, the resources visible to this variant) and
    /// the host's bindings: an unresolved `LoadCharacter` or `LoadResource` id, or an unknown animation or state, is a diagnostic and no
    /// instance is created (CS §9.7, §14).
    /// - Throws: `ScriptHostMisuseError` when the script was not loaded, or for misuse of `createInstance`.
    public func createInstance(on host: ScriptHost, bindings: ScriptBindings = ScriptBindings(),
                               options: ScriptInstanceOptions = ScriptInstanceOptions()) throws -> ScriptCreateResult {
        guard succeeded, let tree, let entry else {
            throw ScriptHostMisuseError(.invalidOperation, "The script was not loaded: " + (error?.description ?? "no tree"))
        }
        func exact(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }
        func ascii(_ a: String, _ b: String) -> Bool {
            let x = Array(a.utf8), y = Array(b.utf8)
            func fold(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 0x20 : c }
            return x.count == y.count && zip(x, y).allSatisfy { fold($0) == fold($1) }
        }
        let met = entry.hostCharacters.allSatisfy { name in bindings.characters.contains { exact($0.name, name) } }
            && entry.hostObjects.allSatisfy { required in
                bindings.hostObjects.contains { exact($0.name, required.name) && ascii($0.object.interface.name, required.interface) }
            }
        if !met { return ScriptCreateResult(instance: nil, diagnostics: diagnostics, refusals: [PackCodes.scriptRequirements]) }
        var withResolver = bindings
        withResolver.resolver = resolver
        withResolver.characterDescriptions = characterDescriptions
        withResolver.resourceDescriptions = resourceDescriptions
        return try host.createInstance(tree, bindings: withResolver, options: options)
    }
}
