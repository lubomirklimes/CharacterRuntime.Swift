// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Node kinds of the concrete tree, one per production of CharacterScript.md §15 (§16.1). `name` is the `kind` value of the canonical form.
public enum ScriptSyntaxKind: String, Sendable, Hashable {
    case script = "Script", versionDirective = "VersionDirective", optionExplicitStatement = "OptionExplicitStatement"
    case constStatement = "ConstStatement", constant = "Constant", dimStatement = "DimStatement", staticStatement = "StaticStatement"
    case variable = "Variable", arrayBound = "ArrayBound", eventDeclaration = "EventDeclaration", typeDeclaration = "TypeDeclaration"
    case field = "Field", subProcedure = "SubProcedure", functionProcedure = "FunctionProcedure", parameter = "Parameter"
    case reDimStatement = "ReDimStatement", reDimItem = "ReDimItem", eraseStatement = "EraseStatement"
    case assignmentStatement = "AssignmentStatement", setStatement = "SetStatement", callStatement = "CallStatement", argument = "Argument"
    case exitStatement = "ExitStatement", onErrorStatement = "OnErrorStatement", resumeStatement = "ResumeStatement"
    case raiseEventStatement = "RaiseEventStatement", sleepStatement = "SleepStatement", waitForStatement = "WaitForStatement"
    case unloadStatement = "UnloadStatement", doEventsStatement = "DoEventsStatement", endStatement = "EndStatement", label = "Label"
    case singleLineIf = "SingleLineIf", ifBlock = "IfBlock", elseIfClause = "ElseIfClause", elseClause = "ElseClause"
    case selectBlock = "SelectBlock", caseClause = "CaseClause", caseElseClause = "CaseElseClause", caseValue = "CaseValue"
    case caseRange = "CaseRange", caseIs = "CaseIs", forBlock = "ForBlock", doBlock = "DoBlock", loopCondition = "LoopCondition"
    case whileBlock = "WhileBlock", withBlock = "WithBlock", parallelBlock = "ParallelBlock", branchClause = "BranchClause"
    case literalExpression = "LiteralExpression", nameExpression = "NameExpression", memberAccess = "MemberAccess"
    case invocationExpression = "InvocationExpression", unaryExpression = "UnaryExpression", binaryExpression = "BinaryExpression"
    case parenthesizedExpression = "ParenthesizedExpression", invalidStatement = "InvalidStatement"

    public var name: String { rawValue }
}

/// A node of the concrete syntax tree (CharacterScript.md §16.1). `elements` holds every token and child node in source order, so the
/// tree reproduces the source exactly; the typed properties of each node kind give the parts. `statementId` is the statement id
/// (pre-order index, §16.1) for statement and clause nodes inside procedures, otherwise −1.
public class ScriptNode: ScriptSyntaxElement {
    /// Tokens and child nodes in source order.
    public let elements: [ScriptSyntaxElement]
    public internal(set) weak var parent: ScriptNode?
    /// The statement id (§16.1), or −1 when the node is not a statement or clause inside a procedure.
    public internal(set) var statementId = -1

    init(_ elements: [ScriptSyntaxElement]) {
        self.elements = elements
        super.init()
        for e in elements { if let n = e as? ScriptNode { n.parent = self } }
    }

    public var kind: ScriptSyntaxKind { fatalError("abstract") }
    /// True for the kinds that receive statement ids inside procedures: statements, block statements and the clauses `ElseIf`, `Else`,
    /// `Case`, `Case Else` and `Branch`.
    public var isStatement: Bool { false }
    public var childNodes: [ScriptNode] { elements.compactMap { $0 as? ScriptNode } }

    override var firstToken: ScriptToken? { for e in elements { if let t = e.firstToken { return t } }; return nil }
    override var lastToken: ScriptToken? { for e in elements.reversed() { if let t = e.lastToken { return t } }; return nil }

    public override var span: SourceSpan {
        guard let first = firstToken else { return .origin }
        let last = significantLast() ?? first
        return first.source.span(first.offset, max(first.offset, last.end))
    }
    public override var fullSpan: SourceSpan {
        guard let first = firstToken, let last = lastToken else { return .origin }
        return first.source.span(first.fullSpan.start, last.end)
    }

