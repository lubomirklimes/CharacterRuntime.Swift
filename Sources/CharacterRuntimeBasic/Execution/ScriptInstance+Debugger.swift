// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

package enum ScriptStepKind: Sendable, Hashable { case none, into, over, out }

/// Why the debugger suspended the instance (§16.6 *Reasons*), in precedence order.
package enum SuspendReason: Sendable, Hashable { case breakpoint, step, pause }

/// Variable categories of §16.6.
package enum VariableCategory: Sendable, Hashable { case parameter, result, local, `static`, module, field, element }

/// Context states of §16.6.
package enum ContextState: Sendable, Hashable { case notStarted, running, runnable, waiting, suspended, completed, failed, cancelled }

/// Blocking points of §16.6 (`wait`).
package enum ContextWait: Sendable, Hashable { case none, request, hostCall, sleep, event, branches, handlers, budget }

/// A variable as the debugger shows it (§16.6): its name, type name, category, parameter passing, declaration and value — a scalar, an
/// object handle (nil for `Nothing`), the fields of a record, or an array (`array`: the live storage, read only by the inspection code;
/// `children` holds the first `ScriptInstance.maxInspectedElements` elements of a top-level array only when the caller asked for them
/// eagerly — arrays inside elements and fields never list elements).
package struct ScriptVariableView {
    package let name: String
    package let type: String
    package let category: VariableCategory
    package let passing: ParameterPassing?
    package let withEvents: Bool
    package let declaration: SourceSpan?
    package let scalar: ScriptValue?
    package let object: ScriptObject?
    package let children: [ScriptVariableView]?
    package let array: ScriptArray?
}

/// One frame of a context's call stack, innermost first: the procedure, the statement and its variables (parameters, function result,
/// locals and `Static` locals).
package struct ScriptFrameView {
    package let procedure: String
    package let statement: Int
    package let variables: [ScriptVariableView]
}

/// A running execution or branch (§16.2 "branches"): the branch path, its state and the statement it is at.
package struct ScriptBranchView {
    package let execution: ScriptExecution
    package let branch: [Int]
    package let state: FiberState
    package let statement: Int
}

/// An execution context (§16.6) as inspected: the fiber (kept only by the snapshot that holds this view) and its members.
package struct ScriptContextView {
    package let fiber: ScriptFiber
    package let state: ContextState
    package let wait: ContextWait
    package let until: Double?
    package let procedure: String?
    package let statement: Int?
    package let isSuspension: Bool
    package let callStack: [ScriptStackEntry]
}

extension ScriptInstance {
    /// Elements given eagerly by the legacy views (`frames(execution)`, `moduleVariables()`).
    package static let maxInspectedElements = 1000
    /// The largest page `elements` returns (§16.6: at least 1,000).
    package static let maxElementPage = 10_000

    var debuggerActive: Bool { !breakpointSet.isEmpty || stepKind != .none || pauseRequested }

    /// The instance is suspended by the debugger (§9.3 "Paused execution"): `settle()` runs nothing; the script host does not advance
    /// the clock (a breakpoint freezes logical time).
    package var isSuspended: Bool { pausedFiberStorage != nil }
    /// The paused fiber (execution or branch), or nil.
    package var pausedFiber: ScriptFiber? { pausedFiberStorage }
    /// The reason of the current suspension (§16.6); meaningless while not suspended.
    package var pausedReason: SuspendReason { pausedReasonStorage }
    /// A pause is pending (§16.6 `suspendPending`).
    package var isPauseRequested: Bool { pauseRequested }

    /// Breakpoints by statement id (§16.1): the execution pauses before such a statement or clause.
    package func setBreakpoints<S: Sequence>(_ statementIds: S) where S.Element == Int { breakpointSet = Set(statementIds) }
    package var breakpoints: Set<Int> { breakpointSet }

    /// `suspend` (§16.6): a pause becomes pending unless the instance is suspended (then nothing happens) or has ended.
    package func requestPause() {
        if isSuspended || isEnded { return }
        pauseRequested = true
    }

