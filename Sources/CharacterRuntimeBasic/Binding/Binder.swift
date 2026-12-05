// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

typealias Codes = ScriptDiagnosticCodes

/// Binding and static validation (CharacterScript.md §5–§12, §16.3, §17): resolves every name, type, member and label, inserts every
/// conversion, evaluates constant expressions, checks the static rules and, with an environment, resolves characters, resources and host
/// interfaces. Produces a `BoundProgram` and the static and resolution diagnostics. Never executes script code. This file holds the
/// module-level declarations; statements, expressions, calls and analyses are in the other parts.
final class Binder {
    let tree: ScriptSyntaxTree
    let env: ScriptEnvironment?
    let limits: ScriptLimits
    /// The storage limits of the static checks are always the defaults (§17, §17.1): a host's lowered or raised storage limits apply at
    /// `createInstance` (`limit-exceeded`) and at run time (error 7).
    static var staticStorage: ScriptLimits { .default }
    var diagnostics: [ScriptDiagnostic] = []

    var module: [CaseInsensitiveKey: Symbol] = [:]
    var moduleVariables: [VariableSymbol] = []
    var staticVariables: [VariableSymbol] = []
    var records: [RecordType] = []
    var recordStates: [ObjectIdentifier: Int] = [:]
    var procedures: [ProcedureSymbol] = []
    var events: [EventSymbol] = []
    var constants: [ConstantSymbol] = []
    var hostTypes: [CaseInsensitiveKey: ObjectType] = [:]
    struct EventKey: Hashable { let source: ObjectIdentifier; let event: String }
    var eventKinds: [EventKey: EventKind] = [:]
    /// The event kinds in order of creation (the .NET dictionary's enumeration order).
    var eventKindOrder: [EventKind] = []
    var handlers: [EventKind: ProcedureSymbol] = [:]
    var statementsById: [Int: BoundStatement] = [:]
    var uncheckedMembers = false
    /// True while binding a `Const` value, a declared array bound or an `Optional` default: the only places where a failing constant
    /// expression is `constant-error` (decision I.5); elsewhere it is evaluated, and fails, at run time.
    var constantContext = false
    /// Fixed-size array types already reported as invalid (more than 8 dimensions): indexing them gives no follow-on.
    var invalidArrays = Set<ObjectIdentifier>()
    var observed = Set<EventKind>()

    /// The statement being bound (for the statement id of diagnostics).
    var currentStatement: ScriptNode?
    /// The procedure being bound; nil at module level.
    var proc: ProcedureSymbol?

    // statements
    var contexts: [Context] = []
    var procedureEffects: [ProcedureSymbol: Effects] = [:]
    var forChecks: [(variable: VariableSymbol, context: Context)] = []
    var parallels: [(block: BoundParallel, branches: [Effects])] = []
    var waits: [(kind: EventKind, at: ScriptNode)] = []
    var locals: [VariableSymbol] = []
    var procEffects = Effects()
    var withSlots = 0

    // analysis
    var requestChecks: [(call: BoundMemberCall, statement: ScriptNode?)] = []
    var setSources: [VariableSymbol: [BoundExpression]] = [:]
    var sourceUnknown = Set<VariableSymbol>()
    var summaries: [ProcedureSymbol: ProcedureSummary] = [:]

    // facts (CharacterPack.md §12.2)
    var loadCharacterIds: [String] = [], loadResourceIds: [String] = [], loadResStringIds: [String] = [], hostCharacterNames: [String] = []
    var hostObjects: [(name: String, interface: String)] = []

    /// Resolutions recorded for the semantic model (§16.7): identifier token offset → what it denotes. Nil when binding for validation
    /// or execution (the hooks `note` and `noteBuiltin` then do nothing).
    var references: [Int: SemanticTarget]?

    init(_ tree: ScriptSyntaxTree, _ env: ScriptEnvironment?) { self.tree = tree; self.env = env; limits = tree.limits }

    /// Binds a tree. The diagnostics are the static and resolution diagnostics only (the caller adds parse diagnostics).
    static func bind(_ tree: ScriptSyntaxTree, _ environment: ScriptEnvironment?) -> (program: BoundProgram, diagnostics: [ScriptDiagnostic], facts: ScriptFacts) {
        let binder = Binder(tree, environment)
        let program = binder.run()
        return (program, binder.diagnostics, binder.facts())
    }

