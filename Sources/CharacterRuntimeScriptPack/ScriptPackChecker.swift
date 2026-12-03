// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeScript
import CharacterRuntimePack

/// The pack bridge's script checker (CharacterPack.md §12.2, CharacterScript.md §14): implements the Pack module's port
/// `PackScriptChecker` with the CharacterScript `parse`, `validate` and `inspect` operations (CS §10.1). At the `content` level a script
/// is parsed; at the `deep` level it is validated against the package environment (characters with their animation and state names, the
/// resources visible to the variant, and the host interface descriptions the caller supplied). The pack maps the result (CP §12.2): this
/// checker reports CharacterScript diagnostics and facts unchanged.
public final class ScriptPackChecker: PackScriptChecker {
    /// The CharacterScript version the checker declares.
    public let supportedVersion: PackVersion

    /// A checker for the CharacterScript version this SDK implements (CS §3.1).
    public convenience init() {
        self.init(supportedVersion: PackVersion(major: CharacterScript.supportedMajor, minor: CharacterScript.supportedMinor))
    }

    /// A checker that declares `supportedVersion` (conformance models older and newer checkers with it, Conformance.md §14.4); the
    /// analysis is always this SDK's.
    package init(supportedVersion: PackVersion) { self.supportedVersion = supportedVersion }

    public func check(_ request: ScriptCheckRequest) -> ScriptCheckResult {
        let parsed = CharacterScript.parse(utf8: request.bytes)
        // A script that does not parse has no reliable facts (CP §12.2: "null when the script could not be parsed far enough").
        guard let tree = parsed.tree, !tree.hasErrors else { return ScriptCheckResult(diagnostics: Self.map(parsed.diagnostics), facts: nil) }
        let facts = Self.facts(CharacterScript.inspect(tree))
        if request.level != .deep { return ScriptCheckResult(diagnostics: Self.map(parsed.diagnostics), facts: facts) }
        let (environment, interfaceProblems) = Self.environment(request.environment)
        let diagnostics = Self.map(CharacterScript.validate(tree, environment: environment))
        return ScriptCheckResult(diagnostics: interfaceProblems + diagnostics, facts: facts)
    }

    /// The deep-check environment (CP §12.1): host bindings are not part of it — the pack compares the script's host requirements with
    /// the manifest itself (`script-requirements`), so they are left unchecked here.
    static func environment(_ environment: ScriptCheckEnvironment?) -> (ScriptEnvironment, [ScriptCheckDiagnostic]) {
        guard let environment else { return (ScriptEnvironment(), []) }
        var problems: [ScriptCheckDiagnostic] = []
        var interfaces: [ScriptInterfaceDescription] = []
        for json in environment.interfaceDescriptions {
            let (description, diagnostics) = ScriptInterfaceDescription.fromJson(json)
            if let description { interfaces.append(description) }
            problems += map(diagnostics)
        }
        return (ScriptEnvironment(
            characters: environment.characters.map { ScriptCharacterDescription(id: $0.id, animations: $0.animations, states: $0.states) },
            resources: environment.resources.map { ScriptResourceDescription(id: $0.id, type: $0.type, language: $0.language, durationMs: $0.durationMs) },
            // Without descriptions host members are unchecked (unchecked-member), never valid (CS §10.2, CP §12.1).
            interfaces: environment.interfaceDescriptions.isEmpty ? nil : interfaces), problems)
    }

    static func map(_ diagnostics: [ScriptDiagnostic]) -> [ScriptCheckDiagnostic] {
        diagnostics.map {
            ScriptCheckDiagnostic(code: $0.code, severity: $0.isError ? .error : .warning, line: $0.span.startLine, column: $0.span.startColumn, message: $0.message)
        }
    }

    static func facts(_ facts: ScriptFacts) -> ScriptCheckFacts {
        var version: PackVersion?
        if let major = facts.versionMajor, let minor = facts.versionMinor { version = PackVersion(major: major, minor: minor) }
        return ScriptCheckFacts(
            version: version,
            // Entry points take scalar parameters only (CS §3.2; an array parameter is invalid-entry), so isArray is always false.
            publicSubs: facts.entries.map { e in
                ScriptCheckProcedure(name: e.name, parameters: e.parameters.map {
                    ScriptCheckParameter(name: $0.name, type: $0.type.description, byRef: $0.isByRef, optional: $0.isOptional, isArray: false)
                })
            },
            loadCharacterIds: facts.characterIds,
            loadResourceIds: facts.resourceIds,
            loadResStringIds: facts.resStringIds,
            hostCharacters: facts.hostCharacters,
            hostObjects: facts.hostObjects.map { PackHostObject(name: $0.name, interface: $0.interface) })
    }
}
