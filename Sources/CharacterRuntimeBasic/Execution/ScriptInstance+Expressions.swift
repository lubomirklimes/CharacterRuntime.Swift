// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

extension ScriptInstance {
    // ─────────────────────────────────────────── expressions (§6, §6.8) ───────────────────────────────────────────
    //
    // An expression evaluates, operands left to right (§6.8), to a Slot: a scalar, an object (nil for `Nothing`) or a record. A record
    // read from a designator is the live record of that location (assignment copies it, §5.3). Expressions the binder folded carry their
    // value. An expression that contains no procedure or member call cannot block and is evaluated directly (`eval`); any other is
    // evaluated by heap tasks (`evalOrPush`), so a fiber can suspend anywhere inside it.

    /// True when evaluating the expression may block (it contains a procedure or member call).
    func mayBlock(_ e: BoundExpression) -> Bool {
        if e.constant != nil { return false }
        if e is BoundVariableReference || e is BoundLiteral { return false }
        let key = ObjectIdentifier(e)
        if let b = blockingCache[key] { return b }
        let b = computeBlocking(e)
        blockingCache[key] = b
        return b
    }

    private func computeBlocking(_ e: BoundExpression) -> Bool {
        switch e {
        case is BoundProcedureCall, is BoundMemberCall: return true
        case let c as BoundConversion: return mayBlock(c.operand)
        case let u as BoundUnary: return mayBlock(u.operand)
        case let b as BoundBinary: return mayBlock(b.left) || mayBlock(b.right)
        case let i as BoundIs: return mayBlock(i.left) || mayBlock(i.right)
        case let call as BoundBuiltinCall: return call.arguments.contains { mayBlock($0) }
        case let call as BoundIntrinsicCall: return call.arguments.contains { $0.map { mayBlock($0) } ?? false }
        case let read as BoundPropertyRead: return mayBlock(read.target)
        case let element as BoundElementReference: return mayBlock(element.array) || element.indexes.contains { mayBlock($0) }
        case let field as BoundFieldReference: return mayBlock(field.record)
        default: return false
        }
    }

    /// Evaluates an expression that cannot block (`mayBlock` false), directly.
    func eval(_ act: Activation, _ e: BoundExpression) throws -> Slot {
        // literals and folded constants are checked against a lowered string length limit where evaluated (decision M.2)
        if let constant = e.constant { return .value(try checkLength(constant)) }
        if let v = e as? BoundVariableReference { return variableLocation(act.frame, v.variable).slot }
        if let b = e as? BoundBinary {
            let left = try eval(act, b.left).value
            let right = try eval(act, b.right).value
            return .value(try binary(b.op, left, right))
        }
        if let l = e as? BoundLiteral { return .value(try checkLength(l.value)) }
        if let c = e as? BoundConversion { return .value(try conversion(c, try eval(act, c.operand).value)) }
        if e is BoundElementReference || e is BoundFieldReference {
            let base = scratch.count
            defer { scratch.removeSubrange(base...) }
            try prepareSync(act, e)
            return try resolveScratch(act, e, base).location.slot
        }
        switch e {
        case is BoundNothing: return .nothing
        case let w as BoundWithReference: return try resolveScratch(act, w, scratch.count).location.slot
        case let u as BoundUnary: return .value(try unary(u, try eval(act, u.operand).value))
        case let i as BoundIs:
            let left = try eval(act, i.left).object
            let right = try eval(act, i.right).object
            return .value(.boolean(left === right))
        case let call as BoundBuiltinCall:
            var args = [ScriptValue]()
            args.reserveCapacity(call.arguments.count)
            for a in call.arguments { args.append(try eval(act, a).value) }
            return .value(try builtin(call, args))
        case let call as BoundIntrinsicCall:
            let base = scratch.count
            defer { scratch.removeSubrange(base...) }
            var values = [Slot]()
            if call.intrinsic == .lBound || call.intrinsic == .uBound {
                try prepareSync(act, call.arguments[0]!)
                let path = Array(scratch[base...])
                if let d = call.arguments[1] { values.append(try eval(act, d)) }
                return try intrinsic(act, call, values, path: path)
            }
            if call.intrinsic == .rnd || call.intrinsic == .errClear || call.intrinsic == .errNumber || call.intrinsic == .errSource
                || call.intrinsic == .errDescription || call.name != nil {
                return try intrinsic(act, call, [], path: [])
            }
            for a in call.arguments { if let a { values.append(try eval(act, a)) } }
            return try intrinsic(act, call, values, path: [])
        case let read as BoundPropertyRead:
            return try propertyRead(act, read, try eval(act, read.target))
        default:
            preconditionFailure("CharacterScript: the expression \(type(of: e)) cannot be evaluated directly.")
        }
    }