    func facts() -> ScriptFacts {
        ScriptFacts(
            versionMajor: tree.root.version?.major, versionMinor: tree.root.version?.minor,
            entries: procedures.filter(\.isEntry).map { p in
                ScriptEntryFact(name: p.name, parameters: p.parameters.map { x in
                    ScriptParameterFact(name: x.name, type: (x.type as? ScalarType)?.scalar ?? .long, isByRef: x.passing == .byRef,
                                        isOptional: x.isOptional, defaultValue: x.defaultValue)
                })
            },
            characterIds: loadCharacterIds, resourceIds: loadResourceIds, resStringIds: loadResStringIds, hostCharacters: hostCharacterNames,
            hostObjects: hostObjects.map { ScriptHostObjectDescription(name: $0.name, interface: $0.interface) },
            events: events.map { e in ScriptEventFact(name: e.name, parameters: e.parameters.map { ScriptParameterFact(name: $0.name, type: $0.type.scalar) }) },
            observedEvents: eventKindOrder.filter { observed.contains($0) }.map {
                ScriptObservedEventFact(variable: $0.source.name, event: $0.event, hasHandler: handlers[$0] != nil)
            })
    }

    func run() -> BoundProgram {
        declareModule()
        for r in records { resolveRecord(r) }
        resolveModuleVariables()
        for c in constants { evaluateConstant(c) }
        for e in events { resolveEvent(e) }
        for p in procedures { resolveSignature(p) }
        for p in procedures { resolveHandler(p) }
        for p in procedures { bindProcedure(p) }
        analyze()
        checkStaticLimits()
        return BoundProgram(
            tree: tree, moduleVariables: moduleVariables, staticVariables: staticVariables, procedures: procedures, records: records,
            events: events, observedEvents: eventKindOrder.filter { observed.contains($0) }, handlers: handlers,
            moduleCells: moduleCells(), hasErrors: diagnostics.contains { $0.isError } || tree.hasErrors, hasUncheckedMembers: uncheckedMembers,
            statementsById: statementsById)
    }

    // ───────────────────────────── diagnostics ─────────────────────────────

    func report(_ code: String, span: SourceSpan, _ message: String, related: [SourceSpan] = []) {
        diagnostics.append(ScriptDiagnostic(code, .error, span, message, statementId: Binder.statementIdOf(currentStatement), related: related))
    }

    func report(_ code: String, _ at: ScriptSyntaxElement, _ message: String, related: [SourceSpan] = []) {
        report(code, span: at.span, message, related: related)
    }

    func warn(_ code: String, _ at: ScriptSyntaxElement, _ message: String) {
        diagnostics.append(ScriptDiagnostic(code, .warning, at.span, message, statementId: Binder.statementIdOf(currentStatement)))
    }

    static func statementIdOf(_ node: ScriptNode?) -> Int? {
        var n = node
        while let x = n { if x.statementId >= 0 { return x.statementId }; n = x.parent }
        return nil
    }

    // ───────────────────────────── names ─────────────────────────────

    /// Names of the language that scripts cannot declare (§11, §6.1): built-in functions, constants, `Err` and the built-in object types.
    static let builtinNames: Set<CaseInsensitiveKey> = Set([
        "Len", "Left", "Right", "Mid", "InStr", "InStrRev", "UCase", "LCase", "Trim", "LTrim", "RTrim", "Space", "Replace", "Asc", "Chr",
        "Str", "Val", "Hex", "Oct", "Abs", "Sgn", "Int", "Fix", "Round", "Sqr", "Sin", "Cos", "Tan", "Atn", "Log", "Exp",
        "CByte", "CInt", "CLng", "CSng", "CDbl", "CBool", "CStr", "Rnd", "Randomize", "LBound", "UBound",
        "LoadCharacter", "HostCharacter", "HostObject", "LoadResource", "LoadResString", "Pi", "vbCrLf", "vbLf", "vbTab", "Err",
        "Character", "Resource",
    ].map(CaseInsensitiveKey.init))

    static func isBuiltinName(_ name: String) -> Bool { builtinNames.contains(CaseInsensitiveKey(name)) }

