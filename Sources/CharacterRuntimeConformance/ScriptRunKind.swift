// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): ScriptRunKind.cs.

/// The fixture kind `script-run` (Conformance.md §13.5, §13.6): a script on the runtime and the script host, driven by the runtime steps
/// of §6.1 and the script steps. The as-written run (`ScriptRunSession`) is the result; a fixture without host input is also run as
/// `step10`, `step70` and `oracle`, and each must give the as-written `script`, `executions`, `requests`, `calls`, `inspections`, `final`
/// and `end`, and per agent the same `events` and `audio` (`ScriptGranularity.run`).
enum ScriptRunKind {
    static func execute(_ input: [String: CValue], named: @escaping (String) throws -> [UInt8]) throws -> CValue {
        try ScriptKinds.members(input, "script-run", "source", "sourceBase64", "agents", "steps", "bindings", "resources")
        return try ScriptGranularity.run(input) { variant in try ScriptRunSession(input: input, named: named, variant: variant).run() }
    }
}
