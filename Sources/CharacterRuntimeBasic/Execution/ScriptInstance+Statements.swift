// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

extension ScriptInstance {
    /// A value-system or host error at the activation's current statement, with its call stack (§16.4).
    func raise(_ act: Activation, _ e: ScriptRuntimeError) -> ScriptRaisedError {
        ScriptRaisedError(ScriptErrorInfo(e.number, e.errorDescription, e.source ?? "", act.statement, act.fiber.branchPath, act.fiber.callStack()))
    }

    func fatal(_ act: Activation, _ number: Int32) -> ScriptRaisedError {
        ScriptRaisedError(ScriptErrorInfo(number, ScriptErrors.describe(number), "", act.statement, act.fiber.branchPath, act.fiber.callStack()), fatal: true)
    }

    /// Counts one statement (also a loop iteration) as one work unit, plus the bulk work done since the previous statement (decision
    /// N.1): at most `maxStatementsPerTime` units per execution at one logical time (decision N.2; error 1050, which fails only this
    /// execution), and the units are taken from the advance budget (decision N.3), which never fails anything.
    @inline(__always) func countStatement(_ act: Activation) throws {
        let units = 1 + pendingWork
        pendingWork = 0
        if charge(act.fiber.execution, units) { throw fatal(act, ScriptErrors.limitExceeded) }
    }

    /// Adds work units to an execution's count at the current logical time and to the advance budget; true when the execution is over
    /// its per-time limit.
    func charge(_ execution: ScriptExecution, _ units: Int64) -> Bool {
        let now = host.now
        if now != execution.counterTime { execution.counterTime = now; execution.statementsAtTime = 0 }
        execution.statementsAtTime &+= units
        budget.take(units)
        return execution.statementsAtTime > maxStatementsPerTime
    }

    /// Bulk work of one operation on `n` array elements, record cells or string scalar values (decision N.1): ⌊n / 1,024⌋ units, counted
    /// with the next statement of the fiber (or when it stops running).
    @inline(__always) func work(_ n: Int64) {
        if n >= 1024 { pendingWork &+= n >> 10 }
    }

    /// A loop header evaluated again: counts as a statement and honours cancellation, so an empty loop cannot run forever. True when the
    /// advance budget is exhausted: the caller must pause (`pauseForBudget`) and count the statement when it resumes.
    func loopIteration(_ act: Activation, _ loop: BoundStatement) throws -> Bool {
        act.statement = loop.id
        try act.fiber.throwIfCancelled()
        if budget.isExhausted { return true }
        try countStatement(act)
        return false
    }

    /// A clause header (`ElseIf`, `Else`, `Case`, `Case Else`, `Branch`): it has its own statement id (§16.1) for breakpoints and error
    /// positions. True when the debugger paused the fiber (the caller returns `.suspend`).
    func clause(_ act: Activation, _ id: Int) throws -> Bool {
        if id < 0 { return false }
        act.statement = id
        if debuggerActive { return try checkpoint(act, id) }
        return false
    }