    /// Declares a module-level name (§5.1: unique per scope).
    @discardableResult
    func declareModuleName(_ name: ScriptToken, _ symbol: Symbol) -> Bool {
        if Binder.isBuiltinName(name.text) {
            report(Codes.duplicateDeclaration, name, "'\(name.text)' is a built-in name and cannot be declared (CharacterScript.md §4.3, decision H.1).")
            return false
        }
        let key = CaseInsensitiveKey(name.text)
        if let existing = module[key] {
            report(Codes.duplicateDeclaration, name, "'\(name.text)' is already declared in this module (CharacterScript.md §5.1).", related: [existing.span])
            return false
        }
        module[key] = symbol
        return true
    }

    /// Declares a procedure-level name: unique in the procedure and not repeating a module-level name (§5.1 `shadowed-name`).
    @discardableResult
    func declareLocalName(_ p: ProcedureSymbol, _ name: ScriptToken, _ symbol: Symbol) -> Bool {
        if Binder.isBuiltinName(name.text) {
            report(Codes.duplicateDeclaration, name, "'\(name.text)' is a built-in name and cannot be declared (CharacterScript.md §4.3, decision H.1).")
            return false
        }
        let key = CaseInsensitiveKey(name.text)
        if let outer = module[key] {
            report(Codes.shadowedName, name, "'\(name.text)' repeats a module-level name; choose another name (CharacterScript.md §5.1).", related: [outer.span])
            return false
        }
        if let existing = p.scope[key] {
            report(Codes.duplicateDeclaration, name, "'\(name.text)' is already declared in this procedure (CharacterScript.md §5.1).", related: [existing.span])
            return false
        }
        p.scope[key] = symbol
        return true
    }

    func lookup(_ name: String) -> Symbol? {
        let key = CaseInsensitiveKey(name)
        if let proc, let local = proc.scope[key] { return local }
        return module[key]
    }

    // ───────────────────────────── module declarations ─────────────────────────────

    private func declareModule() {
        for member in tree.root.members {
            currentStatement = member
            switch member {
            case let t as TypeDeclaration:
                let record = RecordType(t.name.text, t, records.count)
                if records.count == limits.maxRecordTypes { report(Codes.limitExceeded, t.name, "At most \(limits.maxRecordTypes) record types are allowed (CharacterScript.md §17).") }
                records.append(record)
                declareModuleName(t.name, RecordSymbol(t.name.text, t.name.span, record))
            case let p as ProcedureDeclaration:
                let procedure = ProcedureSymbol(p.name.text, p.name.span, p)
                if procedures.count == limits.maxProcedures { report(Codes.limitExceeded, p.name, "At most \(limits.maxProcedures) procedures are allowed (CharacterScript.md §17).") }
                procedures.append(procedure)
                declareModuleName(p.name, procedure)
            case let e as EventDeclaration:
                let ev = EventSymbol(e.name.text, e.name.span, e)
                events.append(ev)
                declareModuleName(e.name, ev)
            case let c as ConstStatement:
                for d in c.constants {
                    let constant = ConstantSymbol(d.name.text, d.name.span, d, nil)
                    constants.append(constant)
                    declareModuleName(d.name, constant)
                }
            case let dim as DimStatement:
                for v in dim.variables {
                    let variable = VariableSymbol(v.name.text, v.name.span, .module, ErrorType.instance, nil, v)
                    variable.isWithEvents = dim.withEvents
                    if moduleVariables.count == limits.maxModuleVariables {
                        report(Codes.limitExceeded, v.name, "At most \(limits.maxModuleVariables) module variables are allowed (CharacterScript.md §17).")
                    }
                    variable.slot = moduleVariables.count
                    moduleVariables.append(variable)
                    declareModuleName(v.name, variable)
                }
            default: break
            }
        }
        currentStatement = nil
    }

    private func resolveModuleVariables() {
        for v in moduleVariables {
            let d = v.declaration as! VariableDeclarator
            currentStatement = d.parent
            v.type = declaredType(d.name, d.typeName, d.bounds)
            if v.isWithEvents { checkWithEventsType(v, d) }
        }
        currentStatement = nil
    }