    /// `cancelSuspend` (§16.6): withdraws a pending pause; true when one was pending. Nothing else changes.
    package func cancelPause() -> Bool {
        let was = pauseRequested
        pauseRequested = false
        return was
    }

    /// Continues a paused instance (the host then advances as usual).
    package func continueExecution() { release(.none) }
    /// Continues and pauses again at the next statement of the paused fiber (entering calls).
    package func stepInto() { release(.into) }
    /// Continues and pauses again at the next statement of the paused fiber in the same or an outer procedure.
    package func stepOver() { release(.over) }
    /// Continues and pauses again at the next statement of the paused fiber in an outer procedure.
    package func stepOut() { release(.out) }

    private func release(_ kind: ScriptStepKind) {
        guard let fiber = pausedFiberStorage else { return }
        stepKind = kind
        stepFiber = kind == .none ? nil : fiber
        stepDepth = fiber.depth
        releaseSuspension()
        releasedFiber = fiber
    }

    /// Ends a suspension without stepping (also used by disposal and cancellation).
    func releaseSuspension() {
        pause?.released = true
        pause = nil
        pausedFiberStorage = nil
        pausedStatement = -1
    }

    func clearStep() { stepKind = .none; stepFiber = nil }

    /// The stepped branch finished: stepping continues in the enclosing branch, as a step over the `Parallel`.
    func retargetStep(_ parent: ScriptFiber) {
        stepFiber = parent
        stepKind = .over
        stepDepth = parent.depth
    }

    /// Before a statement or clause while the debugger is active (a suspension point, §16.6): suspends for a breakpoint, a completed step
    /// or a pending pause — the reason is the first of these that holds — reports `script-paused` with the context's identity captured
    /// here, and waits until the host continues. Every suspension ends the step and clears the pending pause. True when the fiber blocked
    /// (the caller returns `.suspend`).
    func checkpoint(_ act: Activation, _ statement: Int) throws -> Bool {
        let fiber = act.fiber
        if isSuspended { return false }   // defensive: nothing of a suspended instance runs (§16.6)
        let byBreakpoint = breakpointSet.contains(statement)
        var byStep = false
        if let s = stepFiber, s === fiber || stepKind == .into && s.isAncestor(of: fiber) {
            switch stepKind {
            case .into: byStep = true
            case .over: byStep = fiber.depth <= stepDepth
            case .out: byStep = fiber.depth < stepDepth
            case .none: byStep = false
            }
        }
        if !byBreakpoint && !byStep && !pauseRequested { return false }
        let reason: SuspendReason = byBreakpoint ? .breakpoint : byStep ? .step : .pause
        pauseRequested = false
        clearStep()
        pausedFiberStorage = fiber
        pausedStatement = statement
        pausedReasonStorage = reason
        let wait = PauseWait()
        pause = wait
        host.observe(.paused(execution: fiber.execution, branch: fiber.branchPath, statement: statement, reason: reason, callStack: fiber.callStack()))
        _ = try block(fiber, wait)
        return true
    }

    // ─────────────────────────────────────────── Parallel starts across a suspension ───────────────────────────────────────────

    /// The branch `child` (or a context nested in it) waits for the debugger: it is suspended, or it is itself holding the start of a
    /// nested `Parallel`.
    static func heldByDebugger(_ child: ScriptFiber) -> Bool {
        if child.state == .waiting && (child.wait is PauseWait || child.wait is HoldWait) { return true }
        if let children = child.children { for c in children where heldByDebugger(c) { return true } }
        return false
    }

    /// A suspension inside the branch a `Parallel` was starting: the parent stops starting branches (§16.6 *Suspension points*) and
    /// continues, in `continueHeld`, right after that branch reaches its next blocking point.
    func holdForSuspension(_ parent: ScriptFiber, _ child: ScriptFiber) throws -> Next {
        let next = try block(parent, HoldWait(child))
        held.append(parent)
        return next
    }

