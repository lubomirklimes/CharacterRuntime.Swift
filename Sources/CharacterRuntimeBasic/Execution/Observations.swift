// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Execution states of §10.1.
package enum ScriptExecutionStatus: Sendable, Hashable { case running, completed, failed, cancelled, ended }

/// One entry of a call stack (§16.4 `callStack`, innermost first): the procedure in its declared spelling and the statement it is
/// executing.
package struct ScriptStackEntry: Hashable, Sendable {
    package let procedure: String
    package let statement: Int
    package init(_ procedure: String, _ statement: Int) { self.procedure = procedure; self.statement = statement }
}

/// A run-time error as the host sees it (§10.1 `error`, §16.4 `script-error`): number, description (not normative except after
/// `Err.Raise` with a description), `Err.Source`, the statement that raised it, the branch path (statement ids of the enclosing `Branch`
/// headers, outermost first) and the call stack at that moment.
package struct ScriptErrorInfo: Sendable {
    package let number: Int32
    package let description: String
    package let source: String
    package let statement: Int
    package let branch: [Int]
    package let callStack: [ScriptStackEntry]
    package init(_ number: Int32, _ description: String, _ source: String, _ statement: Int, _ branch: [Int], _ callStack: [ScriptStackEntry]) {
        self.number = number; self.description = description; self.source = source; self.statement = statement
        self.branch = branch; self.callStack = callStack
    }
}

/// A script event of §16.4 produced by the engine. The host stamps it with T and adds its own events (`script-submitted`,
/// `script-request-ended`, `script-host-call`, `script-host-result`).
package enum ScriptObservation {
    /// `script-started`: `entry` is the entry point or the handler (declared spelling).
    case started(execution: ScriptExecution, entry: String, arguments: [ScriptValue])
    /// `script-statement` (only while tracing is enabled).
    case statement(execution: ScriptExecution, statement: Int, branch: [Int])
    /// `script-raised` (`RaiseEvent`): the event in its declared spelling.
    case raised(execution: ScriptExecution, event: String, arguments: [ScriptValue])
    /// `script-event-queued` (`dropped` false) and `script-event-dropped` (`dropped` true).
    case eventQueued(event: String, source: ScriptObject, arguments: [ScriptValue], dropped: Bool)
    /// `script-event-taken`: `byHandler` true for `handler`, false for `wait-for` (then `statement` is the `Wait For`, else -1).
    case eventTaken(event: String, source: ScriptObject, arguments: [ScriptValue], execution: ScriptExecution, byHandler: Bool, statement: Int)
    /// `script-event-removed`: `byEnd` true for `end`, false for `rebinding`.
    case eventRemoved(event: String, source: ScriptObject, arguments: [ScriptValue], byEnd: Bool)
    /// `script-error`: every error, handled or not (§12.1).
    case error(execution: ScriptExecution, error: ScriptErrorInfo, handled: Bool)
    /// `script-paused` (§16.4, §16.6): the suspended context (execution and branch path), the statement, the reason and the call stack,
    /// captured at the suspension point.
    case paused(execution: ScriptExecution, branch: [Int], statement: Int, reason: SuspendReason, callStack: [ScriptStackEntry])
    /// `script-ended`.
    case ended(execution: ScriptExecution, status: ScriptExecutionStatus, error: ScriptErrorInfo?)
}