    /// `Dim WithEvents x As T`: T is `Character` or a host interface type with events (§5.1, §9.5).
    private func checkWithEventsType(_ v: VariableSymbol, _ d: VariableDeclarator) {
        if v.type.isLenient { return }
        if let o = v.type as? ObjectType, o.kind == .character { return }
        if let host = v.type as? ObjectType, host.kind == .host {
            if let i = host.interface, i.events.isEmpty {
                report(Codes.typeMismatch, d.typeName ?? d.name, "WithEvents needs an interface with events; '\(host.name)' has none (CharacterScript.md §9.5).")
            }
            return
        }
        report(Codes.typeMismatch, d.typeName ?? d.name, "WithEvents variables have the type Character or a host interface type with events (CharacterScript.md §5.1, §9.5).")
    }

    // ───────────────────────────── types ─────────────────────────────

    /// The type named by `As T` (§6.1); `missing-type` when there is no `As` clause (§5.1).
    func resolveType(_ name: ScriptToken, _ typeName: ScriptToken?) -> BoundType {
        guard let typeName else {
            report(Codes.missingType, name, "'\(name.text)' needs an explicit type: add 'As Type' (CharacterScript.md §5.1).")
            return ErrorType.instance
        }
        if typeName.isKeyword {
            if let scalar = TypeFacts.scalarFromKeyword(typeName.kind) { return scalar }
            report(Codes.unknownType, typeName, "'\(typeName.text)' is not a type (CharacterScript.md §6.1).")
            return ErrorType.instance
        }
        let text = typeName.text
        if ASCII.equalsIgnoringCase(text, "Character") { noteBuiltin(typeName, "Character"); return ObjectType.character }
        if ASCII.equalsIgnoringCase(text, "Resource") { noteBuiltin(typeName, "Resource"); return ObjectType.resource }
        if let symbol = module[CaseInsensitiveKey(text)] {
            if let r = symbol as? RecordSymbol { note(typeName, r); resolveRecord(r.type); return r.type }
            report(Codes.unknownType, typeName, "'\(text)' is not a type (CharacterScript.md §6.1).", related: [symbol.span])
            return ErrorType.instance
        }
        if Binder.isBuiltinName(text) || proc?.scope[CaseInsensitiveKey(text)] != nil {
            report(Codes.unknownType, typeName, "'\(text)' is not a type (CharacterScript.md §6.1).")
            return ErrorType.instance
        }
        return hostType(typeName)
    }

    /// Any other name is a host interface type (§10.2, decision J.1): when the environment lists interface descriptions (even none) one
    /// must describe it, else `unknown-type`; when it lists none the type is unchecked (`unchecked-member`).
    private func hostType(_ typeName: ScriptToken) -> BoundType {
        let key = CaseInsensitiveKey(typeName.text)
        if let known = hostTypes[key] { return known }
        var description: ScriptInterfaceDescription?
        if let interfaces = env?.interfaces {
            description = interfaces.first { ASCII.equalsIgnoringCase($0.name, typeName.text) }
            if description == nil {
                report(Codes.unknownType, typeName, "'\(typeName.text)' is neither a type of the language, a record type nor an interface the environment describes (CharacterScript.md §6.1, §10.2, decision J.1).")
                return ErrorType.instance
            }
        }
        let type = ObjectType.host(typeName.text, description)
        hostTypes[key] = type
        return type
    }

    /// The type of a declared variable or field: the element type, or a fixed-size array with constant bounds, or a dynamic array (§5.2).
    func declaredType(_ name: ScriptToken, _ typeName: ScriptToken?, _ bounds: [ArrayBound]?) -> BoundType {
        let element = resolveType(name, typeName)
        guard let bounds else { return element }
        if bounds.isEmpty { return ArrayType(element, false, nil) }
        var oversize = false
        return fixedArray(element, bounds, name, &oversize)
    }

