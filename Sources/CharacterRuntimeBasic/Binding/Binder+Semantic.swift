// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// What an identifier denotes, recorded by the binder for the semantic model (CharacterScript.md §16.7).
enum SemanticTarget {
    /// A declaration of the script: a `Symbol`, a record field (its `FieldDeclarator`) or a label (its `LabelNode`), by identity.
    case declared(AnyObject)
    /// A member of an object type (`Character`, `Resource`, a described interface).
    case member(ObjectMember)
    /// A built-in name or an `Err` member.
    case symbol(ScriptSymbol)
    /// A `Wait For` event name: an event of the object type (§9.5).
    case event(type: String, event: String)
}

extension Binder {
    // ───────────────────────────── hooks (no effect unless analysing) ─────────────────────────────

    func note(_ token: ScriptToken, _ target: Symbol?) {
        guard references != nil, let target else { return }
        references![token.offset] = .declared(target)
    }

    func note(_ token: ScriptToken, _ node: ScriptNode) {
        guard references != nil else { return }
        references![token.offset] = .declared(node)
    }

    func noteMember(_ token: ScriptToken, _ member: ObjectMember?) {
        guard references != nil, let member else { return }
        references![token.offset] = .member(member)
    }

    func noteSymbol(_ token: ScriptToken, _ symbol: ScriptSymbol) {
        guard references != nil else { return }
        references![token.offset] = .symbol(symbol)
    }

    func noteBuiltin(_ token: ScriptToken, _ name: String) {
        guard references != nil, let builtin = SemanticCatalog.builtin(name) else { return }
        references![token.offset] = .symbol(builtin)
    }

    /// A built-in name in a value or call position, which the binder binds as that built-in (`bindBuiltin`); the type names
    /// `Character` and `Resource` are not values there (`unknown-name`), so they are not noted.
    func noteBuiltinUse(_ token: ScriptToken, _ spelling: String) {
        guard references != nil else { return }
        // the written name: an identifier directly followed by a refused `$` (a `type-suffix` error, e.g. `Len$`) is not a $ function
        var written = spelling
        let end = token.offset + token.length
        if token.kind == .identifier && end < tree.source.units.count && tree.source.units[end] == 0x24 { written += "$" }
        guard let builtin = SemanticCatalog.builtin(written), builtin.kind != .builtinType else { return }
        references![token.offset] = .symbol(builtin)
    }

    func noteEvent(_ token: ScriptToken, type: String, event: String) {
        guard references != nil else { return }
        references![token.offset] = .event(type: type, event: event)
    }

    // ───────────────────────────── analyze (§16.7) ─────────────────────────────

    /// Binds the tree recording every resolution, and builds the immutable model. The diagnostics are those of `validate`.
    static func analyze(_ tree: ScriptSyntaxTree, _ environment: ScriptEnvironment?) -> ScriptSemanticModel {
        let binder = Binder(tree, environment)
        binder.references = [:]
        _ = binder.run()
        let diagnostics = tree.hasErrors ? tree.diagnostics : ScriptDiagnosticCodes.normalize(tree.diagnostics + binder.diagnostics)
        return binder.buildModel(diagnostics)
    }