    /// The last token that is not a line end (spans of statements and blocks end before their final line end).
    func significantLast() -> ScriptToken? {
        for e in elements.reversed() {
            if let t = e as? ScriptToken {
                if t.kind != .newLine && t.kind != .endOfFile { return t }
            } else if let n = e as? ScriptNode, let t = n.significantLast() { return t }
        }
        return nil
    }

    /// All tokens of the subtree in source order.
    public func tokens() -> [ScriptToken] { var result: [ScriptToken] = []; collectTokens(&result); return result }
    func collectTokens(_ result: inout [ScriptToken]) {
        for e in elements { if let t = e as? ScriptToken { result.append(t) } else if let n = e as? ScriptNode { n.collectTokens(&result) } }
    }

    /// All nodes of the subtree in pre-order (this node first).
    public func descendantsAndSelf() -> [ScriptNode] { var result: [ScriptNode] = []; collectNodes(&result); return result }
    func collectNodes(_ result: inout [ScriptNode]) {
        result.append(self)
        for e in elements { if let n = e as? ScriptNode { n.collectNodes(&result) } }
    }

    public override func write(to text: inout String) { for e in elements { e.write(to: &text) } }

    /// The members of the canonical form other than `kind`, `line`, `column` and `id`.
    func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {}
}

/// Base of statement nodes (§15.3) and of the module-level declarations that share their productions.
public class ScriptStatement: ScriptNode {
    public override var isStatement: Bool { true }
}

/// Base of expression nodes (§15.4).
public class ScriptExpression: ScriptNode {
    /// Depth of the expression tree below and including this node (§17 expression limits).
    var treeDepth = 1
    /// Expression nodes of the subtree (§17 expression limits).
    var treeNodes = 1
}

private typealias Canon = ScriptCanonicalForm

// ───────────────────────────────── module ─────────────────────────────────

/// The whole script (§15.2).
public final class ScriptRoot: ScriptNode {
    /// The version line; nil only in a tree with a `missing-version` diagnostic.
    public let version: VersionDirective?
    /// Module lines: declarations, procedures and (in a tree with errors) invalid statements.
    public let members: [ScriptNode]
    init(_ e: [ScriptSyntaxElement], _ version: VersionDirective?, _ members: [ScriptNode]) { self.version = version; self.members = members; super.init(e) }
    public override var kind: ScriptSyntaxKind { .script }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["version"] = Canon.node(version); m["members"] = Canon.nodes(members) }
}

/// `Version major.minor` (§3.1, decision B.4).
public final class VersionDirective: ScriptNode {
    public let major: Int
    public let minor: Int
    init(_ e: [ScriptSyntaxElement], _ major: Int, _ minor: Int) { self.major = major; self.minor = minor; super.init(e) }
    public override var kind: ScriptSyntaxKind { .versionDirective }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["major"] = .int(Int64(major)); m["minor"] = .int(Int64(minor)) }
}

/// `Option Explicit` (no effect: declarations are always required).
public final class OptionExplicitStatement: ScriptStatement {
    public override var kind: ScriptSyntaxKind { .optionExplicitStatement }
    public override var isStatement: Bool { false }
}

/// `Const` with one or more items (module or procedure).
public final class ConstStatement: ScriptStatement {
    public let constants: [ConstantDeclarator]
    init(_ e: [ScriptSyntaxElement], _ constants: [ConstantDeclarator]) { self.constants = constants; super.init(e) }
    public override var kind: ScriptSyntaxKind { .constStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["constants"] = Canon.nodes(constants) }
}

/// `Name [As Type] = expression` of a `Const`.
public final class ConstantDeclarator: ScriptNode {
    public let name: ScriptToken
    /// The type token, or nil when `As` is missing (`missing-type`).
    public let typeName: ScriptToken?
    public let value: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ name: ScriptToken, _ type: ScriptToken?, _ value: ScriptExpression) {
        self.name = name; self.typeName = type; self.value = value; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .constant }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["name"] = .string(name.text); m["type"] = Canon.name(typeName); m["value"] = Canon.node(value) }
}

/// `Dim [WithEvents] var, …` (module or procedure).
public final class DimStatement: ScriptStatement {
    public let withEvents: Bool
    public let variables: [VariableDeclarator]
    init(_ e: [ScriptSyntaxElement], _ withEvents: Bool, _ variables: [VariableDeclarator]) { self.withEvents = withEvents; self.variables = variables; super.init(e) }
    public override var kind: ScriptSyntaxKind { .dimStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["withEvents"] = .bool(withEvents); m["variables"] = Canon.nodes(variables) }
}

