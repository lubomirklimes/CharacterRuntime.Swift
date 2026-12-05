// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A run-time error travelling up the interpreter (§12; .NET `ScriptRuntimeError`): created at the statement that raised it (with its
/// call stack), caught by the `On Error` state of the activations it passes, reported once as a `script-error` when its fate is decided.
/// A `fatal` error (the statement limits of §9.3, error 1050) cannot be handled: it fails the execution. (A `ScriptRuntimeError` thrown
/// by the value system or the host becomes one of these at the statement that raised it.)
package final class ScriptRaisedError: Error {
    package let info: ScriptErrorInfo
    package let fatal: Bool
    init(_ info: ScriptErrorInfo, fatal: Bool = false) { self.info = info; self.fatal = fatal }
}

/// Cancellation or the end of the instance unwinding an execution or branch (§9.6, §9.7). It is not an error: `On Error` never sees
/// it and `Err` is not set.
package struct ScriptAbort: Error {
    package let ended: Bool
}

/// A misuse of the engine API by the host (for example an event with arguments of the wrong types).
package struct ScriptEngineMisuse: Error, CustomStringConvertible {
    package let description: String
}

/// The `Err` object of an execution or branch (§12.2).
package final class ErrState {
    package var number: Int32 = 0
    package var description = ""
    package var source = ""
    func clear() { number = 0; description = ""; source = "" }
    func set(_ e: ScriptErrorInfo) { number = e.number; description = e.description; source = e.source }
}

/// The storage of one procedure call (§5.1, §7.4, §17.1): parameters, the function result and the non-static locals by
/// `VariableSymbol.slot`, the `With` holders, the argument temporaries and the references the frame owns (released, with their array
/// locks, when the call ends).
package final class Frame {
    package let procedure: ProcedureSymbol
    package let slots: SlotStore
    let withs: SlotStore
    package let depth: Int
    var cells: Int64 = 0
    var references: [Reference] = []
    var temporaries: [SlotStore] = []
    var released = false
    var nextLive: Frame?
    var previousLive: Frame?   // strong; unlinked by frameEnded (every frame) and dispose
    nonisolated(unsafe) static let noWiths = SlotStore([])
    init(_ procedure: ProcedureSymbol, _ slots: SlotStore, _ depth: Int) {
        self.procedure = procedure; self.slots = slots; self.depth = depth
        withs = procedure.withSlots == 0 ? Frame.noWiths : SlotStore(count: procedure.withSlots)
    }
}

/// A procedure body (or a `Branch` body) being executed by one fiber in one frame: the statement it is at and its own `On Error` state
/// (§12.2; a branch has its own, §9.4).
package final class Activation {
    package unowned let fiber: ScriptFiber
    package let frame: Frame
    let body: BoundBlock
    package var statement = -1
    var mode: OnErrorMode = .disable
    var label: BoundLabel?
    /// A handler is active: it is handling an error and has not yet resumed (§12.2).
    var inHandler = false
    init(_ fiber: ScriptFiber, _ frame: Frame, _ body: BoundBlock) { self.fiber = fiber; self.frame = frame; self.body = body }
    var context: ScriptCallContext { ScriptCallContext(fiber.execution, fiber, statement) }
}

package enum FiberState: Sendable, Hashable { case notStarted, running, waiting, finished }
package enum FiberOutcome: Sendable, Hashable { case none, completed, failed, cancelled, ended }

