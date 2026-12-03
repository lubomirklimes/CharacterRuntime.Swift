// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The validation levels of CharacterPack.md §12.1.
public enum PackValidationLevel: Int, Sendable, Comparable {
    /// Everything `open` checks (§10.1, §10.3, §14).
    case structure
    /// + every entry read as in §10.2, every ACS header decoded, every script parsed (through the script checker).
    case content
    /// + every ACS decoded completely, every script validated against the package environment, the MP3 duration estimate.
    case deep
    public static func < (a: PackValidationLevel, b: PackValidationLevel) -> Bool { a.rawValue < b.rawValue }
}

/// The script checker port of CharacterPack.md §12.2. The Pack module defines it and never depends on the CharacterScript module; the
/// pack bridge (CharacterRuntimeScriptPack) implements it with the CharacterScript `parse` and `validate` operations.
public protocol PackScriptChecker: AnyObject {
    /// The highest CharacterScript `major.minor` the checker implements.
    var supportedVersion: PackVersion { get }
    /// Analyses one script variant. Never fails for problems in the script: they are diagnostics of the result.
    func check(_ request: ScriptCheckRequest) -> ScriptCheckResult
}

/// One script variant to check (plain data, §12.2).
public struct ScriptCheckRequest: Sendable {
    /// The verified bytes of the `.charscript` entry (§10.2). The parser decides their encoding (CharacterScript.md §4.1).
    public let bytes: [UInt8]
    /// The bytes decoded as UTF-8 without a leading BOM (invalid sequences replaced by U+FFFD).
    public let text: String
    /// The script entry: id, language, `entries`, `hostCharacters`, `hostObjects`.
    public let script: PackScriptEntry
    /// `.content` (parse) or `.deep` (parse and validate).
    public let level: PackValidationLevel
    /// For `.deep`: the package environment of this variant; nil for content.
    public let environment: ScriptCheckEnvironment?
    public init(bytes: [UInt8], text: String, script: PackScriptEntry, level: PackValidationLevel, environment: ScriptCheckEnvironment?) {
        self.bytes = bytes; self.text = text; self.script = script; self.level = level; self.environment = environment
    }
}

/// The environment of a deep check (§12.1, §12.2): the package's characters, the resources this script variant can receive (§9) and
/// the host interface descriptions the caller supplied.
public struct ScriptCheckEnvironment: Sendable {
    public let characters: [ScriptCheckCharacter]
    /// For a variant with a language: for each resource id, the variant §9 selects for that language. For a language-neutral script
    /// variant, which a host may run with any language: every variant of every resource id.
    public let resources: [ScriptCheckResource]
    /// Interface descriptions (CharacterScript.md §10.2) as JSON texts, passed through unchanged; empty when the caller supplied none.
    public let interfaceDescriptions: [String]
    public init(characters: [ScriptCheckCharacter], resources: [ScriptCheckResource], interfaceDescriptions: [String]) {
        self.characters = characters; self.resources = resources; self.interfaceDescriptions = interfaceDescriptions
    }
}

/// A character of the package with the animation and state names of its ACS header.
public struct ScriptCheckCharacter: Sendable, Hashable {
    public let id: String
    public let animations: [String]
    public let states: [String]
    public init(id: String, animations: [String], states: [String]) { self.id = id; self.animations = animations; self.states = states }
}

/// A resource variant visible to the script: id, resolved language (nil for neutral), media type, declared duration.
public struct ScriptCheckResource: Sendable, Hashable {
    public let id: String
    public let language: String?
    public let type: String
    public let durationMs: Int?
    public init(id: String, language: String?, type: String, durationMs: Int?) { self.id = id; self.language = language; self.type = type; self.durationMs = durationMs }
}

/// The result of `PackScriptChecker.check` (plain data, §12.2).
public struct ScriptCheckResult: Sendable {
    /// The CharacterScript diagnostics (CharacterScript.md §16.3).
    public let diagnostics: [ScriptCheckDiagnostic]
    /// What the pack compares with the manifest; nil when the script could not be parsed far enough to know them.
    public let facts: ScriptCheckFacts?
    public init(diagnostics: [ScriptCheckDiagnostic], facts: ScriptCheckFacts?) { self.diagnostics = diagnostics; self.facts = facts }
}

/// One CharacterScript diagnostic: code, severity and the 1-based line and column of the start of its span.
public struct ScriptCheckDiagnostic: Sendable, Hashable {
    public let code: String
    public let severity: PackSeverity
    public let line: Int
    public let column: Int
    public let message: String
    public init(code: String, severity: PackSeverity, line: Int, column: Int, message: String) {
        self.code = code; self.severity = severity; self.line = line; self.column = column; self.message = message
    }
}

/// The facts of one script (§12.2).
public struct ScriptCheckFacts: Sendable {
    /// The `Version` header; nil when the script has none.
    public var version: PackVersion?
    /// The `Public Sub` procedures (the entry points, CharacterScript.md §3.2) with their parameters.
    public var publicSubs: [ScriptCheckProcedure]
    public var loadCharacterIds: [String]
    public var loadResourceIds: [String]
    public var loadResStringIds: [String]
    /// The `HostCharacter` names the script uses.
    public var hostCharacters: [String]
    /// The `HostObject` names with the interface types of the variables they are assigned to.
    public var hostObjects: [PackHostObject]
    public init(version: PackVersion? = nil, publicSubs: [ScriptCheckProcedure] = [], loadCharacterIds: [String] = [], loadResourceIds: [String] = [],
                loadResStringIds: [String] = [], hostCharacters: [String] = [], hostObjects: [PackHostObject] = []) {
        self.version = version; self.publicSubs = publicSubs; self.loadCharacterIds = loadCharacterIds; self.loadResourceIds = loadResourceIds
        self.loadResStringIds = loadResStringIds; self.hostCharacters = hostCharacters; self.hostObjects = hostObjects
    }
}

/// A procedure and its parameters.
public struct ScriptCheckProcedure: Sendable, Hashable {
    public let name: String
    public let parameters: [ScriptCheckParameter]
    public init(name: String, parameters: [ScriptCheckParameter]) { self.name = name; self.parameters = parameters }
}

/// A parameter: name, declared type name (as CharacterScript spells it, compared ignoring case), passing mode, whether it is optional and
/// whether it is an array parameter.
public struct ScriptCheckParameter: Sendable, Hashable {
    public let name: String
    public let type: String
    public let byRef: Bool
    public let optional: Bool
    public let isArray: Bool
    public init(name: String, type: String, byRef: Bool, optional: Bool, isArray: Bool) {
        self.name = name; self.type = type; self.byRef = byRef; self.optional = optional; self.isArray = isArray
    }
}