/// `Static var, …` (procedure).
public final class StaticStatement: ScriptStatement {
    public let variables: [VariableDeclarator]
    init(_ e: [ScriptSyntaxElement], _ variables: [VariableDeclarator]) { self.variables = variables; super.init(e) }
    public override var kind: ScriptSyntaxKind { .staticStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["variables"] = Canon.nodes(variables) }
}

/// `name[(bounds)] [As Type]`: `bounds` is nil for a scalar, empty for a dynamic array (`()`), else the dimensions of a fixed-size array.
public final class VariableDeclarator: ScriptNode {
    public let name: ScriptToken
    public let bounds: [ArrayBound]?
    public let typeName: ScriptToken?
    init(_ e: [ScriptSyntaxElement], _ name: ScriptToken, _ bounds: [ArrayBound]?, _ type: ScriptToken?) {
        self.name = name; self.bounds = bounds; self.typeName = type; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .variable }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["name"] = .string(name.text); m["bounds"] = Canon.bounds(bounds); m["type"] = Canon.name(typeName) }
}

/// One dimension `[lower To] upper`.
public final class ArrayBound: ScriptNode {
    public let lower: ScriptExpression?
    public let upper: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ lower: ScriptExpression?, _ upper: ScriptExpression) { self.lower = lower; self.upper = upper; super.init(e) }
    public override var kind: ScriptSyntaxKind { .arrayBound }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["lower"] = Canon.node(lower); m["upper"] = Canon.node(upper) }
}

/// `Event Name[(params)]` (§9.5).
public final class EventDeclaration: ScriptStatement {
    public let name: ScriptToken
    public let parameters: [ParameterDeclaration]
    init(_ e: [ScriptSyntaxElement], _ name: ScriptToken, _ parameters: [ParameterDeclaration]) { self.name = name; self.parameters = parameters; super.init(e) }
    public override var kind: ScriptSyntaxKind { .eventDeclaration }
    public override var isStatement: Bool { false }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["name"] = .string(name.text); m["parameters"] = Canon.nodes(parameters) }
}

/// `[Private] Type Name … End Type` (§5.3).
public final class TypeDeclaration: ScriptStatement {
    public let isPrivate: Bool
    public let name: ScriptToken
    public let fields: [FieldDeclarator]
    init(_ e: [ScriptSyntaxElement], _ isPrivate: Bool, _ name: ScriptToken, _ fields: [FieldDeclarator]) {
        self.isPrivate = isPrivate; self.name = name; self.fields = fields; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .typeDeclaration }
    public override var isStatement: Bool { false }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["private"] = .bool(isPrivate); m["name"] = .string(name.text); m["fields"] = Canon.nodes(fields) }
}

/// A record field `name[(bounds)] [As Type]`.
public final class FieldDeclarator: ScriptNode {
    public let name: ScriptToken
    public let bounds: [ArrayBound]?
    public let typeName: ScriptToken?
    init(_ e: [ScriptSyntaxElement], _ name: ScriptToken, _ bounds: [ArrayBound]?, _ type: ScriptToken?) {
        self.name = name; self.bounds = bounds; self.typeName = type; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .field }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["name"] = .string(name.text); m["bounds"] = Canon.bounds(bounds); m["type"] = Canon.name(typeName) }
}

/// Base of `Sub` and `Function` procedures (§7.3).
public class ProcedureDeclaration: ScriptStatement {
    /// The `Public` or `Private` keyword, or nil.
    public let access: ScriptToken?
    public let name: ScriptToken
    public let parameters: [ParameterDeclaration]
    /// Statements and labels.
    public let body: [ScriptNode]
    init(_ e: [ScriptSyntaxElement], _ access: ScriptToken?, _ name: ScriptToken, _ parameters: [ParameterDeclaration], _ body: [ScriptNode]) {
        self.access = access; self.name = name; self.parameters = parameters; self.body = body; super.init(e)
    }
    public override var isStatement: Bool { false }
    public var isPublic: Bool { access?.kind == .public }
}

