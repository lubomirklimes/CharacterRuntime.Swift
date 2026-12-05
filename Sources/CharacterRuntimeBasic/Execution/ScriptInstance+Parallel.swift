// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

// ─────────────────────────────────────────── Parallel (§9.4) ───────────────────────────────────────────

/// `Parallel [Any]`: resolves the branches' write sets to storage units (error 1032 at the statement when two intersect, before any
/// branch runs); starts the branches in source order at this logical time, each until its first blocking point (a branch is not started
/// once the block is decided); then waits until the block is decided in a later settle round:
/// - a branch failed: the others are cancelled (source order), the first failure in source order is raised here, the other failures are
///   reported as unhandled `script-error` events and discarded;
/// - `Any`: the first branch in source order that finished normally wins; the others are cancelled;
/// - otherwise: every branch finished.
/// The leases of the branches pass back to the enclosing branch at `End Parallel`.
final class ParallelTask: Resumable {
    let act: Activation
    let p: BoundParallel
    var pc = 0
    var children: [ScriptFiber]?
    var next = 0
    var finalized = false
    init(_ act: Activation, _ p: BoundParallel) { self.act = act; self.p = p }

    override func step(_ x: ScriptInstance) throws -> Next {
        let parent = act.fiber
        switch pc {
        case 0:
            let frame = act.frame
            var sets = [Set<StorageUnit>]()
            for i in p.branches.indices {
                let set = Set(p.branches[i].writeSet.map { x.unitOf(frame, $0) })
                for j in 0..<i where !set.isDisjoint(with: sets[j]) { throw ScriptRuntimeError(ScriptErrors.storageInUse) }
                sets.append(set)
            }
            let outer = parent.outer + parent.stack.dropLast()
            var children = [ScriptFiber]()
            for i in p.branches.indices {
                let branch = p.branches[i]
                let child = ScriptFiber(parent.execution, parent, branch, i)
                child.outer = outer
                child.parallelOf = (p.id, p.isAny)
                // unowned: the closure is stored in the child itself and runs only as `child.body!()` while the child is resumed
                child.body = { [unowned child] in BranchTask(child, frame, branch) }
                children.append(child)
            }
            self.children = children
            parent.children = children
            pc = 1
            fallthrough
        case 1:
            let children = self.children!
            while next < children.count {
                if ParallelTask.decided(children, p.isAny) { break }
                try parent.throwIfCancelled()
                let child = children[next]
                next += 1
                try x.resume(child)
                // the debugger suspended the instance inside the branch: start no further branch until that branch has reached its next
                // blocking point after the instance is resumed (§16.6 Suspension points)
                if ScriptInstance.heldByDebugger(child) { return try x.holdForSuspension(parent, child) }
                // the advance budget ran out inside the branch: stop here too, so the next settle continues the branch first (N.3)
                if x.budget.isExhausted { return try x.pauseForBudget(parent) }
            }
            pc = 2
            fallthrough
        default:
            let children = self.children!
            if !ScriptInstance.parallelResolved(children, p.isAny) { return try x.block(parent, ParallelWait(parent, p.isAny)) }
            try parent.throwIfCancelled()
            let failures = children.filter { $0.state == .finished && $0.outcome == .failed }
            let winner = failures.isEmpty && p.isAny ? children.first { $0.state == .finished && $0.outcome == .completed } : nil
            if !failures.isEmpty || winner != nil {
                for c in children where c.state != .finished {
                    let started = c.state != .notStarted
                    try x.cancelFiber(c)
                    if started { x.host.branchCancelled(c) }
                }
            }
            if let first = failures.first {
                for f in failures.dropFirst() { x.host.observe(.error(execution: parent.execution, error: f.failure!.info, handled: false)) }
                throw first.failure!
            }
            try finalize(x)
            parent.flow = .normal
            return .done
        }
    }

    /// A branch failed, or a `Parallel Any` branch finished normally.
    static func decided(_ children: [ScriptFiber], _ any: Bool) -> Bool {
        children.contains { $0.state == .finished && ($0.outcome == .failed || any && $0.outcome == .completed) }
    }

    private func finalize(_ x: ScriptInstance) throws {
        guard let children, !finalized else { return }
        finalized = true
        let parent = act.fiber
        // cancellation of the enclosing execution: the branches were cancelled first (innermost first, §9.4)
        for c in children where c.state != .finished { try x.cancelFiber(c) }
        parent.children = nil
        let leases = parent.execution.leases
        for (key, lease) in leases where parent.isAncestor(of: lease.holder) { parent.execution.leases[key] = (lease.target, parent) }
        if let s = x.stepFiber, parent.isAncestor(of: s) { x.retargetStep(parent) }
    }

    override func fail(_ x: ScriptInstance, _ error: Error) throws -> Next {
        try finalize(x)
        throw error
    }
}

/// The body of a branch: its own activation (own `On Error` state, §9.4) over the shared frame of the procedure.
final class BranchTask: Resumable {
    unowned let child: ScriptFiber
    let act: Activation
    var pc = 0
    init(_ child: ScriptFiber, _ frame: Frame, _ branch: BoundBranch) {
        self.child = child
        act = Activation(child, frame, branch.body)
    }

    override func step(_ x: ScriptInstance) throws -> Next {
        switch pc {
        case 0:
            child.stack.append(act)
            pc = 1
            if try x.clause(act, child.branch!.id) { return .suspend }
            fallthrough
        case 1:
            pc = 2
            x.push(child, BlockTask(act, act.body, 0))
            return .call
        default:
            child.outcome = .completed
            return finish(x)
        }
    }

    override func fail(_ x: ScriptInstance, _ error: Error) throws -> Next {
        switch error {
        case let e as ScriptRaisedError:
            child.outcome = .failed
            child.failure = e
        case is ScriptAbort:
            child.outcome = .cancelled
        default:
            child.outcome = .cancelled
            x.fault = error
        }
        return finish(x)
    }

    private func finish(_ x: ScriptInstance) -> Next {
        child.stack.removeAll()
        child.state = .finished
        if x.stepFiber === child { x.retargetStep(child.parent!) }
        return .done
    }
}