    /// Continues the held `Parallel` starts whose branch no longer waits for the debugger, innermost first (only the innermost hold of a
    /// chain can qualify, because holding is itself waiting for the debugger), while the instance is not suspended. When the advance budget
    /// is exhausted, a hold becomes the budget stop the `Parallel` would have made after starting that branch without the suspension
    /// (decision N.3; innermost first, after the fibers already stopped), so the next settle continues it before anything else. True when
    /// a held start continued.
    @discardableResult
    func continueHeld() throws -> Bool {
        var progressed = false
        while !held.isEmpty && !isSuspended {
            held.removeAll { $0.state != .waiting || !($0.wait is HoldWait) }
            guard let index = held.firstIndex(where: { !ScriptInstance.heldByDebugger(($0.wait as! HoldWait).child) }) else { break }
            let fiber = held.remove(at: index)
            if budget.isExhausted {
                fiber.wait = BudgetWait.instance
                budgetStopped.append(fiber)
            } else {
                try resume(fiber)
                progressed = true
            }
        }
        return progressed
    }

    // ─────────────────────────────────────────── execution contexts (§16.6) ───────────────────────────────────────────

    /// The live execution contexts: executions in start order, each in pre-order (the implicit branch, then each running `Parallel`'s
    /// branches in source order, each followed by its nested contexts).
    package func contexts() -> [ScriptContextView] {
        var list = [ScriptContextView]()
        func visit(_ f: ScriptFiber) {
            list.append(contextOf(f))
            if let children = f.children { for c in children { visit(c) } }
        }
        for e in executionList { visit(e.root) }
        return list
    }

    private func contextOf(_ f: ScriptFiber) -> ScriptContextView {
        var state = ContextState.running
        var wait = ContextWait.none
        var until: Double?
        switch f.state {
        case .notStarted: state = .notStarted
        case .finished:
            switch f.outcome {
            case .completed: state = .completed
            case .failed: state = .failed
            default: state = .cancelled
            }
        case .waiting where f === pausedFiberStorage: state = .suspended
        case .waiting:
            let w = f.wait!
            switch w {
            case let o as OperationWait: wait = o.isHostCall ? .hostCall : .request
            case let s as SleepWait: wait = .sleep; until = s.deadline
            case is EventWait: wait = .event
            case is ParallelWait, is HoldWait: wait = .branches
            case is ExecutionWait: wait = .handlers
            case is BudgetWait: wait = .budget
            default: wait = .none
            }
            state = w is BudgetWait || !(w is HoldWait) && w.isSatisfied(self) ? .runnable : .waiting
            if w is PauseWait { wait = .none; state = .runnable }   // released, not yet continued
        case .running: state = .running
        }
        var procedure: String?, statement: Int?
        let live = f.state != .notStarted && f.state != .finished
        if live, let top = f.stack.last {
            procedure = top.frame.procedure.name
            statement = top.statement
        }
        return ScriptContextView(fiber: f, state: state, wait: wait, until: until, procedure: procedure, statement: statement,
                                 isSuspension: f === pausedFiberStorage, callStack: live ? f.callStack() : [])
    }

    /// Every execution and branch that has not finished, executions in start order, branches depth first in source order.
    package func branches() -> [ScriptBranchView] {
        contexts().filter { $0.fiber.state != .finished }.map {
            ScriptBranchView(execution: $0.fiber.execution, branch: $0.fiber.branchPath, state: $0.fiber.state, statement: $0.fiber.stack.last?.statement ?? -1)
        }
    }

    // ─────────────────────────────────────────── frames and variables (§16.6) ───────────────────────────────────────────

    /// The frames of a fiber's call stack, innermost first, with their variables; none for a fiber that has not started or has finished.
    /// `eagerElements`: the variables' own arrays also list their first `maxInspectedElements` elements (the legacy views); arrays inside
    /// elements and fields give metadata only either way.
    package func frames(_ fiber: ScriptFiber, eagerElements: Bool = true) -> [ScriptFrameView] {
        if fiber.state == .notStarted || fiber.state == .finished { return [] }
        return fiber.stack.reversed().map { frameView($0, eagerElements) } + fiber.outer.reversed().map { frameView($0, eagerElements) }
    }

