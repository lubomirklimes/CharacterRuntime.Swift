// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

extension Binder {
    // ───────────────────────────── entry points ─────────────────────────────

    /// Binds an expression in any position (values, references, arrays, calls without value).
    func bindExpression(_ e: ScriptExpression) -> BoundExpression {
        switch e {
        case let l as LiteralExpression: return bindLiteral(l)
        case let p as ParenthesizedExpression: return bindExpression(p.expression)
        case let n as NameExpression: return bindName(n)
        case let m as MemberAccessExpression:
            if Binder.isErr(m.target) { return bindErr(m, nil, statement: false, m) }
            guard let target = memberTarget(m) else { return BoundError(m) }
            return bindMemberAccess(m, target, nil, statement: false, m)
        case let i as InvocationExpression: return bindCall(i.target, i.arguments, i, statement: false)
        case let u as UnaryExpression: return bindUnary(u)
        case let b as BinaryExpression: return bindBinary(b)
        default: return BoundError(e)
        }
    }

    /// A value: not a call without value (§7.3) and not a whole array (§5.2).
    func bindValue(_ e: ScriptExpression) -> BoundExpression {
        let bound = requireValue(bindExpression(e), e)
        if bound.type is ArrayType {
            report(Codes.typeMismatch, e, "A whole array cannot be used here; index it, or pass it to an array parameter (CharacterScript.md §5.2).")
            return BoundError(e)
        }
        return bound
    }

    func requireValue(_ bound: BoundExpression, _ at: ScriptNode) -> BoundExpression {
        if !(bound.type is VoidType) { return bound }
        report(Codes.typeMismatch, at, "This call returns no value: a Sub or a method can only be called as a statement (CharacterScript.md §7.3).")
        return BoundError(at)
    }

    static func isErr(_ target: ScriptExpression?) -> Bool {
        guard let n = target as? NameExpression, n.name.kind == .identifier else { return false }
        return ASCII.equalsIgnoringCase(n.identifier, "Err")
    }

    /// A designator that names storage (§7.4 "assignable arguments"): variables, elements, fields of assignable records and the reference
    /// held by a record `With`; never a parenthesized expression.
    static func assignable(_ bound: BoundExpression, _ syntax: ScriptExpression) -> Bool {
        !(syntax is ParenthesizedExpression) && (bound as? BoundReference).map(isAssignable) == true
    }

    static func isAssignable(_ r: BoundReference) -> Bool {
        switch r {
        case is BoundVariableReference: return true
        case let e as BoundElementReference: return isAssignable(e.array)
        case let f as BoundFieldReference: return (f.record as? BoundReference).map(isAssignable) == true
        case let w as BoundWithReference: return w.with.isReference
        default: return false
        }
    }

    static func literal(_ at: ScriptNode, _ value: ScriptValue) -> BoundLiteral {
        let l = BoundLiteral(at, value)
        l.constant = value
        return l
    }

    private func bindLiteral(_ l: LiteralExpression) -> BoundExpression {
        switch l.token.kind {
        case .stringLiteral: return Binder.literal(l, .string(l.token.stringValue ?? ""))
        case .true: return Binder.literal(l, .boolean(true))
        case .false: return Binder.literal(l, .boolean(false))
        case .nothing: return BoundNothing(l)
        default: return l.token.value.map { Binder.literal(l, $0) } ?? BoundError(l)
        }
    }

    // ───────────────────────────── names ─────────────────────────────

