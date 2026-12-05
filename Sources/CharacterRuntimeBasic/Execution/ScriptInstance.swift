// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A script instance (CharacterScript.md §3.3): module variables, the `Static` locals of every procedure, the random generator, the
/// event queue and subscriptions, the executions and their scheduler, the storage accounting of §17.1 and the debugger state. It is the
/// portable engine: it knows the host only through `ScriptEngineHost`. Nothing runs except inside `settle()` (and the synchronous
/// unwinding of `ScriptExecution.cancel()` and `dispose()`), which the host calls from its `advance` (§9.3).
///
/// Execution model: the interpreter walks the bound tree. Every fiber keeps its continuation stack on the heap (`ScriptFiber.tasks`,
/// see `Resumable`); a flat driver loop (`drive`) steps the top task. Expressions and statements that cannot block are evaluated
/// directly (their native depth is bounded by the parser's expression limits); anything that can block — a procedure call, a member
/// call, a blocking statement, a debugger or budget stop — continues as heap tasks. Script recursion, error unwinding and suspension
/// therefore never grow the native stack, whatever the script; only `Parallel` nests a driver (bounded by the Parallel nesting limit).
package final class ScriptInstance {
    var executionList: [ScriptExecution] = []
    var queue: [QueuedEvent] = []
    var subscriptions: [VariableSymbol: ScriptObject?] = [:]
    /// The live frames as an intrusive doubly linked list (O(1) per call, no hashing).
    var liveFramesHead: Frame?
    var fault: Error?
    /// Bulk work units not yet counted (decision N.1; `work`).
    var pendingWork: Int64 = 0
    /// Fibers stopped by the exhausted advance budget, in the order they stopped (innermost first).
    var budgetStopped: [ScriptFiber] = []
    /// The scheduling round the budget interrupted, and the position of its next fiber; nil between rounds.
    var round: [ScriptFiber]?
    var roundNext = 0
    var stoppedByBudget = false
    var endingExecution: ScriptExecution?
    /// The prepared designator paths of synchronous evaluation (a stack: evaluation is last in, first out).
    var scratch: [Slot] = []
    /// Expressions that may block (contain a procedure or member call), by node.
    var blockingCache: [ObjectIdentifier: Bool] = [:]
    var moduleBySlot: [VariableSymbol?]?
    let maxStringLength: Int64
    let maxStatementsPerTime: Int64

    // debugger state (ScriptInstance+Debugger.swift)
    var breakpointSet = Set<Int>()
    var pausedFiberStorage: ScriptFiber?
    var pause: PauseWait?
    var pauseRequested = false
    var stepKind: ScriptStepKind = .none
    var stepFiber: ScriptFiber?
    var stepDepth = 0
    var pausedReasonStorage: SuspendReason = .pause
    /// `Parallel` statements that stopped starting their branches because of a suspension (§16.6; `continueHeld`).
    var held: [ScriptFiber] = []
    /// The context the debugger released (`resume` or a step): the next settle continues it first.
    var releasedFiber: ScriptFiber?
    package internal(set) var pausedStatement = -1

    private init(_ program: BoundProgram, _ host: ScriptEngineHost, _ seed: Int64, _ limits: ScriptLimits) throws {
        self.program = program; self.host = host; self.seed = seed; self.limits = limits
        random = ScriptRandom(seed: seed)
        account = StorageAccount(limits)
        budget = ScriptStatementBudget(ScriptStatementBudget.defaultLimit)
        maxStringLength = Int64(limits.maxStringLength)
        maxStatementsPerTime = Int64(limits.maxStatementsPerTime)
        moduleSlots = SlotStore(count: program.moduleVariables.count)
        for v in program.moduleVariables { moduleSlots.slots[v.slot] = StorageOps.defaultSlot(v.type) }
        staticSlots = SlotStore(count: program.staticVariables.count)
        for v in program.staticVariables { staticSlots.slots[v.slot] = StorageOps.defaultSlot(v.type) }
        for v in program.moduleVariables where v.isWithEvents { subscriptions[v] = .some(nil) }
        try account.allocate(program.moduleCells, 0)
    }

    /// `createInstance` (§10.1, §17.1): allocates the module variables and every procedure's `Static` locals. Returns nil with the runtime
    /// diagnostic `limit-exceeded` when they need more storage cells than `limits` allow. The program must be executable
    /// (`BoundProgram.isExecutable`) and the limits valid: anything else is misuse (thrown).
    package static func create(_ program: BoundProgram, _ host: ScriptEngineHost, seed: Int64, limits: ScriptLimits? = nil) throws
        -> (instance: ScriptInstance?, refusals: [String]) {
        if !program.isExecutable {
            throw ScriptEngineMisuse(description: "The script has errors or unchecked host members and cannot run (CharacterScript.md §16.3).")
        }
        let limits = limits ?? .default
        try limits.validate()
        if program.moduleCells > Int64(limits.maxStorageCells) { return (nil, [ScriptDiagnosticCodes.limitExceeded]) }
        return (try ScriptInstance(program, host, seed, limits), [])
    }

    package let program: BoundProgram
    package let host: ScriptEngineHost
    package let seed: Int64
    package let limits: ScriptLimits
    package let random: ScriptRandom
    package let account: StorageAccount
    /// The statement budget of the current `advance` (§9.3); the script host replaces it by one budget shared by its instances and resets
    /// it at every `advance`.
    package var budget: ScriptStatementBudget
    /// Report `script-statement` events (§16.4; editors).
    package var tracing = false
    let moduleSlots: SlotStore
    let staticSlots: SlotStore
    /// The execution started by the host or at idle (§3.3: at most one is active), or nil when the instance is idle.
    package private(set) var active: ScriptExecution?
    package var isIdle: Bool { active == nil }
    /// `End` ran or the host disposed the instance (§9.7): entries are refused with `instance-ended`.
    package private(set) var isEnded = false
    package private(set) var isDisposed = false
    /// The executions that have not finished, in start order (the active one and the handlers its `DoEvents` runs).
    package var executions: [ScriptExecution] { executionList }
    /// The events in the queue (§9.5), oldest first.
    package var queuedEvents: [QueuedEvent] { queue }

    // ─────────────────────────────────────────── run ───────────────────────────────────────────

    /// `instance.run(entry, arguments)` (§3.2, §10.1): creates an execution of a `Public Sub`; its first statement runs in the next
    /// `settle()`. Arguments are positional and/or named (names ignoring case) and are converted to the parameter types as for
    /// assignment (§6.2). Refusals (sorted): `instance-ended`, `instance-busy`, `unknown-entry`, `argument-missing`, `argument-unknown`,
    /// `argument-type`.
    package func run(_ entry: String, positional: [ScriptValue]? = nil, named: [(name: String, value: ScriptValue)]? = nil)
        -> (execution: ScriptExecution?, refusals: [String]) {
        precondition(!isDisposed, "The script instance is disposed.")
        if isEnded { return (nil, ["instance-ended"]) }
        if active != nil { return (nil, ["instance-busy"]) }
        guard let procedure = program.entry(entry) else { return (nil, ["unknown-entry"]) }
        var codes = Set<String>()
        let parameters = procedure.parameters
        var given = [ScriptValue?](repeating: nil, count: parameters.count)
        let positional = positional ?? []
        for i in positional.indices {
            if i >= parameters.count { codes.insert("argument-unknown"); break }
            given[i] = positional[i]
        }
        for (name, value) in named ?? [] {
            guard let index = parameters.firstIndex(where: { ASCII.equalsIgnoringCase($0.name, name) }), given[index] == nil else {
                codes.insert("argument-unknown"); continue
            }
            given[index] = value
        }
        var values = [ScriptValue]()
        for i in parameters.indices {
            let p = parameters[i]
            guard let value = given[i] else {
                if p.isOptional, let d = p.defaultValue { values.append(d) } else { codes.insert("argument-missing") }
                continue
            }
            if let type = p.type as? ScalarType, let converted = convertForEntry(value, type) { values.append(converted) }
            else { codes.insert("argument-type") }
        }
        if !codes.isEmpty { return (nil, codes.sorted(by: ASCII.ordinalLess)) }
        let execution = ScriptExecution(self, host.nextExecutionId(), procedure, values, nil)
        execution.entryArguments = values.map { .value($0) }
        // unowned: the closure lives in the execution's own root fiber and runs only from `resume`, which reaches the fiber through
        // the running execution; capturing it strongly would be a cycle (execution → root → body → execution)
        execution.root.body = { [unowned execution] in RootTask(execution) }
        active = execution
        executionList.append(execution)
        return (execution, [])
    }

    /// Host values converted to a parameter type as for assignment (§3.2, §6.2): numbers to any numeric type (error 6 → nil), Strings and
    /// Booleans only to their own type; a String longer than the instance's string limit is refused (decision N.7).
    func convertForEntry(_ value: ScriptValue, _ type: ScalarType) -> ScriptValue? {
        if let s = value.stringValue { return type.scalar == .string && scalarLength(s) <= maxStringLength ? value : nil }
        if value.type == type.scalar { return value }
        if !value.isNumeric || !type.isNumeric { return nil }
        return try? ScriptConversions.toNumeric(value, type.scalar)
    }

    // ─────────────────────────────────────────── scheduler (§9.3, §9.4) ───────────────────────────────────────────

    /// The instance's part of `settle()` (§9.3) at the host's processed time: starts an event handler when the instance is idle (§9.5),
    /// then runs every runnable execution and branch — executions in start order, each execution's branches depth first in source order
    /// — each until it reaches an unsatisfied blocking point, in rounds, until nothing is runnable. Returns true when anything ran. Does
    /// nothing while the debugger suspends the instance (§9.3 "Paused execution").
    ///
    /// The advance budget (decision N.3): when `budget` runs out, every running fiber stops before its next statement and `settle()`
    /// returns at once with `isStoppedByBudget` set; the next settle after `budget.reset()` continues exactly there (stopped fibers first,
    /// innermost first, then the interrupted round). Rethrows a host failure (an error other than `ScriptRuntimeError`).
    @discardableResult
    package func settle() throws -> Bool {
        stoppedByBudget = false
        if isDisposed { return false }
        var progressed = false
        while !isSuspended {
            if budget.isExhausted { stoppedByBudget = true; return progressed }
            if let fiber = releasedFiber {
                // the context the debugger released continues first, exactly where it was suspended, then the Parallel starts it held,
                // then whatever had been stopped or scheduled before the suspension (§16.6: the run is the same as without it)
                releasedFiber = nil
                if fiber.state == .waiting && fiber.wait is PauseWait {
                    let rest = budgetStopped
                    budgetStopped = []
                    defer { budgetStopped.append(contentsOf: rest) }
                    try resume(fiber)
                    try continueHeld()
                    progressed = true
                }
                continue
            }
            if !budgetStopped.isEmpty {
                // continue the stopped fibers; fibers that stop again go before those still waiting (they are inner to them)
                let fiber = budgetStopped.removeFirst()
                let rest = budgetStopped
                budgetStopped = []
                defer { budgetStopped.append(contentsOf: rest) }
                if fiber.state == .waiting && fiber.wait is BudgetWait { try resume(fiber); progressed = true }
                if try continueHeld() { progressed = true }
                continue
            }
            if round == nil {
                if active == nil && !isEnded && tryStartHandler() { progressed = true }
                var runnable = [ScriptFiber]()
                for e in executionList { collect(e.root, &runnable) }
                if runnable.isEmpty { break }
                round = runnable
                roundNext = 0
            }
            guard let current = round, roundNext < current.count else { round = nil; continue }
            let next = current[roundNext]
            roundNext += 1
            if !isRunnable(next) { continue }
            try resume(next)
            progressed = true
            // a Parallel held by a suspension continues as soon as the branch it was starting has blocked (§16.6)
            try continueHeld()
        }
        // the debugger suspended the instance: the interrupted round (`round`, `roundNext`) is kept, so after the released context the
        // rest of the round runs as it would have without the suspension (§16.6)
        return progressed
    }

    /// The last `settle()` returned because the advance budget is exhausted (decision N.3); work may remain.
    package var isStoppedByBudget: Bool { stoppedByBudget }

    /// Stops a fiber before a statement while the advance budget is exhausted (decision N.3).
    func pauseForBudget(_ fiber: ScriptFiber) throws -> Next {
        try fiber.throwIfCancelled()
        budgetStopped.append(fiber)
        fiber.wait = BudgetWait.instance
        fiber.state = .waiting
        return .suspend
    }

    /// Suspends the fiber at a blocking point until the scheduler resumes it (§9.2).
    func block(_ fiber: ScriptFiber, _ wait: Wait) throws -> Next {
        // cancelled while running (a host callback cancelled or disposed): the wait it was about to enter is abandoned as a waiting
        // fiber's would be (§9.6: its request is cancelled, its host call receives the cancellation signal), then the fiber unwinds
        if fiber.cancelRequested || fiber.execution.cancelRequested { wait.abandon(); try fiber.throwIfCancelled() }
        fiber.wait = wait
        fiber.state = .waiting
        return .suspend
    }

    private func collect(_ fiber: ScriptFiber, _ into: inout [ScriptFiber]) {
        if isRunnable(fiber) { into.append(fiber) }
        if let children = fiber.children { for c in children { collect(c, &into) } }
    }

    private func isRunnable(_ f: ScriptFiber) -> Bool {
        switch f.state {
        // a branch is started only by its Parallel (§9.4 Creation), never by a round
        case .notStarted: return f.parent == nil
        case .waiting: return f.wait!.isSatisfied(self)
        default: return false
        }
    }

    /// Runs a fiber until it blocks or finishes (synchronously).
    func resume(_ fiber: ScriptFiber) throws {
        if pendingWork != 0 { _ = charge(fiber.execution, pendingWork); pendingWork = 0 }
        var error: Error?
        if fiber.state == .notStarted {
            fiber.state = .running
            let body = fiber.body!
            fiber.body = nil   // used once; dropping it releases what it captured
            fiber.tasks.append(body())
        } else {
            fiber.state = .running
            fiber.wait = nil
            if let e = fiber.resumeWith { fiber.resumeWith = nil; error = e }
            else if fiber.cancelRequested || fiber.execution.cancelRequested { error = ScriptAbort(ended: fiber.execution.endRequested) }
        }
        drive(fiber, error)
        // bulk work after the fiber's last statement (it blocked or finished) is its own; its next statement checks the limit
        if pendingWork != 0 { _ = charge(fiber.execution, pendingWork); pendingWork = 0 }
        if let f = fault { fault = nil; throw f }
    }

    /// The driver of a fiber's heap continuation stack: steps the top task until the fiber blocks or its stack is empty. A failure is
    /// delivered to the task that raised it (`fail`), and from there, if rethrown, to the task below.
    private func drive(_ fiber: ScriptFiber, _ initial: Error?) {
        var pending = initial
        while let top = fiber.tasks.last {
            let next: Next
            if let e = pending {
                pending = nil
                do { next = try top.fail(self, e) } catch {
                    fiber.tasks.removeLast()
                    pending = error
                    continue
                }
            } else {
                do { next = try top.step(self) } catch {
                    pending = error
                    continue
                }
            }
            switch next {
            case .call: continue
            case .done: fiber.tasks.removeLast()
            case .suspend: return
            }
        }
        if let e = pending, fault == nil { fault = e }
    }

    /// Pushes a child task of `fiber`; the caller returns `.call`.
    @inline(__always) func push(_ fiber: ScriptFiber, _ task: Resumable) { fiber.tasks.append(task) }

    /// The earliest `Sleep` deadline after `after` among the waiting fibers (§9.3 candidates), or nil.
    package func nextSleepDeadline(after: Double) -> Double? {
        var best: Double?
        func visit(_ f: ScriptFiber) {
            if f.state == .waiting, let s = f.wait as? SleepWait, s.deadline > after, best == nil || s.deadline < best! { best = s.deadline }
            if let children = f.children { for c in children { visit(c) } }
        }
        for e in executionList { visit(e.root) }
        return best
    }

    /// True when some fiber waits for a pending host operation (§9.3: R2 is consulted only then).
    package var awaitsOperation: Bool {
        var found = false
        func visit(_ f: ScriptFiber) {
            if f.state == .waiting, let o = f.wait as? OperationWait, o.operation.isPending { found = true }
            if let children = f.children { for c in children { visit(c) } }
        }
        for e in executionList { visit(e.root) }
        return found
    }

    // ─────────────────────────────────────────── executions ───────────────────────────────────────────

    func finishExecution(_ execution: ScriptExecution) {
        let root = execution.root!
        switch root.outcome {
        case .completed: execution.status = .completed
        case .failed: execution.status = .failed
        case .ended: execution.status = .ended
        default: execution.status = .cancelled
        }
        if let failure = root.failure {
            execution.error = failure.info
            host.observe(.error(execution: execution, error: failure.info, handled: false))
        }
        execution.leases.removeAll()
        executionList.removeAll { $0 === execution }
        if active === execution { active = nil }
        host.observe(.ended(execution: execution, status: execution.status, error: execution.error))
        host.executionFinished(execution)
        if let s = stepFiber, s.execution === execution { clearStep() }
    }

    /// Cancels an execution (§9.6) and the handler its `DoEvents` runs.
    func cancelExecution(_ execution: ScriptExecution, ended: Bool) throws {
        if execution.status != .running { return }
        execution.cancelRequested = true
        if ended { execution.endRequested = true }
        if let child = execution.doEventsChild { try cancelExecution(child, ended: ended) }
        if !execution.started && execution.root.state == .notStarted {
            execution.root.state = .finished
            execution.root.outcome = .cancelled
            finishExecution(execution)
            return
        }
        try cancelFiber(execution.root)
    }

    /// Cancels a fiber: its nested branches first (innermost first), then the fiber. A waiting fiber unwinds at once (its host operation
    /// is abandoned); a running fiber at its next statement or blocking point; a fiber waiting for branches or a handler that are still
    /// running is resumed when they have finished.
    func cancelFiber(_ fiber: ScriptFiber) throws {
        if fiber.state == .finished { return }
        fiber.cancelRequested = true
        if fiber === pausedFiberStorage { releaseSuspension() }
        if let children = fiber.children { for c in children { try cancelFiber(c) } }
        switch fiber.state {
        case .notStarted:
            fiber.state = .finished
            fiber.outcome = .cancelled
        case .waiting:
            let wait = fiber.wait!
            if (wait is ParallelWait || wait is ExecutionWait) && !wait.isSatisfied(self) { break }
            wait.abandon()
            fiber.resumeWith = ScriptAbort(ended: fiber.execution.endRequested)
            try resume(fiber)
        default: break
        }
    }

    /// True when a `Parallel` needs its parent's attention: a branch failed, a `Parallel Any` branch finished normally, or every branch
    /// has finished (§9.4).
    static func parallelResolved(_ children: [ScriptFiber], _ any: Bool) -> Bool {
        var all = true
        for c in children {
            if c.state != .finished { all = false; continue }
            if c.outcome == .failed { return true }
            if any && c.outcome == .completed { return true }
        }
        return all
    }

    // ─────────────────────────────────────────── events (§9.5) ───────────────────────────────────────────

    /// Host input: the object `source` raised `eventName`. For every `WithEvents` variable currently subscribed to the object whose kind
    /// is observed, the event is queued (`script-event-queued`), or dropped when the queue is full (`script-event-dropped`). The script
    /// host calls this in `settle`, never inside a running statement (§9.3). Arguments must have the event's types (misuse otherwise).
    package func deliverEvent(_ source: ScriptObject, _ eventName: String, _ arguments: [ScriptValue]) throws {
        precondition(!isDisposed, "The script instance is disposed.")
        if isEnded { return }
        for kind in program.observedEvents {
            if !ASCII.equalsIgnoringCase(kind.event, eventName) { continue }
            guard let entry = subscriptions[kind.source], let subscribed = entry, subscribed === source else { continue }
            if arguments.count != kind.parameterTypes.count || zip(arguments, kind.parameterTypes).contains(where: { $0.type != $1.scalar }) {
                throw ScriptEngineMisuse(description: "The event \(kind) takes (\(kind.parameterTypes.map { $0.name }.joined(separator: ", "))).")
            }
            if queue.count >= limits.maxQueuedEvents {
                host.observe(.eventQueued(event: kind.event, source: source, arguments: arguments, dropped: true))
                continue
            }
            queue.append(QueuedEvent(kind, source, arguments))
            host.observe(.eventQueued(event: kind.event, source: source, arguments: arguments, dropped: false))
        }
    }

    func hasQueued(_ kind: EventKind) -> Bool { queue.contains { $0.kind === kind } }

    func take(_ kind: EventKind) -> QueuedEvent {
        let index = queue.firstIndex { $0.kind === kind }!
        return queue.remove(at: index)
    }

    /// A `Set` of a `WithEvents` variable (§9.5 rebinding): removes its pending events and subscribes to the new object.
    func rebind(_ variable: VariableSymbol, _ value: ScriptObject?) {
        var i = 0
        while i < queue.count {
            let e = queue[i]
            if e.kind.source === variable {
                queue.remove(at: i)
                host.observe(.eventRemoved(event: e.kind.event, source: e.source, arguments: e.arguments, byEnd: false))
            } else { i += 1 }
        }
        subscriptions[variable] = .some(value)
    }

    /// When idle: consumes the oldest queued event that has a handler and starts its handler execution (§9.5).
    private func tryStartHandler() -> Bool {
        guard let index = queue.firstIndex(where: { program.handlers[$0.kind] != nil }) else { return false }
        let e = queue.remove(at: index)
        active = startHandler(e, nil)
        return true
    }

    func startHandler(_ e: QueuedEvent, _ parent: ScriptExecution?) -> ScriptExecution {
        let handler = program.handlers[e.kind]!
        let execution = ScriptExecution(self, host.nextExecutionId(), handler, e.arguments, parent)
        execution.entryArguments = e.arguments.map { .value($0) }
        // unowned: the closure lives in the execution's own root fiber and runs only from `resume`, which reaches the fiber through
        // the running execution; capturing it strongly would be a cycle (execution → root → body → execution)
        execution.root.body = { [unowned execution] in RootTask(execution) }
        executionList.append(execution)
        host.observe(.eventTaken(event: e.kind.event, source: e.source, arguments: e.arguments, execution: execution, byHandler: true, statement: -1))
        return execution
    }

    // ─────────────────────────────────────────── End and disposal (§9.7) ───────────────────────────────────────────

    /// `End`: ends the instance; the executing execution ends with status `ended`, every other one is cancelled.
    func endInstance(_ executing: ScriptExecution) throws {
        if isEnded { return }
        isEnded = true
        pauseRequested = false
        endingExecution = executing
        for e in executionList { try cancelExecution(e, ended: true) }
        clearQueue()
        host.instanceEnded(self)
    }

    private func clearQueue() {
        for e in queue { host.observe(.eventRemoved(event: e.kind.event, source: e.source, arguments: e.arguments, byEnd: true)) }
        queue.removeAll()
    }

    /// `instance.dispose()` (§9.7, §10.1): as `End` (every execution is cancelled), then the instance's storage is released. Further calls
    /// are misuse, except `dispose()` itself and `settle()` (which does nothing). Rethrows a host failure raised while unwinding.
    package func dispose() throws {
        if isDisposed { return }
        if !isEnded {
            isEnded = true
            for e in executionList { try cancelExecution(e, ended: false) }
            clearQueue()
            host.instanceEnded(self)
        }
        // waiting fibers were unwound by the cancellation; those that waited for running work are resumed here
        pauseRequested = false
        releaseSuspension()
        releasedFiber = nil
        try settle()
        held.removeAll()
        isDisposed = true
        account.close()
        // the live-frame list holds its links strongly: unlink whatever is left
        while let f = liveFramesHead { frameEnded(f) }
    }

    // ─────────────────────────────────────────── storage helpers ───────────────────────────────────────────

    func frameStarted(_ frame: Frame) {
        frame.nextLive = liveFramesHead
        liveFramesHead?.previousLive = frame
        liveFramesHead = frame
    }

    func frameEnded(_ frame: Frame) {
        if let p = frame.previousLive { p.nextLive = frame.nextLive } else if liveFramesHead === frame { liveFramesHead = frame.nextLive }
        frame.nextLive?.previousLive = frame.previousLive
        frame.nextLive = nil
        frame.previousLive = nil
    }

    var liveFrames: [Frame] {
        var list = [Frame]()
        var f = liveFramesHead
        while let frame = f { list.append(frame); f = frame.nextLive }
        return list
    }

    /// `Unload` (§8.2): every variable, array element and field of the instance that refers to the character becomes `Nothing`; a
    /// `WithEvents` variable loses its subscription (its queued events stay).
    func clearReferences(_ target: ScriptObject) {
        StorageOps.clearObject(moduleSlots, target) { index in
            let variable = self.program.moduleVariables[index]
            if variable.isWithEvents { self.subscriptions[variable] = .some(nil) }
        }
        StorageOps.clearObject(staticSlots, target)
        for frame in liveFrames {
            let symbols = frame.procedure.frameSlots
            for i in 0..<frame.slots.count where !symbols[i].isReference { clearOne(frame.slots, i, target) }
            for t in frame.temporaries { StorageOps.clearObject(t, target) }
        }
    }

    private func clearOne(_ store: SlotStore, _ index: Int, _ target: ScriptObject) {
        switch store.slots[index] {
        case .object(let o?) where o === target: store.slots[index] = .nothing
        case .record(let r): StorageOps.clearObject(r.fields, target)
        case .array(let a): if let e = a.elements { StorageOps.clearObject(e, target) }
        default: break
        }
    }
}
