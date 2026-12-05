// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A prepared argument of a script procedure call (§7.4): a value (`ByVal`) or a reference (an assignable `ByRef` or array argument,
/// or a temporary).
enum CallArgument {
    case value(Slot)
    case reference(Reference)
}

extension ScriptInstance {
    static func temporaryCells(_ value: Slot) -> Int64 {
        if case .record(let r) = value { return r.type.cells }
        return 1
    }

    static func temporary(_ value: Slot, _ temporaries: inout [SlotStore]) -> Reference {
        let store = SlotStore([value])
        temporaries.append(store)
        return Reference(Location(store, 0), StorageUnit(store, 0), [])
    }

    /// Allocates a frame (§17.1): `ByVal` parameters, temporaries (unless `temporariesAllocated`: the arguments of a call allocate them
    /// when they are made), every non-static local and the function result, with the string data of their initial values; error 7
    /// creates nothing (the locals are created only once the storage is granted). The frame owns the temporaries either way and releases
    /// them.
    func buildFrame(_ p: ProcedureSymbol, _ args: [CallArgument?], _ temporaries: [SlotStore], _ depth: Int, temporariesAllocated: Bool) throws -> Frame {
        let symbols = p.frameSlots
        var slots = [Slot](repeating: .nothing, count: symbols.count)
        var cells = p.frameCells, strings: Int64 = 0
        for v in symbols where v.kind == .parameter {
            switch args[v.parameterIndex] {
            case .reference(let r)?: slots[v.slot] = .reference(r)
            case .value(let value)?: slots[v.slot] = value; strings += StorageOps.strings(value)
            case nil: break
            }
        }
        let frameCells = cells, frameStrings = strings
        for t in temporaries {
            let add = ScriptInstance.temporaryCells(t.slots[0])
            cells = cells > Int64.max - add ? Int64.max : cells + add
            strings += StorageOps.strings(t)
        }
        work(cells)
        if temporariesAllocated { try account.allocate(frameCells, frameStrings) } else { try account.allocate(cells, strings) }
        for v in symbols where v.kind != .parameter { slots[v.slot] = StorageOps.defaultSlot(v.type) }
        let frame = Frame(p, SlotStore(slots), depth)
        frame.cells = cells
        frame.temporaries = temporaries
        for a in args { if case .reference(let r)? = a { frame.references.append(r) } }
        return frame
    }

    /// Releases a frame (§17.1): its cells (with the current storage of its dynamic arrays), the string data it holds, its references and
    /// their array locks.
    func releaseFrame(_ frame: Frame) {
        if frame.released { return }
        frame.released = true
        var cells = frame.cells, strings: Int64 = 0
        let symbols = frame.procedure.frameSlots
        for i in 0..<frame.slots.count {
            let v = symbols[i]
            if v.isReference { continue }
            let slot = frame.slots.slots[i]
            strings += StorageOps.releasing(slot)
            if let a = v.type as? ArrayType, a.isFixed != true { cells &+= StorageOps.cells(v.type, slot) }
        }
        for t in frame.temporaries { strings += StorageOps.releasing(t) }
        work(cells)
        account.release(cells, strings)
        for r in frame.references { r.release() }
        frameEnded(frame)
    }
}

/// A call of a script procedure (§7.3, §7.4, §17.1): the arguments in written order (references are made, temporaries allocated and
/// filled, error 7; omitted optional arguments last), then the call-depth check (error 28), then the frame allocation (error 7), all
/// raised at the call statement in the caller. Then the body runs in the frame on the caller's fiber, as a heap task (script recursion
/// never uses the native stack). The frame is released however the call ends; references, their array locks and the temporaries with
/// it. A call that fails before its frame exists releases the references and temporaries it made.
final class CallTask: Resumable {
    let caller: Activation
    let call: BoundProcedureCall
    let order: [Int]
    var args: [CallArgument?]
    var temporaries: [SlotStore] = []
    var pc = 0
    var k = 0
    var owned = false
    var frame: Frame?
    var running = false