    private func buildModel(_ diagnostics: [ScriptDiagnostic]) -> ScriptSemanticModel {
        var map: [ObjectIdentifier: ScriptSymbol] = [:]
        var all: [ScriptSymbol] = []
        var moduleList: [(start: Int, symbol: ScriptSymbol)] = []
        var scopes: [ScriptSemanticModel.ProcedureScope] = []
        var members: [String: [ScriptSymbol]] = [:]
        let units = tree.source.units

        for symbol in module.values {
            guard let s = moduleSymbol(symbol) else { continue }
            map[ObjectIdentifier(symbol)] = s
            moduleList.append((symbol.span.start, s))
            all.append(s)
        }
        moduleList.sort { $0.start < $1.start }
        let moduleSymbols = moduleList.map(\.symbol)

        for record in records {
            guard let owner = module[CaseInsensitiveKey(record.name)] as? RecordSymbol, owner.type === record else { continue }
            var fields: [ScriptSymbol] = []
            for f in record.fields {
                let s = ScriptSymbol(f.name, .field, type: Binder.typeName(f.type), container: record.name, declaration: f.declaration.name.span,
                                     bounds: Binder.fixedBounds(f.type))
                map[ObjectIdentifier(f.declaration)] = s
                fields.append(s); all.append(s)
            }
            members[ASCII.upper(record.name)] = fields
        }

        for p in procedures {
            guard let declared = module[CaseInsensitiveKey(p.name)], declared === p, let procedure = map[ObjectIdentifier(p)] else { continue }
            var locals: [(start: Int, symbol: ScriptSymbol)] = []
            for symbol in p.scope.values {
                guard let s = Binder.localSymbol(p, symbol) else { continue }
                map[ObjectIdentifier(symbol)] = s
                locals.append((symbol.span.start, s))
                all.append(s)
            }
            for label in p.labels.values {
                let s = ScriptSymbol(label.name, .label, container: p.name, declaration: label.node.name.span)
                map[ObjectIdentifier(label.node)] = s
                locals.append((label.node.name.span.start, s))
                all.append(s)
            }
            locals.sort { $0.start < $1.start }
            // §16.7 scopeAt: from the first token to the end of the `End Sub` / `End Function` line (trailing blanks and comment included)
            let span = p.declaration.span
            var end = span.end
            while end < units.count && units[end] != 0x0A && units[end] != 0x0D { end += 1 }
            scopes.append(.init(procedure: procedure, start: span.start, end: end, locals: locals.map(\.symbol)))
        }

        members["CHARACTER"] = SemanticCatalog.characterMembers
        members["RESOURCE"] = SemanticCatalog.resourceMembers
        members["ERR"] = SemanticCatalog.errMembers
        var interfaces: [ScriptInterfaceDescription] = env?.interfaces ?? []
        for t in hostTypes.values {
            if let i = t.interface, !interfaces.contains(where: { $0 === i }) { interfaces.append(i) }
        }
        for i in interfaces {
            let key = ASCII.upper(i.name)
            if members[key] == nil { members[key] = SemanticCatalog.interfaceMembers(i) }
        }

        var byToken: [Int: ScriptSymbol] = [:]
        for s in all { if let d = s.declaration { byToken[d.start] = s } }
        for (offset, target) in references ?? [:] {
            let s: ScriptSymbol?
            switch target {
            case .symbol(let symbol): s = symbol
            case .member(let member): s = SemanticCatalog.memberSymbol(member, members)
            case .event(let type, let event):
                s = members[ASCII.upper(type)]?.first { $0.kind == .event && ASCII.equalsIgnoringCase($0.name, event) }
            case .declared(let object): s = map[ObjectIdentifier(object)]
            }
            if let s { byToken[offset] = s }
        }

        all.sort { $0.declaration!.start < $1.declaration!.start }
        return ScriptSemanticModel(tree: tree, diagnostics: diagnostics, symbols: all, moduleSymbols: moduleSymbols, procedures: scopes,
                                   byToken: byToken, members: members)
    }

    /// The type name of §16.6; nil when there is none or it did not resolve (also an array of an unresolved element type).
    static func typeName(_ type: BoundType) -> String? {
        if let array = type as? ArrayType { return typeName(array.element).map { _ in array.name } }
        return type is ErrorType || type is UncheckedType || type is VoidType ? nil : type.name
    }

    static func fixedBounds(_ type: BoundType) -> [ScriptArrayBound]? {
        guard let array = type as? ArrayType, array.isFixed == true, let bounds = array.bounds else { return nil }
        return bounds.map { ScriptArrayBound(lower: Int($0.lower), upper: Int($0.upper)) }
    }

    static func passing(_ passing: ParameterPassing) -> ScriptParameterPassing {
        switch passing {
        case .byVal: .byVal
        case .byRef: .byRef
        case .array: .array
        }
    }

    static func parameter(_ p: VariableSymbol) -> ScriptSymbolParameter {
        ScriptSymbolParameter(name: p.name, type: typeName(p.type), passing: passing(p.passing), isOptional: p.isOptional, defaultValue: p.defaultValue)
    }

    private func moduleSymbol(_ symbol: Symbol) -> ScriptSymbol? {
        switch symbol {
        case let p as ProcedureSymbol:
            return ScriptSymbol(p.name, p.isFunction ? .function : .sub, type: p.isFunction ? Binder.typeName(p.returnType) : nil, declaration: p.span,
                                access: p.isPublic ? "Public" : "Private", isEntry: p.isEntry, handler: p.handledEvent?.description,
                                parameters: p.parameters.map(Binder.parameter))
        case let v as VariableSymbol:
            return ScriptSymbol(v.name, .moduleVariable, type: Binder.typeName(v.type), declaration: v.span, isWithEvents: v.isWithEvents,
                                bounds: Binder.fixedBounds(v.type))
        case let c as ConstantSymbol:
            return ScriptSymbol(c.name, .constant, type: Binder.typeName(c.type), declaration: c.span, value: c.value)
        case let r as RecordSymbol:
            return ScriptSymbol(r.name, .record, declaration: r.span)
        case let e as EventSymbol:
            return ScriptSymbol(e.name, .event, declaration: e.span, parameters: e.parameters.enumerated().map { i, x in
                ScriptSymbolParameter(name: x.name, type: e.parameterTypeResolved[i] ? x.type.name : nil, passing: .byVal, isOptional: false, defaultValue: nil)
            })
        default:
            return nil
        }
    }