    private func bindName(_ n: NameExpression) -> BoundExpression {
        if n.name.kind != .identifier { noteBuiltinUse(n.name, n.identifier); return bindBuiltin(n.identifier, [], n, statement: false, parenthesized: false) }
        let symbol = lookup(n.identifier)
        note(n.name, symbol)
        switch symbol {
        case let v as VariableSymbol:
            v.referenced = true
            return BoundVariableReference(n, v)
        case let c as ConstantSymbol:
            c.referenced = true
            evaluateConstant(c)
            return c.value.map { Binder.literal(n, $0) } ?? BoundError(n)
        case let p as ProcedureSymbol where p === proc && p.result != nil:
            return BoundVariableReference(n, p.result!)
        case let p as ProcedureSymbol:
            return bindProcedureCall(p, [], n)
        case nil where Binder.isBuiltinName(n.identifier):
            noteBuiltinUse(n.name, n.identifier)
            return bindBuiltin(n.identifier, [], n, statement: false, parenthesized: false)
        case nil:
            report(Codes.unknownName, n, "'\(n.identifier)' is not declared; declare it with Dim or Const (CharacterScript.md §5.1).")
            return BoundError(n)
        default:
            report(Codes.typeMismatch, n, "'\(symbol!.name)' is not a value.")
            return BoundError(n)
        }
    }

    /// A call, an array index or the index of an array field (§15.5 rule 3), decided from the declaration; in statement position only
    /// procedures, methods and built-in subs (§7.3).
    func bindCall(_ callee: ScriptExpression, _ arguments: [ArgumentNode], _ syntax: ScriptNode, statement: Bool) -> BoundExpression {
        switch callee {
        case let n as NameExpression:
            if n.name.kind != .identifier { noteBuiltinUse(n.name, n.identifier); return bindBuiltin(n.identifier, arguments, syntax, statement: statement, parenthesized: !statement) }
            let symbol = lookup(n.identifier)
            note(n.name, symbol)
            switch symbol {
            case let p as ProcedureSymbol: return bindProcedureCall(p, arguments, syntax)
            case let v as VariableSymbol where !statement && v.type is ArrayType:
                v.referenced = true
                return index(BoundVariableReference(n, v), arguments, syntax)
            case nil where Binder.isBuiltinName(n.identifier):
                noteBuiltinUse(n.name, n.identifier)
                return bindBuiltin(n.identifier, arguments, syntax, statement: statement, parenthesized: !statement)
            case nil:
                bindArgumentsForErrors(arguments)
                report(Codes.unknownName, n, "'\(n.identifier)' is not declared (CharacterScript.md §5.1, §7.3).")
                return BoundError(syntax)
            default:
                bindArgumentsForErrors(arguments)
                if let variable = symbol as? VariableSymbol { variable.referenced = true }
                report(Codes.typeMismatch, n, statement ? "'\(symbol!.name)' is not a procedure." : "'\(symbol!.name)' is neither an array nor a function.")
                return BoundError(syntax)
            }
        case let m as MemberAccessExpression:
            if Binder.isErr(m.target) { return bindErr(m, arguments, statement: statement, syntax) }
            guard let target = memberTarget(m) else { bindArgumentsForErrors(arguments); return BoundError(syntax) }
            return bindMemberAccess(m, target, arguments, statement: statement, syntax)
        default:
            let bound = bindExpression(callee)
            bindArgumentsForErrors(arguments)
            if !bound.type.isLenient { report(Codes.typeMismatch, callee, statement ? "This is not a procedure." : "Only arrays and functions take arguments in parentheses.") }
            return BoundError(syntax)
        }
    }

    func bindArgumentsForErrors(_ arguments: [ArgumentNode]) { for a in arguments { _ = bindExpression(a.value) } }

    /// `a(i, …)` (§5.2): positional Long indexes; for arrays of known rank the count must match (`index-count`).
    private func index(_ array: BoundExpression, _ arguments: [ArgumentNode], _ syntax: ScriptNode) -> BoundExpression {
        let type = array.type as! ArrayType
        var valid = true
        for a in arguments {
            guard let name = a.name else { continue }
            report(Codes.unknownArgument, name, "Array indexes are positional (CharacterScript.md §5.2).")
            valid = false
        }
        if invalidArrays.contains(ObjectIdentifier(type)) { valid = false }
        else if let rank = type.rank, rank != arguments.count {
            report(Codes.indexCount, syntax, "The array has \(rank) dimension(s); give \(rank) index(es) (CharacterScript.md §5.2).")
            valid = false
        } else if arguments.isEmpty || arguments.count > 8 {
            report(Codes.indexCount, syntax, "An array is indexed with 1 to 8 indexes (CharacterScript.md §5.2).")
            valid = false
        }
        let indexes = arguments.map { longValue($0.value, "an array index") }
        guard valid, let reference = array as? BoundReference else { return BoundError(syntax) }
        return BoundElementReference(syntax, reference, indexes)
    }