    /// Evaluates an expression: directly into `fiber.acc` (returns false), or by pushing its task (returns true; the task leaves the value
    /// in `fiber.acc` and the caller returns `.call`).
    @inline(__always) func evalOrPush(_ act: Activation, _ e: BoundExpression) throws -> Bool {
        if !mayBlock(e) { act.fiber.acc = try eval(act, e); return false }
        push(act.fiber, makeEvalTask(act, e))
        return true
    }

    func makeEvalTask(_ act: Activation, _ e: BoundExpression) -> Resumable {
        switch e {
        case let call as BoundProcedureCall: return CallTask(act, call)
        case let call as BoundMemberCall: return MemberCallTask(act, call)
        default:
            var operands = [BoundExpression]()
            switch e {
            case let c as BoundConversion: operands = [c.operand]
            case let u as BoundUnary: operands = [u.operand]
            case let b as BoundBinary: operands = [b.left, b.right]
            case let i as BoundIs: operands = [i.left, i.right]
            case let call as BoundBuiltinCall: operands = call.arguments
            case let call as BoundIntrinsicCall:
                if call.intrinsic == .lBound || call.intrinsic == .uBound {
                    pathExpressions(call.arguments[0]!, &operands)
                    let pathCount = operands.count
                    if let d = call.arguments[1] { operands.append(d) }
                    return GatherTask(act, e, operands, pathCount: pathCount)
                }
                operands = call.arguments.compactMap { $0 }
            case let read as BoundPropertyRead: operands = [read.target]
            default: pathExpressions(e, &operands)
            }
            return GatherTask(act, e, operands, pathCount: 0)
        }
    }

    /// The value of an expression whose operands were evaluated by a `GatherTask` (heap evaluation).
    func finishGathered(_ act: Activation, _ e: BoundExpression, _ values: [Slot], _ pathCount: Int) throws -> Slot {
        switch e {
        case let c as BoundConversion: return .value(try conversion(c, values[0].value))
        case let u as BoundUnary: return .value(try unary(u, values[0].value))
        case let b as BoundBinary: return .value(try binary(b.op, values[0].value, values[1].value))
        case is BoundIs: return .value(.boolean(values[0].object === values[1].object))
        case let call as BoundBuiltinCall: return .value(try builtin(call, values.map { $0.value }))
        case let call as BoundIntrinsicCall:
            if call.intrinsic == .lBound || call.intrinsic == .uBound {
                return try intrinsic(act, call, Array(values[pathCount...]), path: Array(values[..<pathCount]))
            }
            return try intrinsic(act, call, values, path: [])
        case let read as BoundPropertyRead: return try propertyRead(act, read, values[0])
        default: return try resolvePath(act, e, values).location.slot
        }
    }

    func conversion(_ c: BoundConversion, _ v: ScriptValue) throws -> ScriptValue {
        c.kind == .numeric ? try ScriptConversions.toNumeric(v, c.target.scalar) : try checkLength(ScriptConversions.explicit(v, c.target.scalar))
    }

    func unary(_ u: BoundUnary, _ v: ScriptValue) throws -> ScriptValue {
        u.op == .negate ? try ScriptOperators.negate(v) : try ScriptOperators.not(v)
    }

