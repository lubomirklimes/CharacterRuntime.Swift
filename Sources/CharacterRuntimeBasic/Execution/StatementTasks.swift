// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

// The statements that may block, as heap tasks (each mirrors one async method of the .NET interpreter). `pc` is the resumption point;
// a task that pushes a child returns `.call` and continues at `pc` with the child's result in the fiber's registers.

// ─────────────────────────────────────────── assignment (§7.1, §6.8) ───────────────────────────────────────────

/// Target indexes (left to right), then the value, then the bounds check, then the write (§6.8): an index out of range raises 9 after
/// the value was evaluated and writes nothing.
final class AssignTask: Resumable {
    let act: Activation
    let a: BoundAssignment
    var pc = 0
    var path: [Slot] = []
    init(_ act: Activation, _ a: BoundAssignment) { self.act = act; self.a = a }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        switch pc {
        case 0:
            pc = 1
            if try x.prepareOrPush(act, a.target) { return .call }
            fallthrough
        case 1:
            path = fiber.path
            pc = 2
            if a.isArrayCopy {
                if try x.prepareOrPush(act, a.value) { return .call }
            } else {
                if try x.evalOrPush(act, a.value) { return .call }
            }
            fallthrough
        default:
            if a.isArrayCopy {
                let sourceReference = a.value as! BoundReference
                let source = try x.resolvePath(act, sourceReference, fiber.path).location.slot.array
                let target = try x.resolvePath(act, a.target, path)
                try x.assignArray(target.location.slot.array, source)
            } else {
                let location = try x.resolvePath(act, a.target, path).location
                try x.write(location, a.target.type, fiber.acc)
            }
            fiber.flow = .normal
            return .done
        }
    }
}

final class SetTask: Resumable {
    let act: Activation
    let s: BoundSet
    var pc = 0
    var path: [Slot] = []
    init(_ act: Activation, _ s: BoundSet) { self.act = act; self.s = s }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        switch pc {
        case 0:
            pc = 1
            if try x.prepareOrPush(act, s.target) { return .call }
            fallthrough
        case 1:
            path = fiber.path
            pc = 2
            if try x.evalOrPush(act, s.value) { return .call }
            fallthrough
        default:
            let location = try x.resolvePath(act, s.target, path).location
            x.writeObject(location, fiber.acc.object, isSet: true)
            fiber.flow = .normal
            return .done
        }
    }
}

final class PropertyAssignTask: Resumable {
    let act: Activation
    let p: BoundPropertyAssignment
    var pc = 0
    var target: ScriptObject?
    init(_ act: Activation, _ p: BoundPropertyAssignment) { self.act = act; self.p = p }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        switch pc {
        case 0:
            pc = 1
            if try x.evalOrPush(act, p.target) { return .call }
            fallthrough
        case 1:
            target = try ScriptInstance.object(fiber.acc)
            pc = 2
            if try x.evalOrPush(act, p.value) { return .call }
            fallthrough
        default:
            try x.lease(fiber, target!)
            try x.host.setProperty(act.context, target!, p.member, fiber.acc.value)
            fiber.flow = .normal
            return .done
        }
    }
}

// ─────────────────────────────────────────── control flow (§7.2) ───────────────────────────────────────────

final class IfTask: Resumable {
    let act: Activation
    let s: BoundIf
    var pc = 0
    var k = 0
    init(_ act: Activation, _ s: BoundIf) { self.act = act; self.s = s }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        while true {
            switch pc {
            case 0:   // clause k: its header
                if k >= s.clauses.count { pc = 3; continue }
                pc = 1
                if k > 0, try x.clause(act, s.clauses[k].syntax.statementId) { return .suspend }
            case 1:   // its condition
                act.statement = s.id   // a header error belongs to the whole block (§12.2)
                pc = 2
                if try x.evalOrPush(act, s.clauses[k].condition) { return .call }
            case 2:
                act.statement = s.id
                if fiber.acc.value.booleanValue == true {
                    pc = 5
                    x.push(fiber, BlockTask(act, s.clauses[k].body, 0))
                    return .call
                }
                k += 1
                pc = 0
            case 3:   // Else
                guard let elseBlock = s.elseBlock else { fiber.flow = .normal; return .done }
                pc = 4
                if let ifBlock = s.syntax as? IfBlock, let elseClause = ifBlock.elseClause, try x.clause(act, elseClause.statementId) { return .suspend }
                _ = elseBlock
            case 4:
                pc = 5
                x.push(fiber, BlockTask(act, s.elseBlock!, 0))
                return .call
            default:
                return .done   // the body's flow is in fiber.flow
            }
        }
    }
}

