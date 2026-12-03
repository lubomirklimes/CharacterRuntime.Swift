// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

extension CharacterScript {
    /// Static validation (CharacterScript.md §10.1 `validate`, §16.3): the parse diagnostics of the tree followed by the static diagnostics
    /// and, with an `environment`, the resolution of characters, resources, host bindings and interfaces. A tree with parse errors is not
    /// bound (its parse diagnostics are returned). Without interface descriptions host members are reported as `unchecked-member`
    /// warnings, never as valid. Sorted by line, column and code; at most 100.
    public static func validate(_ tree: ScriptSyntaxTree, environment: ScriptEnvironment? = nil) -> [ScriptDiagnostic] {
        if tree.hasErrors { return tree.diagnostics }
        let bound = Binder.bind(tree, environment)
        return ScriptDiagnosticCodes.normalize(tree.diagnostics + bound.diagnostics)
    }

    /// The facts of a script that tools compare without running it (CharacterPack.md §12.2): the version, the entry points with their
    /// parameters, the ids of `LoadCharacter`, `LoadResource` and `LoadResString`, the `HostCharacter` names, the `HostObject` names with
    /// the interface types of their targets, the declared events and the observed event kinds. Names that are not constant expressions
    /// are not facts (they are `dynamic-name` errors of `validate`).
    public static func inspect(_ tree: ScriptSyntaxTree) -> ScriptFacts {
        Binder.bind(tree, nil).facts
    }

    /// Binds a tree for execution (interpreter, `createInstance`): the bound program and every diagnostic (parse, static, resolve). The
    /// program is executable only when `BoundProgram.isExecutable`.
    package static func bind(_ tree: ScriptSyntaxTree, environment: ScriptEnvironment? = nil) -> (program: BoundProgram, diagnostics: [ScriptDiagnostic]) {
        let bound = Binder.bind(tree, environment)
        return (bound.program, ScriptDiagnosticCodes.normalize(tree.diagnostics + bound.diagnostics))
    }
}

/// Facts of a script (CharacterPack.md §12.2), see `CharacterScript.inspect`. Lists keep the order of first appearance and contain each
/// value once.
public struct ScriptFacts: Sendable, Hashable {
    /// The `Version` line (§3.1); nil when it is missing.
    public let versionMajor: Int?
    public let versionMinor: Int?
    /// The `Public Sub` entry points (§3.2) in source order.
    public let entries: [ScriptEntryFact]
    public let characterIds: [String]
    public let resourceIds: [String]
    public let resStringIds: [String]
    public let hostCharacters: [String]
    /// `HostObject` binding names with the interface the script declares for them.
    public let hostObjects: [ScriptHostObjectDescription]
    /// The events the script raises (`Event` declarations, §9.5).
    public let events: [ScriptEventFact]
    /// The observed event kinds (§9.5): handled or taken by `Wait For`.
    public let observedEvents: [ScriptObservedEventFact]
}

/// An entry point and its parameters (§3.2).
public struct ScriptEntryFact: Sendable, Hashable {
    public let name: String
    public let parameters: [ScriptParameterFact]
}

/// A scalar parameter of an entry point or an event; `defaultValue` is the converted default of an optional parameter.
public struct ScriptParameterFact: Sendable, Hashable {
    public let name: String
    public let type: ScriptScalarType
    public let isByRef: Bool
    public let isOptional: Bool
    public let defaultValue: ScriptValue?
    public init(name: String, type: ScriptScalarType, isByRef: Bool = false, isOptional: Bool = false, defaultValue: ScriptValue? = nil) {
        self.name = name; self.type = type; self.isByRef = isByRef; self.isOptional = isOptional; self.defaultValue = defaultValue
    }
}

/// An event declared with `Event` (§9.5).
public struct ScriptEventFact: Sendable, Hashable {
    public let name: String
    public let parameters: [ScriptParameterFact]
}

/// An observed event kind: the `WithEvents` variable, the event, and whether a handler exists (else a `Wait For` takes it).
public struct ScriptObservedEventFact: Sendable, Hashable {
    public let variable: String
    public let event: String
    public let hasHandler: Bool
}
