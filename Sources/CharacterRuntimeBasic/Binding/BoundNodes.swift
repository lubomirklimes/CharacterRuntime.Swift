// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

// The bound tree is the contract between the binder and the interpreter (CharacterScript.md §14, §16.1 "Binding"). It is produced only
// for scripts without errors and contains everything an asynchronous tree-walking interpreter needs: typed expressions with every
// conversion explicit, exact literal values, resolved storage (module, static and frame slots, element and field designators),
// procedures with frame layouts, statement ids, resolved labels and the static data of Parallel blocks. It holds no runtime objects:
// characters, resources and host members are referenced by name and descriptor. Dispatch on node classes with `switch node { case
// let s as BoundAssignment: … }`.

/// A bound script (§3): module storage layout, procedures, records, events and the facts the interpreter and `createInstance` need.
/// Executable only when `isExecutable` is true (no errors and no unchecked host members, §10.2).
package final class BoundProgram {
    package let tree: ScriptSyntaxTree
    /// Module variables by `VariableSymbol.slot` (module storage, default-initialized by `createInstance`).
    package let moduleVariables: [VariableSymbol]
    /// `Static` locals of all procedures by `VariableSymbol.slot` (instance storage).
    package let staticVariables: [VariableSymbol]
    package let procedures: [ProcedureSymbol]
    package let records: [RecordType]
    /// Events the script raises (`Event` declarations, §9.5).
    package let events: [EventSymbol]
    /// Every observed event kind (§9.5): handled or named by a `Wait For`. Kinds are interned: the same instance everywhere.
    package let observedEvents: [EventKind]
    /// Handlers by event kind (§9.5).
    package let handlers: [EventKind: ProcedureSymbol]
    /// Storage cells allocated by `createInstance`: module variables and all `Static` locals (decision B.6).
    package let moduleCells: Int64
    package let hasErrors: Bool
    /// The script refers to host members of interfaces that were not described: it validates with warnings but cannot run.
    package let hasUncheckedMembers: Bool
    /// All bound statements by statement id (§16.1).
    package let statementsById: [Int: BoundStatement]

    package init(tree: ScriptSyntaxTree, moduleVariables: [VariableSymbol], staticVariables: [VariableSymbol], procedures: [ProcedureSymbol],
                 records: [RecordType], events: [EventSymbol], observedEvents: [EventKind], handlers: [EventKind: ProcedureSymbol],
                 moduleCells: Int64, hasErrors: Bool, hasUncheckedMembers: Bool, statementsById: [Int: BoundStatement]) {
        self.tree = tree; self.moduleVariables = moduleVariables; self.staticVariables = staticVariables; self.procedures = procedures
        self.records = records; self.events = events; self.observedEvents = observedEvents; self.handlers = handlers
        self.moduleCells = moduleCells; self.hasErrors = hasErrors; self.hasUncheckedMembers = hasUncheckedMembers; self.statementsById = statementsById
    }

    package var isExecutable: Bool { !hasErrors && !hasUncheckedMembers }

    /// An entry point by name, ignoring case (§3.2, §10.1).
    package func entry(_ name: String) -> ProcedureSymbol? { procedures.first { $0.isEntry && ASCII.equalsIgnoringCase($0.name, name) } }
}

/// A bound node with the syntax it came from.
package class BoundNode {
    package let syntax: ScriptNode
    init(_ syntax: ScriptNode) { self.syntax = syntax }
    package var span: SourceSpan { syntax.span }
}

// ─────────────────────────────────────────── statements ───────────────────────────────────────────

/// A statement list (a procedure body, a clause body, a `Branch` body). Declarations (`Dim`, `Static`, `Const` in a procedure) are not
/// part of it: frames are default-initialized when a call starts (§5.1). `labels` maps the labels of this list to the index of the
/// statement that follows them (§12.2); labels exist only in procedure bodies and `Branch` bodies.
package final class BoundBlock {
    package var statements: [BoundStatement] = []
    package var labels: [CaseInsensitiveKey: Int] = [:]
    package init() {}
}