final class SelectTask: Resumable {
    let act: Activation
    let s: BoundSelect
    var pc = 0
    var selector = Slot.noValue
    var c = 0
    var item = 0
    var lower = Slot.noValue
    init(_ act: Activation, _ s: BoundSelect) { self.act = act; self.s = s }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        while true {
            switch pc {
            case 0:
                pc = 1
                if try x.evalOrPush(act, s.selector) { return .call }
            case 1:
                selector = fiber.acc.value
                pc = 2
            case 2:   // case clause c: its header
                if c >= s.cases.count { pc = 7; continue }
                pc = 3
                if try x.clause(act, s.cases[c].syntax.statementId) { return .suspend }
            case 3:
                act.statement = s.id
                item = 0
                pc = 4
            case 4:   // item: its first value
                let items = s.cases[c].items
                if item >= items.count { c += 1; pc = 2; continue }
                pc = 5
                if try x.evalOrPush(act, items[item].value) { return .call }
            case 5:
                let it = s.cases[c].items[item]
                let match: Bool
                switch it.kind {
                case .range:
                    lower = fiber.acc.value
                    pc = 6
                    if try x.evalOrPush(act, it.upper!) { return .call }
                    continue
                case .is: match = try ScriptOperators.compare(it.op, selector, fiber.acc.value).booleanValue == true
                case .value: match = try ScriptOperators.compare(.equal, selector, fiber.acc.value).booleanValue == true
                }
                if try matched(x, match) { return .call }
            case 6:
                let upper = fiber.acc.value
                let match = try ScriptOperators.compare(.lessOrEqual, lower, selector).booleanValue == true
                    && ScriptOperators.compare(.lessOrEqual, selector, upper).booleanValue == true
                if try matched(x, match) { return .call }
            case 7:   // Case Else
                guard let other = s.elseCase else { fiber.flow = .normal; return .done }
                pc = 8
                if try x.clause(act, other.syntax.statementId) { return .suspend }
            case 8:
                pc = 9
                x.push(fiber, BlockTask(act, s.elseCase!.body, 0))
                return .call
            default:
                return .done
            }
        }
    }

    private func matched(_ x: ScriptInstance, _ match: Bool) throws -> Bool {
        if match {
            act.statement = s.id
            pc = 9
            x.push(act.fiber, BlockTask(act, s.cases[c].body, 0))
            return true
        }
        item += 1
        pc = 4
        return false
    }
}

/// `For` (§7.2): start, limit and step are evaluated once, in that order (already converted to the variable's type); a zero step is
/// error 5; the body runs while v ≤ limit (step > 0) or v ≥ limit (step < 0); the increment follows §6.3 in the variable's type (error 6
/// on overflow); afterwards v holds the first value that failed the test. Errors of the header and of the increment have the whole loop
/// as resumption statement.
final class ForTask: Resumable {
    let act: Activation
    let f: BoundFor
    var pc = 0
    var start = Slot.noValue, step = Slot.noValue
    var limit = 0.0
    var up = true
    var location: Location?
    var body: BlockTask?
    init(_ act: Activation, _ f: BoundFor) { self.act = act; self.f = f }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        while true {
            switch pc {
            case 0:
                pc = 1
                if try x.evalOrPush(act, f.start) { return .call }
            case 1:
                start = fiber.acc.value
                pc = 2
                if try x.evalOrPush(act, f.limit) { return .call }
            case 2:
                limit = fiber.acc.value.numericValue ?? 0
                pc = 3
                if try x.evalOrPush(act, f.step) { return .call }
            case 3:
                step = fiber.acc.value
                act.statement = f.id
                let s = step.numericValue ?? 0
                if s == 0 { throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall) }
                let location = x.variable(act.frame, f.variable.variable).location
                location.slot = .value(start)
                self.location = location
                up = s > 0
                pc = 5
            case 4:   // the next iteration
                pc = 5
                if try x.loopIteration(act, f) { pc = 6; return try x.pauseForBudget(fiber) }
            case 6:   // resumed after the budget stop
                try x.countStatement(act)
                pc = 5
            case 5:   // the test
                let v = location!.slot.value.numericValue ?? 0
                if up ? v > limit : v < limit { fiber.flow = .normal; return .done }
                pc = 7
                if let body { body.reset(f.body) } else { body = BlockTask(act, f.body, 0) }
                x.push(fiber, body!)
                return .call
            default:   // after the body
                let flow = fiber.flow
                if flow.kind == .exitFor { fiber.flow = .normal; return .done }
                if !flow.isNormal { return .done }
                act.statement = f.id
                location!.slot = .value(try ScriptOperators.arithmetic(.add, location!.slot.value, step))
                pc = 4
            }
        }
    }
}