/// A cooperative thread of an execution (§9.4): the execution's implicit branch, or one `Branch` of a running `Parallel`. It runs until
/// it reaches a blocking point, then the scheduler resumes it when its `wait` is satisfied. Each branch has its own `Err` and
/// activations; the frames of the procedure that contains the `Parallel` are shared with its parent.
///
/// The fiber's execution state lives entirely on the heap: `tasks` is its continuation stack (see `Resumable`), so a fiber can suspend
/// anywhere — in the middle of an expression whose procedure call blocks — and the native stack never grows with the script.
package final class ScriptFiber: CustomStringConvertible {
    init(_ execution: ScriptExecution, _ parent: ScriptFiber?, _ branch: BoundBranch?, _ index: Int) {
        self.execution = execution; self.parent = parent; self.branch = branch; self.index = index
        if let parent { branchPath = branch.map { parent.branchPath + [$0.id] } ?? parent.branchPath } else { branchPath = [] }
    }

    package unowned let execution: ScriptExecution
    package let parent: ScriptFiber?
    /// The `Branch`, or nil for the execution's implicit branch.
    package let branch: BoundBranch?
    /// Position among the branches of its `Parallel` (source order).
    package let index: Int
    /// For a branch: the statement id of its `Parallel` and whether it is `Parallel Any` (§16.6 `parallel`).
    package internal(set) var parallelOf: (statement: Int, isAny: Bool)?
    /// Statement ids of the enclosing `Branch` headers, outermost first (§16.4 `branch`).
    package let branchPath: [Int]
    package internal(set) var state: FiberState = .notStarted
    package internal(set) var outcome: FiberOutcome = .none
    var wait: Wait?
    var resumeWith: Error?
    var children: [ScriptFiber]?
    var cancelRequested = false
    var failure: ScriptRaisedError?
    let err = ErrState()
    /// The activations of this fiber (procedure calls and the branch body).
    var stack: [Activation] = []
    /// The activations below this branch (its parent's, for the call stack of §16.4).
    var outer: [Activation] = []
    /// The first task of the fiber (the execution's entry or the branch body).
    var body: (() -> Resumable)?

    // the heap continuation stack and its registers
    var tasks: [Resumable] = []
    /// The result of the last expression task.
    var acc: Slot = .nothing
    /// The flow of the last statement or block task.
    var flow: Flow = .normal
    /// The result of the last designator task (the prepared path) or reference task.
    var path: [Slot] = []
    var reference: Reference?

    package func isAncestor(of other: ScriptFiber) -> Bool {
        var f = other.parent
        while let p = f { if p === self { return true }; f = p.parent }
        return false
    }

    /// The call stack, innermost first (§16.4).
    package func callStack() -> [ScriptStackEntry] {
        var list = [ScriptStackEntry]()
        list.reserveCapacity(stack.count + outer.count)
        for a in stack.reversed() { list.append(ScriptStackEntry(a.frame.procedure.name, a.statement)) }
        for a in outer.reversed() { list.append(ScriptStackEntry(a.frame.procedure.name, a.statement)) }
        return list
    }

    /// The number of procedure frames of this fiber's call stack (for stepping and the call depth).
    var depth: Int { stack.count + outer.count }

    @inline(__always) package func throwIfCancelled() throws {
        if cancelRequested || execution.cancelRequested { throw ScriptAbort(ended: execution.endRequested) }
    }

    /// The statement the fiber is at (-1 before its first statement).
    package var currentStatement: Int { stack.last?.statement ?? -1 }

    package var description: String { branch.map { "execution \(execution.id) branch \($0.id)" } ?? "execution \(execution.id)" }
}

/// What a waiting fiber waits for (§9.2).
class Wait {
    func isSatisfied(_ instance: ScriptInstance) -> Bool { false }
    /// Cancellation of the waiting fiber: abandon host operations (§9.6).
    func abandon() {}
}

final class SleepWait: Wait {
    let deadline: Double
    init(_ deadline: Double) { self.deadline = deadline }
    override func isSatisfied(_ instance: ScriptInstance) -> Bool { instance.host.now >= deadline }
}

final class OperationWait: Wait {
    let operation: ScriptOperation
    /// A host member call (§10.2) rather than a character request (§8.3), for inspection (§16.6 `wait`).
    let isHostCall: Bool
    init(_ operation: ScriptOperation, hostCall: Bool) { self.operation = operation; isHostCall = hostCall }
    override func isSatisfied(_ instance: ScriptInstance) -> Bool { !operation.isPending }
    override func abandon() { operation.abandon() }
}

final class EventWait: Wait {
    let kind: EventKind
    init(_ kind: EventKind) { self.kind = kind }
    override func isSatisfied(_ instance: ScriptInstance) -> Bool { instance.hasQueued(kind) }
}

final class ParallelWait: Wait {
    unowned let parent: ScriptFiber
    let any: Bool
    init(_ parent: ScriptFiber, _ any: Bool) { self.parent = parent; self.any = any }
    override func isSatisfied(_ instance: ScriptInstance) -> Bool { ScriptInstance.parallelResolved(parent.children ?? [], any) }
}

final class ExecutionWait: Wait {
    let child: ScriptExecution
    init(_ child: ScriptExecution) { self.child = child }
    override func isSatisfied(_ instance: ScriptInstance) -> Bool { child.status != .running }
}

/// Stopped before a statement because the advance budget ran out (decision N.3): resumed only by the next settle, in the order the
/// fibers stopped (`ScriptInstance.settle()`).
final class BudgetWait: Wait {
    nonisolated(unsafe) static let instance = BudgetWait()
}

final class PauseWait: Wait {
    var released = false
    override func isSatisfied(_ instance: ScriptInstance) -> Bool { released && !instance.isSuspended }
}