/// A label resolved to the block that owns it (a procedure body or a `Branch` body); execution continues at `index` of that block (the
/// statement after the label), unwinding the blocks entered since.
package final class BoundLabel {
    package let name: String
    package let block: BoundBlock
    package init(_ name: String, _ block: BoundBlock) { self.name = name; self.block = block }
    package var index: Int { block.labels[CaseInsensitiveKey(name)] ?? block.statements.count }
}

/// A statement with its id (§16.1). The interpreter executes statements one at a time; a statement is also the unit of error resumption
/// (§12.2): an error while evaluating a block statement's header (condition, selector, `For` bounds, `With` expression) has the whole
/// block as resumption statement, an error inside a body statement has that statement.
package class BoundStatement: BoundNode {
    package var id: Int { syntax.statementId }
}

/// `x = e`, `a(i) = e`, `p.X = e` (§7.1): `value` is already converted to the target's type. For a record the value is copied field by
/// field; for an array (`isArrayCopy`, §5.2) the target dynamic array receives a copy of the source array's storage. The target's indexes
/// are evaluated before the value (§6.8).
package final class BoundAssignment: BoundStatement {
    package let target: BoundReference
    package let value: BoundExpression
    package init(_ syntax: ScriptNode, _ target: BoundReference, _ value: BoundExpression) { self.target = target; self.value = value; super.init(syntax) }
    package var isRecordCopy: Bool { target.type is RecordType }
    package var isArrayCopy: Bool { target.type is ArrayType }
}

/// `Set x = obj` (§7.1). When `target` is a `WithEvents` variable, the assignment ends the old subscription and starts a new one (§9.5).
package final class BoundSet: BoundStatement {
    package let target: BoundReference
    package let value: BoundExpression
    package init(_ syntax: ScriptNode, _ target: BoundReference, _ value: BoundExpression) { self.target = target; self.value = value; super.init(syntax) }
    package var withEventsVariable: VariableSymbol? {
        if let v = target as? BoundVariableReference, v.variable.isWithEvents { return v.variable }
        return nil
    }
}

/// A property write on a character or host object (§8.3, §10.2): an ordinary operation for `Parallel` leases.
package final class BoundPropertyAssignment: BoundStatement {
    package let target: BoundExpression
    package let member: ObjectMember
    package let value: BoundExpression
    package init(_ syntax: ScriptNode, _ target: BoundExpression, _ member: ObjectMember, _ value: BoundExpression) {
        self.target = target; self.member = member; self.value = value; super.init(syntax)
    }
}

/// A call statement (§7.3): the value of a function is discarded.
package final class BoundCallStatement: BoundStatement {
    /// A `BoundProcedureCall`, `BoundMemberCall`, `BoundBuiltinCall` or `BoundIntrinsicCall`.
    package let call: BoundExpression
    package init(_ syntax: ScriptNode, _ call: BoundExpression) { self.call = call; super.init(syntax) }
}

/// A condition and the block it guards (an `If` or `ElseIf` clause).
package struct BoundConditional {
    package let syntax: ScriptNode
    package let condition: BoundExpression
    package let body: BoundBlock
    package init(_ syntax: ScriptNode, _ condition: BoundExpression, _ body: BoundBlock) { self.syntax = syntax; self.condition = condition; self.body = body }
}

/// Block and single-line `If` (§7.2): the first clause whose Boolean condition is true runs, else `elseBlock`. The first clause is the
/// `If` itself (this statement's id); `ElseIf` clauses have their own ids (statement events of a clause are optional for the
/// interpreter; errors in an `ElseIf` condition resume after the whole block).
package final class BoundIf: BoundStatement {
    package let clauses: [BoundConditional]
    package let elseBlock: BoundBlock?
    package init(_ syntax: ScriptNode, _ clauses: [BoundConditional], _ elseBlock: BoundBlock?) { self.clauses = clauses; self.elseBlock = elseBlock; super.init(syntax) }
}

package enum CaseItemKind: Sendable, Hashable { case value, range, `is` }

