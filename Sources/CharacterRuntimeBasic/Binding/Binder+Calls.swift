// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

extension Binder {
    // ───────────────────────────── argument lists (§7.3) ─────────────────────────────

    /// Places arguments on parameters: positional first, then named; each parameter at most once (`duplicate-argument`,
    /// `unknown-argument`, `too-many-arguments`, `missing-argument`). Nil (after binding the arguments for errors) when invalid.
    private func placeArguments(_ names: [String], _ optional: [Bool], _ arguments: [ArgumentNode], _ syntax: ScriptNode, _ what: String, _ order: inout [Int]) -> [ArgumentNode?]? {
        var slots = [ArgumentNode?](repeating: nil, count: names.count)
        var valid = true
        var position = 0
        for a in arguments {
            let index: Int
            if let name = a.name {
                guard let i = names.firstIndex(where: { ASCII.equalsIgnoringCase($0, name.text) }) else {
                    report(Codes.unknownArgument, name, "\(Binder.capitalize(what)) has no parameter '\(name.text)' (CharacterScript.md §7.3).")
                    valid = false; _ = bindExpression(a.value); continue
                }
                index = i
            } else {
                index = position
                position += 1
                if index >= names.count {
                    if index == names.count { report(Codes.tooManyArguments, a, "\(Binder.capitalize(what)) takes \(names.count) argument(s) (CharacterScript.md §7.3).") }
                    valid = false; _ = bindExpression(a.value); continue
                }
            }
            if slots[index] != nil {
                report(Codes.duplicateArgument, a, "The parameter '\(names[index])' is given twice (CharacterScript.md §7.3).")
                valid = false; _ = bindExpression(a.value); continue
            }
            slots[index] = a
            order.append(index)
        }
        for i in 0..<names.count where slots[i] == nil && !optional[i] {
            report(Codes.missingArgument, syntax, "\(Binder.capitalize(what)) needs the argument '\(names[i])' (CharacterScript.md §7.3).")
            valid = false
        }
        if valid { return slots }
        for case let a? in slots { _ = bindExpression(a.value) }
        return nil
    }

    /// A call of a script procedure (§7.3, §7.4) with `ByVal`, `ByRef`, array and omitted optional arguments.
    func bindProcedureCall(_ p: ProcedureSymbol, _ arguments: [ArgumentNode], _ syntax: ScriptNode) -> BoundExpression {
        var order: [Int] = []
        guard let slots = placeArguments(p.parameters.map(\.name), p.parameters.map(\.isOptional), arguments, syntax, "'\(p.name)'", &order) else {
            return BoundError(syntax)
        }
        let n = p.parameters.count
        var bound = [BoundArgument?](repeating: nil, count: n)
        var kinds = [ArgumentKind](repeating: .default, count: n)
        var roots = [VariableSymbol?](repeating: nil, count: n)
        var argumentSyntax = [ScriptNode?](repeating: nil, count: n)
        var valid = true
        for i in 0..<n {
            let parameter = p.parameters[i]
            guard let argument = slots[i] else {
                bound[i] = BoundArgument(.default, nil, parameter.defaultValue)
                kinds[i] = .default
                continue
            }
            let value = bindExpression(argument.value)
            argumentSyntax[i] = argument.value
            roots[i] = (value as? BoundReference)?.root
            guard let result = bindArgument(parameter, argument.value, value) else { valid = false; continue }
            bound[i] = result
            kinds[i] = result.kind
            if result.kind == .reference && parameter.type is ObjectType, let root = roots[i] { sourceUnknown.insert(root) }
        }
        if !valid { return BoundError(syntax) }
        recordCall(CallSite(p, kinds, roots, syntax, argumentSyntax))
        return BoundProcedureCall(syntax, p, bound.map { $0! }, order)
    }