public final class SubProcedure: ProcedureDeclaration {
    public override var kind: ScriptSyntaxKind { .subProcedure }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["access"] = Canon.name(access); m["name"] = .string(name.text); m["parameters"] = Canon.nodes(parameters); m["body"] = Canon.nodes(body)
    }
}

public final class FunctionProcedure: ProcedureDeclaration {
    public let returnType: ScriptToken?
    init(_ e: [ScriptSyntaxElement], _ access: ScriptToken?, _ name: ScriptToken, _ parameters: [ParameterDeclaration], _ returnType: ScriptToken?, _ body: [ScriptNode]) {
        self.returnType = returnType; super.init(e, access, name, parameters, body)
    }
    public override var kind: ScriptSyntaxKind { .functionProcedure }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["access"] = Canon.name(access); m["name"] = .string(name.text); m["parameters"] = Canon.nodes(parameters)
        m["returnType"] = Canon.name(returnType); m["body"] = Canon.nodes(body)
    }
}

/// `[Optional] [ByVal|ByRef] name[()] [As Type] [= default]`.
public final class ParameterDeclaration: ScriptNode {
    public let isOptional: Bool
    /// The `ByVal` or `ByRef` keyword, or nil (ByRef by default, §7.4).
    public let passing: ScriptToken?
    public let name: ScriptToken
    public let isArray: Bool
    public let typeName: ScriptToken?
    public let defaultValue: ScriptExpression?
    init(_ e: [ScriptSyntaxElement], _ optional: Bool, _ passing: ScriptToken?, _ name: ScriptToken, _ isArray: Bool, _ type: ScriptToken?, _ defaultValue: ScriptExpression?) {
        isOptional = optional; self.passing = passing; self.name = name; self.isArray = isArray; typeName = type; self.defaultValue = defaultValue
        super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .parameter }
    public var isByVal: Bool { passing?.kind == .byVal }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["optional"] = .bool(isOptional); m["passing"] = Canon.name(passing); m["name"] = .string(name.text); m["array"] = .bool(isArray)
        m["type"] = Canon.name(typeName); m["default"] = Canon.node(defaultValue)
    }
}

// ───────────────────────────────── statements ─────────────────────────────────

/// `ReDim [Preserve] item, …`.
public final class ReDimStatement: ScriptStatement {
    public let preserve: Bool
    public let items: [ReDimItem]
    init(_ e: [ScriptSyntaxElement], _ preserve: Bool, _ items: [ReDimItem]) { self.preserve = preserve; self.items = items; super.init(e) }
    public override var kind: ScriptSyntaxKind { .reDimStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["preserve"] = .bool(preserve); m["items"] = Canon.nodes(items) }
}

/// `target(bounds) [As Type]` of a `ReDim`.
public final class ReDimItem: ScriptNode {
    public let target: ScriptExpression
    public let bounds: [ArrayBound]
    public let typeName: ScriptToken?
    init(_ e: [ScriptSyntaxElement], _ target: ScriptExpression, _ bounds: [ArrayBound], _ type: ScriptToken?) {
        self.target = target; self.bounds = bounds; self.typeName = type; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .reDimItem }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["target"] = Canon.node(target); m["bounds"] = Canon.nodes(bounds); m["type"] = Canon.name(typeName) }
}

public final class EraseStatement: ScriptStatement {
    public let targets: [ScriptExpression]
    init(_ e: [ScriptSyntaxElement], _ targets: [ScriptExpression]) { self.targets = targets; super.init(e) }
    public override var kind: ScriptSyntaxKind { .eraseStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["targets"] = Canon.nodes(targets) }
}

/// `[Let] target = value`.
public final class AssignmentStatement: ScriptStatement {
    public let hasLet: Bool
    public let target: ScriptExpression
    public let value: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ hasLet: Bool, _ target: ScriptExpression, _ value: ScriptExpression) {
        self.hasLet = hasLet; self.target = target; self.value = value; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .assignmentStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["let"] = .bool(hasLet); m["target"] = Canon.node(target); m["value"] = Canon.node(value) }
}

/// `Set target = value`.
public final class SetStatement: ScriptStatement {
    public let target: ScriptExpression
    public let value: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ target: ScriptExpression, _ value: ScriptExpression) { self.target = target; self.value = value; super.init(e) }
    public override var kind: ScriptSyntaxKind { .setStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["target"] = Canon.node(target); m["value"] = Canon.node(value) }
}