/// A `Case` item, its values converted to the comparison type: `v` (equality), `a To b` (a ≤ e ≤ b) or `Is op v`.
package struct BoundCaseItem {
    package let kind: CaseItemKind
    package let value: BoundExpression
    package let upper: BoundExpression?
    package let op: ScriptBinaryOperator
    package init(_ kind: CaseItemKind, _ value: BoundExpression, upper: BoundExpression? = nil, op: ScriptBinaryOperator = .equal) {
        self.kind = kind; self.value = value; self.upper = upper; self.op = op
    }
}

package struct BoundCase {
    package let syntax: ScriptNode
    package let items: [BoundCaseItem]
    package let body: BoundBlock
    package init(_ syntax: ScriptNode, _ items: [BoundCaseItem], _ body: BoundBlock) { self.syntax = syntax; self.items = items; self.body = body }
}

/// `Select Case` (§7.2): `selector` (converted to `comparisonType`: Double for numbers, String or Boolean) is evaluated once; items are
/// compared with `ScriptOperators.compare` in order until one matches; the first matching case runs.
package final class BoundSelect: BoundStatement {
    package let selector: BoundExpression
    package let comparisonType: ScalarType
    package let cases: [BoundCase]
    package let elseCase: BoundCase?
    package init(_ syntax: ScriptNode, _ selector: BoundExpression, _ comparisonType: ScalarType, _ cases: [BoundCase], _ elseCase: BoundCase?) {
        self.selector = selector; self.comparisonType = comparisonType; self.cases = cases; self.elseCase = elseCase; super.init(syntax)
    }
}

/// `For v = a To b [Step s]` (§7.2): start, limit and step are converted to the variable's type and evaluated once in that order; the
/// step defaults to 1; a zero step is error 5; the increment uses `ScriptOperators.arithmetic(.add, …)` in the variable's type.
package final class BoundFor: BoundStatement {
    package let variable: BoundVariableReference
    package let start: BoundExpression
    package let limit: BoundExpression
    package let step: BoundExpression
    package let body: BoundBlock
    package init(_ syntax: ScriptNode, _ variable: BoundVariableReference, _ start: BoundExpression, _ limit: BoundExpression, _ step: BoundExpression, _ body: BoundBlock) {
        self.variable = variable; self.start = start; self.limit = limit; self.step = step; self.body = body; super.init(syntax)
    }
    package var type: ScalarType { variable.type as! ScalarType }
}

/// A loop condition: run while the Boolean condition is true, or until it is true (`isUntil`).
package struct BoundLoopCondition {
    package let isUntil: Bool
    package let condition: BoundExpression
    package init(_ isUntil: Bool, _ condition: BoundExpression) { self.isUntil = isUntil; self.condition = condition }
}

/// `Do [While|Until c] … Loop [While|Until c]` and `While c … Wend` (as a `Do While`).
package final class BoundDo: BoundStatement {
    package let preCondition: BoundLoopCondition?
    package let postCondition: BoundLoopCondition?
    package let body: BoundBlock
    package init(_ syntax: ScriptNode, _ pre: BoundLoopCondition?, _ post: BoundLoopCondition?, _ body: BoundBlock) {
        preCondition = pre; postCondition = post; self.body = body; super.init(syntax)
    }
    /// A `While … Wend` loop: `Exit Do` never leaves it (§7.2).
    package var isWhileWend: Bool { syntax is WhileBlock }
}

/// `With e … End With` (§7.2): evaluates `target` once into the frame's with-holder `slot`: an object value, or (`isReference`) a
/// reference to a record variable, element or field, which locks an array like an element reference (§5.2). `BoundWithReference` reads
/// the holder.
package final class BoundWith: BoundStatement {
    package let slot: Int
    package let target: BoundExpression
    package let body = BoundBlock()
    package init(_ syntax: ScriptNode, _ slot: Int, _ target: BoundExpression) { self.slot = slot; self.target = target; super.init(syntax) }
    package var isReference: Bool { target is BoundReference && target.type is RecordType }
}

