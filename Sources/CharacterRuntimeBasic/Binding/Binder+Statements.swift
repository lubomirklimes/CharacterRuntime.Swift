// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

extension Binder {
    enum ContextKind { case branch, `for`, `do`, `while`, with }

    /// An enclosing block during statement binding.
    final class Context {
        let kind: ContextKind
        let node: ScriptNode
        var with: BoundWith?
        var forVariable: VariableSymbol?
        /// The effects of a branch (§9.4).
        var effects: Effects?
        /// The body of a branch: the scope of its labels.
        var body: BoundBlock?
        /// Calls inside a `For` body (for `loop-variable-assigned` through `ByRef`).
        var calls: [CallSite] = []
        init(_ kind: ContextKind, _ node: ScriptNode) { self.kind = kind; self.node = node }
    }

    // ───────────────────────────── procedures ─────────────────────────────

    func bindProcedure(_ p: ProcedureSymbol) {
        proc = p
        let d = p.declaration
        currentStatement = d
        declareLocals(p)
        procEffects = Effects()
        procedureEffects[p] = procEffects
        withSlots = 0
        let body = BoundBlock()
        p.body = body
        bindList(d.body, body, d)
        p.withSlots = withSlots
        var cells: Int64 = 0
        for v in p.frameSlots where !v.isReference { cells = Binder.saturatingAdd(cells, v.type.cells) }
        p.frameCells = cells
        proc = nil; currentStatement = nil
    }

    /// Declares the procedure's locals, `Static` locals, constants and labels (§5.1: the whole procedure is their scope; there is no
    /// block scope).
    private func declareLocals(_ p: ProcedureSymbol) {
        var declared: [(variable: VariableSymbol, declaration: VariableDeclarator)] = []
        for node in p.declaration.body.flatMap({ $0.descendantsAndSelf() }) {
            currentStatement = node
            switch node {
            case is DimStatement, is StaticStatement:
                let isStatic = node is StaticStatement
                let variables = (node as? DimStatement)?.variables ?? (node as! StaticStatement).variables
                for v in variables {
                    let variable = VariableSymbol(v.name.text, v.name.span, isStatic ? .static : .local, ErrorType.instance, p, v)
                    variable.declaringBranch = Binder.ancestor(v, BranchClause.self)
                    if !declareLocalName(p, v.name, variable) { continue }
                    declared.append((variable, v))
                }
            case let c as ConstStatement:
                for d in c.constants {
                    let constant = ConstantSymbol(d.name.text, d.name.span, d, p)
                    if declareLocalName(p, d.name, constant) { p.constants.append(constant) }
                }
            case let label as LabelNode:
                let scope: ScriptNode? = label.parent is ProcedureDeclaration || label.parent is BranchClause ? label.parent : nil
                let key = CaseInsensitiveKey(label.name.text)
                if let first = p.labels[key] {
                    report(Codes.duplicateDeclaration, label.name, "The label '\(label.name.text)' is already defined in this procedure (CharacterScript.md §12.2).", related: [first.node.name.span])
                } else {
                    p.labels[key] = LabelInfo(name: label.name.text, node: label, scope: scope)
                }
            default: break
            }
        }
        for (variable, d) in declared {
            currentStatement = d.parent
            variable.type = declaredType(d.name, d.typeName, d.bounds)
            if variable.kind == .static {
                variable.slot = staticVariables.count
                staticVariables.append(variable)
                p.statics.append(variable)
            } else {
                variable.slot = p.frameSlots.count
                p.frameSlots.append(variable)
            }
            locals.append(variable)
        }
        currentStatement = nil
    }

    static func ancestor<T: ScriptNode>(_ node: ScriptNode, _: T.Type) -> T? {
        var n = node.parent
        while let x = n { if let t = x as? T { return t }; n = x.parent }
        return nil
    }

    // ───────────────────────────── statement lists ─────────────────────────────

    /// Binds a statement list. Labels are bound only in the list of their scope (a procedure or `Branch` body); statements after `Exit`,
    /// `End` or `Resume` up to the next label are `unreachable-code`.
    func bindList(_ nodes: [ScriptNode], _ block: BoundBlock, _ owner: ScriptNode) {
        var unreachable = false, warned = false
        for node in nodes {
            if let label = node as? LabelNode {
                let key = CaseInsensitiveKey(label.name.text)
                if let info = proc!.labels[key], info.node === label, info.scope === owner { block.labels[key] = block.statements.count }
                unreachable = false
                continue
            }
            guard let bound = bindStatement(node) else { continue }
            if unreachable && !warned {
                currentStatement = node
                warn(Codes.unreachableCode, node, "This statement can never run: it follows Exit, End or Resume without a label in between.")
                warned = true
            }
            block.statements.append(bound)
            if bound.id >= 0 { statementsById[bound.id] = bound }
            if bound is BoundExit || bound is BoundEnd || bound is BoundResume { unreachable = true }
        }
    }