    /// `target.Member[(args)]`: a record field (§5.3) or a member of `Character`, `Resource` or a host interface (§8.3, §10.2, §10.3).
    func bindMemberAccess(_ m: MemberAccessExpression, _ target: BoundExpression, _ arguments: [ArgumentNode]?, statement: Bool, _ syntax: ScriptNode) -> BoundExpression {
        let name = m.member.text
        switch target.type {
        case let record as RecordType:
            guard let field = record.field(name) else {
                if let arguments { bindArgumentsForErrors(arguments) }
                report(Codes.unknownMember, m.member, "The record '\(record.name)' has no field '\(name)' (CharacterScript.md §5.3).")
                return BoundError(syntax)
            }
            note(m.member, field.declaration)
            let reference = BoundFieldReference(m, target, field)
            if statement {
                if let arguments { bindArgumentsForErrors(arguments) }
                report(Codes.typeMismatch, m.member, "'\(field.name)' is a field, not a procedure.")
                return BoundError(syntax)
            }
            guard let arguments else { return reference }
            if field.type is ArrayType { return index(reference, arguments, syntax) }
            bindArgumentsForErrors(arguments)
            report(Codes.typeMismatch, syntax, "The field '\(field.name)' is not an array.")
            return BoundError(syntax)
        case let type as ObjectType:
            let found = MemberCatalog.find(type, name)
            noteMember(m.member, found)
            guard let member = found else {
                if let arguments { bindArgumentsForErrors(arguments) }
                if type.kind == .host && type.interface == nil {
                    uncheckedMember(m, type)
                    if let arguments, arguments.count > limits.maxHostCallArguments {
                        report(Codes.limitExceeded, arguments[limits.maxHostCallArguments], "A host call has at most \(limits.maxHostCallArguments) arguments (CharacterScript.md §17).")
                    }
                    if target is BoundReference { recordLease(target, syntax) }
                    return BoundUnchecked(syntax)
                }
                report(Codes.unknownMember, m.member, "'\(type.name)' has no member '\(name)' (CharacterScript.md §8.3, §10.2, §10.3).")
                return BoundError(syntax)
            }
            if member.kind == .property {
                if let arguments, !arguments.isEmpty {
                    bindArgumentsForErrors(arguments)
                    report(Codes.tooManyArguments, arguments[0], "The property '\(member.name)' takes no arguments.")
                    return BoundError(syntax)
                }
                if statement {
                    report(Codes.typeMismatch, m.member, "'\(member.name)' is a property: read it in an expression or assign it (CharacterScript.md §7.1).")
                    return BoundError(syntax)
                }
                return BoundPropertyRead(syntax, target, member)
            }
            return bindMemberCall(syntax, target, member, arguments ?? [])
        default:
            if let arguments { bindArgumentsForErrors(arguments) }
            if target.type is UncheckedType { return BoundUnchecked(syntax) }
            if !target.type.isLenient { report(Codes.typeMismatch, m.member, "A value of type \(target.type.name) has no members.") }
            return BoundError(syntax)
        }
    }

    /// A member of an interface without description: accepted with the warning `unchecked-member` (§10.2, §16.3).
    func uncheckedMember(_ m: MemberAccessExpression, _ type: ObjectType) {
        uncheckedMembers = true
        warn(Codes.uncheckedMember, m.member, "The interface '\(type.name)' is not described: '\(m.member.text)' is not checked (CharacterScript.md §10.2).")
    }

    // ───────────────────────────── conversions (§6.2) ─────────────────────────────