/// One `Branch` (§9.4). `writeSet` lists the variables whose storage the branch may write (directly, through procedures it calls and
/// through `ByRef` arguments): the run-time rule resolves each to its storage location at the `Parallel` statement (a reference parameter
/// to the location it refers to, an element reference to its array; a module or static variable to its slot; a local to the current
/// frame's slot) and raises error 1032 when two branches' resolved sets intersect. The body's labels are the branch's own (own error
/// handler state and own `Err`, §12.2).
package final class BoundBranch: BoundNode {
    package let body: BoundBlock
    package var writeSet: [VariableSymbol] = []
    package init(_ syntax: ScriptNode, _ body: BoundBlock) { self.body = body; super.init(syntax) }
    package var id: Int { syntax.statementId }
}

/// `Parallel [Any] … End Parallel` (§9.4).
package final class BoundParallel: BoundStatement {
    package let isAny: Bool
    package let branches: [BoundBranch]
    package init(_ syntax: ScriptNode, _ isAny: Bool, _ branches: [BoundBranch]) { self.isAny = isAny; self.branches = branches; super.init(syntax) }
}

/// New bounds for a dynamic array (§5.2): bounds are Long expressions evaluated left to right; a missing lower bound is 0.
package struct BoundReDimItem {
    package let target: BoundReference
    package let bounds: [(lower: BoundExpression?, upper: BoundExpression)]
    package init(_ target: BoundReference, _ bounds: [(lower: BoundExpression?, upper: BoundExpression)]) { self.target = target; self.bounds = bounds }
}

package final class BoundReDim: BoundStatement {
    package let preserve: Bool
    package let items: [BoundReDimItem]
    package init(_ syntax: ScriptNode, _ preserve: Bool, _ items: [BoundReDimItem]) { self.preserve = preserve; self.items = items; super.init(syntax) }
}

/// `Erase a, …` (§5.2): resets a fixed-size array, releases a dynamic one.
package final class BoundErase: BoundStatement {
    package let targets: [BoundReference]
    package init(_ syntax: ScriptNode, _ targets: [BoundReference]) { self.targets = targets; super.init(syntax) }
}

package enum ExitKind: Sendable, Hashable { case sub, function, `do`, `for` }

/// `Exit Sub|Function|Do|For`: leaves the procedure or the innermost loop of that kind (never a `Branch`).
package final class BoundExit: BoundStatement {
    package let kind: ExitKind
    package init(_ syntax: ScriptNode, _ kind: ExitKind) { self.kind = kind; super.init(syntax) }
}

/// `On Error GoTo label | GoTo 0 | Resume Next` (§12.2), for the current activation (or branch).
package final class BoundOnError: BoundStatement {
    package let mode: OnErrorMode
    package let label: BoundLabel?
    package init(_ syntax: ScriptNode, _ mode: OnErrorMode, _ label: BoundLabel?) { self.mode = mode; self.label = label; super.init(syntax) }
}

/// `Resume Next` (`label` nil) or `Resume label` (§12.2).
package final class BoundResume: BoundStatement {
    package let label: BoundLabel?
    package init(_ syntax: ScriptNode, _ label: BoundLabel?) { self.label = label; super.init(syntax) }
}

/// `RaiseEvent Name(args)` (§9.5): arguments converted to the event's parameter types, in parameter order.
package final class BoundRaiseEvent: BoundStatement {
    package let event: EventSymbol
    package let arguments: [BoundExpression]
    package init(_ syntax: ScriptNode, _ event: EventSymbol, _ arguments: [BoundExpression]) { self.event = event; self.arguments = arguments; super.init(syntax) }
}

/// `Sleep ms` (§9.2): a Long duration, 0 … 600,000 (error 5 otherwise).
package final class BoundSleep: BoundStatement {
    package let duration: BoundExpression
    package init(_ syntax: ScriptNode, _ duration: BoundExpression) { self.duration = duration; super.init(syntax) }
}

/// `Wait For x.Event[(captures)]` (§9.5): takes the oldest queued event of the kind and writes its arguments into the capture variables
/// (exactly the event's parameter types).
package final class BoundWaitFor: BoundStatement {
    package let kind: EventKind
    package let captures: [BoundVariableReference]
    package init(_ syntax: ScriptNode, _ kind: EventKind, _ captures: [BoundVariableReference]) { self.kind = kind; self.captures = captures; super.init(syntax) }
}

