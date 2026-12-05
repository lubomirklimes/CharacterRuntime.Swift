// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeScript

/// The fixture kinds of the CharacterScript suite (Conformance.md §13): `script-parse` and `script-validate` through the public
/// CharacterScript operations (CS §10.1), `script-eval` (`ScriptEvaluation`), `script-run` (`ScriptRunKind`) and `script-semantic` (`ScriptSemanticKind`). The runner adds no
/// behavior: it decodes the input, calls the implementation and writes down its diagnostics in the canonical form. The input helpers
/// here are shared by the other script kinds.
enum ScriptKinds {
    /// The script host's default per-advance statement budget (CS §9.3; `statementsPerAdvance` of CF §13.1).
    static let defaultAdvanceBudget = 1_000_000

    static func handles(_ kind: String) -> Bool { ["script-parse", "script-validate", "script-eval", "script-run", "script-semantic"].contains(kind) }

    static func execute(_ kind: String, _ input: [String: CValue], named: @escaping (String) throws -> [UInt8]) throws -> CValue {
        switch kind {
        case "script-parse": return try parse(input)
        case "script-validate": return try validate(input)
        case "script-eval": return try ScriptKindRoutes.evaluate(input, named: named)
        case "script-run": return try ScriptKindRoutes.run(input, named: named)
        case "script-semantic": return try ScriptSemanticKind.execute(input)
        default: throw ConformanceError("fixture-kind", "Unknown fixture kind: " + kind)
        }
    }

    // ---------------------------------------------------------------- script-parse (CF §13.2)
    static func parse(_ input: [String: CValue]) throws -> CValue {
        try members(input, "script-parse", "source", "sourceBase64", "limits")
        let parsed = try CharacterScript.parse(utf8: try source(input), limits: try limits(input) ?? .default)
        if parsed.success, let tree = parsed.tree { return .object(["tree": canonical(tree.toCanonical())]) }
        return .object(["diagnostics": diagnostics(parsed.diagnostics, withSeverity: false)])
    }

    // ---------------------------------------------------------------- script-validate (CF §13.3)
    static func validate(_ input: [String: CValue]) throws -> CValue {
        try members(input, "script-validate", "source", "sourceBase64", "limits", "environment")
        let environment = try self.environment(input["environment"].flatMap { $0 == .null ? nil : $0 })
        return .object(["diagnostics": diagnostics(try check(input, environment), withSeverity: true)])
    }

    /// Parse and validate (CS §10.1): the parse diagnostics alone when parsing reports an error (validation needs a tree), otherwise every
    /// diagnostic of the categories parse, static and resolve.
    static func check(_ input: [String: CValue], _ environment: ScriptEnvironment?) throws -> [ScriptDiagnostic] {
        let parsed = try CharacterScript.parse(utf8: try source(input), limits: try limits(input) ?? .default)
        if let tree = parsed.tree, !tree.hasErrors { return CharacterScript.validate(tree, environment: environment) }
        return parsed.diagnostics
    }

    /// The canonical form of a script tree in the conformance value model.
    static func canonical(_ value: ScriptCanonicalValue) -> CValue {
        switch value {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .int(let n): return .int(n)
        case .string(let s): return .string(s)
        case .list(let items): return .list(items.map(canonical))
        case .object(let map): return .object(map.mapValues(canonical))
        }
    }

