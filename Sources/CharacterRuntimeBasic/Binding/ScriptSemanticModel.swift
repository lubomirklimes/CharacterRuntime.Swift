// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The kind of a symbol of the semantic model (CharacterScript.md §16.7). The raw value is the spelling of §16.7.
public enum ScriptSymbolKind: String, Sendable, Hashable {
    case sub, function, parameter, local, `static`
    case moduleVariable = "module-variable"
    case constant, record, field, event, label
    /// A member of an object type without a value (character request and control methods, host subs, `Err.Raise`).
    case method
    /// A property of an object type (§8.3, §10.2, §10.3, `Err`).
    case property
    case builtinFunction = "builtin-function"
    case builtinSub = "builtin-sub"
    case builtinConstant = "builtin-constant"
    case builtinObject = "builtin-object"
    case builtinType = "builtin-type"
}

/// A parameter of a procedure, an event, a built-in function or a member: name, type name, passing (nil for built-ins and members, which
/// take values), optional, and the typed default of an optional parameter that has one.
public struct ScriptSymbolParameter: Sendable, Hashable {
    public let name: String
    /// The type name; nil when the declared type did not resolve.
    public let type: String?
    public let passing: ScriptParameterPassing?
    public let isOptional: Bool
    public let defaultValue: ScriptValue?

    public init(name: String, type: String?, passing: ScriptParameterPassing?, isOptional: Bool, defaultValue: ScriptValue?) {
        self.name = name; self.type = type; self.passing = passing; self.isOptional = isOptional; self.defaultValue = defaultValue
    }
}

/// A symbol of the semantic model (§16.7): a declaration of the script, a built-in name or a member of a type. Members that do not apply
/// to the symbol's kind are nil. Immutable; compared by identity.
public final class ScriptSymbol: Sendable, CustomStringConvertible {
    /// The declared spelling.
    public let name: String
    public let kind: ScriptSymbolKind
    /// The value type name (§16.6 type names, `T()` for arrays); for a function its result type; nil for subs, events, labels, records,
    /// methods without value and built-in objects and types.
    public let type: String?
    /// The procedure, record or type the symbol belongs to; nil at module level and for built-in names.
    public let container: String?
    /// The span of the declared name; nil for built-in names and members of object types.
    public let declaration: SourceSpan?
    /// Procedures: `Public` or `Private`.
    public let access: String?
    /// Procedures: an entry point (§3.2).
    public let isEntry: Bool?
    /// A handler (§9.5): the event kind it handles, `variable.Event`.
    public let handler: String?
    /// Procedures, events, built-in functions and methods: the parameters in order.
    public let parameters: [ScriptSymbolParameter]?
    /// Constants: the typed value (nil when its evaluation failed).
    public let value: ScriptValue?
    /// Module variables: declared `WithEvents`.
    public let isWithEvents: Bool?
    /// Fixed-size arrays: the constant bounds.
    public let bounds: [ScriptArrayBound]?
    /// Properties: writable.
    public let isWritable: Bool?
    /// Methods: a character request method (§8.3).
    public let isRequest: Bool?

    init(_ name: String, _ kind: ScriptSymbolKind, type: String? = nil, container: String? = nil, declaration: SourceSpan? = nil,
         access: String? = nil, isEntry: Bool? = nil, handler: String? = nil, parameters: [ScriptSymbolParameter]? = nil, value: ScriptValue? = nil,
         isWithEvents: Bool? = nil, bounds: [ScriptArrayBound]? = nil, isWritable: Bool? = nil, isRequest: Bool? = nil) {
        self.name = name; self.kind = kind; self.type = type; self.container = container; self.declaration = declaration
        self.access = access; self.isEntry = isEntry; self.handler = handler; self.parameters = parameters; self.value = value
        self.isWithEvents = isWithEvents; self.bounds = bounds; self.isWritable = isWritable; self.isRequest = isRequest
    }

    /// A one-line signature for display, for example `Function Twice(ByVal V As Long) As Long`; not normative.
    public var signature: String {
        var b = ""
        switch kind {
        case .sub, .builtinSub: b += "Sub "
        case .function, .builtinFunction: b += "Function "
        case .event: b += "Event "
        case .constant, .builtinConstant: b += "Const "
        case .property: b += "Property "
        case .record: b += "Type "
        default: break
        }
        if let container, kind == .method || kind == .property || kind == .field { b += container + "." }
        b += name
        if let parameters {
            b += "("
            for (i, p) in parameters.enumerated() {
                if i > 0 { b += ", " }
                if p.isOptional { b += "Optional " }
                if p.passing == .byVal { b += "ByVal " } else if p.passing == .byRef { b += "ByRef " }
                b += p.name
                if p.passing == .array { b += "()" }
                let type = p.type ?? "?"
                b += " As " + (p.passing == .array && type.hasSuffix("()") ? String(type.dropLast(2)) : type)
                if let d = p.defaultValue { b += " = " + ScriptSymbol.display(d) }
            }
            b += ")"
        }
        if let type { b += " As " + type }
        if let value { b += " = " + ScriptSymbol.display(value) }
        return b
    }

