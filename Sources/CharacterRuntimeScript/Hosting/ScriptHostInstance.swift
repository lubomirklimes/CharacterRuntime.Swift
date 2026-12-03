// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// A script instance on a `ScriptHost` (CharacterScript.md §3.3, §10.1): module state, the event queue, the executions and the debugger.
/// Nothing runs outside the script host's `advance`, except the synchronous unwinding of a cancellation or of `dispose()`. Script events
/// (§16.4) are reported to `onScriptEvent` as they happen and returned by the next `advance`; `RaiseEvent` calls `onEventRaised`
/// synchronously.
///
/// The instance refers to its script host weakly: once the script host is released, every operation throws `ScriptHostMisuseError`
/// (`disposed`).
public final class ScriptHostInstance {
    private weak var hostRef: ScriptHost?
    let input: HostInputQueue
    private(set) var port: InstancePort!
    private(set) var engine: ScriptInstance!
    private var wrappers: [ObjectIdentifier: ScriptHostExecution] = [:]
    private var disposedFlag = false

    init(_ host: ScriptHost, _ bindings: ScriptBindings) {
        hostRef = host
        input = host.input
        port = InstancePort(self, bindings)
    }

    func attach(_ engine: ScriptInstance) {
        self.engine = engine
        port.bindHostObjects()
    }

    /// The script host this instance belongs to (nil once it was released).
    public var host: ScriptHost? { hostRef }
    /// The script host, for the adapter: present while anything can run.
    var scriptHost: ScriptHost {
        guard let host = hostRef else { preconditionFailure("The script host of a running instance was released.") }
        return host
    }
    private func liveHost() throws -> ScriptHost {
        if disposedFlag { throw ScriptHostMisuseError.disposed("script instance") }
        guard let host = hostRef else { throw ScriptHostMisuseError(.disposed, "The script host of this instance was released.") }
        return host
    }

    public var seed: Int64 { engine.seed }
    /// `dispose()` ran (or the script host was released).
    public var isDisposed: Bool { disposedFlag || hostRef == nil }
    /// `End` ran or the instance was disposed (§9.7): entries are refused with `instance-ended`.
    public var isEnded: Bool { engine.isEnded }
    /// No execution is active (§3.3).
    public var isIdle: Bool { engine.isIdle }
    /// Report `script-statement` events (§16.4; editors highlight the running statement).
    public var tracing: Bool { get { engine.tracing } set { engine.tracing = newValue } }
    /// The executions that have not finished, in start order.
    public var executions: [ScriptHostExecution] { engine.executions.map(wrap) }

    /// Every script event of §16.4 this instance produces, at the moment it is produced. An error the listener throws is rethrown by the
    /// public call that was running, after the script host finished its work (decision N.6).
    public var onScriptEvent: ((ScriptEvent) throws -> Void)?
    /// `RaiseEvent` (§9.5): called synchronously inside the statement. The listener may deliver input (queued) or cancel executions;
    /// starting an execution of this instance is refused (`instance-busy`).
    public var onEventRaised: ((ScriptRaisedEvent) throws -> Void)?

    // MARK: Session API (§10.1)

    /// `instance.run(entry, arguments)` (§10.1): creates an execution of the `Public Sub` `entry`; its first statement runs in the next
    /// `advance`. Arguments are positional and/or named (names ignoring case) and are converted to the parameter types as for assignment.
    /// Refusals: `instance-ended`, `instance-busy`, `unknown-entry`, `argument-missing`, `argument-unknown`, `argument-type`.
    /// - Throws: `ScriptHostMisuseError` after `dispose()`; a listener's error (decision N.6).
    public func run(_ entry: String = "Main", arguments: [ScriptValue]? = nil, named: [(name: String, value: ScriptValue)]? = nil) throws -> ScriptStartResult {
        let host = try liveHost()
        let (execution, refusals) = try host.operation { engine.run(entry, positional: arguments, named: named) }
        guard let execution else { return ScriptStartResult(execution: nil, refusals: refusals.sorted(by: ASCIIText.ordinalLess)) }
        return ScriptStartResult(execution: wrap(execution), refusals: [])
    }

    /// `instance.reportClick(agent)` (§8.3, §10.1): the player reports a click on the character; host input (§9.3).
    public func reportClick(_ agent: CharacterAgent) throws { try report(agent, "Click") }

    /// `instance.reportDoubleClick(agent)`.
    public func reportDoubleClick(_ agent: CharacterAgent) throws { try report(agent, "DoubleClick") }