    private func bindArgument(_ parameter: VariableSymbol, _ syntax: ScriptExpression, _ value: BoundExpression) -> BoundArgument? {
        if value.type.isLenient || parameter.type.isLenient { return BoundArgument(.temporary, value) }
        let what = "the parameter '\(parameter.name)'"
        switch parameter.passing {
        case .array:
            let element = (parameter.type as! ArrayType).element
            if Binder.assignable(value, syntax), let a = value.type as? ArrayType, TypeFacts.sameType(a.element, element) { return BoundArgument(.array, value) }
            report(Codes.byRefTypeMismatch, syntax, "\(Binder.capitalize(what)) is an array of \(element.name): pass an array variable or field of exactly that element type (CharacterScript.md §5.2).")
            return nil
        case .byVal:
            let v = requireValue(value, syntax)
            if v.type is ArrayType { report(Codes.typeMismatch, syntax, "A whole array can only be passed to an array parameter (CharacterScript.md §5.2)."); return nil }
            let converted = convertAssignment(v, parameter.type, syntax, what)
            return converted is BoundError ? nil : BoundArgument(.value, converted)
        case .byRef:
            if Binder.assignable(value, syntax) {
                if TypeFacts.sameType(value.type, parameter.type) && !(value.type is ArrayType) { return BoundArgument(.reference, value) }
                report(Codes.byRefTypeMismatch, syntax, "A \(value.type.name) variable cannot be passed to the ByRef parameter '\(parameter.name)' of type \(parameter.type.name); pass (expression) to pass a converted copy, or declare the parameter ByVal (CharacterScript.md §7.4).")
                return nil
            }
            let v = requireValue(value, syntax)
            if v.type is ArrayType { report(Codes.typeMismatch, syntax, "A whole array can only be passed to an array parameter (CharacterScript.md §5.2)."); return nil }
            let converted = convertAssignment(v, parameter.type, syntax, what)
            return converted is BoundError ? nil : BoundArgument(.temporary, converted)
        }
    }

    /// By-value arguments of members and events: converted as for assignment; nil for an omitted optional parameter without default;
    /// defaults filled.
    func bindValueArguments(_ parameters: [MemberParameter], _ arguments: [ArgumentNode], _ syntax: ScriptNode, _ what: String, _ order: inout [Int]) -> [BoundExpression?]? {
        order = []
        guard let slots = placeArguments(parameters.map(\.name), parameters.map(\.isOptional), arguments, syntax, what, &order) else { return nil }
        var values: [BoundExpression?] = []
        var valid = true
        for (i, parameter) in parameters.enumerated() {
            guard let argument = slots[i] else {
                values.append(parameter.defaultValue.map { Binder.literal(syntax, $0) })
                continue
            }
            let converted = convertAssignment(bindValue(argument.value), parameter.type, argument.value, "the parameter '\(parameter.name)'")
            if converted is BoundError { valid = false }
            values.append(converted)
        }
        return valid ? values : nil
    }

    func bindMemberCall(_ syntax: ScriptNode, _ target: BoundExpression, _ member: ObjectMember, _ arguments: [ArgumentNode]) -> BoundExpression {
        var order: [Int] = []
        guard let values = bindValueArguments(member.parameters, arguments, syntax, "'\(member.name)'", &order) else { return BoundError(syntax) }
        let call = BoundMemberCall(syntax, target, member, values, order)
        if member.isRequest || member.character == .dismissBalloon || member.owner == .host { recordLease(target, syntax) }
        if member.character == .play || member.character == .playState || member.character == .speak { requestChecks.append((call, currentStatement)) }
        return call
    }

    // ───────────────────────────── built-in functions (§11) ─────────────────────────────