    private static func localSymbol(_ p: ProcedureSymbol, _ symbol: Symbol) -> ScriptSymbol? {
        switch symbol {
        case let v as VariableSymbol where v.kind == .parameter:
            return ScriptSymbol(v.name, .parameter, type: typeName(v.type), container: p.name, declaration: v.span)
        case let v as VariableSymbol:
            return ScriptSymbol(v.name, v.kind == .static ? .static : .local, type: typeName(v.type), container: p.name, declaration: v.span,
                                bounds: fixedBounds(v.type))
        case let c as ConstantSymbol:
            return ScriptSymbol(c.name, .constant, type: typeName(c.type), container: p.name, declaration: c.span, value: c.value)
        default:
            return nil
        }
    }
}

/// The built-in names (§11, §12.2, §6.1) and the members of the built-in object types as semantic symbols (§16.7).
enum SemanticCatalog {
    private static let l1 = ScriptValue.long(1), l0 = ScriptValue.long(0), lm1 = ScriptValue.long(-1)

    private static func p(_ name: String, _ type: String, _ optional: Bool = false, _ defaultValue: ScriptValue? = nil) -> ScriptSymbolParameter {
        ScriptSymbolParameter(name: name, type: type, passing: nil, isOptional: optional, defaultValue: defaultValue)
    }

    private static func f(_ name: String, _ type: String?, _ ps: ScriptSymbolParameter...) -> ScriptSymbol {
        ScriptSymbol(name, .builtinFunction, type: type, parameters: ps)
    }

    /// `builtins()` in the order of §16.7.
    static let builtins: [ScriptSymbol] = [
        f("Len", "Long", p("s", "String")),
        f("Left$", "String", p("s", "String"), p("n", "Long")),
        f("Right$", "String", p("s", "String"), p("n", "Long")),
        f("Mid$", "String", p("s", "String"), p("start", "Long"), p("length", "Long", true)),
        f("InStr", "Long", p("start", "Long", true, l1), p("s", "String"), p("find", "String")),
        f("InStrRev", "Long", p("s", "String"), p("find", "String"), p("start", "Long", true, lm1)),
        f("UCase$", "String", p("s", "String")),
        f("LCase$", "String", p("s", "String")),
        f("Trim$", "String", p("s", "String")),
        f("LTrim$", "String", p("s", "String")),
        f("RTrim$", "String", p("s", "String")),
        f("Space$", "String", p("n", "Long")),
        f("String$", "String", p("n", "Long"), p("c", "scalar")),
        f("Replace", "String", p("s", "String"), p("find", "String"), p("repl", "String"), p("start", "Long", true, l1), p("count", "Long", true, lm1)),
        f("Asc", "Long", p("s", "String")),
        f("Chr$", "String", p("n", "Long")),
        f("Str$", "String", p("x", "numeric")),
        f("Val", "Double", p("s", "String")),
        f("Hex$", "String", p("n", "Long")),
        f("Oct$", "String", p("n", "Long")),
        f("Abs", "numeric", p("x", "numeric")),
        f("Sgn", "Integer", p("x", "numeric")),
        f("Int", "numeric", p("x", "numeric")),
        f("Fix", "numeric", p("x", "numeric")),
        f("Round", "numeric", p("x", "numeric"), p("digits", "Long", true, l0)),
        f("Sqr", "Double", p("x", "Double")),
        f("Sin", "Double", p("x", "Double")),
        f("Cos", "Double", p("x", "Double")),
        f("Tan", "Double", p("x", "Double")),
        f("Atn", "Double", p("x", "Double")),
        f("Log", "Double", p("x", "Double")),
        f("Exp", "Double", p("x", "Double")),
        f("CByte", "Byte", p("x", "scalar")),
        f("CInt", "Integer", p("x", "scalar")),
        f("CLng", "Long", p("x", "scalar")),
        f("CSng", "Single", p("x", "scalar")),
        f("CDbl", "Double", p("x", "scalar")),
        f("CBool", "Boolean", p("x", "scalar")),
        f("CStr", "String", p("x", "scalar")),
        f("Rnd", "Single"),
        f("LBound", "Long", p("a", "array"), p("d", "Long", true, l1)),
        f("UBound", "Long", p("a", "array"), p("d", "Long", true, l1)),
        f("LoadCharacter", "Character", p("id", "String")),
        f("HostCharacter", "Character", p("name", "String")),
        f("HostObject", nil, p("name", "String")),
        f("LoadResource", "Resource", p("id", "String")),
        f("LoadResString", "String", p("id", "String")),
        ScriptSymbol("Randomize", .builtinSub, parameters: [p("seed", "Long", true)]),
        ScriptSymbol("Pi", .builtinConstant, type: "Double"),
        ScriptSymbol("vbCrLf", .builtinConstant, type: "String"),
        ScriptSymbol("vbLf", .builtinConstant, type: "String"),
        ScriptSymbol("vbTab", .builtinConstant, type: "String"),
        ScriptSymbol("Err", .builtinObject),
    ] + ["Byte", "Integer", "Long", "Single", "Double", "Boolean", "String", "Character", "Resource"].map { ScriptSymbol($0, .builtinType) }