/// A call statement (§7.3, §15.5 rules 2 and 4): `Name args` or `Call Name(args)`. An argument written as a parenthesized expression is
/// a `ParenthesizedExpression` (it passes a temporary, §7.4).
public final class CallStatement: ScriptStatement {
    public let hasCall: Bool
    public let callee: ScriptExpression
    public let arguments: [ArgumentNode]
    init(_ e: [ScriptSyntaxElement], _ hasCall: Bool, _ callee: ScriptExpression, _ arguments: [ArgumentNode]) {
        self.hasCall = hasCall; self.callee = callee; self.arguments = arguments; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .callStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["call"] = .bool(hasCall); m["callee"] = Canon.node(callee); m["arguments"] = Canon.nodes(arguments) }
}

/// `[Name :=] value`.
public final class ArgumentNode: ScriptNode {
    public let name: ScriptToken?
    public let value: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ name: ScriptToken?, _ value: ScriptExpression) { self.name = name; self.value = value; super.init(e) }
    public override var kind: ScriptSyntaxKind { .argument }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["name"] = Canon.text(name); m["value"] = Canon.node(value) }
}

/// `Exit Do|For|Sub|Function`.
public final class ExitStatement: ScriptStatement {
    public let target: ScriptToken
    init(_ e: [ScriptSyntaxElement], _ target: ScriptToken) { self.target = target; super.init(e) }
    public override var kind: ScriptSyntaxKind { .exitStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["target"] = .string(target.canonicalText) }
}

/// The forms of `On Error` (§12.2).
public enum OnErrorMode: String, Sendable, Hashable { case goTo = "GoTo", disable = "Disable", resumeNext = "ResumeNext" }

public final class OnErrorStatement: ScriptStatement {
    public let mode: OnErrorMode
    public let label: ScriptToken?
    init(_ e: [ScriptSyntaxElement], _ mode: OnErrorMode, _ label: ScriptToken?) { self.mode = mode; self.label = label; super.init(e) }
    public override var kind: ScriptSyntaxKind { .onErrorStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["mode"] = .string(mode.rawValue); m["label"] = Canon.text(label) }
}

/// `Resume Next` (`label` nil) or `Resume label`.
public final class ResumeStatement: ScriptStatement {
    public let label: ScriptToken?
    init(_ e: [ScriptSyntaxElement], _ label: ScriptToken?) { self.label = label; super.init(e) }
    public override var kind: ScriptSyntaxKind { .resumeStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["label"] = Canon.text(label) }
}

public final class RaiseEventStatement: ScriptStatement {
    public let name: ScriptToken
    public let arguments: [ArgumentNode]
    init(_ e: [ScriptSyntaxElement], _ name: ScriptToken, _ arguments: [ArgumentNode]) { self.name = name; self.arguments = arguments; super.init(e) }
    public override var kind: ScriptSyntaxKind { .raiseEventStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["name"] = .string(name.text); m["arguments"] = Canon.nodes(arguments) }
}

public final class SleepStatement: ScriptStatement {
    public let duration: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ duration: ScriptExpression) { self.duration = duration; super.init(e) }
    public override var kind: ScriptSyntaxKind { .sleepStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["duration"] = Canon.node(duration) }
}

/// `Wait For object.Event[(captures)]` (§9.5).
public final class WaitForStatement: ScriptStatement {
    public let source: ScriptToken
    public let eventName: ScriptToken
    public let captures: [ScriptToken]
    init(_ e: [ScriptSyntaxElement], _ source: ScriptToken, _ eventName: ScriptToken, _ captures: [ScriptToken]) {
        self.source = source; self.eventName = eventName; self.captures = captures; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .waitForStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["object"] = .string(source.text); m["event"] = .string(eventName.text); m["captures"] = .list(captures.map { .string($0.text) })
    }
}

public final class UnloadStatement: ScriptStatement {
    public let target: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ target: ScriptExpression) { self.target = target; super.init(e) }
    public override var kind: ScriptSyntaxKind { .unloadStatement }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["target"] = Canon.node(target) }
}

public final class DoEventsStatement: ScriptStatement {
    public override var kind: ScriptSyntaxKind { .doEventsStatement }
}

/// `End` alone: ends the instance (§9.7).
public final class EndStatement: ScriptStatement {
    public override var kind: ScriptSyntaxKind { .endStatement }
}