    /// A built-in function, constant or sub by name (the `$` form means the same, §11). Arguments are positional only (decision B.2: a
    /// named argument is `unknown-argument`).
    func bindBuiltin(_ spelling: String, _ arguments: [ArgumentNode], _ syntax: ScriptNode, statement: Bool, parenthesized: Bool) -> BoundExpression {
        let name = Binder.trimDollars(spelling)
        for a in arguments {
            guard let argumentName = a.name else { continue }
            report(Codes.unknownArgument, argumentName, "Built-in functions take positional arguments only (CharacterScript.md §11, decision B.2).")
            bindArgumentsForErrors(arguments)
            return BoundError(syntax)
        }
        func count(_ min: Int, _ max: Int) -> Bool {
            if arguments.count < min {
                report(Codes.missingArgument, syntax, "\(name) needs \(min == max ? "\(min)" : "at least \(min)") argument(s) (CharacterScript.md §11).")
                bindArgumentsForErrors(arguments); return false
            }
            if arguments.count > max {
                report(Codes.tooManyArguments, arguments[max], "\(name) takes \(min == max ? "\(max)" : "at most \(max)") argument(s) (CharacterScript.md §11).")
                bindArgumentsForErrors(arguments); return false
            }
            return true
        }
        func typed(_ i: Int, _ kind: Character) -> BoundExpression? {
            let e = arguments[i].value
            let v = bindValue(e)
            if v.type.isLenient { return nil }
            switch kind {
            case "S":
                if v.type.is(.string) { return v }
                report(Codes.typeMismatch, e, "\(name) needs a String here, not \(v.type.name); use CStr (CharacterScript.md §11)."); return nil
            case "L", "D":
                if v.type.isNumeric { return convert(v, kind == "L" ? ScalarType.long : ScalarType.double, e) }
                report(Codes.typeMismatch, e, "\(name) needs a number here, not \(v.type.name) (CharacterScript.md §11)."); return nil
            case "N":
                if v.type.isNumeric { return v }
                report(Codes.typeMismatch, e, "\(name) needs a number, not \(v.type.name) (CharacterScript.md §11)."); return nil
            default:
                if v.type is ScalarType { return v }
                report(Codes.typeMismatch, e, "\(name) needs a scalar value, not \(v.type.name) (CharacterScript.md §11)."); return nil
            }
        }
        func pure(_ function: BuiltinFunction, _ kinds: String, _ result: BoundType? = nil, optionalFrom: Int = Int.max, _ fills: ScriptValue...) -> BoundExpression {
            let k = Array(kinds)
            if !count(Swift.min(optionalFrom, k.count), k.count) { return BoundError(syntax) }
            var values: [BoundExpression] = []
            var valid = true
            for i in 0..<arguments.count { if let v = typed(i, k[i]) { values.append(v) } else { valid = false } }
            if !valid { return BoundError(syntax) }
            var i = arguments.count
            while i < k.count && i - optionalFrom < fills.count { values.append(Binder.literal(syntax, fills[i - optionalFrom])); i += 1 }
            let type = result ?? values[0].type
            let constant = (function == .len || function == .chr || function == .abs) && values.allSatisfy { $0.constant != nil }
            if constant {
                let args = values.map { $0.constant! }
                return fold(syntax, { try Builtins.evaluate(function, args) }, { BoundBuiltinCall(syntax, function, values, type) })
            }
            return BoundBuiltinCall(syntax, function, values, type)
        }
        func conversion(_ target: ScalarType, _ constant: Bool) -> BoundExpression {
            if !count(1, 1) { return BoundError(syntax) }
            guard let v = typed(0, "X") else { return BoundError(syntax) }
            return convert(v, target, syntax, .explicit, foldable: constant)
        }
        func value(_ value: ScriptValue) -> BoundExpression {
            if !arguments.isEmpty || parenthesized && syntax is InvocationExpression {
                report(Codes.tooManyArguments, syntax, "\(name) is a constant and takes no arguments (CharacterScript.md §11).")
                bindArgumentsForErrors(arguments)
                return BoundError(syntax)
            }
            return Binder.literal(syntax, value)
        }
        let S = ScalarType.string, L = ScalarType.long, D = ScalarType.double
        let upper = ASCII.upper(name)
        switch upper {
        case "LEN": return pure(.len, "S", L)
        case "LEFT": return pure(.left, "SL", S)
        case "RIGHT": return pure(.right, "SL", S)
        case "MID": return pure(.mid, "SLL", S, optionalFrom: 2)
        case "INSTR":
            if arguments.count == 2 {
                guard let c2 = pure(.inStr, "SS", L) as? BoundBuiltinCall else { return BoundError(syntax) }
                return BoundBuiltinCall(syntax, .inStr, [Binder.literal(syntax, .long(1))] + c2.arguments, L)
            }
            return pure(.inStr, "LSS", L, optionalFrom: 2)
        case "INSTRREV": return pure(.inStrRev, "SSL", L, optionalFrom: 2, .long(-1))
        case "UCASE": return pure(.uCase, "S", S)
        case "LCASE": return pure(.lCase, "S", S)
        case "TRIM": return pure(.trim, "S", S)
        case "LTRIM": return pure(.lTrim, "S", S)
        case "RTRIM": return pure(.rTrim, "S", S)
        case "SPACE": return pure(.space, "L", S)
        case "STRING":
            if !count(2, 2) { return BoundError(syntax) }
            let n = typed(0, "L")
            let c = bindValue(arguments[1].value)
            guard let n, !c.type.isLenient else { return BoundError(syntax) }
            if c.type.is(.string) { return BoundBuiltinCall(syntax, .stringOfString, [n, c], S) }
            if c.type.isNumeric { return BoundBuiltinCall(syntax, .stringOfCode, [n, convert(c, L, arguments[1].value)], S) }
            report(Codes.typeMismatch, arguments[1].value, "String$ repeats a String or a character code, not \(c.type.name) (CharacterScript.md §11.1).")
            return BoundError(syntax)
        case "REPLACE": return pure(.replace, "SSSLL", S, optionalFrom: 3, .long(1), .long(-1))
        case "ASC": return pure(.asc, "S", L)
        case "CHR": return pure(.chr, "L", S)
        case "STR": return pure(.str, "N", S)
        case "VAL": return pure(.val, "S", D)
        case "HEX": return pure(.hex, "L", S)
        case "OCT": return pure(.oct, "L", S)
        case "ABS": return pure(.abs, "N")
        case "SGN": return pure(.sgn, "N", ScalarType.integer)
        case "INT": return pure(.int, "N")
        case "FIX": return pure(.fix, "N")
        case "ROUND": return pure(.round, "NL", nil, optionalFrom: 1, .long(0))
        case "SQR": return pure(.sqr, "D", D)
        case "SIN": return pure(.sin, "D", D)
        case "COS": return pure(.cos, "D", D)
        case "TAN": return pure(.tan, "D", D)
        case "ATN": return pure(.atn, "D", D)
        case "LOG": return pure(.log, "D", D)
        case "EXP": return pure(.exp, "D", D)
        case "CBYTE": return conversion(ScalarType.byte, true)
        case "CINT": return conversion(ScalarType.integer, true)
        case "CLNG": return conversion(ScalarType.long, true)
        case "CSNG": return conversion(ScalarType.single, true)
        case "CDBL": return conversion(ScalarType.double, true)
        case "CBOOL": return conversion(ScalarType.boolean, false)
        case "CSTR": return conversion(ScalarType.string, false)
        case "PI": return value(ScriptValue.double(Double.pi)!)
        case "VBCRLF": return value(.string("\r\n"))
        case "VBLF": return value(.string("\n"))
        case "VBTAB": return value(.string("\t"))
        case "RND":
            if !count(0, 0) { return BoundError(syntax) }
            return BoundIntrinsicCall(syntax, .rnd, [], ScalarType.single)
        case "RANDOMIZE":
            if !count(0, 1) { return BoundError(syntax) }
            if arguments.isEmpty { return BoundIntrinsicCall(syntax, .randomize, [nil], VoidType.instance) }
            guard let seed = typed(0, "X") else { return BoundError(syntax) }
            return BoundIntrinsicCall(syntax, .randomize, [convert(seed, L, arguments[0].value, .explicit, foldable: false)], VoidType.instance)
        case "LBOUND", "UBOUND":
            if !count(1, 2) { return BoundError(syntax) }
            let array = bindExpression(arguments[0].value)
            let dimension: BoundExpression? = arguments.count == 2 ? typed(1, "L") : nil
            if array.type.isLenient || arguments.count == 2 && dimension == nil { return BoundError(syntax) }
            if !(array is BoundReference) || !(array.type is ArrayType) {
                report(Codes.typeMismatch, arguments[0].value, "\(name) needs an array (CharacterScript.md §5.2).")
                return BoundError(syntax)
            }
            return BoundIntrinsicCall(syntax, upper == "LBOUND" ? .lBound : .uBound, [array, dimension], L)
        case "LOADCHARACTER", "HOSTCHARACTER", "LOADRESOURCE", "LOADRESSTRING":
            if !count(1, 1) { return BoundError(syntax) }
            guard let id = constantName(arguments[0].value, name) else { return BoundError(syntax) }
            let intrinsic: Intrinsic = switch upper {
            case "LOADCHARACTER": .loadCharacter
            case "HOSTCHARACTER": .hostCharacter
            case "LOADRESOURCE": .loadResource
            default: .loadResString
            }
            resolveObjectName(intrinsic, id, arguments[0].value)
            let type: BoundType = switch intrinsic {
            case .loadResource: ObjectType.resource
            case .loadResString: S
            default: ObjectType.character
            }
            return BoundIntrinsicCall(syntax, intrinsic, [], type, name: id)
        case "HOSTOBJECT":
            bindArgumentsForErrors(arguments)
            report(Codes.typeMismatch, syntax, "HostObject(\"name\") is assigned with Set to a variable of a host interface type, which gives the interface (CharacterScript.md §10.2).")
            return BoundError(syntax)
        case "ERR":
            bindArgumentsForErrors(arguments)
            report(Codes.typeMismatch, syntax, "Err is used through its members: Err.Number, Err.Description, Err.Source, Err.Raise, Err.Clear (CharacterScript.md §12.2).")
            return BoundError(syntax)
        default:
            bindArgumentsForErrors(arguments)
            report(Codes.unknownName, syntax, "'\(spelling)' is not declared.")
            return BoundError(syntax)
        }
    }