/// `Unload x` (§8.2): `target` is a `Character` value.
package final class BoundUnload: BoundStatement {
    package let target: BoundExpression
    package init(_ syntax: ScriptNode, _ target: BoundExpression) { self.target = target; super.init(syntax) }
}

/// `DoEvents` (§9.5).
package final class BoundDoEvents: BoundStatement {}

/// `End` (§9.7).
package final class BoundEnd: BoundStatement {}

// ─────────────────────────────────────────── expressions ───────────────────────────────────────────

/// A typed expression. When `constant` is set the expression is a constant expression (§5.1) already evaluated by the binder: the
/// interpreter uses the value and evaluates nothing.
package class BoundExpression: BoundNode {
    package let type: BoundType
    package internal(set) var constant: ScriptValue?
    init(_ syntax: ScriptNode, _ type: BoundType) { self.type = type; super.init(syntax) }
}

/// A literal or folded constant (exact value; Single and Double keep their bits).
package final class BoundLiteral: BoundExpression {
    package let value: ScriptValue
    package init(_ syntax: ScriptNode, _ value: ScriptValue) { self.value = value; super.init(syntax, ScalarType.of(value.type)) }
}

/// `Nothing`.
package final class BoundNothing: BoundExpression {
    package init(_ syntax: ScriptNode) { super.init(syntax, NothingType.instance) }
}

package enum ConversionKind: Sendable, Hashable {
    /// §6.2 numeric conversion (`ScriptConversions.toNumeric`): widening of operands, assignment narrowing.
    case numeric
    /// The conversion functions `CByte … CStr` and the `CStr` of `&` operands (`ScriptConversions.explicit`).
    case explicit
}

package final class BoundConversion: BoundExpression {
    package let operand: BoundExpression
    package let kind: ConversionKind
    package init(_ syntax: ScriptNode, _ operand: BoundExpression, _ target: ScalarType, _ kind: ConversionKind) {
        self.operand = operand; self.kind = kind; super.init(syntax, target)
    }
    package var target: ScalarType { type as! ScalarType }
}

package enum UnaryOperator: Sendable, Hashable { case negate, not }

/// Unary `-` (`ScriptOperators.negate`; a Byte operand was converted to Integer) or `Not` (`ScriptOperators.not`; Single and Double
/// operands were converted to Long).
package final class BoundUnary: BoundExpression {
    package let op: UnaryOperator
    package let operand: BoundExpression
    package init(_ syntax: ScriptNode, _ op: UnaryOperator, _ operand: BoundExpression) { self.op = op; self.operand = operand; super.init(syntax, operand.type) }
}

/// A binary operator with operands already converted as the Values contract requires: `add … modulo` → `ScriptOperators.arithmetic`,
/// `power` → `ScriptOperators.power`, `concatenate` (`&` and String `+`) → `ScriptOperators.concatenate`, comparisons →
/// `ScriptOperators.compare` (Boolean result), `and … imp` → `ScriptOperators.logical`. Both operands are always evaluated, left first
/// (§6.5).
package final class BoundBinary: BoundExpression {
    package let op: ScriptBinaryOperator
    package let left: BoundExpression
    package let right: BoundExpression
    package init(_ syntax: ScriptNode, _ op: ScriptBinaryOperator, _ left: BoundExpression, _ right: BoundExpression, _ type: BoundType) {
        self.op = op; self.left = left; self.right = right; super.init(syntax, type)
    }
}

/// `a Is b`: reference identity of two objects (or both `Nothing`).
package final class BoundIs: BoundExpression {
    package let left: BoundExpression
    package let right: BoundExpression
    package init(_ syntax: ScriptNode, _ left: BoundExpression, _ right: BoundExpression) { self.left = left; self.right = right; super.init(syntax, ScalarType.boolean) }
}

/// A pure built-in (§11) with exactly the arguments `Builtins.evaluate` expects (converted, defaults filled).
package final class BoundBuiltinCall: BoundExpression {
    package let function: BuiltinFunction
    package let arguments: [BoundExpression]
    package init(_ syntax: ScriptNode, _ function: BuiltinFunction, _ arguments: [BoundExpression], _ type: BoundType) {
        self.function = function; self.arguments = arguments; super.init(syntax, type)
    }
}