    func binary(_ op: ScriptBinaryOperator, _ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        switch op {
        case .add, .subtract, .multiply, .divide, .integerDivide, .modulo: return try ScriptOperators.arithmetic(op, left, right)
        case .power: return try ScriptOperators.power(left, right)
        case .concatenate:
            let result = try checkLength(ScriptOperators.concatenate(left, right))
            work(ScriptInstance.stringWork(result))
            return result
        case .equal, .notEqual, .less, .greater, .lessOrEqual, .greaterOrEqual: return try ScriptOperators.compare(op, left, right)
        default: return try ScriptOperators.logical(op, left, right)
        }
    }

    func builtin(_ call: BoundBuiltinCall, _ args: [ScriptValue]) throws -> ScriptValue {
        let result = try checkLength(Builtins.evaluate(call.function, args))
        // a string built-in is one bulk operation (§17 work units): the result's length plus the length of every string argument, in
        // scalar values, summed before ⌊n / 1,024⌋ is taken. A UTF-8 length bounds the scalar length, so short totals cost nothing.
        var bytes = result.stringValue?.utf8.count ?? 0
        for a in args { bytes &+= a.stringValue?.utf8.count ?? 0 }
        if bytes >= 1024 {
            var n: Int64 = result.stringValue.map(scalarLength) ?? 0
            for a in args { if let s = a.stringValue { n &+= scalarLength(s) } }
            work(n)
        }
        return result
    }

    func propertyRead(_ act: Activation, _ read: BoundPropertyRead, _ target: Slot) throws -> Slot {
        guard let object = target.object else { throw ScriptRuntimeError(ScriptErrors.objectNotSet) }
        let value = try host.getProperty(act.context, object, read.member)
        return .value(try checkLength(value))
    }

    /// The scalar values of a string value for a single-string bulk operation (concatenation): 0 for other values and for strings
    /// shorter than 1,024 UTF-16 code units, which have fewer than 1,024 scalar values and so cost ⌊n / 1,024⌋ = 0 anyway.
    static func stringWork(_ value: ScriptValue) -> Int64 {
        guard let s = value.stringValue, s.utf8.count >= 1024, s.utf16.count >= 1024 else { return 0 }
        return scalarLength(s)
    }

    /// The string length limit when the host lowered it (§17: error 14). The value system enforces the default itself.
    @inline(__always) func checkLength(_ value: ScriptValue) throws -> ScriptValue {
        if maxStringLength < 65_536, let s = value.stringValue, scalarLength(s) > maxStringLength {
            throw ScriptRuntimeError(ScriptErrors.outOfStringSpace)
        }
        return value
    }

    /// An object operand: `Nothing` is error 91 (§6.1).
    @inline(__always) static func object(_ slot: Slot) throws -> ScriptObject {
        guard let o = slot.object else { throw ScriptRuntimeError(ScriptErrors.objectNotSet) }
        return o
    }