    /// Executes a statement that cannot block directly and returns its flow, or pushes its task and returns nil.
    func execute(_ act: Activation, _ statement: BoundStatement) throws -> Flow? {
        switch statement {
        case let a as BoundAssignment:
            if mayBlock(a.target) || mayBlock(a.value) { push(act.fiber, AssignTask(act, a)); return nil }
            let base = scratch.count
            defer { scratch.removeSubrange(base...) }
            try prepareSync(act, a.target)
            if a.isArrayCopy {
                let sourceReference = a.value as! BoundReference
                let sourceBase = scratch.count
                try prepareSync(act, sourceReference)
                let source = try resolveScratch(act, sourceReference, sourceBase).location.slot.array
                let target = try resolveScratch(act, a.target, base)
                try assignArray(target.location.slot.array, source)
                return .normal
            }
            let value = try eval(act, a.value)
            let location = try resolveScratch(act, a.target, base).location
            if let s = a.target.type as? ScalarType, s.scalar != .string, case .value(let v) = value {
                location.slot = .value(v)   // a non-string scalar: no string data changes (§17.1)
            } else {
                try write(location, a.target.type, value)
            }
            return .normal
        case let c as BoundCallStatement:
            if mayBlock(c.call) {
                push(act.fiber, makeEvalTask(act, c.call))
                return nil
            }
            _ = try eval(act, c.call)
            return .normal
        case let s as BoundSet:
            if mayBlock(s.target) || mayBlock(s.value) { push(act.fiber, SetTask(act, s)); return nil }
            let base = scratch.count
            defer { scratch.removeSubrange(base...) }
            try prepareSync(act, s.target)
            let value = try eval(act, s.value)
            writeObject(try resolveScratch(act, s.target, base).location, value.object, isSet: true)
            return .normal
        case let e as BoundExit: return executeExit(act, e)
        case let o as BoundOnError:
            act.mode = o.mode
            act.label = o.mode == .goTo ? o.label : nil
            act.fiber.err.clear()
            return .normal
        case let r as BoundResume:
            // only in an active handler (error 20 otherwise); clears Err (F.9)
            if !act.inHandler { throw ScriptRuntimeError(ScriptErrors.resumeWithoutError) }
            act.inHandler = false
            act.fiber.err.clear()
            return r.label == nil ? Flow(.resumeNext) : Flow(.jump, r.label)
        case is BoundEnd:
            try endInstance(act.fiber.execution)
            throw ScriptAbort(ended: true)
        case let i as BoundIf: push(act.fiber, IfTask(act, i)); return nil
        case let f as BoundFor: push(act.fiber, ForTask(act, f)); return nil
        case let d as BoundDo: push(act.fiber, DoTask(act, d)); return nil
        case let s as BoundSelect: push(act.fiber, SelectTask(act, s)); return nil
        case let w as BoundWith: push(act.fiber, WithTask(act, w)); return nil
        case let p as BoundParallel: push(act.fiber, ParallelTask(act, p)); return nil
        case let r as BoundReDim: push(act.fiber, ReDimTask(act, r)); return nil
        case let e as BoundErase: push(act.fiber, EraseTask(act, e)); return nil
        case let p as BoundPropertyAssignment: push(act.fiber, PropertyAssignTask(act, p)); return nil
        case let r as BoundRaiseEvent: push(act.fiber, RaiseEventTask(act, r)); return nil
        case let s as BoundSleep: push(act.fiber, SleepTask(act, s)); return nil
        case let w as BoundWaitFor: push(act.fiber, WaitForTask(act, w)); return nil
        case let u as BoundUnload: push(act.fiber, UnloadTask(act, u)); return nil
        case is BoundDoEvents: push(act.fiber, DoEventsTask(act)); return nil
        default: preconditionFailure("CharacterScript: unknown bound statement \(type(of: statement)).")
        }
    }

    func executeExit(_ act: Activation, _ e: BoundExit) -> Flow {
        switch e.kind {
        case .do: return Flow(.exitDo)
        case .for: return Flow(.exitFor)
        default:
            // §12.2 and decision F.9: Exit Sub/Function clears Err only when a handler was active
            if act.inHandler { act.fiber.err.clear(); act.inHandler = false }
            return Flow(.exitScope)
        }
    }
}

// ─────────────────────────────────────────── statement lists and error handling (§12.2) ───────────────────────────────────────────

/// Executes a statement list from a start index. Each statement is the unit of error resumption: an error raised while it runs (in its
/// own expressions, in a called procedure that does not handle it, or in a block header) is handled here, with this statement as the
/// resumption statement, by the `On Error` state of the activation. A handler runs on top of the failing statement, so `Resume Next`
/// continues inside the enclosing blocks (loops keep their state); `Resume label` unwinds to the body that owns the label. A handler run
/// (`handlerRun`) never consumes a jump. Before every statement: cancellation (§9.6), the debugger (§16.2), the statement limits (§9.3)
/// and tracing (§16.4).
final class BlockTask: Resumable {
    enum Phase { case begin, checkpointed, counted, statement, call, handler }
    let act: Activation
    var block: BoundBlock
    var i: Int
    let handlerRun: Bool
    var phase = Phase.begin