/// Built-ins that are not pure (§11): they need the instance, the execution or the host.
package enum Intrinsic: Sendable, Hashable {
    /// `Rnd` → Single (§11.5).
    case rnd
    /// `Randomize [seed]`: argument 0 is a Long (already converted with `CLng`) or absent (instance seed).
    case randomize
    /// `LBound(a[, d])`, `UBound(a[, d])` → Long: argument 0 is an array reference, argument 1 a Long or absent (1).
    case lBound, uBound
    /// `LoadCharacter(id)`, `HostCharacter(name)` → Character; `BoundIntrinsicCall.name` is the constant.
    case loadCharacter, hostCharacter
    /// `HostObject(name)` → the target's interface type (`BoundIntrinsicCall.interface`).
    case hostObject
    /// `LoadResource(id)` → Resource; `LoadResString(id)` → String (§10.3).
    case loadResource, loadResString
    /// `Err.Number` → Long, `Err.Description`, `Err.Source` → String (§12.2).
    case errNumber, errDescription, errSource
    /// `Err.Raise number[, source[, description]]`: Long, String, String (absent when not written).
    case errRaise
    /// `Err.Clear`.
    case errClear
}

/// A non-pure built-in. Arguments are converted; an absent optional argument is nil.
package final class BoundIntrinsicCall: BoundExpression {
    package let intrinsic: Intrinsic
    package let arguments: [BoundExpression?]
    /// The constant id or binding name of `LoadCharacter`, `HostCharacter`, `HostObject`, `LoadResource`, `LoadResString`.
    package internal(set) var name: String?
    /// The interface the target of `HostObject` declares (checked against the binding at `createInstance`).
    package internal(set) var interface: String?
    package init(_ syntax: ScriptNode, _ intrinsic: Intrinsic, _ arguments: [BoundExpression?], _ type: BoundType, name: String? = nil, interface: String? = nil) {
        self.intrinsic = intrinsic; self.arguments = arguments; self.name = name; self.interface = interface; super.init(syntax, type)
    }
}

package enum ArgumentKind: Sendable, Hashable {
    /// `ByVal`: `BoundArgument.value` converted to the parameter type, copied into a new frame slot.
    case value
    /// `ByRef` with an assignable argument of exactly the parameter type: `BoundArgument.value` is a `BoundReference` whose location the
    /// parameter refers to (indexes evaluated once at the call; an element or a field of an element locks its array until the call
    /// returns).
    case reference
    /// `ByRef` with another argument (expression, constant, parenthesized, property, `With` object member): a temporary initialized with
    /// `BoundArgument.value` (converted), counted as a storage cell (decision B.6).
    case temporary
    /// An array parameter: `BoundArgument.value` is a reference to an array of exactly the element type.
    case array
    /// An omitted `Optional` argument: `BoundArgument.defaultValue` (nil for an object parameter: `Nothing`); a `ByRef` parameter
    /// receives a temporary holding it.
    case `default`
}

package struct BoundArgument {
    package let kind: ArgumentKind
    package let value: BoundExpression?
    package let defaultValue: ScriptValue?
    package init(_ kind: ArgumentKind, _ value: BoundExpression?, _ defaultValue: ScriptValue? = nil) { self.kind = kind; self.value = value; self.defaultValue = defaultValue }
}

/// A call of a script procedure (§7.3): one argument per parameter, in parameter order (named arguments are already placed). The
/// arguments are evaluated left to right in source order (§6.8): `evaluationOrder` lists parameter indexes in the order their arguments
/// were written; omitted ones follow.
package final class BoundProcedureCall: BoundExpression {
    package let procedure: ProcedureSymbol
    package let arguments: [BoundArgument]
    package let evaluationOrder: [Int]
    package init(_ syntax: ScriptNode, _ procedure: ProcedureSymbol, _ arguments: [BoundArgument], _ order: [Int]) {
        self.procedure = procedure; self.arguments = arguments; evaluationOrder = order
        super.init(syntax, procedure.isFunction ? procedure.returnType : VoidType.instance)
    }
}

