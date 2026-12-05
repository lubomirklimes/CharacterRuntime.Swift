// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A declared name (CharacterScript.md §16.1 "Binding"): its declared spelling and the span of its declaration. Symbols are compared by
/// identity (`===`); `Hashable` is identity-based.
package class Symbol: Hashable, CustomStringConvertible {
    /// The spelling of the declaration (references are compared ignoring ASCII case).
    package let name: String
    package let span: SourceSpan
    init(_ name: String, _ span: SourceSpan) { self.name = name; self.span = span }
    package var description: String { name }
    package static func == (a: Symbol, b: Symbol) -> Bool { a === b }
    package func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// Where a variable lives.
package enum VariableKind: Sendable, Hashable {
    /// A module variable: slot in the instance's module storage (allocated by `createInstance`).
    case module
    /// A `Static` local: slot in the instance's static storage (shared by all activations of its procedure).
    case `static`
    /// A local variable: slot in the frame of each call.
    case local
    /// A parameter: slot in the frame; holds a value (`ByVal`) or a reference (`ByRef`, arrays).
    case parameter
    /// The return value of a `Function` (assigned through the function's name): slot in the frame.
    case functionResult
}

/// Parameter passing (§7.4).
package enum ParameterPassing: Sendable, Hashable {
    /// A writable local copy initialized from the argument converted as for assignment.
    case byVal
    /// The argument's storage location (or a temporary for a non-assignable argument).
    case byRef
    /// An array parameter `Name() As T`: always a reference to the caller's array.
    case array
}

/// A variable, parameter or function result. `slot` indexes the module storage (`.module`), the instance's static storage (`.static`)
/// or the frame (`ProcedureSymbol.frameSlots`) of its procedure. A frame slot of a `ByRef` or array parameter holds a reference (§7.4),
/// every other slot holds storage of `type` (default-initialized, §5.1).
package final class VariableSymbol: Symbol {
    package let kind: VariableKind
    package var type: BoundType
    /// The owning procedure; nil for module variables.
    package private(set) weak var procedure: ProcedureSymbol?
    package var slot = -1
    package let declaration: ScriptNode
    /// A module `Dim WithEvents` variable (§9.5).
    package var isWithEvents = false
    // parameters
    package var parameterIndex = -1
    package var passing: ParameterPassing = .byVal
    package var isOptional = false
    /// The default of an `Optional` parameter, converted to the parameter type (§7.3); nil for object parameters (whose default is
    /// `Nothing`).
    package var defaultValue: ScriptValue?
    /// Static rule data: the variable is referenced somewhere (for `unused-variable`).
    var referenced = false
    /// The `Branch` a local variable is declared in (§9.4 "locals of a branch").
    var declaringBranch: BranchClause?

    package init(_ name: String, _ span: SourceSpan, _ kind: VariableKind, _ type: BoundType, _ procedure: ProcedureSymbol?, _ declaration: ScriptNode) {
        self.kind = kind; self.type = type; self.procedure = procedure; self.declaration = declaration
        super.init(name, span)
    }

    /// True when the frame slot holds a reference rather than storage (`ByRef` and array parameters).
    package var isReference: Bool { kind == .parameter && passing != .byVal }
}

/// A `Const` (module or procedure) with its value (§5.1); `value` is nil when its evaluation failed.
package final class ConstantSymbol: Symbol {
    package let declaration: ConstantDeclarator
    package private(set) weak var procedure: ProcedureSymbol?
    package var type: BoundType = ErrorType.instance
    package var value: ScriptValue?
    var state = 0   // 0 not evaluated, 1 evaluating, 2 done
    var referenced = false
    package init(_ name: String, _ span: SourceSpan, _ declaration: ConstantDeclarator, _ procedure: ProcedureSymbol?) {
        self.declaration = declaration; self.procedure = procedure; super.init(name, span)
    }
}

/// A script-declared event (§9.5): parameters are `ByVal` scalars.
package final class EventSymbol: Symbol {
    package let declaration: EventDeclaration
    package var parameters: [(name: String, type: ScalarType)] = []
    /// Per parameter: its declared type resolved to a scalar (otherwise `parameters` holds `Long` after a reported error).
    var parameterTypeResolved: [Bool] = []
    package init(_ name: String, _ span: SourceSpan, _ declaration: EventDeclaration) { self.declaration = declaration; super.init(name, span) }
}

/// A record type name in the module scope.
package final class RecordSymbol: Symbol {
    package let type: RecordType
    package init(_ name: String, _ span: SourceSpan, _ type: RecordType) { self.type = type; super.init(name, span) }
}

/// A `Sub` or `Function` (§7.3) with its frame layout: `frameSlots` lists the parameters (in order), then the function result, then the
/// non-static locals; `statics` are its `Static` locals (instance storage). A call allocates `frameCells` storage cells plus the argument
/// temporaries (decision B.6).
package final class ProcedureSymbol: Symbol {
    package let declaration: ProcedureDeclaration
    package var parameters: [VariableSymbol] = []
    package var returnType: BoundType = VoidType.instance
    package var result: VariableSymbol?
    package var frameSlots: [VariableSymbol] = []
    package var statics: [VariableSymbol] = []
    package var constants: [ConstantSymbol] = []
    /// Number of `With` statements in the procedure: each has a frame-local holder (`BoundWith.slot`).
    package var withSlots = 0
    /// The bound body; nil only when binding failed before the body.
    package var body: BoundBlock?
    /// An entry point (§3.2): a `Public Sub` with scalar parameters.
    package var isEntry = false
    /// The event this procedure handles (§9.5), or nil.
    package var handledEvent: EventKind?
    /// Storage cells of a frame without argument temporaries: `ByVal` parameters, non-static locals and the result.
    package var frameCells: Int64 = 0
    /// Per parameter (in order): the procedure may write it, directly or through calls (§7.4 may-write fixed point).
    package var mayWriteParameter: [Bool] = []
    /// Module variables and `Static` locals the procedure may write, directly or through calls (§9.4 write sets).
    package var mayWriteGlobals: Set<VariableSymbol> = []
    var scope: [CaseInsensitiveKey: Symbol] = [:]
    var labels: [CaseInsensitiveKey: LabelInfo] = [:]

    package init(_ name: String, _ span: SourceSpan, _ declaration: ProcedureDeclaration) { self.declaration = declaration; super.init(name, span) }
    package var isFunction: Bool { declaration is FunctionProcedure }
    package var isPublic: Bool { declaration.isPublic }
}

/// A label (§12.2) and the node whose body owns it (the procedure or a `Branch`); nil for a label nested in another block.
struct LabelInfo {
    let name: String
    let node: LabelNode
    let scope: ScriptNode?
}

/// An event kind (§9.5): the `WithEvents` module variable and the event name (canonical spelling of the event's declaration when known,
/// else as written). Character events are `Click` and `DoubleClick`; host events come from the interface. Kinds are interned by the
/// binder: equality and hashing are by identity.
package final class EventKind: Hashable, CustomStringConvertible {
    package let source: VariableSymbol
    package let event: String
    package let parameterTypes: [ScalarType]
    package init(_ source: VariableSymbol, _ event: String, _ parameterTypes: [ScalarType]) {
        self.source = source; self.event = event; self.parameterTypes = parameterTypes
    }
    package func matches(_ other: EventKind) -> Bool { source === other.source && ASCII.equalsIgnoringCase(event, other.event) }
    package var description: String { source.name + "." + event }
    package static func == (a: EventKind, b: EventKind) -> Bool { a === b }
    package func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