    private static func trimDollar(_ s: String) -> String {
        var s = Substring(s)
        while s.hasSuffix("$") { s = s.dropLast() }
        return String(s)
    }

    /// The built-in name a written name denotes, ignoring case, or nil: a `$` function also without its `$` (§11); a name written with
    /// `$` only when the built-in is spelled with it (`Len$` is no built-in name).
    static func builtin(_ written: String) -> ScriptSymbol? {
        if written.hasSuffix("$") { return builtins.first { $0.name.hasSuffix("$") && ASCII.equalsIgnoringCase($0.name, written) } }
        return builtins.first { ASCII.equalsIgnoringCase(trimDollar($0.name), written) }
    }

    static let errMembers: [ScriptSymbol] = [
        ScriptSymbol("Number", .property, type: "Long", container: "Err", isWritable: false),
        ScriptSymbol("Description", .property, type: "String", container: "Err", isWritable: false),
        ScriptSymbol("Source", .property, type: "String", container: "Err", isWritable: false),
        ScriptSymbol("Clear", .method, container: "Err", parameters: [], isRequest: false),
        ScriptSymbol("Raise", .method, container: "Err", parameters: [p("number", "Long"), p("source", "String", true), p("description", "String", true)],
                     isRequest: false),
    ]

    static func errMember(_ name: String) -> ScriptSymbol? { errMembers.first { ASCII.equalsIgnoringCase($0.name, name) } }

    private static func member(_ m: ObjectMember, _ container: String) -> ScriptSymbol {
        let kind: ScriptSymbolKind = switch m.kind {
        case .method: .method
        case .function: .function
        case .property: .property
        }
        return ScriptSymbol(m.name, kind, type: m.valueType?.name, container: container,
                            parameters: m.kind == .property ? nil : m.parameters.map { p($0.name, $0.type.name, $0.isOptional, $0.defaultValue) },
                            isWritable: m.kind == .property ? m.isWritable : nil, isRequest: m.kind == .method ? m.isRequest : nil)
    }

    private static func eventMember(_ name: String, _ container: String, _ parameters: [ScriptSymbolParameter]) -> ScriptSymbol {
        ScriptSymbol(name, .event, container: container, parameters: parameters)
    }

    static let characterMembers: [ScriptSymbol] =
        MemberCatalog.character.map { member($0, "Character") } + MemberCatalog.characterEvents.map { eventMember($0, "Character", []) }

    static let resourceMembers: [ScriptSymbol] = MemberCatalog.resource.map { member($0, "Resource") }

    static func interfaceMembers(_ description: ScriptInterfaceDescription) -> [ScriptSymbol] {
        let type = ObjectType.host(description.name, description)
        var list: [ScriptSymbol] = []
        for m in description.members { if let found = MemberCatalog.find(type, m.name) { list.append(member(found, description.name)) } }
        for e in description.events { list.append(eventMember(e.name, description.name, e.parameters.map { p($0.name, ScalarType.of($0.type).name) })) }
        return list
    }

    /// The member symbol of a resolved object member, from the member lists of the model.
    static func memberSymbol(_ member: ObjectMember, _ members: [String: [ScriptSymbol]]) -> ScriptSymbol? {
        let container = switch member.owner {
        case .character: "Character"
        case .resource: "Resource"
        case .host: member.interface ?? ""
        }
        return members[ASCII.upper(container)]?.first { $0.kind != .event && ASCII.equalsIgnoringCase($0.name, member.name) }
    }
}