    public var description: String { signature }

    private static func display(_ v: ScriptValue) -> String {
        switch v.type {
        case .string: return "\"" + String((v.stringValue ?? "").flatMap { $0 == "\"" ? ["\"", "\""] : [$0] }) + "\""
        case .boolean: return v.booleanValue == true ? "True" : "False"
        default: return (try? ScriptConversions.explicit(v, .string))?.stringValue ?? v.description
        }
    }
}

/// Signature help at a position (§16.7 `signatureAt`): the called symbol and the 0-based index of the argument.
public struct ScriptSignatureHelp: Sendable {
    public let callee: ScriptSymbol
    public let argumentIndex: Int
}

/// The semantic model of a parsed tree (CharacterScript.md §16.7, `CharacterScript.analyze`): the symbols the binder declares and the
/// resolutions it makes, computed without running anything. Immutable and tied to its `tree` (one source snapshot); safe to query from any
/// thread any number of times. A tree with parse errors gives an incomplete model (`isComplete` false) with only the declarations and
/// resolutions of the lines that parsed.
public final class ScriptSemanticModel: @unchecked Sendable {
    struct ProcedureScope {
        let procedure: ScriptSymbol
        let start: Int
        let end: Int
        let locals: [ScriptSymbol]
    }

    /// An argument list of a call, `RaiseEvent` or call statement: the callee's identifier offset, the list's extent and its commas.
    private struct CallSite {
        let callee: Int
        let listStart: Int
        let listEnd: Int
        let commas: [Int]
    }

    /// The syntax tree, never mutated by the model.
    public let tree: ScriptSyntaxTree
    /// The diagnostics of `CharacterScript.validate` with the same environment.
    public let diagnostics: [ScriptDiagnostic]
    /// `symbols()`: the declared symbols in the order of their declared names in the text.
    public let symbols: [ScriptSymbol]

    private let byToken: [Int: ScriptSymbol]
    private let procedures: [ProcedureScope]
    private let moduleSymbols: [ScriptSymbol]
    private let memberLists: [String: [ScriptSymbol]]
    /// Identifier tokens (start, end) in text order.
    private let identifiers: [(start: Int, end: Int)]
    private let calls: [CallSite]
    private let lineStarts: [Int]
    private let length: Int

    init(tree: ScriptSyntaxTree, diagnostics: [ScriptDiagnostic], symbols: [ScriptSymbol], moduleSymbols: [ScriptSymbol], procedures: [ProcedureScope],
         byToken: [Int: ScriptSymbol], members: [String: [ScriptSymbol]]) {
        self.tree = tree; self.diagnostics = diagnostics; self.symbols = symbols; self.moduleSymbols = moduleSymbols
        self.procedures = procedures; self.byToken = byToken; memberLists = members
        identifiers = tree.root.tokens()
            .filter { $0.kind == .identifier || $0.kind == .stringFunctionName || byToken[$0.offset] != nil }
            .map { ($0.offset, $0.offset + $0.length) }
        calls = ScriptSemanticModel.callSites(tree.root)
        let units = tree.source.units
        var starts = [0]
        for (i, u) in units.enumerated() where u == 0x0A { starts.append(i + 1) }
        lineStarts = starts
        length = units.count
    }

    /// The tree has no parse errors (§16.7 *Completeness*).
    public var isComplete: Bool { !tree.hasErrors }

    /// `builtins()`: the built-in names (§11, §12.2, §6.1), the same for every script.
    public static var builtins: [ScriptSymbol] { SemanticCatalog.builtins }

    /// The 0-based UTF-16 offset of a 1-based line and column (§4.1: LF and CR LF end lines), clamped to the text.
    public func offset(line: Int, column: Int) -> Int {
        let start = line < 1 ? 0 : line > lineStarts.count ? length : lineStarts[line - 1]
        return min(max(start + column - 1, 0), length)
    }

    /// `scopeAt(p)`: the procedure whose declaration contains the offset, or nil for the module.
    public func scope(at offset: Int) -> ScriptSymbol? { procedure(at: offset)?.procedure }

    private func procedure(at offset: Int) -> ProcedureScope? { procedures.first { $0.start <= offset && offset <= $0.end } }

    /// `visibleAt(p)`: the declared symbols a name at the offset can denote — the procedure's parameters, locals, `Static` locals,
    /// constants and labels, then the module's symbols (no block scope, §5.1). Built-in names are `builtins`; fields and object members
    /// are `members(of:)`.
    public func visibleSymbols(at offset: Int) -> [ScriptSymbol] {
        guard let p = procedure(at: offset) else { return moduleSymbols }
        return p.locals + moduleSymbols
    }