final class DoTask: Resumable {
    let act: Activation
    let d: BoundDo
    var pc = 0
    var first = true
    var body: BlockTask?
    init(_ act: Activation, _ d: BoundDo) { self.act = act; self.d = d }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        while true {
            switch pc {
            case 0:   // the top of an iteration
                pc = 2
                if !first, try x.loopIteration(act, d) { pc = 1; return try x.pauseForBudget(fiber) }
                first = false
            case 1:   // resumed after the budget stop
                try x.countStatement(act)
                first = false
                pc = 2
            case 2:
                guard let pre = d.preCondition else { pc = 4; continue }
                pc = 3
                if try x.evalOrPush(act, pre.condition) { return .call }
            case 3:
                let c = fiber.acc.value.booleanValue == true
                act.statement = d.id
                if d.preCondition!.isUntil ? c : !c { fiber.flow = .normal; return .done }
                pc = 4
            case 4:
                pc = 5
                if let body { body.reset(d.body) } else { body = BlockTask(act, d.body, 0) }
                x.push(fiber, body!)
                return .call
            case 5:   // after the body
                let flow = fiber.flow
                if flow.kind == .exitDo && !d.isWhileWend { fiber.flow = .normal; return .done }
                if !flow.isNormal { return .done }
                guard let post = d.postCondition else { pc = 0; continue }
                act.statement = d.id
                pc = 6
                if try x.evalOrPush(act, post.condition) { return .call }
            default:
                let c = fiber.acc.value.booleanValue == true
                act.statement = d.id
                if d.postCondition!.isUntil ? c : !c { fiber.flow = .normal; return .done }
                pc = 0
            }
        }
    }
}

/// `With` (§7.2): the expression is evaluated once; a record designator is held as a reference (locking an array whose element it is,
/// §5.2) until `End With`.
final class WithTask: Resumable {
    let act: Activation
    let w: BoundWith
    var pc = 0
    var reference: Reference?
    init(_ act: Activation, _ w: BoundWith) { self.act = act; self.w = w }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        switch pc {
        case 0:
            pc = 1
            if w.isReference {
                if try x.prepareOrPush(act, w.target) { return .call }
            } else {
                if try x.evalOrPush(act, w.target) { return .call }
            }
            fallthrough
        case 1:
            if w.isReference {
                let r = try x.makeReference(act, w.target as! BoundReference, path: fiber.path)
                reference = r
                act.frame.withs.slots[w.slot] = .reference(r)
            } else {
                act.frame.withs.slots[w.slot] = fiber.acc
            }
            pc = 2
            x.push(fiber, BlockTask(act, w.body, 0))
            return .call
        default:
            release()
            return .done
        }
    }

    private func release() {
        reference?.release()
        act.frame.withs.slots[w.slot] = .nothing
    }

    override func fail(_ x: ScriptInstance, _ error: Error) throws -> Next {
        if pc == 2 { release() }
        throw error
    }
}

// ─────────────────────────────────────────── events, objects, blocking points ───────────────────────────────────────────

