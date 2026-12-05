// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeScript

/// The fixture kind `script-semantic` (Conformance.md §13.7): parses the source, analyses the tree with the environment through the public
/// semantic model (CS §16.7) and writes down its completeness, symbols, the requested built-in names and the results of the queries in
/// canonical form.
enum ScriptSemanticKind {
    static func execute(_ input: [String: CValue]) throws -> CValue {
        try ScriptKinds.members(input, "script-semantic", "source", "sourceBase64", "limits", "environment", "builtins", "queries")
        let environment = try ScriptKinds.environment(input["environment"].flatMap { $0 == .null ? nil : $0 })
        let parsed = try CharacterScript.parse(utf8: try ScriptKinds.source(input), limits: try ScriptKinds.limits(input) ?? .default)
        guard let tree = parsed.tree else { return .object(["diagnostics": ScriptKinds.diagnostics(parsed.diagnostics, withSeverity: false)]) }
        let model = CharacterScript.analyze(tree, environment: environment)
        let wrapped = CValue.object(input)
        var queries: [CValue] = []
        for q in In.listOrEmpty(wrapped, "queries") {
            guard q.object != nil else { throw ConformanceError("fixture", "A semantic query is an object.") }
            let op = try In.text(q, "op")
            func offset() throws -> Int { model.offset(line: Int(try In.int(q, "line")), column: Int(try In.int(q, "column"))) }
            switch op {
            case "scope": queries.append(.object(["procedure": model.scope(at: try offset()).map { .string($0.name) } ?? .null]))
            case "visible": queries.append(.list(model.visibleSymbols(at: try offset()).map { .object(["name": .string($0.name), "kind": .string($0.kind.rawValue)]) }))
            case "symbol": queries.append(model.symbol(at: try offset()).map(symbol) ?? .null)
            case "signature":
                queries.append(model.signature(at: try offset()).map { .object(["callee": symbol($0.callee), "argument": .int(Int64($0.argumentIndex))]) } ?? .null)
            case "members": queries.append(model.members(of: try In.text(q, "type")).map { .list($0.map(symbol)) } ?? .null)
            default: throw ConformanceError("fixture", "Unknown semantic query: " + op)
            }
        }
        var result: [String: CValue] = ["complete": .bool(model.isComplete), "symbols": .list(model.symbols.map(symbol)), "queries": .list(queries)]
        if In.flag(wrapped, "builtins") { result["builtins"] = .list(ScriptSemanticModel.builtins.map(symbol)) }
        return .object(result)
    }

    static func symbol(_ s: ScriptSymbol) -> CValue {
        func text(_ v: String?) -> CValue { v.map { .string($0) } ?? .null }
        func flag(_ v: Bool?) -> CValue { v.map { .bool($0) } ?? .null }
        return .object([
            "name": .string(s.name), "kind": .string(s.kind.rawValue), "type": text(s.type), "container": text(s.container),
            "line": s.declaration.map { .int(Int64($0.startLine)) } ?? .null, "column": s.declaration.map { .int(Int64($0.startColumn)) } ?? .null,
            "access": text(s.access), "entry": flag(s.isEntry), "handler": text(s.handler),
            "parameters": s.parameters.map { ps in .list(ps.map { p in .object([
                "name": .string(p.name), "type": text(p.type), "passing": text(p.passing?.rawValue), "optional": .bool(p.isOptional),
                "default": p.defaultValue.map(TypedValues.toTyped) ?? .null,
            ]) }) } ?? .null,
            "value": s.value.map(TypedValues.toTyped) ?? .null, "withEvents": flag(s.isWithEvents),
            "bounds": s.bounds.map { bs in .list(bs.map { .list([.int(Int64($0.lower)), .int(Int64($0.upper))]) }) } ?? .null,
            "writable": flag(s.isWritable), "request": flag(s.isRequest),
        ])
    }
}
