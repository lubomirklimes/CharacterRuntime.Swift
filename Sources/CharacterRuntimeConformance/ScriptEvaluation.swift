// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeScript

/// The fixture kind `script-eval` (Conformance.md §13.4): the input is decoded, the script parsed and validated, and the entry run on
/// the headless engine (`ScriptEvalRunner`): one instance with no characters, host objects or resources, advanced to each `Sleep`
/// deadline while the execution sleeps.
enum ScriptEvaluation {
    static func execute(_ input: [String: CValue], named: @escaping (String) throws -> [UInt8]) throws -> CValue {
        try ScriptKinds.members(input, "script-eval", "source", "sourceBase64", "entry", "arguments", "seed", "limits")
        // Validation first: a script with an error is {"diagnostics": …} as in §13.3. The instance has no characters, resources or host
        // objects, so nothing is resolved against an environment.
        let diagnostics = try ScriptKinds.check(input, nil)
        if diagnostics.contains(where: { $0.isError }) { return .object(["diagnostics": ScriptKinds.diagnostics(diagnostics, withSeverity: true)]) }

        var positional: [ScriptValue]?
        var named: [(name: String, value: ScriptValue)]?
        switch input["arguments"] {
        case nil, .null?: break
        case .object(let map)?:
            named = try map.keys.sorted(by: { $0.utf16.lexicographicallyPrecedes($1.utf16) }).map { ($0, try TypedValues.fromTyped(map[$0]!)) }
        case .list(let list)?: positional = try list.map(TypedValues.fromTyped)
        default: throw ConformanceError("fixture", "'arguments' is a list of typed values or an object of named typed values.")
        }
        let entry = input["entry"] != nil ? try In.text(.object(input), "entry") : "Main"
        let seed = In.int(.object(input), "seed", 0)
        let result = try ScriptEvalRunner.run(utf8: try ScriptKinds.source(input), entry: entry, positional: positional, named: named, seed: seed,
                                              limits: try ScriptKinds.limits(input), advanceBudget: ScriptKinds.advanceBudget(input))
        if let diagnostics = result.diagnostics { return .object(["diagnostics": ScriptKinds.diagnostics(diagnostics, withSeverity: true)]) }
        if let refused = result.refused { return refusedResult(refused) }
        return self.result(result.status!, result.raised.map { ($0.event, $0.arguments) },
                           result.errors.map { (Int64($0.number), Int64($0.statement), $0.handled) },
                           result.error.map { (Int64($0.number), Int64($0.statement)) })
    }

    /// The canonical `script-eval` result (CF §13.4): `status` ∈ completed, failed, ended, running; `raised` every `RaiseEvent` as
    /// (declared event name, arguments); `errors` every `script-error` event as (number, statement, handled); `error` the execution's
    /// final error.
    static func result(_ status: String, _ raised: [(String, [ScriptValue])], _ errors: [(Int64, Int64, Bool)], _ error: (Int64, Int64)?) -> CValue {
        .object([
            "status": .string(status),
            "raised": .list(raised.map { .list([.string($0.0), .list($0.1.map(TypedValues.toTyped))]) }),
            "errors": .list(errors.map { .object(["number": .int($0.0), "statement": .int($0.1), "handled": .bool($0.2)]) }),
            "error": error.map { .object(["number": .int($0.0), "statement": .int($0.1)]) } ?? .null,
        ])
    }

    /// The result when `createInstance` or `run` refuses (CF §13.4): the sorted refusal codes.
    static func refusedResult(_ codes: [String]) -> CValue {
        .object(["refused": .list(codes.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }.map { .string($0) })])
    }
}