    /// A fixed-size array type; `oversize` when it exceeds the per-array element limit (reported at the declared name). An invalid array
    /// (bounds, more than 8 dimensions, size) has no bounds, so uses of it give no follow-ons.
    func fixedArray(_ element: BoundType, _ bounds: [ArrayBound], _ name: ScriptToken, _ oversize: inout Bool) -> ArrayType {
        oversize = false
        if bounds.count > 8 {
            report(Codes.limitExceeded, name, "An array has at most 8 dimensions (CharacterScript.md §5.2, §17).")
            let invalid = ArrayType(element, true, nil)
            invalidArrays.insert(ObjectIdentifier(invalid))
            return invalid
        }
        var values: [ArrayBounds] = []
        var valid = true
        let savedContext = constantContext
        constantContext = true
        for b in bounds {
            let lower = b.lower.map { constantLong($0, &valid) } ?? 0
            let upper = constantLong(b.upper, &valid)
            if valid && upper < lower {
                report(Codes.constantError, b, "The upper bound \(upper) is below the lower bound \(lower) (CharacterScript.md §5.2).")
                valid = false
            }
            values.append(ArrayBounds(lower, upper))
        }
        constantContext = savedContext
        if !valid { return ArrayType(element, true, nil) }
        let type = ArrayType(element, true, values)
        if type.elementCount > Int64(Binder.staticStorage.maxArrayElements) {
            oversize = true
            report(Codes.limitExceeded, name, "The array has \(type.elementCount) elements; one array may have at most \(Binder.staticStorage.maxArrayElements) (CharacterScript.md §17, decision B.6).")
            return ArrayType(element, true, nil)
        }
        return type
    }

    /// A constant expression converted to Long (§5.2 bounds).
    private func constantLong(_ expression: ScriptExpression, _ valid: inout Bool) -> Int32 {
        let bound = bindValue(expression)
        if bound.type.isLenient { valid = false; return 0 }
        if !bound.type.isNumeric {
            report(Codes.typeMismatch, expression, "An array bound is a number, not \(bound.type.name) (CharacterScript.md §5.2).")
            valid = false; return 0
        }
        let converted = convert(bound, ScalarType.long, expression)
        if let value = requireConstant(converted, expression) { return value.longValue ?? 0 }
        valid = false
        return 0
    }

    /// The value of a constant expression (§5.1), or nil after `constant-required` (or an earlier error).
    func requireConstant(_ bound: BoundExpression, _ at: ScriptNode) -> ScriptValue? {
        if let value = bound.constant { return value }
        if !bound.type.isLenient {
            report(Codes.constantRequired, at, "A constant expression is required here: literals, constants, operators, Pi and Chr$, Len, Abs, CByte, CInt, CLng, CSng, CDbl (CharacterScript.md §5.1).")
        }
        return nil
    }

    // ───────────────────────────── records ─────────────────────────────

    /// Resolves the fields of a record (§5.3): types, duplicates, recursion (`recursive-type`) and cells (decision B.6).
    func resolveRecord(_ record: RecordType) {
        let id = ObjectIdentifier(record)
        if (recordStates[id] ?? 0) != 0 { return }
        recordStates[id] = 1
        let saved = currentStatement, savedProc = proc
        currentStatement = record.declaration; proc = nil
        var names: [CaseInsensitiveKey: FieldDeclarator] = [:]
        var oversize = false
        for f in record.declaration.fields {
            let key = CaseInsensitiveKey(f.name.text)
            if let first = names[key] {
                report(Codes.duplicateDeclaration, f.name, "The record already has a field '\(f.name.text)' (CharacterScript.md §5.3).", related: [first.name.span])
                continue
            }
            names[key] = f
            if record.fields.count == limits.maxRecordFields { report(Codes.limitExceeded, f.name, "A record has at most \(limits.maxRecordFields) fields (CharacterScript.md §17).") }
            let element = fieldElementType(record, f)
            var fieldOversize = false
            let type: BoundType
            if let bounds = f.bounds, !(element.isLenient && element is ErrorType) { type = fixedArray(element, bounds, f.name, &fieldOversize) }
            else { type = element }
            oversize = oversize || fieldOversize
            record.add(RecordField(f.name.text, record.fields.count, type, f))
        }
        var cells: Int64 = 0
        for f in record.fields { cells = min(Int64.max / 2, cells + min(Int64.max / 4, f.type.cells)) }
        record.cellCount = cells
        // §16.3: a record over the cell limit is reported at the type name (and each oversize field, above)
        if cells > Int64(Binder.staticStorage.maxStorageCells) || oversize {
            report(Codes.limitExceeded, record.declaration.name, "A value of this record occupies \(cells) storage cells; at most \(Binder.staticStorage.maxStorageCells) are allowed (decision B.6).")
        }
        recordStates[id] = 2
        currentStatement = saved; proc = savedProc
    }