/// A label line `name:` (§4.2); not a statement.
public final class LabelNode: ScriptNode {
    public let name: ScriptToken
    init(_ e: [ScriptSyntaxElement], _ name: ScriptToken) { self.name = name; super.init(e) }
    public override var kind: ScriptSyntaxKind { .label }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["name"] = .string(name.text) }
}

/// A single-line `If c Then stmts [Else stmts]` (§15.5 rule 6).
public final class SingleLineIfStatement: ScriptStatement {
    public let condition: ScriptExpression
    public let thenStatements: [ScriptStatement]
    public let elseStatements: [ScriptStatement]?
    init(_ e: [ScriptSyntaxElement], _ condition: ScriptExpression, _ thenStatements: [ScriptStatement], _ elseStatements: [ScriptStatement]?) {
        self.condition = condition; self.thenStatements = thenStatements; self.elseStatements = elseStatements; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .singleLineIf }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["condition"] = Canon.node(condition); m["then"] = Canon.nodes(thenStatements); m["else"] = elseStatements.map { Canon.nodes($0) } ?? .null
    }
}

/// Base of block statements, whose body is a list of statements and labels.
public class BlockStatement: ScriptStatement {
    public let body: [ScriptNode]
    init(_ e: [ScriptSyntaxElement], body: [ScriptNode]) { self.body = body; super.init(e) }
}

/// Base of the clauses that carry statement ids (`ElseIf`, `Else`, `Case`, `Case Else`, `Branch`).
public class ScriptClause: ScriptNode {
    public let body: [ScriptNode]
    init(_ e: [ScriptSyntaxElement], body: [ScriptNode]) { self.body = body; super.init(e) }
    public override var isStatement: Bool { true }
}

public final class IfBlock: BlockStatement {
    public let condition: ScriptExpression
    public let elseIfs: [ElseIfClause]
    public let elseClause: ElseClause?
    init(_ e: [ScriptSyntaxElement], _ condition: ScriptExpression, _ body: [ScriptNode], _ elseIfs: [ElseIfClause], _ elseClause: ElseClause?) {
        self.condition = condition; self.elseIfs = elseIfs; self.elseClause = elseClause; super.init(e, body: body)
    }
    public override var kind: ScriptSyntaxKind { .ifBlock }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["condition"] = Canon.node(condition); m["body"] = Canon.nodes(body); m["elseIfs"] = Canon.nodes(elseIfs); m["else"] = Canon.node(elseClause)
    }
}

public final class ElseIfClause: ScriptClause {
    public let condition: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ condition: ScriptExpression, _ body: [ScriptNode]) { self.condition = condition; super.init(e, body: body) }
    public override var kind: ScriptSyntaxKind { .elseIfClause }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["condition"] = Canon.node(condition); m["body"] = Canon.nodes(body) }
}

public final class ElseClause: ScriptClause {
    public override var kind: ScriptSyntaxKind { .elseClause }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["body"] = Canon.nodes(body) }
}

public final class SelectBlock: BlockStatement {
    public let selector: ScriptExpression
    public let cases: [CaseClause]
    public let elseClause: CaseElseClause?
    init(_ e: [ScriptSyntaxElement], _ selector: ScriptExpression, _ cases: [CaseClause], _ elseClause: CaseElseClause?) {
        self.selector = selector; self.cases = cases; self.elseClause = elseClause; super.init(e, body: [])
    }
    public override var kind: ScriptSyntaxKind { .selectBlock }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["expression"] = Canon.node(selector); m["cases"] = Canon.nodes(cases); m["else"] = Canon.node(elseClause)
    }
}

public final class CaseClause: ScriptClause {
    /// `CaseValueItem`, `CaseRangeItem` and `CaseIsItem` nodes.
    public let items: [ScriptNode]
    init(_ e: [ScriptSyntaxElement], _ items: [ScriptNode], _ body: [ScriptNode]) { self.items = items; super.init(e, body: body) }
    public override var kind: ScriptSyntaxKind { .caseClause }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["items"] = Canon.nodes(items); m["body"] = Canon.nodes(body) }
}

public final class CaseElseClause: ScriptClause {
    public override var kind: ScriptSyntaxKind { .caseElseClause }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["body"] = Canon.nodes(body) }
}