    /// A conversion to a scalar type (numeric conversion or a conversion function), folded when the operand is constant.
    func convert(_ e: BoundExpression, _ target: ScalarType, _ at: ScriptNode, _ kind: ConversionKind = .numeric, foldable: Bool = true) -> BoundExpression {
        if e.type.isLenient { return e }
        if let s = e.type as? ScalarType, s.scalar == target.scalar { return e }
        if foldable, let c = e.constant {
            return fold(at, { kind == .numeric ? try ScriptConversions.toNumeric(c, target.scalar) : try ScriptConversions.explicit(c, target.scalar) },
                        { BoundConversion(at, e, target, kind) })
        }
        return BoundConversion(at, e, target, kind)
    }

    /// Evaluates a constant expression with the run-time rules (§5.1, §6.3). A run-time error is `constant-error` in a `Const` value, a
    /// declared bound or an `Optional` default; elsewhere the expression is left to run time (`runtime`), where it raises the error
    /// (decision I.5).
    func fold(_ at: ScriptNode, _ evaluate: () throws -> ScriptValue, _ runtime: () -> BoundExpression) -> BoundExpression {
        do { return Binder.literal(at, try evaluate()) }
        catch let error as ScriptRuntimeError {
            if !constantContext { return runtime() }
            report(Codes.constantError, at, "Evaluating this constant expression fails with error \(error.number) (\(error.errorDescription)) (CharacterScript.md §5.1).")
            return BoundError(at)
        } catch {
            if !constantContext { return runtime() }
            report(Codes.constantError, at, "Evaluating this constant expression fails (CharacterScript.md §5.1).")
            return BoundError(at)
        }
    }

    /// Implicit conversion as for assignment (§6.2): numeric to numeric (narrowing included), String, Boolean and records only to their
    /// own type, objects to the same object type or from `Nothing`.
    func convertAssignment(_ value: BoundExpression, _ target: BoundType, _ at: ScriptNode, _ what: String) -> BoundExpression {
        if target.isLenient || value.type.isLenient { return value }
        switch target {
        case let t as ScalarType:
            if let s = value.type as? ScalarType {
                if s.isNumeric && t.isNumeric { return convert(value, t, at) }
                if s.scalar == t.scalar { return value }
                report(Codes.typeMismatch, at, "A \(s.name) cannot be assigned to \(what) of type \(t.name) without a conversion; use \(Binder.hint(s, t)) (CharacterScript.md §6.2).")
                return BoundError(at)
            }
        case let o as ObjectType:
            if value.type is NothingType || (value.type as? ObjectType).map({ $0.sameAs(o) }) == true { return value }
        case let r as RecordType:
            if value.type === r { return value }
        default: break
        }
        report(Codes.typeMismatch, at, "A \(value.type.name) cannot be assigned to \(what) of type \(target.name) (CharacterScript.md §6.2).")
        return BoundError(at)
    }

    private static func hint(_ from: ScalarType, _ to: ScalarType) -> String {
        switch to.scalar {
        case .string: "CStr or &"
        case .boolean: "CBool or a comparison"
        default: from.scalar == .string ? "CLng, CDbl or Val" : "CInt or CLng"
        }
    }

    // ───────────────────────────── operators (§6.3–§6.6) ─────────────────────────────

    private func bindUnary(_ u: UnaryExpression) -> BoundExpression {
        let operand = bindValue(u.operand)
        if operand.type.isLenient { return BoundError(u) }
        if u.operatorToken.kind == .minus {
            guard let t = operand.type as? ScalarType, t.isNumeric else {
                report(Codes.typeMismatch, u, "Unary minus needs a number, not \(operand.type.name) (CharacterScript.md §6.3).")
                return BoundError(u)
            }
            let type = t.scalar == .byte ? ScalarType.integer : t
            let converted = convert(operand, type, u.operand)
            if let c = converted.constant { return fold(u, { try ScriptOperators.negate(c) }, { BoundUnary(u, .negate, converted) }) }
            return converted.type.isLenient ? converted : BoundUnary(u, .negate, converted)
        }
        let value: BoundExpression
        switch operand.type.scalarOf {
        case .boolean?, .byte?, .integer?, .long?: value = operand
        case .single?, .double?: value = convert(operand, ScalarType.long, u.operand)
        default:
            report(Codes.typeMismatch, u, "Not needs a Boolean or a number, not \(operand.type.name) (CharacterScript.md §6.5).")
            return BoundError(u)
        }
        if let v = value.constant { return fold(u, { try ScriptOperators.not(v) }, { BoundUnary(u, .not, value) }) }
        return value.type.isLenient ? value : BoundUnary(u, .not, value)
    }