    private func fieldElementType(_ record: RecordType, _ f: FieldDeclarator) -> BoundType {
        if let typeName = f.typeName, !typeName.isKeyword, let inner = module[CaseInsensitiveKey(typeName.text)] as? RecordSymbol {
            note(typeName, inner)
            // §16.3, decision I.3: every field on a cycle (its record type leads back to the field's record) is reported at the field
            var visited = Set<ObjectIdentifier>()
            if reaches(inner.type.declaration, record.declaration, &visited) {
                report(Codes.recursiveType, f.name, "The record '\(record.name)' contains itself through the field '\(f.name.text)' of type '\(inner.name)' (CharacterScript.md §5.3).")
                return ErrorType.instance
            }
            resolveRecord(inner.type)
            return inner.type
        }
        return resolveType(f.name, f.typeName)
    }

    /// True when the record declaration `from` contains `target` through its fields (directly, nested, or as the element type of a
    /// fixed-size array field), judged on the declarations.
    private func reaches(_ from: TypeDeclaration, _ target: TypeDeclaration, _ visited: inout Set<ObjectIdentifier>) -> Bool {
        if from === target { return true }
        if !visited.insert(ObjectIdentifier(from)).inserted { return false }
        for f in from.fields {
            if let t = f.typeName, !t.isKeyword, let r = module[CaseInsensitiveKey(t.text)] as? RecordSymbol, reaches(r.type.declaration, target, &visited) {
                return true
            }
        }
        return false
    }

    // ───────────────────────────── constants ─────────────────────────────

    /// Evaluates a `Const` (§5.1): a scalar type, a constant expression converted as for assignment; a cycle or a run-time error during
    /// evaluation is `constant-error`.
    func evaluateConstant(_ c: ConstantSymbol) {
        if c.state == 2 { return }
        if c.state == 1 {
            report(Codes.constantError, c.declaration.name, "The constant '\(c.name)' depends on itself (CharacterScript.md §5.1).")
            return
        }
        c.state = 1
        let saved = currentStatement, savedProc = proc
        currentStatement = c.declaration.parent; proc = c.procedure
        var type = resolveType(c.declaration.name, c.declaration.typeName)
        if !type.isLenient && !(type is ScalarType) {
            report(Codes.typeMismatch, c.declaration.typeName!, "A constant has a scalar type (CharacterScript.md §5.1).")
            type = ErrorType.instance
        }
        c.type = type
        let savedContext = constantContext
        constantContext = true
        let value = bindValue(c.declaration.value)
        if !type.isLenient {
            let converted = convertAssignment(value, type, c.declaration.value, "the constant's value")
            c.value = requireConstant(converted, c.declaration.value)
        }
        constantContext = savedContext
        currentStatement = saved; proc = savedProc
        c.state = 2
    }

    // ───────────────────────────── events ─────────────────────────────

    /// `Event Name(ByVal p As T, …)` (§9.5): scalar parameters, unique names, at most 16.
    private func resolveEvent(_ e: EventSymbol) {
        currentStatement = e.declaration
        var names = Set<CaseInsensitiveKey>()
        for p in e.declaration.parameters {
            if !names.insert(CaseInsensitiveKey(p.name.text)).inserted { report(Codes.duplicateDeclaration, p.name, "The event already has a parameter '\(p.name.text)'.") }
            if names.count == limits.maxParameters + 1 { report(Codes.limitExceeded, p.name, "At most \(limits.maxParameters) parameters are allowed (CharacterScript.md §17).") }
            let type = resolveType(p.name, p.typeName)
            e.parameterTypeResolved.append(type is ScalarType)
            if let scalar = type as? ScalarType { e.parameters.append((p.name.text, scalar)) }
            else {
                if !type.isLenient { report(Codes.typeMismatch, p.typeName ?? p.name, "Event parameters are scalars (CharacterScript.md §5.1, §9.5).") }
                e.parameters.append((p.name.text, ScalarType.long))
            }
        }
        currentStatement = nil
    }

    // ───────────────────────────── procedures ─────────────────────────────

