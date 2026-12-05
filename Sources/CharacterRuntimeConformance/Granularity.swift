// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): the four-granularity rule of ScriptRunKind.cs.

import Foundation

/// A `script-run` fixture failed the four-granularity rule (Conformance.md §13.6): the as-written result and the difference
/// `"<variant>:<path>"` (§12.4). The runner reports the fixture as failed with exactly this difference and the as-written result as actual.
package struct GranularityError: Error, CustomStringConvertible, Sendable {
    package let result: CValue
    package let difference: String
    package init(result: CValue, difference: String) { self.result = result; self.difference = difference }
    package var description: String { "The four-granularity rule failed at \(difference)." }
}

/// The plumbing of the four-granularity rule (Conformance.md §13.6) for the `script-run` implementation: it runs the as-written variant,
/// and, for a fixture without host input, the variants `step10`, `step70` and `oracle`, comparing each with the as-written result.
package enum ScriptGranularity {
    /// The variant names in the order they are run after `as-written`.
    package static let variants = ["step10", "step70", "oracle"]
    /// The as-written variant's name.
    package static let asWritten = "as-written"
    /// The step operations that are host input (§13.6: such fixtures run as written only).
    package static let hostInputOps: Set<String> = ["reportClick", "reportDoubleClick", "hostEvent", "hostCallComplete"]

    /// The fixture's `steps` contain host input.
    package static func hasHostInput(_ input: [String: CValue]) -> Bool {
        (input["steps"]?.list ?? []).contains { step in step["op"]?.string.map(hostInputOps.contains) ?? false }
    }

    /// The members the four variants must share (§13.6): `script`, `executions`, `requests`, `calls`, `inspections` (when present), `final`,
    /// `end`, and `events` and `audio` split per agent (each record's `agent` member), each agent's subsequence in order. `frames` and `images` are excluded.
    package static func comparable(_ result: CValue) -> CValue {
        func perAgent(_ records: CValue?) -> CValue {
            var map = [String: [CValue]]()
            for r in records?.list ?? [] { map[r["agent"]?.string ?? "", default: []].append(r) }
            return .object(map.mapValues { .list($0) })
        }
        var o = [String: CValue]()
        for key in ["script", "executions", "requests", "calls", "final", "end"] { o[key] = result[key] ?? .null }
        if let inspections = result["inspections"] { o["inspections"] = inspections }
        o["events"] = perAgent(result["events"])
        o["audio"] = perAgent(result["audio"])
        return .object(o)
    }

    /// Runs a `script-run` fixture under the rule: `run(variant)` executes the fixture in one variant (`"as-written"`, `"step10"`,
    /// `"step70"`, `"oracle"`) and returns its canonical result. Returns the as-written result; throws `GranularityError` (with the
    /// as-written result and `"<variant>:<path>"`) when a variant differs. Errors thrown by `run` propagate unchanged.
    package static func run(_ input: [String: CValue], _ run: (String) throws -> CValue) throws -> CValue {
        let result = try run(asWritten)
        if hasHostInput(input) { return result }
        let reference = comparable(result)
        for variant in variants {
            let other = comparable(try run(variant))
            if let difference = Canonical.firstDifference(reference, other) {
                throw GranularityError(result: result, difference: variant + ":" + difference)
            }
        }
        return result
    }
}