    private func bindBinary(_ b: BinaryExpression) -> BoundExpression {
        let left = bindValue(b.left)
        let right = bindValue(b.right)
        if left.type.isLenient || right.type.isLenient { return BoundError(b) }
        let kind = b.operatorToken.kind
        if kind == .is { return bindIs(b, left, right) }
        if kind == .ampersand {
            if !(left.type is ScalarType) || !(right.type is ScalarType) { return mismatch(b, left, right, "& joins scalar values") }
            return makeBinary(b, .concatenate, convert(left, ScalarType.string, b.left, .explicit), convert(right, ScalarType.string, b.right, .explicit), ScalarType.string)
        }
        let lt = left.type as? ScalarType
        let rt = right.type as? ScalarType
        let ln = lt?.isNumeric == true, rn = rt?.isNumeric == true
        switch kind {
        case .plus, .minus, .asterisk:
            let op: ScriptBinaryOperator = kind == .plus ? .add : kind == .minus ? .subtract : .multiply
            if kind == .plus && lt?.scalar == .string && rt?.scalar == .string { return makeBinary(b, .concatenate, left, right, ScalarType.string) }
            if !ln || !rn {
                return mismatch(b, left, right, kind == .plus ? "+ adds two numbers or joins two Strings; use & to join other values" : "arithmetic needs numbers")
            }
            let type = Binder.arithmeticType(lt!, rt!)
            return makeBinary(b, op, convert(left, type, b.left), convert(right, type, b.right), type)
        case .slash:
            if !ln || !rn { return mismatch(b, left, right, "/ needs numbers") }
            let type = Binder.divisionType(lt!, rt!)
            return makeBinary(b, .divide, convert(left, type, b.left), convert(right, type, b.right), type)
        case .backslash, .mod:
            if !ln || !rn { return mismatch(b, left, right, "\\ and Mod need numbers") }
            let type = Binder.integerDivisionType(lt!, rt!)
            return makeBinary(b, kind == .mod ? .modulo : .integerDivide, convert(left, type, b.left), convert(right, type, b.right), type)
        case .caret:
            if !ln || !rn { return mismatch(b, left, right, "^ needs numbers") }
            return makeBinary(b, .power, convert(left, ScalarType.double, b.left), convert(right, ScalarType.double, b.right), ScalarType.double)
        case .equals, .notEquals, .less, .greater, .lessOrEqual, .greaterOrEqual:
            let op = Binder.comparisonOperator(kind)
            if ln && rn { return makeBinary(b, op, convert(left, ScalarType.double, b.left), convert(right, ScalarType.double, b.right), ScalarType.boolean) }
            if lt?.scalar == .string && rt?.scalar == .string { return makeBinary(b, op, left, right, ScalarType.boolean) }
            if lt?.scalar == .boolean && rt?.scalar == .boolean {
                if op == .equal || op == .notEqual { return makeBinary(b, op, left, right, ScalarType.boolean) }
                return mismatch(b, left, right, "Booleans compare with = and <> only")
            }
            return mismatch(b, left, right, left.type.isObject || right.type.isObject ? "objects are compared with Is" : "comparison needs two numbers, two Strings or two Booleans")
        default:
            let op: ScriptBinaryOperator = switch kind {
            case .and: .and
            case .or: .or
            case .xor: .xor
            case .eqv: .eqv
            default: .imp
            }
            if lt?.scalar == .boolean && rt?.scalar == .boolean { return makeBinary(b, op, left, right, ScalarType.boolean) }
            if !ln || !rn { return mismatch(b, left, right, "logical operators need two Booleans or two numbers") }
            let type = !lt!.isIntegral || !rt!.isIntegral ? ScalarType.long : Binder.integerDivisionType(lt!, rt!)
            return makeBinary(b, op, convert(left, type, b.left), convert(right, type, b.right), type)
        }
    }