    func bindBody(_ nodes: [ScriptNode], _ owner: ScriptNode) -> BoundBlock {
        let block = BoundBlock()
        bindList(nodes, block, owner)
        return block
    }

    private func bindStatement(_ node: ScriptNode) -> BoundStatement? {
        currentStatement = node
        switch node {
        case is DimStatement, is StaticStatement, is InvalidStatement: return nil
        case let c as ConstStatement:
            for d in c.constants {
                if let constant = proc!.scope[CaseInsensitiveKey(d.name.text)] as? ConstantSymbol, constant.declaration === d { evaluateConstant(constant) }
            }
            return nil
        case let a as AssignmentStatement: return bindAssignment(a)
        case let s as SetStatement: return bindSet(s)
        case let c as CallStatement: return bindCallStatement(c)
        case let e as ExitStatement: return bindExit(e)
        case let o as OnErrorStatement: return bindOnError(o)
        case let r as ResumeStatement: return BoundResume(r, r.label.flatMap { resolveLabel($0) })
        case let r as RaiseEventStatement: return bindRaiseEvent(r)
        case let s as SleepStatement: return BoundSleep(s, longValue(s.duration, "a Sleep duration"))
        case let w as WaitForStatement: return bindWaitFor(w)
        case let u as UnloadStatement: return bindUnload(u)
        case let d as DoEventsStatement:
            for e in sinks() { e.doEvents.append(d) }
            return BoundDoEvents(d)
        case let e as EndStatement:
            for x in sinks() { x.ends.append(e) }
            return BoundEnd(e)
        case let s as SingleLineIfStatement:
            let condition = self.condition(s.condition)
            let then = bindBody(s.thenStatements, s)
            let elseBlock = s.elseStatements.map { bindBody($0, s) }
            return BoundIf(s, [BoundConditional(s, condition, then)], elseBlock)
        case let i as IfBlock: return bindIf(i)
        case let s as SelectBlock: return bindSelect(s)
        case let f as ForBlock: return bindFor(f)
        case let d as DoBlock: return bindDo(d)
        case let w as WhileBlock:
            let condition = BoundLoopCondition(false, self.condition(w.condition))
            contexts.append(Context(.while, w))
            let body = bindBody(w.body, w)
            contexts.removeLast()
            return BoundDo(w, condition, nil, body)
        case let w as WithBlock: return bindWith(w)
        case let p as ParallelBlock: return bindParallel(p)
        case let r as ReDimStatement: return bindReDim(r)
        case let e as EraseStatement: return bindErase(e)
        default:
            report(Codes.unexpectedToken, node, "This declaration is not allowed inside a procedure.")
            return nil
        }
    }

    /// A condition (§6.5: Boolean only).
    func condition(_ expression: ScriptExpression) -> BoundExpression {
        let value = bindValue(expression)
        if value.type.isLenient || value.type.is(.boolean) { return value }
        report(Codes.typeMismatch, expression, "A condition must be Boolean, not \(value.type.name); compare explicitly, for example x <> 0 (CharacterScript.md §6.5).")
        return BoundError(expression)
    }

    /// A value converted to Long as for assignment (§6.2: indexes, bounds, durations, Long member arguments).
    func longValue(_ expression: ScriptExpression, _ what: String) -> BoundExpression {
        let value = bindValue(expression)
        if value.type.isLenient { return value }
        if !value.type.isNumeric {
            report(Codes.typeMismatch, expression, "\(Binder.capitalize(what)) is a number, not \(value.type.name) (CharacterScript.md §6.2).")
            return BoundError(expression)
        }
        return convert(value, ScalarType.long, expression)
    }

    static func capitalize(_ s: String) -> String {
        guard let first = s.unicodeScalars.first else { return s }
        return ASCII.upper(String(first)) + String(s.unicodeScalars.dropFirst())
    }

    // ───────────────────────────── assignment ─────────────────────────────

    /// The target of an assignment: a storage reference, or a property of an object.
    struct Target { let reference: BoundReference?; let object: BoundExpression?; let property: ObjectMember? }