    /// An intrinsic with its evaluated arguments (`values`: the written arguments in order; `path`: the prepared array designator of
    /// `LBound`/`UBound`).
    func intrinsic(_ act: Activation, _ call: BoundIntrinsicCall, _ values: [Slot], path: [Slot]) throws -> Slot {
        let err = act.fiber.err
        switch call.intrinsic {
        case .rnd: return .value(random.nextSingle())
        case .randomize:
            if call.arguments[0] != nil { random.reseed(Int64(values[0].value.longValue ?? 0)) } else { random.reseed(seed) }
            return .nothing
        case .lBound, .uBound:
            let dimension = call.arguments[1] != nil ? Int(values[0].value.longValue ?? 0) : 1
            let array = try resolvePath(act, call.arguments[0]!, path).location.slot.array
            guard array.hasStorage, dimension >= 1, dimension <= array.rank else { throw ScriptRuntimeError(ScriptErrors.subscriptOutOfRange) }
            return .value(.long(call.intrinsic == .lBound ? array.lower![dimension - 1] : array.upper(dimension - 1)))
        case .loadCharacter: return .object(try host.loadCharacter(act.context, call.name!))
        case .hostCharacter: return .object(try host.hostCharacter(act.context, call.name!))
        case .hostObject: return .object(try host.hostObject(act.context, call.name!, call.interface!))
        case .loadResource: return .object(try host.loadResource(act.context, call.name!))
        case .loadResString: return .value(try checkLength(.string(try host.loadResString(act.context, call.name!))))
        case .errNumber: return .value(.long(err.number))
        case .errDescription: return .value(.string(err.description))
        case .errSource: return .value(.string(err.source))
        case .errClear: err.clear(); return .nothing
        case .errRaise:
            // the written arguments in order: number[, source[, description]] (an omitted middle argument is not evaluated)
            var k = 0
            let number = values[k].value.longValue ?? 0
            k += 1
            var source = "", description = ""
            if call.arguments.count > 1, call.arguments[1] != nil { source = values[k].value.stringValue ?? ""; k += 1 }
            if call.arguments.count > 2, call.arguments[2] != nil { description = values[k].value.stringValue ?? "" }
            if number < 1 || number > 65535 { throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall) }
            throw ScriptRuntimeError(number, description: description, source: source)
        }
    }

    // ─────────────────────────────────────────── object members (§8.3, §10.2) ───────────────────────────────────────────

    /// An ordinary operation (§9.4) leases its object: requests, property writes, `DismissBalloon` and host methods.
    static func isOrdinary(_ member: ObjectMember) -> Bool {
        member.isRequest || member.isHostCall || member.character == .dismissBalloon
    }

    /// Leases a character or host object to the branch (§9.4): free, held by this branch or by an enclosing one (which passes it in), or
    /// error 1030 when another branch of the execution holds it.
    func lease(_ fiber: ScriptFiber, _ target: ScriptObject) throws {
        let key = ObjectIdentifier(target)
        if let holder = fiber.execution.leases[key]?.holder, holder !== fiber, !holder.isAncestor(of: fiber) {
            throw ScriptRuntimeError(ScriptErrors.objectBusy, source: target.sourceName)
        }
        fiber.execution.leases[key] = (target, fiber)
    }
}

/// An expression with blocking operands (heap evaluation): evaluates the operands in order, each directly or by its own task, then the
/// expression (`ScriptInstance.finishGathered`).
final class GatherTask: Resumable {
    let act: Activation
    let expression: BoundExpression
    let operands: [BoundExpression]
    let pathCount: Int
    var values: [Slot] = []
    var started = false

    init(_ act: Activation, _ expression: BoundExpression, _ operands: [BoundExpression], pathCount: Int) {
        self.act = act; self.expression = expression; self.operands = operands; self.pathCount = pathCount
    }

    override func step(_ x: ScriptInstance) throws -> Next {
        if started { values.append(act.fiber.acc) } else { started = true; values.reserveCapacity(operands.count) }
        while values.count < operands.count {
            if try x.evalOrPush(act, operands[values.count]) { return .call }
            values.append(act.fiber.acc)
        }
        act.fiber.acc = try x.finishGathered(act, expression, values, pathCount)
        return .done
    }
}

/// The prepared path of a designator with blocking path expressions (heap evaluation): left in `fiber.path`.
final class PrepareTask: Resumable {
    let act: Activation
    let operands: [BoundExpression]
    var values: [Slot] = []
    var started = false

    init(_ act: Activation, _ x: ScriptInstance, _ reference: BoundExpression) {
        self.act = act
        var operands = [BoundExpression]()
        x.pathExpressions(reference, &operands)
        self.operands = operands
    }

    override func step(_ x: ScriptInstance) throws -> Next {
        if started { values.append(act.fiber.acc) } else { started = true }
        while values.count < operands.count {
            if try x.evalOrPush(act, operands[values.count]) { return .call }
            values.append(act.fiber.acc)
        }
        act.fiber.path = values
        return .done
    }
}