    init(_ act: Activation, _ block: BoundBlock, _ start: Int, handlerRun: Bool = false) {
        self.act = act; self.block = block; i = start; self.handlerRun = handlerRun
    }

    /// Reuses the task for another run of a block (loop bodies).
    func reset(_ block: BoundBlock) { self.block = block; i = 0; phase = .begin }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        while true {
            switch phase {
            case .begin:
                let statements = block.statements
                if i >= statements.count { fiber.flow = .normal; return .done }
                let id = statements[i].id
                act.statement = id
                try fiber.throwIfCancelled()
                phase = .checkpointed
                if x.debuggerActive, try x.checkpoint(act, id) { return .suspend }
            case .checkpointed:
                phase = .counted
                if x.budget.isExhausted { return try x.pauseForBudget(fiber) }
            case .counted:
                if let r = try countAndExecute(x) { return r }
            case .statement:
                phase = .begin
                if let r = advance(fiber.flow) { return r }
            case .call:
                phase = .begin
                i += 1
            case .handler:
                // the handler block finished (HandleError)
                phase = .begin
                var flow = fiber.flow
                switch flow.kind {
                case .resumeNext: flow = .normal
                case .jump, .exitScope: break
                default:
                    // the handler ran to the end of the procedure (or Branch): the procedure ends with the handler active
                    if act.inHandler { fiber.err.clear(); act.inHandler = false }
                    flow = Flow(.exitScope)
                }
                if let r = advance(flow) { return r }
            }
        }
    }

    /// Counts the statement and executes it: directly (its flow is applied: nil continues, `.done` ends the block) or by a pushed task
    /// (`.call`; `phase` becomes `.statement`, or `.call` for a call statement, whose flow is normal).
    private func countAndExecute(_ x: ScriptInstance) throws -> Next? {
        let fiber = act.fiber
        try x.countStatement(act)
        let statement = block.statements[i]
        if x.tracing { x.host.observe(.statement(execution: fiber.execution, statement: statement.id, branch: fiber.branchPath)) }
        if let flow = try x.execute(act, statement) {
            phase = .begin
            return advance(flow)
        }
        phase = statement is BoundCallStatement ? .call : .statement
        return .call
    }

    /// Applies a statement's flow: nil to continue with the next statement, or `.done` (the flow is in `fiber.flow`).
    private func advance(_ flow: Flow) -> Next? {
        switch flow.kind {
        case .normal:
            i += 1
            return nil
        case .jump where !handlerRun && flow.label!.block === block:
            i = flow.label!.index
            return nil
        default:
            act.fiber.flow = flow
            return .done
        }
    }

    override func fail(_ x: ScriptInstance, _ error: Error) throws -> Next {
        if phase == .handler { throw error }   // raised by the handler: it leaves this block
        let raised: ScriptRaisedError
        if let e = error as? ScriptRaisedError { raised = e }
        else if let e = error as? ScriptRuntimeError { raised = x.raise(act, e) }
        else { throw error }
        // HandleError (§12.2) for an error whose resumption statement is the one that just failed
        if raised.fatal || act.inHandler { throw raised }
        let fiber = act.fiber
        switch act.mode {
        case .resumeNext:
            fiber.err.set(raised.info)
            x.host.observe(.error(execution: fiber.execution, error: raised.info, handled: true))
            phase = .begin
            i += 1
            return .call
        case .goTo:
            guard let label = act.label else { throw raised }
            fiber.err.set(raised.info)
            x.host.observe(.error(execution: fiber.execution, error: raised.info, handled: true))
            act.inHandler = true
            phase = .handler
            x.push(fiber, BlockTask(act, label.block, label.index, handlerRun: true))
            return .call
        default:
            throw raised
        }
    }
}