    /// The canonical diagnostic list (CF §13.1): `{code, severity, line, column}` sorted by line, column, code and then severity
    /// (ordinal); `script-parse` omits the severity.
    static func diagnostics(_ diagnostics: [ScriptDiagnostic], withSeverity: Bool) -> CValue {
        let rows = diagnostics.map { d in (line: Int64(d.span.startLine), column: Int64(d.span.startColumn), code: d.code, severity: d.isError ? "error" : "warning") }
        let sorted = rows.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.line != y.line { return x.line < y.line }
            if x.column != y.column { return x.column < y.column }
            if x.code != y.code { return x.code.utf16.lexicographicallyPrecedes(y.code.utf16) }
            if x.severity != y.severity { return x.severity.utf16.lexicographicallyPrecedes(y.severity.utf16) }
            return a.offset < b.offset
        }.map(\.element)
        return .list(sorted.map { d in
            withSeverity
                ? .object(["code": .string(d.code), "severity": .string(d.severity), "line": .int(d.line), "column": .int(d.column)])
                : .object(["code": .string(d.code), "line": .int(d.line), "column": .int(d.column)])
        })
    }

    // ---------------------------------------------------------------- common input members (CF §13.1)

    /// The script bytes: `source` encoded as UTF-8 without a byte-order mark, or the exact bytes of `sourceBase64`.
    static func source(_ input: [String: CValue]) throws -> [UInt8] {
        let text = input["source"] != nil, bytes = input["sourceBase64"] != nil
        if text == bytes { throw ConformanceError("fixture", "A script fixture has exactly one of 'source' and 'sourceBase64'.") }
        if text {
            guard let s = input["source"]?.string else { throw ConformanceError("fixture", "Input member 'source' (text) is missing.") }
            return Array(s.utf8)
        }
        guard let s = input["sourceBase64"]?.string, let data = Data(base64Encoded: s) else {
            throw ConformanceError("fixture", "'sourceBase64' is not standard base64.")
        }
        return [UInt8](data)
    }

    /// The host limits of CF §13.1 (each member an integer from 1 to twice the CS §17 default); nil for the defaults.
    static func limits(_ input: [String: CValue]) throws -> ScriptLimits? {
        guard let value = input["limits"], value != .null else { return nil }
        guard let members = value.object else { throw ConformanceError("fixture", "'limits' is an object.") }
        var limits = ScriptLimits()
        for (name, value) in members.sorted(by: { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }) {
            guard let n = value.int, n >= 1, n <= Int64(Int32.max) else { throw ConformanceError("fixture", "Limit '\(name)' is not a positive integer.") }
            let v = Int(n)
            switch name {
            case "scriptSize": limits.maxScriptBytes = v
            case "blockNesting": limits.maxBlockNesting = v
            case "parallelNesting": limits.maxParallelNesting = v
            case "expressionDepth": limits.maxExpressionDepth = v
            case "expressionNodes": limits.maxExpressionNodes = v
            case "statements": limits.maxStatements = v
            case "procedures": limits.maxProcedures = v
            case "moduleVariables": limits.maxModuleVariables = v
            case "recordTypes": limits.maxRecordTypes = v
            case "recordFields": limits.maxRecordFields = v
            case "parameters": limits.maxParameters = v
            case "arrayElements": limits.maxArrayElements = v
            case "storageCells": limits.maxStorageCells = v
            case "stringData": limits.maxStringData = v
            case "callDepth": limits.maxCallDepth = v
            case "statementsPerTime": limits.maxStatementsPerTime = v
            case "statementsPerAdvance":
                if v > 2 * defaultAdvanceBudget { throw ConformanceError("fixture", "A limit is outside 1 … twice its default: statementsPerAdvance") }
            case "requestsPerExecution": limits.maxRequestsPerExecution = v
            case "characters": limits.maxCharactersPerInstance = v
            case "queuedEvents": limits.maxQueuedEvents = v
            default: throw ConformanceError("fixture", "Unknown limit '\(name)' (CF §13.1).")
            }
        }
        do { try limits.validate() } catch let e as ScriptLimits.OutOfRange {
            throw ConformanceError("fixture", "A limit is outside 1 … twice its default: " + e.name)
        }
        return limits
    }

    /// The script host's per-advance budget of CF §13.1 `statementsPerAdvance` (CS §9.3 partial advance; not an instance limit), or the
    /// default.
    static func advanceBudget(_ input: [String: CValue]) -> Int {
        if let n = input["limits"]?["statementsPerAdvance"]?.int { return Int(n) }
        return defaultAdvanceBudget
    }

    /// The validation environment of CF §13.3; an absent member is not checked.
    static func environment(_ environment: CValue?) throws -> ScriptEnvironment? {
        guard let environment else { return nil }
        guard let map = environment.object else { throw ConformanceError("fixture", "'environment' is an object.") }
        for key in map.keys where !["characters", "resources", "interfaces", "hostCharacters", "hostObjects"].contains(key) {
            throw ConformanceError("fixture", "Unknown environment member '\(key)' (CF §13.3).")
        }
        func items<T>(_ key: String, _ item: (CValue) throws -> T) throws -> [T]? {
            guard let value = map[key] else { return nil }
            guard let list = value.list else { throw ConformanceError("fixture", "Input member '\(key)' (list) is missing.") }
            return try list.map { x in
                guard x.object != nil else { throw ConformanceError("fixture", "An item of '\(key)' is not an object.") }
                return try item(x)
            }
        }
        func names(_ o: CValue, _ key: String) throws -> [String] {
            try In.list(o, key).map { n in
                guard let s = n.string else { throw ConformanceError("fixture", "'\(key)' lists names.") }
                return s
            }
        }
        var result = ScriptEnvironment()
        result.characters = try items("characters") { c in
            ScriptCharacterDescription(id: try In.text(c, "id"), animations: try names(c, "animations"), states: try names(c, "states"))
        }
        result.resources = try items("resources") { r in
            var duration: Int?
            if let d = r["durationMs"], d != .null {
                guard let ms = d.int, ms >= Int64(Int32.min), ms <= Int64(Int32.max) else { throw ConformanceError("fixture", "'durationMs' is an integer.") }
                duration = Int(ms)
            }
            return ScriptResourceDescription(id: try In.text(r, "id"), type: try In.text(r, "type"), language: In.textOrNil(r, "language"), durationMs: duration)
        }
        result.interfaces = try items("interfaces") { i in
            let (description, problems) = ScriptInterfaceDescription.fromJson(Canonical.serialize(i))
            guard let description else {
                throw ConformanceError("fixture", "Invalid interface description: " + problems.map(\.message).joined(separator: "; "))
            }
            return description
        }
        if map["hostCharacters"] != nil { result.hostCharacters = try names(environment, "hostCharacters") }
        result.hostObjects = try items("hostObjects") { h in ScriptHostObjectDescription(name: try In.text(h, "name"), interface: try In.text(h, "interface")) }
        return result
    }

    /// Refuses input members the kind does not define (a fixture error, CF §12.2).
    static func members(_ input: [String: CValue], _ kind: String, _ allowed: String...) throws {
        for key in input.keys where !allowed.contains(key) { throw ConformanceError("fixture", "'\(key)' is not an input member of \(kind).") }
    }
}