public final class CaseValueItem: ScriptNode {
    public let value: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ value: ScriptExpression) { self.value = value; super.init(e) }
    public override var kind: ScriptSyntaxKind { .caseValue }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["value"] = Canon.node(value) }
}

public final class CaseRangeItem: ScriptNode {
    public let lower: ScriptExpression
    public let upper: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ lower: ScriptExpression, _ upper: ScriptExpression) { self.lower = lower; self.upper = upper; super.init(e) }
    public override var kind: ScriptSyntaxKind { .caseRange }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["lower"] = Canon.node(lower); m["upper"] = Canon.node(upper) }
}

/// `Is op value` (op one of `= <> < > <= >=`, decision B.3).
public final class CaseIsItem: ScriptNode {
    public let operatorToken: ScriptToken
    public let value: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ op: ScriptToken, _ value: ScriptExpression) { operatorToken = op; self.value = value; super.init(e) }
    public override var kind: ScriptSyntaxKind { .caseIs }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["operator"] = .string(operatorToken.text); m["value"] = Canon.node(value) }
}

public final class ForBlock: BlockStatement {
    public let variable: ScriptToken
    public let start: ScriptExpression
    public let end: ScriptExpression
    public let step: ScriptExpression?
    public let nextVariable: ScriptToken?
    init(_ e: [ScriptSyntaxElement], _ variable: ScriptToken, _ start: ScriptExpression, _ end: ScriptExpression, _ step: ScriptExpression?, _ body: [ScriptNode], _ nextVariable: ScriptToken?) {
        self.variable = variable; self.start = start; self.end = end; self.step = step; self.nextVariable = nextVariable; super.init(e, body: body)
    }
    public override var kind: ScriptSyntaxKind { .forBlock }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["variable"] = .string(variable.text); m["start"] = Canon.node(start); m["end"] = Canon.node(end); m["step"] = Canon.node(step)
        m["body"] = Canon.nodes(body); m["next"] = Canon.text(nextVariable)
    }
}

/// `While c` or `Until c` after `Do` or `Loop`.
public final class LoopCondition: ScriptNode {
    public let isUntil: Bool
    public let condition: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ isUntil: Bool, _ condition: ScriptExpression) { self.isUntil = isUntil; self.condition = condition; super.init(e) }
    public override var kind: ScriptSyntaxKind { .loopCondition }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["until"] = .bool(isUntil); m["condition"] = Canon.node(condition) }
}

public final class DoBlock: BlockStatement {
    public let doCondition: LoopCondition?
    public let loopCondition: LoopCondition?
    init(_ e: [ScriptSyntaxElement], _ doCondition: LoopCondition?, _ body: [ScriptNode], _ loopCondition: LoopCondition?) {
        self.doCondition = doCondition; self.loopCondition = loopCondition; super.init(e, body: body)
    }
    public override var kind: ScriptSyntaxKind { .doBlock }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["doCondition"] = Canon.node(doCondition); m["body"] = Canon.nodes(body); m["loopCondition"] = Canon.node(loopCondition)
    }
}

public final class WhileBlock: BlockStatement {
    public let condition: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ condition: ScriptExpression, _ body: [ScriptNode]) { self.condition = condition; super.init(e, body: body) }
    public override var kind: ScriptSyntaxKind { .whileBlock }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["condition"] = Canon.node(condition); m["body"] = Canon.nodes(body) }
}

public final class WithBlock: BlockStatement {
    public let expression: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ expression: ScriptExpression, _ body: [ScriptNode]) { self.expression = expression; super.init(e, body: body) }
    public override var kind: ScriptSyntaxKind { .withBlock }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["expression"] = Canon.node(expression); m["body"] = Canon.nodes(body) }
}

/// `Parallel [Any]` … `End Parallel` (§9.4).
public final class ParallelBlock: BlockStatement {
    public let isAny: Bool
    public let branches: [BranchClause]
    init(_ e: [ScriptSyntaxElement], _ isAny: Bool, _ branches: [BranchClause]) { self.isAny = isAny; self.branches = branches; super.init(e, body: []) }
    public override var kind: ScriptSyntaxKind { .parallelBlock }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["any"] = .bool(isAny); m["branches"] = Canon.nodes(branches) }
}