    private func frameView(_ act: Activation, _ eager: Bool) -> ScriptFrameView {
        let frame = act.frame
        var variables = [ScriptVariableView]()
        for v in frame.procedure.frameSlots {
            let category: VariableCategory = v.kind == .parameter ? .parameter : v.kind == .functionResult ? .result : .local
            variables.append(ScriptInstance.view(v.name, v.type, category, v.kind == .parameter ? v.passing : nil, false, v.span,
                                                 variableLocation(frame, v).slot, eager))
        }
        for v in frame.procedure.statics {
            variables.append(ScriptInstance.view(v.name, v.type, .static, nil, false, v.span, staticSlots.slots[v.slot], eager))
        }
        return ScriptFrameView(procedure: frame.procedure.name, statement: act.statement, variables: variables)
    }

    /// The module variables in declaration order.
    package func moduleVariableViews(eagerElements: Bool = true) -> [ScriptVariableView] {
        program.moduleVariables.map {
            ScriptInstance.view($0.name, $0.type, .module, nil, $0.isWithEvents, $0.span, moduleSlots.slots[$0.slot], eagerElements)
        }
    }

    static func view(_ name: String, _ type: BoundType, _ category: VariableCategory, _ passing: ParameterPassing?, _ withEvents: Bool,
                     _ declaration: SourceSpan?, _ slot: Slot, _ eager: Bool) -> ScriptVariableView {
        switch type {
        case is ScalarType:
            return ScriptVariableView(name: name, type: type.name, category: category, passing: passing, withEvents: withEvents, declaration: declaration,
                                      scalar: slot.value, object: nil, children: nil, array: nil)
        case let r as RecordType:
            let record = slot.record
            // arrays inside fields give their metadata only (§16.6), also in the eager legacy views
            let fields = r.fields.map { view($0.name, $0.type, .field, nil, false, $0.declaration.name.span, record.fields.slots[$0.index], false) }
            return ScriptVariableView(name: name, type: type.name, category: category, passing: passing, withEvents: withEvents, declaration: declaration,
                                      scalar: nil, object: nil, children: fields, array: nil)
        case is ArrayType:
            let array = slot.array
            let children = eager ? elementViews(array, 0, maxInspectedElements) : nil
            return ScriptVariableView(name: name, type: type.name, category: category, passing: passing, withEvents: withEvents, declaration: declaration,
                                      scalar: nil, object: nil, children: children, array: array)
        default:
            return ScriptVariableView(name: name, type: type.name, category: category, passing: passing, withEvents: withEvents, declaration: declaration,
                                      scalar: nil, object: slot.object, children: nil, array: nil)
        }
    }

    /// Total elements of an array's current storage (0 without storage).
    package static func elementCount(_ array: ScriptArray) -> Int64 { Int64(array.elements?.count ?? 0) }

    /// `elements(array, start, count)` (§16.6): at most `count` elements (at most `maxElementPage`) from the flat position `start`, last
    /// index fastest, read from the array's current storage; nested arrays give metadata only. `start` and `count` must not be negative.
    package static func elements(_ array: ScriptArray, start: Int64, count: Int) -> [ScriptVariableView] {
        precondition(start >= 0 && count >= 0, "start and count must not be negative")
        return elementViews(array, start, min(count, maxElementPage))
    }

    /// Elements give their own arrays (inside records) as metadata only.
    private static func elementViews(_ array: ScriptArray, _ start: Int64, _ count: Int) -> [ScriptVariableView] {
        guard let elements = array.elements, let lower = array.lower, let length = array.length else { return [] }
        let total = Int64(elements.count)
        if start >= total { return [] }
        let end = min(total, start + Int64(count))
        var list = [ScriptVariableView]()
        list.reserveCapacity(Int(end - start))
        var index = [Int64](repeating: 0, count: array.rank)
        for i in start..<end {
            var rest = i
            for d in stride(from: array.rank - 1, through: 0, by: -1) {
                index[d] = Int64(lower[d]) + rest % Int64(length[d])
                rest /= Int64(length[d])
            }
            let name = "(" + index.map { String($0) }.joined(separator: ", ") + ")"
            list.append(view(name, array.element, .element, nil, false, nil, elements.slots[Int(i)], false))
        }
        return list
    }
}