    private func bindTarget(_ syntax: ScriptExpression) -> Target? {
        switch syntax {
        case let n as NameExpression:
            let symbol = lookup(n.identifier)
            note(n.name, symbol)
            switch symbol {
            case let v as VariableSymbol:
                v.referenced = true
                return Target(reference: BoundVariableReference(n, v), object: nil, property: nil)
            case let p as ProcedureSymbol where p === proc && p.result != nil:
                return Target(reference: BoundVariableReference(n, p.result!), object: nil, property: nil)
            case let c as ConstantSymbol:
                report(Codes.readOnly, n, "'\(c.name)' is a constant and cannot be assigned (CharacterScript.md §5.1).")
                return nil
            case let p as ProcedureSymbol:
                report(Codes.typeMismatch, n, p.isFunction ? "The return value of '\(p.name)' can only be assigned inside '\(p.name)' (CharacterScript.md §7.3)." : "'\(p.name)' is a Sub, not a variable.")
                return nil
            case nil where Binder.isBuiltinName(Binder.trimDollars(n.identifier)):
                noteBuiltinUse(n.name, n.identifier)
                report(Codes.readOnly, n, "'\(n.identifier)' is built in and cannot be assigned (CharacterScript.md §11).")
                return nil
            case nil:
                report(Codes.unknownName, n, "'\(n.identifier)' is not declared; declare it with Dim (CharacterScript.md §5.1).")
                return nil
            default:
                report(Codes.typeMismatch, n, "'\(symbol!.name)' is not a variable.")
                return nil
            }
        case let m as MemberAccessExpression:
            if Binder.isErr(m.target) {
                report(Codes.readOnly, m, "The members of Err are read-only; use Err.Raise and Err.Clear (CharacterScript.md §12.2).")
                return nil
            }
            guard let target = memberTarget(m) else { return nil }
            switch target.type {
            case is RecordType:
                if let r = bindMemberAccess(m, target, nil, statement: false, m) as? BoundReference { return Target(reference: r, object: nil, property: nil) }
                return nil
            case let o as ObjectType:
                let found = MemberCatalog.find(o, m.member.text)
                noteMember(m.member, found)
                guard let member = found else {
                    if o.kind == .host && o.interface == nil { uncheckedMember(m, o); return Target(reference: nil, object: target, property: nil) }
                    report(Codes.unknownMember, m.member, "'\(o.name)' has no member '\(m.member.text)' (CharacterScript.md §8.3, §10.2).")
                    return nil
                }
                if member.kind != .property {
                    report(Codes.typeMismatch, m.member, "'\(member.name)' is a method, not a property.")
                    return nil
                }
                if !member.isWritable {
                    report(Codes.readOnly, m.member, "The property '\(member.name)' is read-only (CharacterScript.md §8.3, §10.2).")
                    return nil
                }
                return Target(reference: nil, object: target, property: member)
            default:
                if !target.type.isLenient { report(Codes.typeMismatch, m.member, "A value of type \(target.type.name) has no members.") }
                return nil
            }
        default:
            let bound = bindExpression(syntax)
            if let reference = bound as? BoundReference, Binder.assignable(bound, syntax) { return Target(reference: reference, object: nil, property: nil) }
            if !bound.type.isLenient { report(Codes.typeMismatch, syntax, "Only variables, array elements, record fields and writable properties can be assigned (CharacterScript.md §7.1).") }
            return nil
        }
    }