    private func report(_ agent: CharacterAgent, _ name: String) throws {
        _ = try liveHost()
        input.enqueue { [weak self] in
            guard let self, let handle = self.port.handleOf(agent) else { return }
            try self.deliverEvent(handle, name, [])
        }
    }

    /// Queues an event of an object for the instance's subscriptions (moved in at settle).
    func deliverEvent(_ source: ScriptObject, _ name: String, _ arguments: [ScriptValue]) throws {
        if isDisposed { return }
        try engine.deliverEvent(source, name, arguments)
    }

    /// `instance.dispose()` (§9.7, §10.1): as `End` — every execution is cancelled, the queue cleared, the script-owned characters
    /// unloaded — then the instance's storage is released. Disposing twice is harmless.
    /// - Throws: a listener's error (decision N.6) or a host callback's failure raised while unwinding.
    public func dispose() throws {
        if disposedFlag { return }
        guard let host = hostRef else { disposedFlag = true; return }
        try host.operation {
            do { try engine.dispose() } catch {
                finishDispose(host)
                throw error
            }
            finishDispose(host)
            host.poll()
        }
    }

    private func finishDispose(_ host: ScriptHost) {
        disposedFlag = true
        port.unbindHostObjects()
        host.remove(self)
    }

    // MARK: Debugger (§16.2)

    /// The instance is suspended at a breakpoint or step: the script host does not advance (§9.3 "Paused execution").
    public var isSuspended: Bool { !isDisposed && engine.isSuspended }
    /// The statement the instance is suspended before, or nil.
    public var suspendedStatement: Int? { isSuspended ? engine.pausedStatement : nil }

    /// `setBreakpoints(statementIds)`: an execution pauses before such a statement or clause (§16.1 ids).
    public func setBreakpoints<S: Sequence>(_ statementIds: S) throws where S.Element == Int { _ = try liveHost(); engine.setBreakpoints(statementIds) }
    /// The breakpoints set.
    public var breakpoints: Set<Int> { engine.breakpoints }
    /// `suspend`: pauses before the next statement any execution of the instance runs.
    public func suspend() throws { _ = try liveHost(); engine.requestPause() }
    /// `resume`: continues a suspended instance; the next `advance` continues from T.
    public func resume() throws { _ = try liveHost(); engine.continueExecution() }
    public func stepInto() throws { _ = try liveHost(); engine.stepInto() }
    public func stepOver() throws { _ = try liveHost(); engine.stepOver() }
    public func stepOut() throws { _ = try liveHost(); engine.stepOut() }

    /// `frames(execution)`: the call stack of the execution (of its suspended branch when the instance is suspended in it), innermost
    /// first, with the variables of each frame.
    /// - Throws: `ScriptHostMisuseError` after disposal or for an execution of another instance.
    public func frames(_ execution: ScriptHostExecution) throws -> [ScriptDebugFrame] {
        _ = try liveHost()
        guard execution.instance === self else { throw ScriptHostMisuseError.argument("The execution belongs to another instance.") }
        var fiber: ScriptFiber = execution.engine.root
        if let paused = engine.pausedFiber, paused.execution === execution.engine { fiber = paused }
        return engine.frames(fiber).map { ScriptDebugFrame(procedure: $0.procedure, statement: $0.statement, variables: $0.variables.map(Self.view)) }
    }

    /// The module variables in declaration order.
    public func moduleVariables() throws -> [ScriptDebugVariable] {
        _ = try liveHost()
        return engine.moduleVariableViews().map(Self.view)
    }

    private static func view(_ v: ScriptVariableView) -> ScriptDebugVariable {
        ScriptDebugVariable(name: v.name, type: v.type, value: v.scalar, object: v.object?.sourceName, children: v.children?.map(view))
    }

    // MARK: Internals

    func wrap(_ execution: ScriptExecution) -> ScriptHostExecution {
        let key = ObjectIdentifier(execution)
        if let w = wrappers[key] { return w }
        let w = ScriptHostExecution(self, execution)
        wrappers[key] = w
        return w
    }

    func forget(_ execution: ScriptExecution) { wrappers.removeValue(forKey: ObjectIdentifier(execution)) }

    func emit(_ e: ScriptEvent) {
        let host = scriptHost
        host.record(e)
        host.notify(onScriptEvent, e)
    }

    func raise(_ execution: ScriptHostExecution, _ name: String, _ arguments: [ScriptValue]) {
        scriptHost.notify(onEventRaised, ScriptRaisedEvent(execution: execution, name: name, arguments: arguments))
    }