    /// Parameters, return type, entry status (§3.2, §7.3, §7.4).
    private func resolveSignature(_ p: ProcedureSymbol) {
        let d = p.declaration
        currentStatement = d; proc = p
        if d.parameters.count > limits.maxParameters {
            report(Codes.limitExceeded, d.tokens()[0], "A procedure has at most \(limits.maxParameters) parameters (CharacterScript.md §17).")
        }
        for pd in d.parameters {
            let element = resolveType(pd.name, pd.typeName)
            let variable = VariableSymbol(pd.name.text, pd.name.span, .parameter, element, p, pd)
            variable.parameterIndex = p.parameters.count
            variable.isOptional = pd.isOptional
            variable.passing = pd.isArray ? .array : pd.isByVal ? .byVal : .byRef
            if pd.isArray {
                variable.type = ArrayType(element, nil, nil)
                if pd.isByVal { report(Codes.arrayByVal, pd.passing!, "Array parameters are always passed by reference: remove ByVal (CharacterScript.md §5.2).") }
            } else if element is RecordType && pd.isByVal {
                report(Codes.recordByVal, pd.passing!, "Records are passed by reference only: remove ByVal (CharacterScript.md §5.3).")
            }
            if pd.isOptional { resolveDefault(variable, pd) }
            declareLocalName(p, pd.name, variable)
            p.parameters.append(variable)
            variable.slot = p.frameSlots.count
            p.frameSlots.append(variable)
        }
        if let f = d as? FunctionProcedure {
            p.returnType = resolveType(f.name, f.returnType)   // decision J.2: the same rule as variable types
            let result = VariableSymbol(f.name.text, f.name.span, .functionResult, p.returnType, p, f)
            result.slot = p.frameSlots.count
            p.result = result
            p.frameSlots.append(result)
        }
        if d.isPublic {
            if d is FunctionProcedure {
                report(Codes.invalidEntry, d.access!, "Entry points return no value: a Public Function is not allowed; make it Private, or a Public Sub that raises an event (CharacterScript.md §3.2).")
            } else if let bad = p.parameters.first(where: { !($0.type is ScalarType) && !$0.type.isLenient }) {
                report(Codes.invalidEntry, (bad.declaration as! ParameterDeclaration).name, "Entry point parameters have scalar types (CharacterScript.md §3.2).")
            } else {
                p.isEntry = true
            }
        }
        currentStatement = nil; proc = nil
    }

    /// The default of an `Optional` parameter: a constant expression converted as for assignment; `Nothing` for object parameters; arrays
    /// and records cannot be optional (§7.3).
    private func resolveDefault(_ variable: VariableSymbol, _ pd: ParameterDeclaration) {
        guard let defaultSyntax = pd.defaultValue else { return }
        if variable.type is ArrayType || variable.type is RecordType {
            report(Codes.typeMismatch, pd.name, "Array and record parameters cannot be Optional (CharacterScript.md §7.3).")
            return
        }
        if variable.type is ObjectType {
            if !((defaultSyntax as? LiteralExpression)?.token.kind == .nothing) {
                report(Codes.typeMismatch, defaultSyntax, "The default of an optional object parameter is Nothing (CharacterScript.md §7.3).")
            }
            return
        }
        let savedContext = constantContext
        constantContext = true
        let bound = bindValue(defaultSyntax)
        if !variable.type.isLenient {
            variable.defaultValue = requireConstant(convertAssignment(bound, variable.type, defaultSyntax, "the default value"), defaultSyntax)
        }
        constantContext = savedContext
    }