extension ScriptInstance {
    /// Prepares a designator: directly into `fiber.path` (returns false), or by pushing a `PrepareTask` (returns true).
    func prepareOrPush(_ act: Activation, _ reference: BoundExpression) throws -> Bool {
        if reference is BoundVariableReference || reference is BoundWithReference { act.fiber.path = []; return false }
        if !mayBlock(reference) {
            let base = scratch.count
            defer { scratch.removeSubrange(base...) }
            try prepareSync(act, reference)
            act.fiber.path = Array(scratch[base...])
            return false
        }
        push(act.fiber, PrepareTask(act, self, reference))
        return true
    }
}

/// A member call (§8.3, §10.2): the target (error 91 for `Nothing`), the arguments in written order (then the filled defaults), the
/// request limit (1050), the branch lease (§9.4, 1030), then the host call. A pending operation is a blocking point (§9.2); its failure
/// is raised when the statement resumes. A host function's value is converted to the declared type (1060 when it does not convert).
final class MemberCallTask: Resumable {
    let act: Activation
    let call: BoundMemberCall
    let order: [Int]
    var pc = 0
    var k = 0
    var target: ScriptObject?
    var args: [ScriptArgument]
    var operation: ScriptOperation?

    init(_ act: Activation, _ call: BoundMemberCall) {
        self.act = act; self.call = call
        let n = call.member.parameters.count
        var order = call.evaluationOrder
        var done = [Bool](repeating: false, count: n)
        for i in order where i < n { done[i] = true }
        for i in 0..<n where !done[i] { order.append(i) }
        self.order = order
        args = [ScriptArgument](repeating: .none, count: n)
    }

    private func store(_ i: Int, _ slot: Slot) {
        guard let e = call.arguments[i] else { args[i] = .none; return }
        if e.type.isObject { args[i] = slot.object.map { .object($0) } ?? .none } else { args[i] = .value(slot.value) }
    }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        switch pc {
        case 0:
            pc = 1
            if try x.evalOrPush(act, call.target) { return .call }
            fallthrough
        case 1:
            target = try ScriptInstance.object(fiber.acc)
            pc = 2
            fallthrough
        case 2:
            while k < order.count {
                let i = order[k]
                guard let e = i < call.arguments.count ? call.arguments[i] : nil else { args[i] = .none; k += 1; continue }
                pc = 3
                if try x.evalOrPush(act, e) { return .call }
                store(i, fiber.acc)
                k += 1
                pc = 2
            }
            pc = 4
            return try invoke(x)
        case 3:
            store(order[k], fiber.acc)
            k += 1
            pc = 2
            return .call
        default:
            return try finish(x)
        }
    }

    private func invoke(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        let member = call.member
        if member.isRequest {
            fiber.execution.requests += 1
            if fiber.execution.requests > x.limits.maxRequestsPerExecution { throw ScriptRuntimeError(ScriptErrors.limitExceeded) }
        }
        if ScriptInstance.isOrdinary(member) { try x.lease(fiber, target!) }
        let operation = try x.host.invoke(act.context, target!, member, args)
        self.operation = operation
        if operation.isPending { return try x.block(fiber, OperationWait(operation, hostCall: member.isHostCall)) }
        return try finish(x)
    }

    private func finish(_ x: ScriptInstance) throws -> Next {
        let operation = self.operation!
        switch operation.state {
        case .failed:
            throw ScriptRuntimeError(operation.errorNumber, description: operation.errorDescription ?? ScriptErrors.describe(operation.errorNumber),
                                     source: operation.errorSource)
        case .completed: break
        default: throw ScriptAbort(ended: act.fiber.execution.endRequested)
        }
        guard let type = call.member.valueType as? ScalarType else { act.fiber.acc = .nothing; return .done }
        if let result = operation.result, let converted = x.convertForEntry(result, type) {
            act.fiber.acc = .value(try x.checkLength(converted))
            return .done
        }
        throw ScriptRuntimeError(ScriptErrors.hostCallFailed, source: target!.sourceName)
    }
}