    private func mismatch(_ b: BinaryExpression, _ left: BoundExpression, _ right: BoundExpression, _ rule: String) -> BoundExpression {
        report(Codes.typeMismatch, b, "Type mismatch: \(left.type.name) \(b.operatorToken.text) \(right.type.name) — \(rule) (CharacterScript.md §6.2–§6.6).")
        return BoundError(b)
    }

    private func bindIs(_ b: BinaryExpression, _ left: BoundExpression, _ right: BoundExpression) -> BoundExpression {
        let compatible: Bool
        switch (left.type, right.type) {
        case (is NothingType, is NothingType), (is NothingType, is ObjectType), (is ObjectType, is NothingType): compatible = true
        case let (l as ObjectType, r as ObjectType): compatible = l.sameAs(r)
        default: compatible = false
        }
        if !compatible { return mismatch(b, left, right, "Is compares two references of the same object type or Nothing") }
        return BoundIs(b, left, right)
    }

    private func makeBinary(_ b: BinaryExpression, _ op: ScriptBinaryOperator, _ left: BoundExpression, _ right: BoundExpression, _ type: ScalarType) -> BoundExpression {
        if left.type.isLenient || right.type.isLenient { return BoundError(b) }
        if let l = left.constant, let r = right.constant { return fold(b, { try Binder.evaluate(op, l, r) }, { BoundBinary(b, op, left, right, type) }) }
        return BoundBinary(b, op, left, right, type)
    }

    /// The evaluation the Values contract defines for each operator.
    static func evaluate(_ op: ScriptBinaryOperator, _ left: ScriptValue, _ right: ScriptValue) throws -> ScriptValue {
        switch op {
        case .add, .subtract, .multiply, .divide, .integerDivide, .modulo: try ScriptOperators.arithmetic(op, left, right)
        case .power: try ScriptOperators.power(left, right)
        case .concatenate: try ScriptOperators.concatenate(left, right)
        case .equal, .notEqual, .less, .greater, .lessOrEqual, .greaterOrEqual: try ScriptOperators.compare(op, left, right)
        case .and, .or, .xor, .eqv, .imp: try ScriptOperators.logical(op, left, right)
        }
    }

    /// `+ - *` (§6.3): the higher rank, except Single with Long gives Double.
    static func arithmeticType(_ a: ScalarType, _ b: ScalarType) -> ScalarType {
        if a.scalar == .single && b.scalar == .long || a.scalar == .long && b.scalar == .single { return ScalarType.double }
        return a.scalar >= b.scalar ? a : b
    }

    /// `/` (§6.3): Single when one operand is Single and the other Byte, Integer or Single; otherwise Double.
    static func divisionType(_ a: ScalarType, _ b: ScalarType) -> ScalarType {
        func small(_ t: ScalarType) -> Bool { t.scalar == .byte || t.scalar == .integer || t.scalar == .single }
        return a.scalar == .single && small(b) || b.scalar == .single && small(a) ? ScalarType.single : ScalarType.double
    }

    /// `\`, `Mod` and bitwise operators (§6.3, §6.5): Byte when both are Byte, Integer when both are Byte or Integer, otherwise Long.
    static func integerDivisionType(_ a: ScalarType, _ b: ScalarType) -> ScalarType {
        if a.scalar == .byte && b.scalar == .byte { return ScalarType.byte }
        if a.scalar <= .integer && b.scalar <= .integer { return ScalarType.integer }
        return ScalarType.long
    }
}