    init(_ caller: Activation, _ call: BoundProcedureCall) {
        self.caller = caller; self.call = call
        let n = call.procedure.parameters.count
        var order = call.evaluationOrder
        if order.count != n {
            var done = [Bool](repeating: false, count: n)
            for i in order where i < n { done[i] = true }
            for i in 0..<n where !done[i] { order.append(i) }
        }
        self.order = order
        args = [CallArgument?](repeating: nil, count: n)
    }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = caller.fiber
        let p = call.procedure
        switch pc {
        case 0:
            while k < order.count {
                let i = order[k]
                let argument = call.arguments[i]
                let parameter = p.parameters[i]
                switch argument.kind {
                case .reference, .array:
                    let reference = argument.value as! BoundReference
                    pc = 1
                    if try x.prepareOrPush(caller, reference) { return .call }
                    args[i] = .reference(try x.makeReference(caller, reference, path: fiber.path))
                case .default:
                    // an omitted object Optional is Nothing (decision M.1)
                    let value: Slot = parameter.type.isObject ? .nothing : .value(try x.checkLength(argument.defaultValue ?? parameter.defaultValue!))
                    if !parameter.isReference { args[i] = .value(value) } else {
                        try x.account.allocate(ScriptInstance.temporaryCells(value), StorageOps.strings(value))
                        args[i] = .reference(ScriptInstance.temporary(value, &temporaries))
                    }
                default:
                    pc = 2
                    if try x.evalOrPush(caller, argument.value!) { return .call }
                    try value(x, i, fiber.acc)
                }
                pc = 0
                k += 1
            }
            return try enter(x)
        case 1:
            let i = order[k]
            args[i] = .reference(try x.makeReference(caller, call.arguments[i].value as! BoundReference, path: fiber.path))
            k += 1
            pc = 0
            return .call
        case 2:
            try value(x, order[k], fiber.acc)
            k += 1
            pc = 0
            return .call
        default:
            // the body finished: the function result (a record: the frame's own record, which leaves with the released frame)
            let frame = self.frame!
            let result: Slot = p.result.map { frame.slots.slots[$0.slot] } ?? .nothing
            leave(x)
            fiber.acc = result
            return .done
        }
    }

    /// A `ByVal` value or a temporary for a non-assignable `ByRef` argument (§7.4). A temporary is allocated (§17.1, error 7) before it
    /// is filled, so pending arguments of nested calls cannot hold more than the storage limits allow (and a record copied for a `ByRef`
    /// argument is counted at once).
    private func value(_ x: ScriptInstance, _ i: Int, _ source: Slot) throws {
        let parameter = call.procedure.parameters[i]
        if parameter.isReference { try x.account.allocate(ScriptInstance.temporaryCells(source), StorageOps.strings(source)) }
        let value = StorageOps.clone(source)
        if case .record(let record) = value { x.work(record.type.cells) }   // the argument's copy
        args[i] = parameter.isReference ? .reference(ScriptInstance.temporary(value, &temporaries)) : .value(value)
    }

    private func enter(_ x: ScriptInstance) throws -> Next {
        let fiber = caller.fiber
        let p = call.procedure
        let depth = fiber.depth + 1
        if depth > x.limits.maxCallDepth { throw ScriptRuntimeError(ScriptErrors.outOfStackSpace) }
        let frame = try x.buildFrame(p, args, temporaries, depth, temporariesAllocated: true)
        owned = true
        self.frame = frame
        let act = Activation(fiber, frame, p.body!)
        x.frameStarted(frame)
        fiber.stack.append(act)
        running = true
        pc = 3
        x.push(fiber, BlockTask(act, p.body!, 0))
        return .call
    }

    private func leave(_ x: ScriptInstance) {
        if running {
            running = false
            caller.fiber.stack.removeLast()
            x.releaseFrame(frame!)
        }
    }

    override func fail(_ x: ScriptInstance, _ error: Error) throws -> Next {
        if owned { leave(x) } else {
            for case .reference(let r)? in args { r.release() }
            var cells: Int64 = 0, strings: Int64 = 0
            for t in temporaries { cells += ScriptInstance.temporaryCells(t.slots[0]); strings += StorageOps.strings(t) }
            x.account.release(cells, strings)
            owned = true   // released once
        }
        throw error
    }
}

/// The body of an execution (.NET `RunExecution` with `CallEntry`): `script-started`, then the entry or handler in frame 1 (§3.2, §9.5;
/// an entry's `ByRef` parameters refer to copies of the arguments; a failing allocation, error 7, fails the execution at once), then the
/// outcome of the execution.
final class RootTask: Resumable {
    unowned let execution: ScriptExecution
    var frame: Frame?
    var running = false
    init(_ execution: ScriptExecution) { self.execution = execution }

    override func step(_ x: ScriptInstance) throws -> Next {
        let root = execution.root!
        if running {
            leave(x)
            root.outcome = .completed
            return finish(x)
        }
        execution.started = true
        x.host.observe(.started(execution: execution, entry: execution.entry.name, arguments: execution.arguments))
        let p = execution.entry
        var args = [CallArgument?]()
        var temporaries = [SlotStore]()
        for i in p.parameters.indices {
            let value = execution.entryArguments[i]
            args.append(p.parameters[i].isReference ? .reference(ScriptInstance.temporary(value, &temporaries)) : .value(value))
        }
        let frame: Frame
        do {
            if x.limits.maxCallDepth < 1 { throw ScriptRuntimeError(ScriptErrors.outOfStackSpace) }
            frame = try x.buildFrame(p, args, temporaries, 1, temporariesAllocated: false)
        } catch let e as ScriptRuntimeError {
            throw ScriptRaisedError(ScriptErrorInfo(e.number, e.errorDescription, e.source ?? "", -1, [], [ScriptStackEntry(p.name, -1)]))
        }
        self.frame = frame
        let act = Activation(root, frame, p.body!)
        x.frameStarted(frame)
        root.stack.append(act)
        running = true
        x.push(root, BlockTask(act, p.body!, 0))
        return .call
    }

    private func leave(_ x: ScriptInstance) {
        if running {
            running = false
            execution.root.stack.removeLast()
            x.releaseFrame(frame!)
        }
    }

    override func fail(_ x: ScriptInstance, _ error: Error) throws -> Next {
        leave(x)
        let root = execution.root!
        switch error {
        case let e as ScriptRaisedError:
            root.outcome = .failed
            root.failure = e
        case is ScriptAbort:
            root.outcome = execution.endRequested && x.endingExecution === execution ? .ended : .cancelled
        default:
            root.outcome = .cancelled
            x.fault = error
        }
        return finish(x)
    }

    private func finish(_ x: ScriptInstance) -> Next {
        execution.root.state = .finished
        x.finishExecution(execution)
        return .done
    }
}