    /// The constant String argument of `LoadCharacter`, `HostCharacter`, `HostObject`, `LoadResource` and `LoadResString` (§8.1, §10.3:
    /// `dynamic-name` otherwise).
    private func constantName(_ syntax: ScriptExpression, _ function: String) -> String? {
        let value = bindValue(syntax)
        if value.type.isLenient { return nil }
        if !value.type.is(.string) {
            report(Codes.typeMismatch, syntax, "\(function) takes a String (CharacterScript.md §8.1, §10.3).")
            return nil
        }
        guard let constant = value.constant else {
            report(Codes.dynamicName, syntax, "The argument of \(function) must be a constant String expression, so that tools know every name without running the script (CharacterScript.md §8.1, §10.3).")
            return nil
        }
        return constant.stringValue ?? ""
    }

    /// `Set x = HostObject("name")` (§10.2): the object takes the interface type of the target.
    func bindHostObject(_ invocation: InvocationExpression, _ target: ObjectType) -> BoundExpression {
        if let hostObjectName = invocation.target as? NameExpression { noteBuiltin(hostObjectName.name, "HostObject") }
        for a in invocation.arguments {
            guard let argumentName = a.name else { continue }
            report(Codes.unknownArgument, argumentName, "Built-in functions take positional arguments only (CharacterScript.md §11, decision B.2).")
            return BoundError(invocation)
        }
        if invocation.arguments.count != 1 {
            bindArgumentsForErrors(invocation.arguments)
            report(invocation.arguments.isEmpty ? Codes.missingArgument : Codes.tooManyArguments, invocation, "HostObject takes one argument, the binding name (CharacterScript.md §10.2).")
            return BoundError(invocation)
        }
        guard let name = constantName(invocation.arguments[0].value, "HostObject") else { return BoundError(invocation) }
        if target.kind != .host {
            report(Codes.typeMismatch, invocation, target.kind == .character
                ? "HostObject gives host objects; a character bound by the host is obtained with HostCharacter (CharacterScript.md §8.1)."
                : "HostObject gives host objects, not \(target.name) (CharacterScript.md §10.2).")
            return BoundError(invocation)
        }
        if !hostObjects.contains(where: { ASCII.exactEquals($0.name, name) && ASCII.equalsIgnoringCase($0.interface, target.name) }) { hostObjects.append((name, target.name)) }
        if let bindings = env?.hostObjects {
            let at = invocation.arguments[0].value
            if let binding = bindings.first(where: { ASCII.exactEquals($0.name, name) }) {
                if let interfaces = env?.interfaces, !interfaces.contains(where: { ASCII.equalsIgnoringCase($0.name, binding.interface) }) {
                    report(Codes.unknownInterface, at, "The host object \"\(name)\" has the interface \(binding.interface), which the environment does not describe (CharacterScript.md §10.2, decision J.1).")
                } else if !ASCII.equalsIgnoringCase(binding.interface, target.name) {
                    report(Codes.interfaceMismatch, at, "The host object \"\(name)\" has the interface \(binding.interface), not \(target.name) (CharacterScript.md §10.2).")
                }
            } else {
                report(Codes.hostObjectMissing, at, "The host binds no object named \"\(name)\" (CharacterScript.md §10.1, §10.2).")
            }
        }
        return BoundIntrinsicCall(invocation, .hostObject, [], target, name: name, interface: target.name)
    }

