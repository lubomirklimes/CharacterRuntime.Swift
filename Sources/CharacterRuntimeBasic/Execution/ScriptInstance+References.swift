// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A designator resolved to its location and the storage unit it belongs to (§9.4).
struct Resolved {
    let location: Location
    let unit: StorageUnit
}

extension ScriptInstance {
    // ─────────────────────────────────────────── designators (§6.8, §7.4) ───────────────────────────────────────────
    //
    // A designator is prepared, then resolved. Preparing evaluates the parts that are expressions, left to right: array indexes (each
    // completely, in source order) and a record value that is not itself a designator (a function result). Nothing is checked yet:
    // resolving checks the bounds, after the right-hand side of an assignment (§6.8). The prepared values form the designator's path.

    /// The expressions of a designator's path in evaluation order (heap evaluation).
    func pathExpressions(_ e: BoundExpression, _ into: inout [BoundExpression]) {
        if let element = e as? BoundElementReference {
            pathExpressions(element.array, &into)
            into.append(contentsOf: element.indexes)
        } else if let field = e as? BoundFieldReference {
            if let inner = field.record as? BoundReference { pathExpressions(inner, &into) } else { into.append(field.record) }
        }
    }

    /// Prepares a designator whose path cannot block, appending its path to `scratch`.
    func prepareSync(_ act: Activation, _ e: BoundExpression) throws {
        if let element = e as? BoundElementReference {
            try prepareSync(act, element.array)
            for index in element.indexes { let v = try eval(act, index); scratch.append(v) }
        } else if let field = e as? BoundFieldReference {
            if let inner = field.record as? BoundReference { try prepareSync(act, inner) } else { let v = try eval(act, field.record); scratch.append(v) }
        }
    }

    /// Resolves a prepared designator: error 9 for an index outside the bounds, a wrong number of indexes or an array without storage
    /// (§5.2). With `locks`, collects the arrays whose elements the designator passes through (§5.2 locking).
    func resolve(_ act: Activation, _ e: BoundExpression, _ path: [Slot], _ cursor: inout Int, _ locks: inout [ScriptArray]?) throws -> Resolved {
        if let v = e as? BoundVariableReference { return variable(act.frame, v.variable) }
        if let element = e as? BoundElementReference {
            let array = try resolve(act, element.array, path, &cursor, &locks)
            let storage = array.location.slot.array
            let flat = try ScriptInstance.flatIndex(storage, path, cursor, element.indexes.count)
            cursor += element.indexes.count
            locks?.append(storage)
            return Resolved(location: Location(storage.elements!, flat), unit: array.unit)
        }
        if let field = e as? BoundFieldReference {
            if let inner = field.record as? BoundReference {
                let record = try resolve(act, inner, path, &cursor, &locks)
                return Resolved(location: Location(record.location.slot.record.fields, field.field.index), unit: record.unit)
            }
            let value = path[cursor].record
            cursor += 1
            return Resolved(location: Location(value.fields, field.field.index), unit: StorageUnit(value.fields, -1))
        }
        if let w = e as? BoundWithReference {
            let holder = act.frame.withs
            if case .reference(let r) = holder.slots[w.slot] { return Resolved(location: r.location, unit: r.unit) }
            return Resolved(location: Location(holder, w.slot), unit: StorageUnit(holder, w.slot))
        }
        preconditionFailure("CharacterScript: not a designator: \(type(of: e)).")
    }

    /// Resolves a prepared path held in `scratch` from `base`.
    @inline(__always) func resolveScratch(_ act: Activation, _ e: BoundExpression, _ base: Int) throws -> Resolved {
        var cursor = base
        var none: [ScriptArray]? = nil
        return try resolve(act, e, scratch, &cursor, &none)
    }

    /// Resolves a prepared path (heap evaluation).
    @inline(__always) func resolvePath(_ act: Activation, _ e: BoundExpression, _ path: [Slot]) throws -> Resolved {
        var cursor = 0
        var none: [ScriptArray]? = nil
        return try resolve(act, e, path, &cursor, &none)
    }

    /// The location of a variable (§7.4): module and static storage, the frame, or the location a reference parameter refers to.
    @inline(__always) func variable(_ frame: Frame, _ v: VariableSymbol) -> Resolved {
        switch v.kind {
        case .module: return Resolved(location: Location(moduleSlots, v.slot), unit: StorageUnit(moduleSlots, v.slot))
        case .static: return Resolved(location: Location(staticSlots, v.slot), unit: StorageUnit(staticSlots, v.slot))
        default:
            if v.isReference, case .reference(let r) = frame.slots.slots[v.slot] { return Resolved(location: r.location, unit: r.unit) }
            return Resolved(location: Location(frame.slots, v.slot), unit: StorageUnit(frame.slots, v.slot))
        }
    }