    /// Event handlers (§9.5): `Private Sub var_Event(ByVal …)` where `var` is a module `WithEvents` variable (the longest matching name).
    /// Other procedures with an underscore are ordinary procedures.
    private func resolveHandler(_ p: ProcedureSymbol) {
        let d = p.declaration
        let procName = Array(p.name.utf16)
        var source: VariableSymbol?
        for v in moduleVariables {
            let prefix = Array((v.name + "_").utf16)
            if !v.isWithEvents || procName.count <= prefix.count { continue }
            if !ASCII.equalsIgnoringCase(String(decoding: procName[0..<prefix.count], as: UTF16.self), v.name + "_") { continue }
            if source == nil || v.name.utf16.count > source!.name.utf16.count { source = v }
        }
        guard let source, let type = source.type as? ObjectType else { return }
        currentStatement = d
        source.referenced = true
        var eventName = String(decoding: procName[(source.name.utf16.count + 1)...], as: UTF16.self)
        let parameterTypes: [ScalarType]
        if let known = MemberCatalog.events(type) {
            guard let match = known.first(where: { ASCII.equalsIgnoringCase($0.name, eventName) }) else {
                report(Codes.unknownMember, d.name, "'\(type.name)' has no event '\(eventName)' (CharacterScript.md §8.3, §10.2).")
                currentStatement = nil
                return
            }
            eventName = match.name
            parameterTypes = match.parameters
        } else {
            uncheckedMembers = true
            warn(Codes.uncheckedMember, d.name, "The interface '\(type.name)' is not described: the event '\(eventName)' is not checked (CharacterScript.md §10.2).")
            parameterTypes = p.parameters.map { ($0.type as? ScalarType) ?? ScalarType.long }
        }
        let kind = intern(source, eventName, parameterTypes)
        p.handledEvent = kind
        observed.insert(kind)
        if handlers[kind] == nil { handlers[kind] = p }
        else { report(Codes.duplicateDeclaration, d.name, "The event \(kind) already has a handler.") }
        var problem: String?
        if d is FunctionProcedure { problem = "a handler is a Sub" }
        else if d.isPublic { problem = "a handler is Private (it is never an entry point)" }
        else if p.parameters.count != parameterTypes.count { problem = "the event has \(parameterTypes.count) parameter(s)" }
        else {
            var i = 0
            while i < parameterTypes.count && problem == nil {
                let pd = p.parameters[i].declaration as! ParameterDeclaration
                if !pd.isByVal || pd.isOptional || pd.isArray { problem = "parameter \(i + 1) must be declared ByVal" }
                else if !p.parameters[i].type.isLenient && !TypeFacts.sameType(p.parameters[i].type, parameterTypes[i]) {
                    problem = "parameter \(i + 1) has the type \(parameterTypes[i].name)"
                }
                i += 1
            }
        }
        if let problem {
            let signature = parameterTypes.enumerated().map { "ByVal Arg\($0.offset + 1) As \($0.element.name)" }.joined(separator: ", ")
            report(Codes.handlerSignature, d.name, "The handler of \(kind) does not match the event: \(problem). Write Private Sub \(source.name)_\(eventName)(\(signature)) (CharacterScript.md §9.5).")
        }
        currentStatement = nil
    }

    func intern(_ source: VariableSymbol, _ eventName: String, _ parameterTypes: [ScalarType]) -> EventKind {
        let key = EventKey(source: ObjectIdentifier(source), event: ASCII.upper(eventName))
        if let kind = eventKinds[key] { return kind }
        let kind = EventKind(source, eventName, parameterTypes)
        eventKinds[key] = kind
        eventKindOrder.append(kind)
        return kind
    }

    // ───────────────────────────── storage (decision B.6) ─────────────────────────────

    private func moduleCells() -> Int64 {
        var total: Int64 = 0
        for v in moduleVariables { total = Binder.saturatingAdd(total, v.type.cells) }
        for v in staticVariables { total = Binder.saturatingAdd(total, v.type.cells) }
        return total
    }

    static func saturatingAdd(_ a: Int64, _ b: Int64) -> Int64 { a > Int64.max - b ? Int64.max : a + b }

    /// The static limits of §17 that are not checked where the declarations are bound, and the module storage limit of B.6.
    private func checkStaticLimits() {
        currentStatement = nil
        if tree.statements.count > limits.maxStatements {
            report(Codes.limitExceeded, tree.statements[limits.maxStatements], "A script has at most \(limits.maxStatements) statements (CharacterScript.md §17).")
        }
        var total: Int64 = 0
        for v in moduleVariables + staticVariables {
            total = Binder.saturatingAdd(total, v.type.cells)
            if total > Int64(Binder.staticStorage.maxStorageCells) {
                report(Codes.limitExceeded, span: v.span, "Module variables and Static locals need more than \(Binder.staticStorage.maxStorageCells) storage cells (decision B.6).")
                break
            }
        }
    }
}