    /// `script-request-ended` (§16.4) at the request's own end time.
    func requestEnded(_ r: RequestRecord) {
        var e = ScriptEvent(.requestEnded, r.request.endedAtMs ?? scriptHost.processedTime, self)
        e.execution = r.execution
        e.agent = r.character.agent
        e.request = r.request
        switch r.request.status {
        case .completed: e.status = "completed"
        case .failed: e.status = "failed"
        default: e.status = "cancelled"
        }
        let code = r.request.failureCode
        e.code = code.isEmpty ? nil : code
        emit(e)
    }
}

/// An execution (§3.3, §10.1): an entry started by `ScriptHostInstance.run` or an event handler.
public final class ScriptHostExecution: @unchecked Sendable, CustomStringConvertible {
    // @unchecked: `finishedResult` and the waiters are guarded by `gate`; `id`, `entry` and `isHandler` are immutable copies; `engine` is
    // used only on the script host's thread (`cancel`, the debugger). `state`, `error` and `result` may be read from any thread.
    private let gate = NSLock()
    private var finishedResult: ScriptExecutionResult?
    private var waiters: [CheckedContinuation<ScriptExecutionResult, Never>] = []
    private weak var instanceRef: ScriptHostInstance?
    let engine: ScriptExecution

    init(_ instance: ScriptHostInstance, _ engine: ScriptExecution) {
        instanceRef = instance; self.engine = engine
        id = engine.id; entry = engine.entry.name; isHandler = engine.isHandler
    }

    /// The instance (nil once it was released).
    public var instance: ScriptHostInstance? { instanceRef }
    /// The execution number (1, 2, … per script host in start order, handlers included).
    public let id: Int
    /// The entry point or handler, in its declared spelling.
    public let entry: String
    public let isHandler: Bool
    /// `running` until the execution finished, then its final state (set when it finished, inside the script host's operation).
    public var state: ScriptExecutionState { result?.state ?? .running }
    /// The uncaught error of a failed execution (§12.3).
    public var error: ScriptExecutionError? { result?.error }
    /// The result once the execution has finished; nil while it runs.
    public var result: ScriptExecutionResult? { gate.lock(); defer { gate.unlock() }; return finishedResult }

    /// The result of the execution (§10.1 `completion`), awaited with Swift concurrency at the API boundary: it resumes when the
    /// execution finishes inside the script host's `advance` (or a cancel or dispose). Never throws.
    public var completion: ScriptExecutionResult {
        get async {
            await withCheckedContinuation { (c: CheckedContinuation<ScriptExecutionResult, Never>) in
                gate.lock()
                if let r = finishedResult { gate.unlock(); c.resume(returning: r); return }
                waiters.append(c)
                gate.unlock()
            }
        }
    }

    /// `execution.cancel()` (§9.6): takes effect at once at T — its requests are cancelled through the runtime, its waits and host calls
    /// abandoned — and the execution ends `cancelled`. False when it had already finished.
    /// - Throws: `ScriptHostMisuseError` when the instance was released; a listener's error (decision N.6); a host callback's failure.
    @discardableResult
    public func cancel() throws -> Bool {
        guard let instance = instanceRef, let host = instance.host else {
            if result != nil || engine.status != .running { return false }
            throw ScriptHostMisuseError(.disposed, "The instance of this execution was released.")
        }
        if instance.isDisposed { return false }
        return try host.operation {
            let cancelled = try engine.cancel()
            host.poll()
            return cancelled
        }
    }

    func finished() {
        let r = ScriptExecutionResult(state: Self.map(engine.status), error: engine.error.map(Self.map))
        gate.lock()
        if finishedResult != nil { gate.unlock(); return }
        finishedResult = r
        let w = waiters
        waiters = []
        gate.unlock()
        for c in w { c.resume(returning: r) }
    }

    static func map(_ status: ScriptExecutionStatus) -> ScriptExecutionState {
        switch status {
        case .running: .running
        case .completed: .completed
        case .failed: .failed
        case .ended: .ended
        case .cancelled: .cancelled
        }
    }

    static func map(_ e: ScriptErrorInfo) -> ScriptExecutionError {
        ScriptExecutionError(number: Int(e.number), errorDescription: e.description, source: e.source, statement: e.statement < 0 ? nil : e.statement,
                             branch: e.branch, callStack: e.callStack.map(frame))
    }

    static func frame(_ s: ScriptStackEntry) -> ScriptCallFrame { ScriptCallFrame(procedure: s.procedure, statement: s.statement < 0 ? nil : s.statement) }

    public var description: String { "execution \(id) (\(entry), \(state.rawValue))" }
}