    // ───────────────────────────── Err (§12.2) ─────────────────────────────

    func bindErr(_ m: MemberAccessExpression, _ arguments: [ArgumentNode]?, statement: Bool, _ syntax: ScriptNode) -> BoundExpression {
        let arguments = arguments ?? []
        let member = m.member.text
        if let errName = m.target as? NameExpression { noteBuiltin(errName.name, "Err") }
        if references != nil, let errMember = SemanticCatalog.errMember(member) { noteSymbol(m.member, errMember) }
        let property: Intrinsic? = switch ASCII.upper(member) {
        case "NUMBER": .errNumber
        case "DESCRIPTION": .errDescription
        case "SOURCE": .errSource
        default: nil
        }
        if let p = property {
            if !arguments.isEmpty { bindArgumentsForErrors(arguments); report(Codes.tooManyArguments, arguments[0], "Err.\(member) takes no arguments."); return BoundError(syntax) }
            if statement { report(Codes.typeMismatch, m, "Err.\(member) is a property, not a statement (CharacterScript.md §12.2)."); return BoundError(syntax) }
            return BoundIntrinsicCall(syntax, p, [], p == .errNumber ? ScalarType.long : ScalarType.string)
        }
        if ASCII.equalsIgnoringCase(member, "Clear") {
            if !arguments.isEmpty { bindArgumentsForErrors(arguments); report(Codes.tooManyArguments, arguments[0], "Err.Clear takes no arguments."); return BoundError(syntax) }
            return BoundIntrinsicCall(syntax, .errClear, [], VoidType.instance)
        }
        if ASCII.equalsIgnoringCase(member, "Raise") {
            for a in arguments {
                guard let argumentName = a.name else { continue }
                bindArgumentsForErrors(arguments)
                report(Codes.unknownArgument, argumentName, "Err.Raise takes positional arguments only: number[, source[, description]] (CharacterScript.md §12.2, coordinator decision E.4).")
                return BoundError(syntax)
            }
            if arguments.isEmpty { report(Codes.missingArgument, syntax, "Err.Raise needs an error number (CharacterScript.md §12.2)."); return BoundError(syntax) }
            if arguments.count > 3 {
                bindArgumentsForErrors(arguments)
                report(Codes.tooManyArguments, arguments[3], "Err.Raise takes number[, source[, description]] (CharacterScript.md §12.2).")
                return BoundError(syntax)
            }
            var values: [BoundExpression?] = []
            var valid = true
            for i in 0..<3 {
                if i >= arguments.count { values.append(nil); continue }
                let e = arguments[i].value
                let v = bindValue(e)
                if v.type.isLenient { valid = false; continue }
                if i == 0 ? !v.type.isNumeric : !v.type.is(.string) {
                    report(Codes.typeMismatch, e, i == 0 ? "The error number is a number (CharacterScript.md §12.2)." : "The source and description are Strings (CharacterScript.md §12.2).")
                    valid = false; continue
                }
                values.append(i == 0 ? convert(v, ScalarType.long, e) : v)
            }
            return valid ? BoundIntrinsicCall(syntax, .errRaise, values, VoidType.instance) : BoundError(syntax)
        }
        bindArgumentsForErrors(arguments)
        report(Codes.unknownMember, m.member, "Err has no member '\(member)'; it has Number, Description, Source, Raise and Clear (CharacterScript.md §12.2).")
        return BoundError(syntax)
    }
}