    static func trimDollars(_ s: String) -> String {
        var scalars = s.unicodeScalars[...]
        while scalars.last == "$" { scalars = scalars.dropLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    /// The object or record before `.Member` (or the `With` holder).
    func memberTarget(_ m: MemberAccessExpression) -> BoundExpression? {
        guard let targetSyntax = m.target else {
            if let with = innermostWith() { return BoundWithReference(m, with, with.target.type) }
            report(Codes.withRequired, m, "A member without an object ('.Name') is only valid inside With … End With (CharacterScript.md §7.2, §15.5).")
            return nil
        }
        let target = bindExpression(targetSyntax)
        return requireValue(target, targetSyntax)
    }

    private func innermostWith() -> BoundWith? {
        for c in contexts.reversed() where c.kind == .with { return c.with }
        return nil
    }

    private func bindAssignment(_ a: AssignmentStatement) -> BoundStatement? {
        guard let target = bindTarget(a.target) else { _ = bindExpression(a.value); return nil }
        if let property = target.property {
            let value = convertAssignment(bindValue(a.value), property.valueType!, a.value, "the property \(property.name)")
            recordLease(target.object!, a)
            return BoundPropertyAssignment(a, target.object!, property, value)
        }
        guard let reference = target.reference else { _ = bindExpression(a.value); return nil }
        checkLoopVariable(reference, a.target)
        recordWrite(reference, a)
        switch reference.type {
        case is ObjectType:
            _ = bindExpression(a.value)
            report(Codes.setRequired, a, "Object references are assigned with Set: write Set " + a.target.toFullString().trimmingASCIIWhitespace() + " = … (CharacterScript.md §7.1).")
            return nil
        case let array as ArrayType:
            let value = bindExpression(a.value)
            if array.isFixed == true {
                report(Codes.arrayFixed, a.target, "A fixed-size array cannot be assigned; only dynamic arrays receive copies (CharacterScript.md §5.2).")
                return nil
            }
            if value.type.isLenient { return nil }
            guard value is BoundReference, let source = value.type as? ArrayType, TypeFacts.sameType(source.element, array.element) else {
                report(Codes.typeMismatch, a.value, "An array of \(array.element.name) can only receive an array with the same element type (CharacterScript.md §5.2).")
                return nil
            }
            return BoundAssignment(a, reference, value)
        default:
            let value = convertAssignment(bindValue(a.value), reference.type, a.value, "the target")
            return BoundAssignment(a, reference, value)
        }
    }

    private func bindSet(_ s: SetStatement) -> BoundStatement? {
        guard let target = bindTarget(s.target) else { _ = bindExpression(s.value); return nil }
        guard target.property == nil, let reference = target.reference else {
            _ = bindExpression(s.value)
            if target.property != nil { report(Codes.setNotAllowed, s, "Properties have scalar types: assign them without Set (CharacterScript.md §7.1).") }
            return nil
        }
        checkLoopVariable(reference, s.target)
        recordWrite(reference, s)
        guard let objectType = reference.type as? ObjectType else {
            _ = bindExpression(s.value)
            if !reference.type.isLenient { report(Codes.setNotAllowed, s, "Set assigns object references; a \(reference.type.name) is assigned without Set (CharacterScript.md §7.1).") }
            return nil
        }
        let value: BoundExpression
        if let invocation = Binder.hostObjectCall(s.value) { value = bindHostObject(invocation, objectType) }
        else { value = requireValue(bindExpression(s.value), s.value) }
        if !value.type.isLenient {
            let compatible = value.type is NothingType || (value.type as? ObjectType).map { $0.sameAs(objectType) } == true
            if !compatible {
                report(Codes.typeMismatch, s.value, "A \(value.type.name) cannot be assigned to a \(objectType.name) reference (CharacterScript.md §6.2).")
                return nil
            }
        }
        if let root = reference.root { recordSource(root, value) }
        return BoundSet(s, reference, value)
    }

    private static func hostObjectCall(_ e: ScriptExpression) -> InvocationExpression? {
        guard let invocation = e as? InvocationExpression, let n = invocation.target as? NameExpression, n.name.kind == .identifier,
              ASCII.equalsIgnoringCase(n.identifier, "HostObject") else { return nil }
        return invocation
    }

    /// A direct assignment of the active `For` variable (§7.2 `loop-variable-assigned`).
    private func checkLoopVariable(_ reference: BoundReference, _ at: ScriptNode) {
        guard let v = (reference as? BoundVariableReference)?.variable else { return }
        if contexts.contains(where: { $0.kind == .for && $0.forVariable === v }) {
            report(Codes.loopVariableAssigned, at, "'\(v.name)' is the variable of an enclosing For loop and cannot be assigned in its body (CharacterScript.md §7.2).")
        }
    }

    // ───────────────────────────── calls ─────────────────────────────

    private func bindCallStatement(_ c: CallStatement) -> BoundStatement? {
        let call = bindCall(c.callee, c.arguments, c, statement: true)
        return call is BoundMemberCall || call is BoundProcedureCall || call is BoundIntrinsicCall || call is BoundBuiltinCall ? BoundCallStatement(c, call) : nil
    }

    // ───────────────────────────── control flow ─────────────────────────────

    private func bindIf(_ i: IfBlock) -> BoundStatement {
        var clauses = [BoundConditional(i, condition(i.condition), bindBody(i.body, i))]
        for e in i.elseIfs {
            currentStatement = e
            clauses.append(BoundConditional(e, condition(e.condition), bindBody(e.body, e)))
        }
        var elseBlock: BoundBlock?
        if let elseClause = i.elseClause { currentStatement = elseClause; elseBlock = bindBody(elseClause.body, elseClause) }
        let result = BoundIf(i, clauses, elseBlock)
        for e in i.elseIfs { registerClause(e, result) }
        if let ec = i.elseClause { registerClause(ec, result) }
        return result
    }

    /// Clauses have statement ids (§16.1); they map to the block statement they belong to.
    private func registerClause(_ clause: ScriptNode, _ owner: BoundStatement) { if clause.statementId >= 0 { statementsById[clause.statementId] = owner } }

    private func bindSelect(_ s: SelectBlock) -> BoundStatement? {
        let selector = bindValue(s.selector)
        var comparison: ScalarType?
        if let t = selector.type as? ScalarType { comparison = t.isNumeric ? ScalarType.double : t }
        if comparison == nil && !selector.type.isLenient {
            report(Codes.typeMismatch, s.selector, "Select Case compares numbers, Strings or Booleans, not \(selector.type.name) (CharacterScript.md §7.2).")
        }
        let converted = comparison.map { convert(selector, $0, s.selector) } ?? selector
        var cases: [BoundCase] = []
        for clause in s.cases {
            currentStatement = clause
            var items: [BoundCaseItem] = []
            for item in clause.items {
                switch item {
                case let v as CaseValueItem: items.append(BoundCaseItem(.value, caseOperand(v.value, comparison, false)))
                case let r as CaseRangeItem: items.append(BoundCaseItem(.range, caseOperand(r.lower, comparison, true), upper: caseOperand(r.upper, comparison, true)))
                case let i as CaseIsItem:
                    let op = Binder.comparisonOperator(i.operatorToken.kind)
                    items.append(BoundCaseItem(.is, caseOperand(i.value, comparison, !(op == .equal || op == .notEqual)), op: op))
                default: break
                }
            }
            cases.append(BoundCase(clause, items, bindBody(clause.body, clause)))
        }
        var elseCase: BoundCase?
        if let e = s.elseClause { currentStatement = e; elseCase = BoundCase(e, [], bindBody(e.body, e)) }
        currentStatement = s
        guard let comparison else { return nil }
        let result = BoundSelect(s, converted, comparison, cases, elseCase)
        for c in s.cases { registerClause(c, result) }
        if let ce = s.elseClause { registerClause(ce, result) }
        return result
    }

    static func comparisonOperator(_ kind: ScriptTokenKind) -> ScriptBinaryOperator {
        switch kind {
        case .notEquals: .notEqual
        case .less: .less
        case .greater: .greater
        case .lessOrEqual: .lessOrEqual
        case .greaterOrEqual: .greaterOrEqual
        default: .equal
        }
    }

    /// A `Case` value: compared with the selector "as for =" (§7.2); Booleans have no order.
    private func caseOperand(_ expression: ScriptExpression, _ comparison: ScalarType?, _ ordered: Bool) -> BoundExpression {
        let value = bindValue(expression)
        guard let comparison, !value.type.isLenient else { return value }
        let compatible = comparison.scalar == .double ? value.type.isNumeric : value.type.is(comparison.scalar)
        if !compatible {
            report(Codes.typeMismatch, expression, "A \(value.type.name) cannot be compared with the Select Case value (CharacterScript.md §6.5, §7.2).")
            return BoundError(expression)
        }
        if ordered && comparison.scalar == .boolean {
            report(Codes.typeMismatch, expression, "Booleans compare with = and <> only (CharacterScript.md §6.5).")
            return BoundError(expression)
        }
        return convert(value, comparison, expression)
    }

    private func bindFor(_ f: ForBlock) -> BoundStatement? {
        var variable: BoundVariableReference?
        let symbol = lookup(f.variable.text)
        note(f.variable, symbol)
        if let next = f.nextVariable, ASCII.equalsIgnoringCase(next.text, f.variable.text) { note(next, symbol) }
        if let v = symbol as? VariableSymbol {
            v.referenced = true
            if !(v.kind == .local || v.kind == .parameter && v.passing == .byVal) {
                report(Codes.typeMismatch, f.variable, "The variable of a For loop is a local variable of the procedure, not \(Binder.describe(v)) (CharacterScript.md §7.2).")
            } else if !v.type.isLenient && !v.type.isNumeric {
                report(Codes.typeMismatch, f.variable, "The variable of a For loop has a numeric type, not \(v.type.name) (CharacterScript.md §7.2).")
            } else {
                variable = BoundVariableReference(f, v)
            }
            if contexts.contains(where: { $0.kind == .for && $0.forVariable === v }) {
                report(Codes.loopVariableAssigned, f.variable, "'\(v.name)' is already the variable of an enclosing For loop (CharacterScript.md §7.2).")
            }
        } else if symbol == nil {
            report(Codes.unknownName, f.variable, "'\(f.variable.text)' is not declared; declare the loop variable with Dim (CharacterScript.md §5.1).")
        } else {
            report(Codes.typeMismatch, f.variable, "'\(f.variable.text)' is not a variable.")
        }
        let type: BoundType = variable?.type ?? ErrorType.instance
        let start = convertAssignment(bindValue(f.start), type, f.start, "the loop variable")
        let limit = convertAssignment(bindValue(f.end), type, f.end, "the loop variable")
        let step: BoundExpression
        if let stepSyntax = f.step {
            step = convertAssignment(bindValue(stepSyntax), type, stepSyntax, "the loop variable")
        } else if let scalar = type as? ScalarType, scalar.isNumeric, let one = try? ScriptConversions.toNumeric(.integer(1), scalar.scalar) {
            step = Binder.literal(f, one)
        } else {
            step = BoundError(f)
        }
        if let variable { recordWrite(variable, f) }
        let context = Context(.for, f)
        context.forVariable = variable?.variable
        contexts.append(context)
        let body = bindBody(f.body, f)
        contexts.removeLast()
        currentStatement = f
        guard let variable else { return nil }
        forChecks.append((variable.variable, context))
        return BoundFor(f, variable, start, limit, step, body)
    }

    private static func describe(_ v: VariableSymbol) -> String {
        switch v.kind {
        case .module: "a module variable"
        case .static: "a Static variable"
        case .parameter: "a ByRef parameter"
        case .functionResult: "a function result"
        case .local: "a local variable"
        }
    }

    private func bindDo(_ d: DoBlock) -> BoundStatement {
        let pre = d.doCondition.map { BoundLoopCondition($0.isUntil, condition($0.condition)) }
        let post = d.loopCondition.map { BoundLoopCondition($0.isUntil, condition($0.condition)) }
        contexts.append(Context(.do, d))
        let body = bindBody(d.body, d)
        contexts.removeLast()
        return BoundDo(d, pre, post, body)
    }

    private func bindExit(_ e: ExitStatement) -> BoundStatement? {
        let kind: ExitKind = switch e.target.kind {
        case .sub: .sub
        case .function: .function
        case .do: .do
        default: .for
        }
        var problem: String?
        if kind == .sub || kind == .function {
            if (kind == .function) != proc!.isFunction { problem = kind == .function ? "Exit Function is only valid in a Function" : "Exit Sub is only valid in a Sub" }
            else if contexts.contains(where: { $0.kind == .branch }) { problem = "Exit \(e.target.text) cannot leave a Branch of a Parallel block (CharacterScript.md §9.4)" }
        } else {
            let wanted: ContextKind = kind == .do ? .do : .for
            problem = "Exit \(e.target.text) is only valid inside a \(kind == .do ? "Do … Loop" : "For … Next") loop"
            for c in contexts.reversed() {
                if c.kind == wanted { problem = nil; break }
                if c.kind == .branch { problem = "Exit \(e.target.text) cannot leave a Branch of a Parallel block (CharacterScript.md §9.4)"; break }
            }
        }
        if let problem { report(Codes.invalidExit, e, problem + " (CharacterScript.md §7.2)."); return nil }
        return BoundExit(e, kind)
    }

    private func bindOnError(_ o: OnErrorStatement) -> BoundStatement {
        BoundOnError(o, o.mode, o.mode == .goTo ? o.label.flatMap { resolveLabel($0) } : nil)
    }

    /// A label of `On Error GoTo` or `Resume` (§12.2): defined in the same procedure, in the same scope (the procedure body, or the body
    /// of the innermost enclosing `Branch`, which has its own error handling, §9.4).
    private func resolveLabel(_ label: ScriptToken) -> BoundLabel? {
        var scopeBlock = proc!.body!
        var scopeNode: ScriptNode = proc!.declaration
        for c in contexts.reversed() where c.kind == .branch { scopeBlock = c.body!; scopeNode = c.node; break }
        guard let info = proc!.labels[CaseInsensitiveKey(label.text)] else {
            report(Codes.unknownLabel, label, "There is no label '\(label.text)' in this procedure (CharacterScript.md §12.2).")
            return nil
        }
        if info.scope !== scopeNode {
            report(Codes.unknownLabel, label, info.scope == nil
                ? "The label '\(label.text)' is inside a block; error-handler labels stand at the top level of the procedure or of a Branch (CharacterScript.md §12.2)."
                : "The label '\(label.text)' belongs to another part of the procedure (a Parallel Branch has its own labels and error handling, CharacterScript.md §9.4, §12.2).",
                related: [info.node.span])
            return nil
        }
        note(label, info.node)
        return BoundLabel(info.name, scopeBlock)
    }

    private func bindWith(_ w: WithBlock) -> BoundStatement? {
        let target = requireValue(bindExpression(w.expression), w.expression)
        var valid = target.type.isLenient
        switch target.type {
        case is ObjectType: valid = true
        case is RecordType:
            if Binder.assignable(target, w.expression) { valid = true }
            else { report(Codes.typeMismatch, w.expression, "With needs a record variable, element or field (assign the value to a variable first) (CharacterScript.md §7.2).") }
        default:
            if !target.type.isLenient { report(Codes.typeMismatch, w.expression, "With applies to an object or a record, not \(target.type.name) (CharacterScript.md §7.2).") }
        }
        let with = BoundWith(w, withSlots, valid ? target : BoundError(w.expression))
        withSlots += 1
        let context = Context(.with, w)
        context.with = with
        contexts.append(context)
        bindList(w.body, with.body, w)
        contexts.removeLast()
        return valid ? with : nil
    }

    private func bindParallel(_ p: ParallelBlock) -> BoundStatement {
        if p.branches.count > limits.maxBranches {
            report(Codes.limitExceeded, p.branches[limits.maxBranches], "A Parallel block has at most \(limits.maxBranches) branches (CharacterScript.md §9.4, §17).")
        }
        var branches: [BoundBranch] = []
        var effects: [Effects] = []
        for b in p.branches {
            currentStatement = b
            let body = BoundBlock()
            let e = Effects()
            let context = Context(.branch, b)
            context.effects = e; context.body = body
            contexts.append(context)
            bindList(b.body, body, b)
            contexts.removeLast()
            branches.append(BoundBranch(b, body))
            effects.append(e)
        }
        currentStatement = p
        let result = BoundParallel(p, p.isAny, branches)
        for b in p.branches { registerClause(b, result) }
        parallels.append((result, effects))
        return result
    }

    // ───────────────────────────── arrays ─────────────────────────────

    private func bindReDim(_ r: ReDimStatement) -> BoundStatement? {
        var items: [BoundReDimItem] = []
        for item in r.items {
            let target = bindExpression(item.target)
            // more than 8 dimensions is run-time error 9 (CharacterScript.md §5.2, decision I.6)
            var bounds: [(lower: BoundExpression?, upper: BoundExpression)] = []
            for b in item.bounds {
                let lower = b.lower.map { longValue($0, "an array bound") }
                bounds.append((lower, longValue(b.upper, "an array bound")))
            }
            if target.type.isLenient { continue }
            guard let reference = target as? BoundReference, let array = target.type as? ArrayType, Binder.isAssignable(reference) else {
                report(Codes.typeMismatch, item.target, "ReDim needs a dynamic array declared with Dim a() As T (CharacterScript.md §5.2, §15.5).")
                continue
            }
            if array.isFixed == true {
                report(Codes.redimFixed, item.target, "A fixed-size array cannot be redimensioned; declare it as a dynamic array with Dim a() As T (CharacterScript.md §5.2).")
                continue
            }
            if let typeName = item.typeName {
                let declared = resolveType(typeName, typeName)
                if !declared.isLenient && !TypeFacts.sameType(declared, array.element) {
                    report(Codes.typeMismatch, typeName, "The array was declared with the element type \(array.element.name) (CharacterScript.md §5.2).")
                }
            }
            recordWrite(reference, r)
            items.append(BoundReDimItem(reference, bounds))
        }
        return items.count == r.items.count ? BoundReDim(r, r.preserve, items) : nil
    }

    private func bindErase(_ e: EraseStatement) -> BoundStatement? {
        var targets: [BoundReference] = []
        for t in e.targets {
            let target = bindExpression(t)
            if target.type.isLenient { continue }
            if let reference = target as? BoundReference, target.type is ArrayType, Binder.assignable(target, t) {
                recordWrite(reference, e)
                targets.append(reference)
            } else {
                report(Codes.typeMismatch, t, "Erase needs an array (CharacterScript.md §5.2).")
            }
        }
        return targets.count == e.targets.count ? BoundErase(e, targets) : nil
    }

    // ───────────────────────────── events and objects ─────────────────────────────

    private func bindRaiseEvent(_ r: RaiseEventStatement) -> BoundStatement? {
        let symbol = lookup(r.name.text)
        note(r.name, symbol)
        guard let e = symbol as? EventSymbol else {
            for a in r.arguments { _ = bindExpression(a.value) }
            if symbol == nil { report(Codes.unknownName, r.name, "There is no event '\(r.name.text)'; declare it with Event at module level (CharacterScript.md §9.5).") }
            else { report(Codes.typeMismatch, r.name, "'\(r.name.text)' is not an event.") }
            return nil
        }
        let parameters = e.parameters.map { MemberParameter($0.name, $0.type, false) }
        var order: [Int] = []
        guard let arguments = bindValueArguments(parameters, r.arguments, r, "the event \(e.name)", &order) else { return nil }
        return BoundRaiseEvent(r, e, arguments.map { $0! })
    }

    private func bindWaitFor(_ w: WaitForStatement) -> BoundStatement? {
        let symbol = lookup(w.source.text)
        note(w.source, symbol)
        if references != nil {
            // every name that resolves is noted, also when the statement is rejected below (§16.7 symbolAt)
            for c in w.captures { note(c, lookup(c.text)) }
            if let s = symbol as? VariableSymbol, s.kind == .module, s.isWithEvents, let t = s.type as? ObjectType {
                noteEvent(w.eventName, type: t.name, event: w.eventName.text)
            }
        }
        guard let source = symbol as? VariableSymbol, source.kind == .module, source.isWithEvents else {
            if symbol == nil { report(Codes.unknownName, w.source, "'\(w.source.text)' is not declared (CharacterScript.md §9.5).") }
            else { report(Codes.typeMismatch, w.source, "Wait For needs a module variable declared with Dim WithEvents; '\(w.source.text)' is not one (CharacterScript.md §9.5).") }
            return nil
        }
        source.referenced = true
        guard let type = source.type as? ObjectType else { return nil }
        var captures: [BoundVariableReference] = []
        var captureTypes: [BoundType] = []
        for c in w.captures {
            let cs = lookup(c.text)
            if let v = cs as? VariableSymbol {
                v.referenced = true
                let reference = BoundVariableReference(w, v)
                captures.append(reference)
                captureTypes.append(v.type)
                checkLoopVariable(reference, w)
                recordWrite(reference, w)
            } else if cs == nil {
                report(Codes.unknownName, c, "'\(c.text)' is not declared (CharacterScript.md §9.5).")
            } else {
                report(Codes.typeMismatch, c, "'\(c.text)' is not a variable; Wait For captures arguments into variables (CharacterScript.md §9.5).")
            }
        }
        if captures.count != w.captures.count { return nil }
        var eventName = w.eventName.text
        let parameterTypes: [ScalarType]
        if let known = MemberCatalog.events(type) {
            guard let match = known.first(where: { ASCII.equalsIgnoringCase($0.name, eventName) }) else {
                report(Codes.unknownMember, w.eventName, "'\(type.name)' has no event '\(eventName)' (CharacterScript.md §8.3, §10.2).")
                return nil
            }
            eventName = match.name
            parameterTypes = match.parameters
        } else {
            uncheckedMembers = true
            warn(Codes.uncheckedMember, w.eventName, "The interface '\(type.name)' is not described: the event '\(eventName)' is not checked (CharacterScript.md §10.2).")
            parameterTypes = captureTypes.map { ($0 as? ScalarType) ?? ScalarType.long }
        }
        var valid = true
        if captures.count > parameterTypes.count {
            report(Codes.tooManyArguments, w.captures[parameterTypes.count], "The event \(source.name).\(eventName) has \(parameterTypes.count) argument(s) (CharacterScript.md §9.5).")
            valid = false
        } else if captures.count > 0 && captures.count < parameterTypes.count {
            report(Codes.missingArgument, w, "Capture all \(parameterTypes.count) arguments of \(source.name).\(eventName), or none (CharacterScript.md §9.5).")
            valid = false
        }
        for i in 0..<min(captures.count, parameterTypes.count) {
            if captureTypes[i].isLenient || TypeFacts.sameType(captureTypes[i], parameterTypes[i]) { continue }
            report(Codes.typeMismatch, w.captures[i], "The capture variable must have exactly the event's parameter type \(parameterTypes[i].name) (CharacterScript.md §9.5).")
            valid = false
        }
        let kind = intern(source, eventName, parameterTypes)
        observed.insert(kind)
        waits.append((kind, w))
        for e in sinks() { e.waits.insert(kind) }
        return valid ? BoundWaitFor(w, kind, captures) : nil
    }

    private func bindUnload(_ u: UnloadStatement) -> BoundStatement? {
        let target = requireValue(bindExpression(u.target), u.target)
        if target.type.isLenient { return nil }
        guard let o = target.type as? ObjectType, o.kind == .character else {
            report(Codes.typeMismatch, u.target, "Unload applies to characters, not \(target.type.name) (CharacterScript.md §8.2).")
            return nil
        }
        return BoundUnload(u, target)
    }
}

extension String {
    /// .NET `string.Trim()` for the ASCII whitespace that occurs in source text (spaces, tabs, line ends).
    func trimmingASCIIWhitespace() -> String {
        var scalars = unicodeScalars[...]
        func ws(_ s: Unicode.Scalar) -> Bool { s == " " || s == "\t" || s == "\r" || s == "\n" }
        while let f = scalars.first, ws(f) { scalars = scalars.dropFirst() }
        while let l = scalars.last, ws(l) { scalars = scalars.dropLast() }
        return String(String.UnicodeScalarView(scalars))
    }
}