/// A `Parallel` stopped starting its branches because the debugger suspended the instance inside the branch it was starting (§16.6
/// *Suspension points*): the remaining branches start, in `ScriptInstance.settle()`, right after that branch has reached its next
/// blocking point or finished. Never satisfied by itself: the instance resumes the held fibers explicitly (`continueHeld`).
final class HoldWait: Wait {
    unowned let child: ScriptFiber
    init(_ child: ScriptFiber) { self.child = child }
}

/// One execution (§3.3, §10.1): an entry point started by the host, or an event handler. Its implicit branch is `root`.
package final class ScriptExecution: CustomStringConvertible {
    init(_ instance: ScriptInstance, _ id: Int, _ entry: ProcedureSymbol, _ arguments: [ScriptValue], _ parent: ScriptExecution?) {
        self.instance = instance; self.id = id; self.entry = entry; self.arguments = arguments; self.parent = parent
        root = nil
        root = ScriptFiber(self, nil, nil, 0)
    }

    package unowned let instance: ScriptInstance
    package let id: Int
    package let entry: ProcedureSymbol
    /// The entry or handler arguments (converted).
    package let arguments: [ScriptValue]
    /// The execution whose `DoEvents` runs this handler, or nil.
    package let parent: ScriptExecution?
    package internal(set) var status: ScriptExecutionStatus = .running
    package internal(set) var error: ScriptErrorInfo?
    package private(set) var root: ScriptFiber!
    package var isHandler: Bool { entry.handledEvent != nil }
    var cancelRequested = false, endRequested = false, started = false
    var statementsAtTime: Int64 = 0
    var counterTime = -Double.infinity
    package internal(set) var requests = 0
    /// Character and host-object leases of the branches (§9.4), by handle.
    package internal(set) var leases: [ObjectIdentifier: (target: ScriptObject, holder: ScriptFiber)] = [:]
    /// Arguments of the entry, already placed and converted, or the handler's event arguments.
    var entryArguments: [Slot] = []
    var doEventsChild: ScriptExecution?

    /// Cancels the execution (§9.6): false when it has already finished. Takes effect at once when it is waiting; a running statement (a
    /// host callback calling in) is abandoned at its next statement or blocking point. Rethrows a host failure raised while unwinding.
    @discardableResult
    package func cancel() throws -> Bool {
        if status != .running { return false }
        try instance.cancelExecution(self, ended: false)
        return true
    }

    package var description: String { "execution \(id) (\(entry.name), \(status))" }
}

/// A queued event (§9.5).
package final class QueuedEvent {
    package let kind: EventKind
    package let source: ScriptObject
    package let arguments: [ScriptValue]
    init(_ kind: EventKind, _ source: ScriptObject, _ arguments: [ScriptValue]) { self.kind = kind; self.source = source; self.arguments = arguments }
}

// ─────────────────────────────────────────── control flow ───────────────────────────────────────────

/// How a statement list continues (§7.2 `Exit`, §12.2 `Resume`).
enum FlowKind {
    case normal, exitDo, exitFor
    /// The procedure (or `Branch`) body ends: `Exit Sub`/`Exit Function`, or a handler ran to `End Sub`.
    case exitScope
    /// `Resume label`: unwind to the body that owns the label and continue there.
    case jump
    /// `Resume Next`: continue after the resumption statement.
    case resumeNext
}

struct Flow {
    let kind: FlowKind
    let label: BoundLabel?
    init(_ kind: FlowKind, _ label: BoundLabel? = nil) { self.kind = kind; self.label = label }
    nonisolated(unsafe) static let normal = Flow(.normal)
    var isNormal: Bool { kind == .normal }
}

// ─────────────────────────────────────────── the heap continuation machine ───────────────────────────────────────────

/// What a task asks of the fiber's driver after a step.
enum Next {
    /// Run the top of the task stack: a child task was pushed (its result arrives in the fiber's registers), or — without a push — this
    /// task continues.
    case call
    /// The task finished; its result is in the fiber's registers.
    case done
    /// The fiber blocked (`wait` is set); the driver returns to the scheduler.
    case suspend
}

/// One activation record of the explicit execution model: the heap counterpart of an async method of the .NET interpreter (a
/// statement, an expression with a blocking operand, a procedure call, a fiber body). A task is a small state machine over the bound
/// tree: `step` continues it from its `pc`; a failure of the task or of a child task is delivered to `fail`, which is the task's
/// `catch`/`finally` (rethrowing passes the error to the task below). The driver (`ScriptInstance.drive`) is a flat loop: script
/// recursion, error unwinding and suspension never use the native stack.
class Resumable {
    func step(_ x: ScriptInstance) throws -> Next { fatalError("abstract") }
    func fail(_ x: ScriptInstance, _ error: Error) throws -> Next { throw error }
}