/// `RaiseEvent` (§9.5): the host's listeners are called synchronously; nothing blocks.
final class RaiseEventTask: Resumable {
    let act: Activation
    let r: BoundRaiseEvent
    var values: [ScriptValue] = []
    var started = false
    init(_ act: Activation, _ r: BoundRaiseEvent) { self.act = act; self.r = r }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        if started { values.append(fiber.acc.value) } else { started = true }
        while values.count < r.arguments.count {
            if try x.evalOrPush(act, r.arguments[values.count]) { return .call }
            values.append(fiber.acc.value)
        }
        x.host.observe(.raised(execution: fiber.execution, event: r.event.name, arguments: values))
        try x.host.raiseEvent(act.context, r.event, values)
        fiber.flow = .normal
        return .done
    }
}

/// `Sleep ms` (§9.2): 0 … the duration limit (error 5 otherwise); resumes at T + ms; `Sleep 0` yields to the other runnable branches
/// and resumes in the same `advance`.
final class SleepTask: Resumable {
    let act: Activation
    let s: BoundSleep
    var pc = 0
    init(_ act: Activation, _ s: BoundSleep) { self.act = act; self.s = s }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        switch pc {
        case 0:
            pc = 1
            if try x.evalOrPush(act, s.duration) { return .call }
            fallthrough
        case 1:
            let ms = Int(fiber.acc.value.longValue ?? 0)
            if ms < 0 || ms > x.limits.maxSleepMilliseconds { throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall) }
            pc = 2
            return try x.block(fiber, SleepWait(x.host.now + Double(ms)))
        default:
            fiber.flow = .normal
            return .done
        }
    }
}

/// `Wait For` (§9.5): takes the oldest queued event of the kind (at once when one arrived early) and writes its arguments into the
/// capture variables.
final class WaitForTask: Resumable {
    let act: Activation
    let w: BoundWaitFor
    init(_ act: Activation, _ w: BoundWaitFor) { self.act = act; self.w = w }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        if !x.hasQueued(w.kind) { return try x.block(fiber, EventWait(w.kind)) }
        let e = x.take(w.kind)
        act.statement = w.id
        x.host.observe(.eventTaken(event: e.kind.event, source: e.source, arguments: e.arguments, execution: fiber.execution, byHandler: false, statement: w.id))
        for i in w.captures.indices {
            try x.writeScalar(x.variable(act.frame, w.captures[i].variable).location, e.arguments[i])
        }
        fiber.flow = .normal
        return .done
    }
}

/// `Unload` (§8.2): error 91 for `Nothing`; the host unloads (error 5 for a host-bound character); then every reference of the instance
/// to the character becomes `Nothing`.
final class UnloadTask: Resumable {
    let act: Activation
    let u: BoundUnload
    var pc = 0
    init(_ act: Activation, _ u: BoundUnload) { self.act = act; self.u = u }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        if pc == 0 {
            pc = 1
            if try x.evalOrPush(act, u.target) { return .call }
        }
        let target = try ScriptInstance.object(fiber.acc)
        try x.host.unload(act.context, target)
        x.clearReferences(target)
        fiber.flow = .normal
        return .done
    }
}

/// `DoEvents` (§9.5): runs, one after another in queue order, the handlers of the events queued now; each is an execution of its own (a
/// failure is reported and the next handler runs); then continues.
final class DoEventsTask: Resumable {
    let act: Activation
    var pending: [QueuedEvent]?
    var k = 0
    var waiting = false
    init(_ act: Activation) { self.act = act }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        let execution = fiber.execution
        if waiting { waiting = false; execution.doEventsChild = nil }
        if pending == nil { pending = x.queue.filter { x.program.handlers[$0.kind] != nil } }
        while k < pending!.count {
            let e = pending![k]
            k += 1
            guard let index = x.queue.firstIndex(where: { $0 === e }) else { continue }   // removed meanwhile (rebinding by an earlier handler)
            x.queue.remove(at: index)
            let child = x.startHandler(e, execution)
            execution.doEventsChild = child
            waiting = true
            return try x.block(fiber, ExecutionWait(child))
        }
        fiber.flow = .normal
        return .done
    }

    override func fail(_ x: ScriptInstance, _ error: Error) throws -> Next {
        if waiting { act.fiber.execution.doEventsChild = nil }
        throw error
    }
}