    /// `symbolAt(p)`: the symbol the identifier at the offset declares or refers to (the identifier whose span contains the offset, else
    /// the one ending at it), or nil when there is none or it is not resolved.
    public func symbol(at offset: Int) -> ScriptSymbol? {
        guard let start = identifier(at: offset) else { return nil }
        return byToken[start]
    }

    private func identifier(at offset: Int) -> Int? {
        var lo = 0, hi = identifiers.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if identifiers[mid].start <= offset { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard found >= 0 else { return nil }
        let t = identifiers[found]
        return offset <= t.end ? t.start : nil
    }

    /// `members(type)`: the members of a type name (a record, `Character`, `Resource`, a described interface, `Err`), or nil when the type
    /// is unknown or undescribed. Type names are compared ignoring case.
    public func members(of type: String) -> [ScriptSymbol]? {
        if type.hasSuffix("()") { return nil }
        return memberLists[ASCII.upper(type)]
    }

    /// `signatureAt(p)`: inside the argument list of a call of a procedure, a built-in, a member or a `RaiseEvent`, the callee and the
    /// index of the argument at the offset; else nil.
    public func signature(at offset: Int) -> ScriptSignatureHelp? {
        var best: ScriptSignatureHelp?
        var bestStart = -1
        for call in calls {
            if offset < call.listStart || offset > call.listEnd { continue }
            guard let symbol = byToken[call.callee], symbol.parameters != nil else { continue }
            if call.listStart <= bestStart { continue }
            let index = call.commas.reduce(0) { $0 + ($1 < offset && $1 >= call.listStart ? 1 : 0) }
            best = ScriptSignatureHelp(callee: symbol, argumentIndex: index)
            bestStart = call.listStart
        }
        return best
    }

    private static func callSites(_ root: ScriptNode) -> [CallSite] {
        func calleeToken(_ e: ScriptExpression?) -> ScriptToken? {
            switch e {
            case let n as NameExpression: n.name
            case let m as MemberAccessExpression: m.member
            default: nil
            }
        }
        func directTokens(_ node: ScriptNode) -> [ScriptToken] { node.elements.compactMap { $0 as? ScriptToken } }
        func commas(_ node: ScriptNode) -> [Int] { directTokens(node).filter { $0.kind == .comma }.map(\.offset) }
        var result: [CallSite] = []
        for node in root.descendantsAndSelf() {
            switch node {
            case let i as InvocationExpression:
                let tokens = directTokens(i)
                guard let callee = calleeToken(i.target), let open = tokens.first(where: { $0.kind == .openParen }) else { continue }
                let close = tokens.last { $0.kind == .closeParen }
                result.append(CallSite(callee: callee.offset, listStart: open.offset + 1, listEnd: close?.offset ?? Int.max, commas: commas(i)))
            case let c as CallStatement:
                guard let callee = calleeToken(c.callee) else { continue }
                let tokens = directTokens(c)
                let calleeEnd = c.callee.span.end
                let open = c.hasCall ? tokens.first { $0.kind == .openParen } : nil
                if c.hasCall && open == nil { continue }   // `Call Foo` without an argument list
                let listStart = open.map { $0.offset + 1 } ?? calleeEnd + 1
                let listEnd: Int
                if c.hasCall {
                    listEnd = tokens.last { $0.kind == .closeParen }?.offset ?? Int.max
                } else {
                    let last = c.tokens().last { !($0.kind == .newLine || $0.kind == .endOfFile || $0.kind == .colon) }
                    listEnd = last.map { $0.offset + $0.length } ?? calleeEnd
                }
                result.append(CallSite(callee: callee.offset, listStart: listStart, listEnd: listEnd, commas: commas(c)))
            case let r as RaiseEventStatement:
                let tokens = directTokens(r)
                guard let open = tokens.first(where: { $0.kind == .openParen }) else { continue }
                let close = tokens.last { $0.kind == .closeParen }
                result.append(CallSite(callee: r.name.offset, listStart: open.offset + 1, listEnd: close?.offset ?? Int.max, commas: commas(r)))
            default:
                continue
            }
        }
        return result
    }
}

extension CharacterScript {
    /// `analyze(tree, environment)` (CharacterScript.md §16.7): the semantic model of a parsed tree — its symbols, scopes and resolutions,
    /// the built-in names and the members of types — computed by the same binder as `validate` without running anything. The model is
    /// immutable and tied to this tree; it is complete only when the tree has no parse errors.
    public static func analyze(_ tree: ScriptSyntaxTree, environment: ScriptEnvironment? = nil) -> ScriptSemanticModel {
        Binder.analyze(tree, environment)
    }
}
