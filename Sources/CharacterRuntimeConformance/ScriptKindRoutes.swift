// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

/// Routes of the script kinds whose runners live in their own files: `script-eval` (ScriptEvaluation) and `script-run`
/// (ScriptRunKind).
enum ScriptKindRoutes {
    static func evaluate(_ input: [String: CValue], named: @escaping (String) throws -> [UInt8]) throws -> CValue {
        try ScriptEvaluation.execute(input, named: named)
    }
    static func run(_ input: [String: CValue], named: @escaping (String) throws -> [UInt8]) throws -> CValue {
        try ScriptRunKind.execute(input, named: named)
    }
}
