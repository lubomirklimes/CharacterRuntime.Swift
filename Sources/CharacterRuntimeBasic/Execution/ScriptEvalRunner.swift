// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A `script-error` of the evaluation (CF §13.4 `errors`).
package struct ScriptEvalErrorEvent: Hashable, Sendable {
    package let number: Int32
    package let statement: Int
    package let handled: Bool
}

/// A `RaiseEvent` of the evaluation (CF §13.4 `raised`).
package struct ScriptEvalRaised: Sendable {
    package let event: String
    package let arguments: [ScriptValue]
}

/// The result of a BASIC-only evaluation (Conformance.md §13.4 `script-eval`): validation diagnostics (when validation reports an error,
/// or the program cannot run), or refusal codes of `createInstance`/`run`, or the execution's status (`completed`, `failed`, `ended`,
/// `running`), the raised events, every `script-error` and the final error.
package struct ScriptEvalResult {
    package var diagnostics: [ScriptDiagnostic]?
    package var refused: [String]?
    package var status: String?
    package var raised: [ScriptEvalRaised] = []
    package var errors: [ScriptEvalErrorEvent] = []
    /// The final error (number, statement), or nil.
    package var error: (number: Int32, statement: Int)?
}

/// The headless runner of the conformance kind `script-eval` (CF §13.4): validates without an environment, creates one instance with no
/// characters, host objects or resources (`LoadCharacter`/`HostCharacter` raise 1031, `LoadResource`/`LoadResString` 1040), runs the
/// entry and advances the logical clock to each `Sleep` deadline while the execution sleeps. An execution that waits for anything else
/// can never continue: the run stops with status `running`.
package enum ScriptEvalRunner {
    package static func run(_ source: String, entry: String = "Main", positional: [ScriptValue]? = nil, named: [(name: String, value: ScriptValue)]? = nil,
                            seed: Int64 = 0, limits: ScriptLimits? = nil, advanceBudget: Int = ScriptStatementBudget.defaultLimit) throws -> ScriptEvalResult {
        try run(CharacterScript.parse(source, limits: limits ?? .default), entry, positional, named, seed, limits, advanceBudget)
    }

    /// The same for the exact bytes of a script (CF §13.1 `sourceBase64`).
    package static func run(utf8: [UInt8], entry: String = "Main", positional: [ScriptValue]? = nil, named: [(name: String, value: ScriptValue)]? = nil,
                            seed: Int64 = 0, limits: ScriptLimits? = nil, advanceBudget: Int = ScriptStatementBudget.defaultLimit) throws -> ScriptEvalResult {
        try run(CharacterScript.parse(utf8: utf8, limits: limits ?? .default), entry, positional, named, seed, limits, advanceBudget)
    }

    private static func run(_ parsed: ScriptParseResult, _ entry: String, _ positional: [ScriptValue]?, _ named: [(name: String, value: ScriptValue)]?,
                            _ seed: Int64, _ limits: ScriptLimits?, _ advanceBudget: Int) throws -> ScriptEvalResult {
        guard parsed.success, let tree = parsed.tree else { return ScriptEvalResult(diagnostics: parsed.diagnostics) }
        let (program, diagnostics) = CharacterScript.bind(tree)
        if !program.isExecutable { return ScriptEvalResult(diagnostics: diagnostics) }

        let host = EvalHost()
        let (created, refusals) = try ScriptInstance.create(program, host, seed: seed, limits: limits)
        guard let instance = created else { return ScriptEvalResult(refused: refusals.sorted(by: ASCII.ordinalLess)) }
        instance.budget.limit = advanceBudget
        let (started, runRefusals) = instance.run(entry, positional: positional, named: named)
        guard let execution = started else { return ScriptEvalResult(refused: runRefusals.sorted(by: ASCII.ordinalLess)) }

        // one advance per Sleep deadline (§9.3): settle at T, then move T to the next deadline; an advance the budget stopped is
        // followed by another at the same T (decision N.3)
        while true {
            instance.budget.reset()
            try instance.settle()
            if execution.status != .running { break }
            if instance.isStoppedByBudget { continue }
            guard let next = instance.nextSleepDeadline(after: host.now) else { break }
            host.now = next
        }
        try instance.dispose()

        let status: String
        switch execution.status {
        case .completed: status = "completed"
        case .failed: status = "failed"
        case .ended: status = "ended"
        default: status = "running"
        }
        var result = ScriptEvalResult(status: status, raised: host.raised, errors: host.errors)
        if status == "failed", let e = execution.error { result.error = (e.number, e.statement) }
        return result
    }

    private struct NoObjects: Error {}

    private final class EvalHost: ScriptEngineHost {
        var ids = 0
        var now: Double = 0
        var raised: [ScriptEvalRaised] = []
        var errors: [ScriptEvalErrorEvent] = []

        func nextExecutionId() -> Int { ids += 1; return ids }

        func observe(_ observation: ScriptObservation) {
            switch observation {
            case .raised(_, let event, let arguments): raised.append(ScriptEvalRaised(event: event, arguments: arguments))
            case .error(_, let error, let handled): errors.append(ScriptEvalErrorEvent(number: error.number, statement: error.statement, handled: handled))
            default: break
            }
        }

        func loadCharacter(_ context: ScriptCallContext, _ id: String) throws -> ScriptObject { throw ScriptRuntimeError(ScriptErrors.characterUnavailable) }
        func hostCharacter(_ context: ScriptCallContext, _ name: String) throws -> ScriptObject { throw ScriptRuntimeError(ScriptErrors.characterUnavailable) }
        func hostObject(_ context: ScriptCallContext, _ name: String, _ interfaceName: String) throws -> ScriptObject {
            throw ScriptRuntimeError(ScriptErrors.characterUnavailable)
        }
        func loadResource(_ context: ScriptCallContext, _ id: String) throws -> ScriptObject { throw ScriptRuntimeError(ScriptErrors.resourceNotFound) }
        func loadResString(_ context: ScriptCallContext, _ id: String) throws -> String { throw ScriptRuntimeError(ScriptErrors.resourceNotFound) }
        func getProperty(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember) throws -> ScriptValue { throw NoObjects() }
        func setProperty(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember, _ value: ScriptValue) throws { throw NoObjects() }
        func invoke(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember, _ arguments: [ScriptArgument]) throws -> ScriptOperation {
            throw NoObjects()
        }
        func unload(_ context: ScriptCallContext, _ character: ScriptObject) throws { throw NoObjects() }
        func raiseEvent(_ context: ScriptCallContext, _ event: EventSymbol, _ arguments: [ScriptValue]) throws {}
        func executionFinished(_ execution: ScriptExecution) {}
        func branchCancelled(_ branch: ScriptFiber) {}
        func instanceEnded(_ instance: ScriptInstance) {}
    }
}
