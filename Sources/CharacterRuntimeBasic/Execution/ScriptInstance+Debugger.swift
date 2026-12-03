// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

package enum ScriptStepKind: Sendable, Hashable { case none, into, over, out }

/// A variable as the debugger shows it (§16.2): its name, its type, and its value — a scalar, an object handle (nil for `Nothing`), or
/// the fields or elements of a record or array (elements named by their index tuple, at most `ScriptInstance.maxInspectedElements`).
package struct ScriptVariableView {
    package let name: String
    package let type: String
    package let scalar: ScriptValue?
    package let object: ScriptObject?
    package let children: [ScriptVariableView]?
}

/// One frame of a paused fiber's call stack, innermost first: the procedure, the statement and its variables (parameters, function
/// result, locals and `Static` locals).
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

extension ScriptInstance {
    package static let maxInspectedElements = 1000

    var debuggerActive: Bool { !breakpointSet.isEmpty || stepKind != .none || pauseRequested }

    /// The instance is suspended by the debugger (§9.3 "Paused execution"): `settle()` runs nothing; the script host does not advance
    /// the clock (a breakpoint freezes logical time).
    package var isSuspended: Bool { pausedFiberStorage != nil }
    /// The paused fiber (execution or branch), or nil.
    package var pausedFiber: ScriptFiber? { pausedFiberStorage }

    /// Breakpoints by statement id (§16.1): the execution pauses before such a statement or clause.
    package func setBreakpoints<S: Sequence>(_ statementIds: S) where S.Element == Int { breakpointSet = Set(statementIds) }
    package var breakpoints: Set<Int> { breakpointSet }

    /// Pauses before the next statement any fiber of the instance executes.
    package func requestPause() { pauseRequested = true }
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

    /// Before a statement or clause while the debugger is active: pauses for a breakpoint, a step or a pause request (`script-paused`,
    /// decision E.2) until the host continues. True when the fiber blocked (the caller returns `.suspend`).
    func checkpoint(_ act: Activation, _ statement: Int) throws -> Bool {
        let fiber = act.fiber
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
        pauseRequested = false
        clearStep()
        pausedFiberStorage = fiber
        pausedStatement = statement
        let wait = PauseWait()
        pause = wait
        host.observe(.paused(execution: fiber.execution, statement: statement, byBreakpoint: byBreakpoint, callStack: fiber.callStack()))
        _ = try block(fiber, wait)
        return true
    }

    // ─────────────────────────────────────────── inspection ───────────────────────────────────────────

    /// The frames of a fiber's call stack, innermost first, with their variables.
    package func frames(_ fiber: ScriptFiber) -> [ScriptFrameView] {
        fiber.stack.reversed().map(frameView) + fiber.outer.reversed().map(frameView)
    }

    private func frameView(_ act: Activation) -> ScriptFrameView {
        let frame = act.frame
        var variables = [ScriptVariableView]()
        for v in frame.procedure.frameSlots { variables.append(ScriptInstance.view(v.name, v.type, variableLocation(frame, v).slot)) }
        for v in frame.procedure.statics { variables.append(ScriptInstance.view(v.name, v.type, staticSlots.slots[v.slot])) }
        return ScriptFrameView(procedure: frame.procedure.name, statement: act.statement, variables: variables)
    }

    /// The module variables in declaration order.
    package func moduleVariableViews() -> [ScriptVariableView] {
        program.moduleVariables.map { ScriptInstance.view($0.name, $0.type, moduleSlots.slots[$0.slot]) }
    }

    /// Every execution and branch that has not finished, executions in start order, branches depth first in source order.
    package func branches() -> [ScriptBranchView] {
        var list = [ScriptBranchView]()
        func visit(_ f: ScriptFiber) {
            if f.state != .finished { list.append(ScriptBranchView(execution: f.execution, branch: f.branchPath, state: f.state, statement: f.stack.last?.statement ?? -1)) }
            if let children = f.children { for c in children { visit(c) } }
        }
        for e in executionList { visit(e.root) }
        return list
    }

    static func view(_ name: String, _ type: BoundType, _ slot: Slot) -> ScriptVariableView {
        switch type {
        case is ScalarType:
            return ScriptVariableView(name: name, type: type.name, scalar: slot.value, object: nil, children: nil)
        case let r as RecordType:
            let record = slot.record
            return ScriptVariableView(name: name, type: type.name, scalar: nil, object: nil,
                                      children: r.fields.map { view($0.name, $0.type, record.fields.slots[$0.index]) })
        case let a as ArrayType:
            let array = slot.array
            var children = [ScriptVariableView]()
            if let elements = array.elements, let lower = array.lower, let length = array.length {
                var index = [Int64](repeating: 0, count: array.rank)
                for i in 0..<min(elements.count, maxInspectedElements) {
                    var rest = Int64(i)
                    for d in stride(from: array.rank - 1, through: 0, by: -1) {
                        index[d] = Int64(lower[d]) + rest % Int64(length[d])
                        rest /= Int64(length[d])
                    }
                    children.append(view("(" + index.map { String($0) }.joined(separator: ", ") + ")", a.element, elements.slots[i]))
                }
            }
            return ScriptVariableView(name: name, type: type.name, scalar: nil, object: nil, children: children)
        default:
            return ScriptVariableView(name: name, type: type.name, scalar: nil, object: slot.object, children: nil)
        }
    }
}