    /// The location of a variable without its storage unit (reads and writes).
    @inline(__always) func variableLocation(_ frame: Frame, _ v: VariableSymbol) -> Location {
        switch v.kind {
        case .module: return Location(moduleSlots, v.slot)
        case .static: return Location(staticSlots, v.slot)
        default:
            if v.isReference, case .reference(let r) = frame.slots.slots[v.slot] { return r.location }
            return Location(frame.slots, v.slot)
        }
    }

    /// An index value as a 64-bit integer (indexes are Long after the binder's conversion).
    @inline(__always) static func indexValue(_ v: ScriptValue) -> Int64 {
        if let i = v.exactInteger { return i }
        guard let d = v.numericValue else { return Int64.min }
        if d >= 9.2e18 { return Int64.max }
        if d <= -9.2e18 { return Int64.min }
        return Int64(d.rounded(.towardZero))
    }

    static func flatIndex(_ array: ScriptArray, _ path: [Slot], _ start: Int, _ count: Int) throws -> Int {
        guard array.hasStorage, array.rank == count, let lower = array.lower, let length = array.length else {
            throw ScriptRuntimeError(ScriptErrors.subscriptOutOfRange)
        }
        var flat: Int64 = 0
        for d in 0..<count {
            let index = indexValue(path[start + d].value)
            let (offset, o) = index.subtractingReportingOverflow(Int64(lower[d]))
            if o || offset < 0 || offset >= Int64(length[d]) { throw ScriptRuntimeError(ScriptErrors.subscriptOutOfRange) }
            flat = flat * Int64(length[d]) + offset
        }
        return Int(flat)
    }

    /// The storage unit of a variable for the write sets of §9.4 (a reference parameter: the unit it refers to).
    func unitOf(_ frame: Frame, _ v: VariableSymbol) -> StorageUnit { variable(frame, v).unit }

    static func isArrayParameter(_ target: BoundReference) -> Bool {
        if let v = target as? BoundVariableReference { return v.variable.kind == .parameter }
        return false
    }

    /// A reference to a designator whose path cannot block (§7.4): evaluated once; locks the arrays it passes through until released.
    func makeReferenceSync(_ act: Activation, _ reference: BoundReference) throws -> Reference {
        let base = scratch.count
        defer { scratch.removeSubrange(base...) }
        try prepareSync(act, reference)
        var cursor = base
        var locks: [ScriptArray]? = []
        let resolved = try resolve(act, reference, scratch, &cursor, &locks)
        return Reference(resolved.location, resolved.unit, locks!)
    }

    func makeReference(_ act: Activation, _ reference: BoundReference, path: [Slot]) throws -> Reference {
        var cursor = 0
        var locks: [ScriptArray]? = []
        let resolved = try resolve(act, reference, path, &cursor, &locks)
        return Reference(resolved.location, resolved.unit, locks!)
    }

    // ─────────────────────────────────────────── writes with string accounting (§17.1) ───────────────────────────────────────────

    /// Writes a scalar or record value into a location, with the string data check of §17.1 (error 7 changes nothing).
    func write(_ location: Location, _ type: BoundType, _ value: Slot) throws {
        if type is RecordType {
            let target = location.slot.record
            let source = value.record
            if target === source { return }
            work(target.type.cells)
            let delta = StorageOps.strings(source.fields) - StorageOps.strings(target.fields)
            try account.check(0, delta)
            StorageOps.copyInto(target, source)
            account.apply(0, delta)
            return
        }
        if type.isObject { writeObject(location, value.object, isSet: true); return }
        try writeScalar(location, value.value)
    }

    func writeScalar(_ location: Location, _ value: ScriptValue) throws {
        var delta: Int64 = 0
        if let s = value.stringValue { delta += scalarLength(s) }
        if case .value(let old) = location.slot, let s = old.stringValue { delta -= scalarLength(s) }
        if delta != 0 { try account.check(0, delta) }
        location.slot = .value(value)
        if delta != 0 { account.apply(0, delta) }
    }

    /// An object write (`Set`, §7.1). A `Set` of a module `WithEvents` variable — directly or through a `ByRef` parameter — rebinds its
    /// subscription (§9.5).
    func writeObject(_ location: Location, _ value: ScriptObject?, isSet: Bool) {
        location.slot = .object(value)
        if !isSet || location.store !== moduleSlots { return }
        if moduleBySlot == nil {
            var index = [VariableSymbol?](repeating: nil, count: moduleSlots.count)
            for v in program.moduleVariables { index[v.slot] = v }
            moduleBySlot = index
        }
        if let variable = moduleBySlot![location.index], variable.isWithEvents { rebind(variable, value) }
    }
}