public final class BranchClause: ScriptClause {
    public override var kind: ScriptSyntaxKind { .branchClause }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["body"] = Canon.nodes(body) }
}

/// Text the parser could not read (always with a parse diagnostic); keeps the tokens for round-tripping.
public final class InvalidStatement: ScriptStatement {
    public override var kind: ScriptSyntaxKind { .invalidStatement }
    public override var isStatement: Bool { false }
}

// ───────────────────────────────── expressions ─────────────────────────────────

/// A literal (§4.2): numeric, string, `True`, `False` or `Nothing`.
public final class LiteralExpression: ScriptExpression {
    public let token: ScriptToken
    init(_ e: [ScriptSyntaxElement], _ token: ScriptToken) { self.token = token; super.init(e) }
    public override var kind: ScriptSyntaxKind { .literalExpression }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        switch token.kind {
        case .stringLiteral: m["type"] = .string("String"); m["value"] = .string(token.stringValue ?? "")
        case .true, .false: m["type"] = .string("Boolean"); m["value"] = .bool(token.kind == .true)
        case .nothing: m["type"] = .string("Nothing"); m["value"] = .null
        default:
            guard let v = token.value else { m["type"] = .null; m["value"] = .null; return }
            m["type"] = .string(v.type.description)
            if let n = v.exactInteger { m["value"] = .int(n) } else { m["value"] = .string(token.text) }
        }
    }
}

/// A name (identifier, string-function name such as `Left$`, or the keyword `String` used as a function).
public final class NameExpression: ScriptExpression {
    public let name: ScriptToken
    init(_ e: [ScriptSyntaxElement], _ name: ScriptToken) { self.name = name; super.init(e) }
    public override var kind: ScriptSyntaxKind { .nameExpression }
    /// The name as written (a keyword in canonical spelling), with `$` for string-function names.
    public var identifier: String { name.canonicalText }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["name"] = .string(identifier) }
}

/// `target.Member`, or `.Member` inside `With` (`target` nil).
public final class MemberAccessExpression: ScriptExpression {
    public let target: ScriptExpression?
    public let member: ScriptToken
    init(_ e: [ScriptSyntaxElement], _ target: ScriptExpression?, _ member: ScriptToken) { self.target = target; self.member = member; super.init(e) }
    public override var kind: ScriptSyntaxKind { .memberAccess }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["target"] = Canon.node(target); m["member"] = .string(member.text) }
}

/// `target(args)`: a call, an array index or the index of an array field (§15.5 rule 3; the binder decides).
public final class InvocationExpression: ScriptExpression {
    public let target: ScriptExpression
    public let arguments: [ArgumentNode]
    init(_ e: [ScriptSyntaxElement], _ target: ScriptExpression, _ arguments: [ArgumentNode]) { self.target = target; self.arguments = arguments; super.init(e) }
    public override var kind: ScriptSyntaxKind { .invocationExpression }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["target"] = Canon.node(target); m["arguments"] = Canon.nodes(arguments) }
}

/// Unary `-` or `Not`.
public final class UnaryExpression: ScriptExpression {
    public let operatorToken: ScriptToken
    public let operand: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ op: ScriptToken, _ operand: ScriptExpression) { operatorToken = op; self.operand = operand; super.init(e) }
    public override var kind: ScriptSyntaxKind { .unaryExpression }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["operator"] = Canon.operatorText(operatorToken); m["operand"] = Canon.node(operand) }
}

public final class BinaryExpression: ScriptExpression {
    public let left: ScriptExpression
    public let operatorToken: ScriptToken
    public let right: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ left: ScriptExpression, _ op: ScriptToken, _ right: ScriptExpression) {
        self.left = left; operatorToken = op; self.right = right; super.init(e)
    }
    public override var kind: ScriptSyntaxKind { .binaryExpression }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) {
        m["operator"] = Canon.operatorText(operatorToken); m["left"] = Canon.node(left); m["right"] = Canon.node(right)
    }
}

public final class ParenthesizedExpression: ScriptExpression {
    public let expression: ScriptExpression
    init(_ e: [ScriptSyntaxElement], _ expression: ScriptExpression) { self.expression = expression; super.init(e) }
    public override var kind: ScriptSyntaxKind { .parenthesizedExpression }
    override func addCanonical(_ m: inout [String: ScriptCanonicalValue]) { m["expression"] = Canon.node(expression) }
}