/// A method or function call on a character or host object (§8.3, §10.2). `target` is evaluated first (error 91 for `Nothing`), then
/// the arguments in `evaluationOrder`. `arguments` has one entry per member parameter in parameter order, converted to the parameter
/// type; nil for an omitted optional parameter without default (passed as absent).
package final class BoundMemberCall: BoundExpression {
    package let target: BoundExpression
    package let member: ObjectMember
    package let arguments: [BoundExpression?]
    package let evaluationOrder: [Int]
    package init(_ syntax: ScriptNode, _ target: BoundExpression, _ member: ObjectMember, _ arguments: [BoundExpression?], _ order: [Int]) {
        self.target = target; self.member = member; self.arguments = arguments; evaluationOrder = order
        super.init(syntax, member.valueType ?? VoidType.instance)
    }
}

/// A property read of a character, resource or host object (synchronous; no lease, §9.4).
package final class BoundPropertyRead: BoundExpression {
    package let target: BoundExpression
    package let member: ObjectMember
    package init(_ syntax: ScriptNode, _ target: BoundExpression, _ member: ObjectMember) {
        self.target = target; self.member = member; super.init(syntax, member.valueType ?? ErrorType.instance)
    }
}

/// An access to a member of an interface without description (§10.2): accepted with `unchecked-member`, never executable.
package final class BoundUnchecked: BoundExpression {
    package init(_ syntax: ScriptNode) { super.init(syntax, UncheckedType.instance) }
}

/// An expression after a reported error.
package final class BoundError: BoundExpression {
    package init(_ syntax: ScriptNode) { super.init(syntax, ErrorType.instance) }
}

// ─────────────────────────────────────────── references ───────────────────────────────────────────

/// A storage designator (§7.4 "Representation"): read as a value in value positions, used as a location for assignment targets, `ByRef`
/// arguments, `With` holders, `ReDim`/`Erase` and captures.
package class BoundReference: BoundExpression {
    /// The variable whose storage contains the location (the `Parallel` storage unit, §9.4); nil for a `With` holder.
    package var root: VariableSymbol? { fatalError("abstract") }
}

/// A variable, parameter or function result. A reference parameter's slot holds a reference that is followed.
package final class BoundVariableReference: BoundReference {
    package let variable: VariableSymbol
    package init(_ syntax: ScriptNode, _ variable: VariableSymbol) { self.variable = variable; super.init(syntax, variable.type) }
    package override var root: VariableSymbol? { variable }
}

/// `a(i, …)`: indexes are Long expressions, one per dimension (error 9 for a wrong count at run time for dynamic arrays).
package final class BoundElementReference: BoundReference {
    package let array: BoundReference
    package let indexes: [BoundExpression]
    package init(_ syntax: ScriptNode, _ array: BoundReference, _ indexes: [BoundExpression]) {
        self.array = array; self.indexes = indexes; super.init(syntax, (array.type as? ArrayType)?.element ?? ErrorType.instance)
    }
    package override var root: VariableSymbol? { array.root }
}

/// `p.Field`: a field of a record designator (a location), or of a record value such as a function result (then only readable).
package final class BoundFieldReference: BoundReference {
    package let record: BoundExpression
    package let field: RecordField
    package init(_ syntax: ScriptNode, _ record: BoundExpression, _ field: RecordField) { self.record = record; self.field = field; super.init(syntax, field.type) }
    package override var root: VariableSymbol? { (record as? BoundReference)?.root }
}

/// The value or reference held by an enclosing `With` (`BoundWith.slot`).
package final class BoundWithReference: BoundReference {
    package let with: BoundWith
    package init(_ syntax: ScriptNode, _ with: BoundWith, _ type: BoundType) { self.with = with; super.init(syntax, type) }
    package var slot: Int { with.slot }
    /// The root of the `With` expression when it is a designator (also for an object variable: its lease unit).
    package override var root: VariableSymbol? { (with.target as? BoundReference)?.root }
}
