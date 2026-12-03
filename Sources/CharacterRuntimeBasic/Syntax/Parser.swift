// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

private typealias K = ScriptTokenKind
private typealias C = ScriptDiagnosticCodes

/// The recursive-descent parser of CharacterScript.md §15 with the resolved ambiguities of §15.5. It never executes code. Errors are
/// reported once and the parser recovers at the next logical line (an `InvalidStatement` keeps the tokens of the line); a block whose
/// header cannot be read keeps its body inside an `InvalidStatement`, so later lines still pair with their block ends. Block nesting,
/// `Parallel` nesting and expression size are limited (§17), which also bounds the native recursion depth.
final class Parser {
    private let tokens: [ScriptToken]
    private let limits: ScriptLimits
    private(set) var diagnostics: [ScriptDiagnostic]
    private let source: SourceText
    private var pos = 0
    // open blocks of the current procedure (innermost last), for block ends and nesting limits
    private var open: [Block] = []
    private var parallelDepth = 0
    // expression limits: the first token of the current top-level expression and the recursion depth inside it
    private var expressionStart: ScriptToken?
    private var expressionRecursion = 0
    private var singleLineIf = false

    private enum Block { case procedure, type, `if`, select, `for`, `do`, `while`, with, parallel }

    /// Thrown after a parse error has been reported; caught where the parser recovers.
    private struct SyntaxError: Error {}

    private init(_ source: SourceText, _ tokens: [ScriptToken], _ limits: ScriptLimits, _ diagnostics: [ScriptDiagnostic]) {
        self.source = source; self.tokens = tokens; self.limits = limits; self.diagnostics = diagnostics
    }

    /// Parses the tokens; returns nil when the version is unsupported (the text is then not read further).
    static func parse(_ source: SourceText, _ tokens: [ScriptToken], _ limits: ScriptLimits, _ diagnostics: inout [ScriptDiagnostic]) -> (root: ScriptRoot?, consumedEnd: Int) {
        let parser = Parser(source, tokens, limits, diagnostics)
        let result = parser.parseScript()
        diagnostics = parser.diagnostics
        return result
    }

    // ───────────────────────────── token helpers ─────────────────────────────

    private var current: ScriptToken { tokens[pos] }
    private func peekToken(_ ahead: Int) -> ScriptToken { tokens[min(pos + ahead, tokens.count - 1)] }
    @discardableResult private func take() -> ScriptToken { let t = tokens[pos]; if pos < tokens.count - 1 { pos += 1 }; return t }
    private func `is`(_ kind: K) -> Bool { current.kind == kind }
    private static func isLineEnd(_ kind: K) -> Bool { kind == .newLine || kind == .endOfFile }
    private var atStatementEnd: Bool { Parser.isLineEnd(current.kind) || `is`(.colon) || (singleLineIf && `is`(.else)) }

    @discardableResult
    private func expect(_ e: inout [ScriptSyntaxElement], _ kind: K, _ what: String) throws -> ScriptToken {
        if !`is`(kind) { throw unexpected(what) }
        let t = take(); e.append(t); return t
    }

    private func report(_ code: String, _ at: ScriptToken, _ message: String) { report(code, at.span, message) }
    private func report(_ code: String, _ span: SourceSpan, _ message: String) { diagnostics.append(ScriptDiagnostic(code, .error, span, message)) }

    private func fail(_ code: String, _ at: ScriptToken, _ message: String) -> SyntaxError { report(code, at, message); return SyntaxError() }

    /// The diagnostic for an unexpected token: `not-supported` for the reserved words without meaning (naming the alternative),
    /// `unexpected-token` otherwise.
    private func unexpected(_ expected: String) -> SyntaxError {
        let t = current
        if t.isKeyword, let alternative = Keywords.unsupported(t.kind) { return fail(C.notSupported, t, alternative) }
        let found = t.kind == .newLine ? "the end of the line" : t.kind == .endOfFile ? "the end of the script" : "'\(t.text)'"
        return fail(C.unexpectedToken, t, "\(expected) expected, but \(found) was found.")
    }

    /// An identifier in a declaring position: keywords are `reserved-word` (§4.3).
    private func expectName(_ e: inout [ScriptSyntaxElement], _ what: String) throws -> ScriptToken {
        if current.isKeyword { throw fail(C.reservedWord, current, "'\(current.text)' is a reserved word and cannot be used as a name (CharacterScript.md §4.3).") }
        return try expect(&e, .identifier, what)
    }

    /// Adds the remaining tokens of the logical line (not its line end) to `e`.
    private func skipRestOfLine(_ e: inout [ScriptSyntaxElement]) { while !Parser.isLineEnd(current.kind) { e.append(take()) } }

    private func endLine(_ e: inout [ScriptSyntaxElement]) throws {
        if !Parser.isLineEnd(current.kind) { throw unexpected("The end of the line") }
        if `is`(.newLine) { e.append(take()) }
    }

    /// Recovery: the tokens from `start` to the end of the logical line become an invalid statement.
    private func recover(_ start: Int) -> InvalidStatement {
        pos = start
        var e: [ScriptSyntaxElement] = []
        skipRestOfLine(&e)
        if `is`(.newLine) { e.append(take()) }
        // (the parser never recovers at the end of the script: every caller stands on a token of a line)
        return InvalidStatement(e)
    }

    // ───────────────────────────── module ─────────────────────────────

    private func parseScript() -> (root: ScriptRoot?, consumedEnd: Int) {
        var e: [ScriptSyntaxElement] = []
        var members: [ScriptNode] = []
        var version: VersionDirective?
        if `is`(.version) {
            let start = pos
            do {
                let (v, number) = try parseVersion()
                version = v
                e.append(v)
                // §3.1 (decision G.3): a major other than 1 (there is no version 0), or major 1 with a higher minor
                if v.major != CharacterScript.supportedMajor || v.minor > CharacterScript.supportedMinor {
                    report(C.unsupportedVersion, number.span, "Version \(v.major).\(v.minor) is not supported; this implementation supports CharacterScript \(CharacterScript.supportedMajor).\(CharacterScript.supportedMinor) (CharacterScript.md §3.1).")
                    return (nil, v.span.end)
                }
            } catch {
                let bad = recover(start); e.append(bad); members.append(bad)
            }
        } else {
            report(C.missingVersion, current, "The first line must be 'Version 1.0' (CharacterScript.md §3.1).")
        }
        while !`is`(.endOfFile) { parseModuleLine(&e, &members) }
        e.append(take())
        return (ScriptRoot(e, version, members), source.length)
    }

    private func parseVersion() throws -> (VersionDirective, ScriptToken) {
        var e: [ScriptSyntaxElement] = [take()]
        let number = current
        guard number.kind == .floatLiteral, let (major, minor) = Parser.versionNumber(number.text) else {
            throw unexpected("A version number 'major.minor' (for example 1.0)")
        }
        e.append(take())
        try endLine(&e)
        return (VersionDirective(e, major, minor), number)
    }

    /// Decision B.4: `digits "." digits`, no exponent; major and minor are decimal integers (leading zeros allowed).
    private static func versionNumber(_ text: String) -> (Int, Int)? {
        let bytes = Array(text.utf8)
        guard let dot = bytes.firstIndex(of: UInt8(ascii: ".")), dot > 0, dot != bytes.count - 1 else { return nil }
        let a = bytes[..<dot], b = bytes[(dot + 1)...]
        let isDigit: (UInt8) -> Bool = { $0 >= 0x30 && $0 <= 0x39 }
        guard a.allSatisfy(isDigit), b.allSatisfy(isDigit) else { return nil }
        func number(_ digits: ArraySlice<UInt8>) -> Int {
            let d = digits.drop { $0 == 0x30 }
            if d.isEmpty { return 0 }
            if d.count > 9 { return Int(Int32.max) }
            return d.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        }
        return (number(a), number(b))
    }

    private func parseModuleLine(_ e: inout [ScriptSyntaxElement], _ members: inout [ScriptNode]) {
        let start = pos
        do {
            let node: ScriptNode
            switch current.kind {
            case .option: node = try parseOption()
            case .const: node = try parseConst(moduleLevel: true)
            case .dim: node = try parseDim(moduleLevel: true)
            case .event: node = try parseEvent()
            case .type: node = try parseType(nil)
            case .sub, .function: node = parseProcedure(nil)
            case .private:
                switch peekToken(1).kind {
                case .type: node = try parseType(take())
                case .sub, .function: node = parseProcedure(take())
                case .identifier: throw fail(C.notSupported, current, "Module variables are declared with Dim (CharacterScript.md §5.1).")
                default: throw unexpectedAfter()
                }
            case .public:
                switch peekToken(1).kind {
                case .sub, .function: node = parseProcedure(take())
                case .type: node = try publicType()
                case .identifier: throw fail(C.notSupported, current, "Module variables are declared with Dim; hosts reach scripts through entry points and events (CharacterScript.md §5.1).")
                default: throw unexpectedAfter()
                }
            default:
                if closerLine() != nil { throw fail(C.blockMismatch, current, "'\(lineText())' has no matching block start.") }
                if current.isKeyword, let alternative = Keywords.unsupported(current.kind) { throw fail(C.notSupported, current, alternative) }
                switch current.kind {
                case .identifier, .dot, .stringFunctionName, .call, .let, .set, .if, .for, .do, .while, .select, .with, .parallel, .reDim, .erase,
                     .exit, .on, .resume, .raiseEvent, .sleep, .wait, .unload, .doEvents, .end, .static:
                    throw fail(C.unexpectedToken, current, "Executable statements and Static declarations must be inside a procedure (CharacterScript.md §3.1).")
                default:
                    throw unexpected("A declaration or a procedure")
                }
            }
            e.append(node); members.append(node)
        } catch {
            let bad = recover(start); e.append(bad); members.append(bad)
        }
    }

    private func unexpectedAfter() -> SyntaxError { take(); return unexpected("Sub, Function or Type") }

    /// `Public Type` (decision I.2): reported once as `not-supported` at `Public`, then parsed as a type declaration so that its fields
    /// and `End Type` give no follow-on diagnostics.
    private func publicType() throws -> TypeDeclaration {
        report(C.notSupported, current, "Records cannot be Public: they do not cross the host boundary; write Private Type or Type (CharacterScript.md §5.3).")
        return try parseType(take())
    }

    private func lineText() -> String {
        var i = pos
        var parts: [String] = []
        while i < tokens.count && !Parser.isLineEnd(tokens[i].kind) && parts.count < 2 { parts.append(tokens[i].text); i += 1 }
        return parts.joined(separator: " ")
    }

    private func parseOption() throws -> OptionExplicitStatement {
        var e: [ScriptSyntaxElement] = [take()]
        if `is`(.identifier) && ASCII.equalsIgnoringCase(current.text, "Explicit") {
            current.tokenClass = .keyword; e.append(take())
        } else if `is`(.identifier) && ["BASE", "COMPARE", "PRIVATE"].contains(ASCII.upper(current.text)) {
            throw fail(C.notSupported, current, "Option \(current.text) is not available: there is one language definition (CharacterScript.md §2).")
        } else {
            throw unexpected("'Explicit'")
        }
        try endLine(&e)
        return OptionExplicitStatement(e)
    }

    private func parseEvent() throws -> EventDeclaration {
        var e: [ScriptSyntaxElement] = [take()]
        let name = try expectName(&e, "An event name")
        let parameters = `is`(.openParen) ? try parseParameterList(&e, isEvent: true) : []
        try endLine(&e)
        return EventDeclaration(e, name, parameters)
    }

    private func parseType(_ access: ScriptToken?) throws -> TypeDeclaration {
        var e: [ScriptSyntaxElement] = []
        if let access { e.append(access) }
        let isPrivate = access?.kind == .private
        e.append(take())
        let name = try expectName(&e, "A record type name")
        try endLine(&e)
        var fields: [FieldDeclarator] = []
        open.append(.type)
        defer { open.removeLast() }
        while true {
            if `is`(.end) && peekToken(1).kind == .type { break }
            if `is`(.endOfFile) || closerLine() != nil {
                report(C.blockMismatch, current, "'End Type' expected (CharacterScript.md §5.3).")
                return TypeDeclaration(e, isPrivate, name, fields)
            }
            let start = pos
            do {
                var fe: [ScriptSyntaxElement] = []
                let fieldName = try expectName(&fe, "A field name")
                var bounds: [ArrayBound]?
                if `is`(.openParen) {
                    if peekToken(1).kind == .closeParen {
                        throw fail(C.notSupported, current, "Dynamic array fields are not available in version 1; give the field constant bounds (CharacterScript.md §5.3, §19).")
                    }
                    fe.append(take()); bounds = try parseDimList(&fe); try expect(&fe, .closeParen, "')'")
                }
                let type = try parseAsType(&fe, allowMissing: true)
                let field = FieldDeclarator(fe, fieldName, bounds, type)
                e.append(field); fields.append(field)
                try endLine(&e)
            } catch {
                e.append(recover(start))
            }
        }
        e.append(take()); e.append(take())
        _ = header(&e) { _ in }
        return TypeDeclaration(e, isPrivate, name, fields)
    }

    private func parseProcedure(_ access: ScriptToken?) -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        if let access { e.append(access) }
        let keyword = take(); e.append(keyword)
        let isFunction = keyword.kind == .function
        var name: ScriptToken?
        var returnType: ScriptToken?
        var parameters: [ParameterDeclaration] = []
        var failed = false
        do {
            name = try expectName(&e, isFunction ? "A function name" : "A procedure name")
            if `is`(.openParen) { parameters = try parseParameterList(&e, isEvent: false) }
            if isFunction {
                returnType = try parseAsType(&e, allowMissing: true)
                if `is`(.openParen) { throw fail(C.notSupported, current, "A Function cannot return an array (CharacterScript.md §5.2).") }
            }
            try endLine(&e)
        } catch {
            failed = true
            skipRestOfLine(&e)
            if `is`(.newLine) { e.append(take()) }
        }
        open.removeAll(); parallelDepth = 0
        open.append(.procedure)
        let body = parseBody(&e)
        open.removeAll()
        if `is`(.end) && (peekToken(1).kind == .sub || peekToken(1).kind == .function) {
            if (peekToken(1).kind == .function) != isFunction {
                report(C.blockMismatch, current, isFunction ? "'End Function' expected." : "'End Sub' expected.")
            }
            e.append(take()); e.append(take())
            if !Parser.isLineEnd(current.kind) { report(C.unexpectedToken, current, "The end of the line expected."); skipRestOfLine(&e) }
            if `is`(.newLine) { e.append(take()) }
        } else {
            report(C.blockMismatch, current, isFunction ? "'End Function' expected (CharacterScript.md §7.3)." : "'End Sub' expected (CharacterScript.md §7.3).")
        }
        guard !failed, let name else { return InvalidStatement(e) }
        return isFunction ? FunctionProcedure(e, access, name, parameters, returnType, body) : SubProcedure(e, access, name, parameters, body)
    }

    private func parseParameterList(_ e: inout [ScriptSyntaxElement], isEvent: Bool) throws -> [ParameterDeclaration] {
        e.append(take())
        var result: [ParameterDeclaration] = []
        var optionalSeen = false
        if !`is`(.closeParen) {
            while true {
                let p = try parseParameter(isEvent: isEvent)
                if optionalSeen && !p.isOptional {
                    report(C.unexpectedToken, p.span, "Optional parameters must follow the required ones (CharacterScript.md §7.3).")
                    throw SyntaxError()
                }
                if p.isOptional { optionalSeen = true }
                result.append(p); e.append(p)
                if !`is`(.comma) { break }
                e.append(take())
            }
        }
        try expect(&e, .closeParen, "')'")
        return result
    }

    private func parseParameter(isEvent: Bool) throws -> ParameterDeclaration {
        var e: [ScriptSyntaxElement] = []
        var optional = false
        var passing: ScriptToken?
        if `is`(.paramArray) { throw fail(C.notSupported, current, Keywords.unsupported(.paramArray)!) }
        if `is`(.optional) {
            if isEvent { throw fail(C.notSupported, current, "Event parameters cannot be Optional (CharacterScript.md §9.5).") }
            optional = true; e.append(take())
        }
        if `is`(.byVal) || `is`(.byRef) {
            if isEvent && `is`(.byRef) { throw fail(C.notSupported, current, "Event parameters are ByVal (CharacterScript.md §5.1, §9.5).") }
            let p = take(); passing = p; e.append(p)
        } else if isEvent {
            throw fail(C.notSupported, current, "Event parameters are passed by value: write ByVal (CharacterScript.md §5.1, §9.5).")
        }
        let name = try expectName(&e, "A parameter name")
        var isArray = false
        if `is`(.openParen) {
            if isEvent { throw fail(C.notSupported, current, "Event parameters are scalars (CharacterScript.md §9.5).") }
            e.append(take()); try expect(&e, .closeParen, "')' (an array parameter is written Name() As Type)"); isArray = true
        }
        let type = try parseAsType(&e, allowMissing: true)
        var defaultValue: ScriptExpression?
        if `is`(.equals) {
            if !optional { throw fail(C.unexpectedToken, current, "Only Optional parameters have a default value (CharacterScript.md §7.3).") }
            e.append(take())
            let d = try parseTopExpression(); defaultValue = d; e.append(d)
        } else if optional {
            throw fail(C.unexpectedToken, current, "An Optional parameter needs a default value: '= constant' (CharacterScript.md §7.3).")
        }
        return ParameterDeclaration(e, optional, passing, name, isArray, type, defaultValue)
    }

    /// `As type-name`; with `allowMissing` a missing `As` is left to the binder (`missing-type`).
    private func parseAsType(_ e: inout [ScriptSyntaxElement], allowMissing: Bool) throws -> ScriptToken? {
        if !`is`(.as) {
            if allowMissing { return nil }
            throw unexpected("'As'")
        }
        e.append(take())
        if `is`(.new) { throw fail(C.notSupported, current, Keywords.unsupported(.new)!) }
        switch current.kind {
        case .byte, .integer, .long, .single, .double, .boolean, .string, .identifier:
            let type = take(); e.append(type)
            type.tokenClass = .typeName
            if type.kind == .string && `is`(.asterisk) { throw fail(C.notSupported, current, "Fixed-length strings are not available (CharacterScript.md §2).") }
            return type
        default:
            if current.isKeyword, let alternative = Keywords.unsupported(current.kind) { throw fail(C.notSupported, current, alternative) }
            throw unexpected("A type name")
        }
    }

    private func parseDimList(_ e: inout [ScriptSyntaxElement]) throws -> [ArrayBound] {
        var bounds: [ArrayBound] = []
        while true {
            var be: [ScriptSyntaxElement] = []
            let first = try parseTopExpression(); be.append(first)
            let bound: ArrayBound
            if `is`(.to) {
                be.append(take()); let upper = try parseTopExpression(); be.append(upper); bound = ArrayBound(be, first, upper)
            } else {
                bound = ArrayBound(be, nil, first)
            }
            bounds.append(bound); e.append(bound)
            if !`is`(.comma) { break }
            e.append(take())
        }
        return bounds
    }

    private func parseVariable() throws -> VariableDeclarator {
        var e: [ScriptSyntaxElement] = []
        let name = try expectName(&e, "A variable name")
        var bounds: [ArrayBound]?
        if `is`(.openParen) {
            e.append(take())
            bounds = `is`(.closeParen) ? [] : try parseDimList(&e)
            try expect(&e, .closeParen, "')'")
        }
        let type = try parseAsType(&e, allowMissing: true)
        return VariableDeclarator(e, name, bounds, type)
    }

    private func parseDim(moduleLevel: Bool) throws -> DimStatement {
        var e: [ScriptSyntaxElement] = [take()]
        var withEvents = false
        if `is`(.withEvents) {
            if !moduleLevel { throw fail(C.unexpectedToken, current, "Dim WithEvents is allowed only at module level (CharacterScript.md §5.1).") }
            withEvents = true; e.append(take())
        }
        let variables = try parseVariableList(&e)
        if moduleLevel { try endLine(&e) }
        return DimStatement(e, withEvents, variables)
    }

    private func parseVariableList(_ e: inout [ScriptSyntaxElement]) throws -> [VariableDeclarator] {
        var variables: [VariableDeclarator] = []
        while true {
            let v = try parseVariable(); variables.append(v); e.append(v)
            if !`is`(.comma) { break }
            e.append(take())
        }
        return variables
    }

    private func parseConst(moduleLevel: Bool) throws -> ConstStatement {
        var e: [ScriptSyntaxElement] = [take()]
        var items: [ConstantDeclarator] = []
        while true {
            var ce: [ScriptSyntaxElement] = []
            let name = try expectName(&ce, "A constant name")
            let type = try parseAsType(&ce, allowMissing: true)
            try expect(&ce, .equals, "'='")
            let value = try parseTopExpression(); ce.append(value)
            let item = ConstantDeclarator(ce, name, type, value)
            items.append(item); e.append(item)
            if !`is`(.comma) { break }
            e.append(take())
        }
        if moduleLevel { try endLine(&e) }
        return ConstStatement(e, items)
    }

    // ───────────────────────────── bodies and blocks ─────────────────────────────

    /// Classifies a line that ends or continues a block: returns the block kind it belongs to, or nil.
    private func closerLine() -> Block? {
        let t = current, n = peekToken(1)
        switch t.kind {
        case .end:
            switch n.kind {
            case .if: return .if
            case .select: return .select
            case .with: return .with
            case .parallel: return .parallel
            case .sub, .function: return .procedure
            case .type: return .type
            default: return nil
            }
        case .elseIf, .else: return .if
        case .case: return .select
        case .next: return .for
        case .loop: return .do
        case .wend: return .while
        case .branch: return .parallel
        case .sub, .function: return .procedure
        case .private, .public: return n.kind == .sub || n.kind == .function || n.kind == .type ? .procedure : nil
        case .type, .event: return .procedure
        default: return nil
        }
    }

    /// Parses body lines until a line that ends or continues an open block (or the end of the script).
    private func parseBody(_ e: inout [ScriptSyntaxElement]) -> [ScriptNode] {
        var items: [ScriptNode] = []
        while !`is`(.endOfFile) {
            if let closer = closerLine() {
                if open.contains(closer) { return items }
                // decision I.1: a block end that does not match the innermost open block closes that block (see close)
                if isBlockEndLine(), let last = open.last, last != .procedure && last != .type { return items }
                report(C.blockMismatch, current, "'\(lineText())' has no matching block start.")
                let bad = recover(pos); e.append(bad); items.append(bad)
                continue
            }
            parseBodyLine(&e, &items)
        }
        return items
    }

    private func parseBodyLine(_ e: inout [ScriptSyntaxElement], _ items: inout [ScriptNode]) {
        let start = pos, elementCount = e.count, itemCount = items.count
        do {
            if `is`(.identifier) && peekToken(1).kind == .colon {
                var le: [ScriptSyntaxElement] = []
                let name = take(); name.tokenClass = .label
                le.append(name); le.append(take())
                let label = LabelNode(le, name)
                e.append(label); items.append(label)
                if Parser.isLineEnd(current.kind) { if `is`(.newLine) { e.append(take()) }; return }
                report(C.labelNotAlone, name, "A label must stand alone on its line; write the statement on the next line, or use Call to call a procedure (CharacterScript.md §4.2).")
            }
            if let block = blockStart() {
                let node = parseBlock(block)
                e.append(node); items.append(node)
                return
            }
            try parseStatementList(&e, &items)
            try endLine(&e)
        } catch {
            e.removeSubrange(elementCount...)
            items.removeSubrange(itemCount...)
            let bad = recover(start); e.append(bad); items.append(bad)
        }
    }

    /// The block a line starts, or nil. An `If` line is a block when `Then` is its last token (§15.5 rule 6).
    private func blockStart() -> Block? {
        switch current.kind {
        case .if: return lastTokenOfLine().kind == .then ? .if : nil
        case .select: return .select
        case .for: return .for
        case .do: return .do
        case .while: return .while
        case .with: return .with
        case .parallel: return .parallel
        default: return nil
        }
    }

    private func lastTokenOfLine() -> ScriptToken {
        var i = pos
        while i + 1 < tokens.count && !Parser.isLineEnd(tokens[i + 1].kind) { i += 1 }
        return tokens[i]
    }

    private func parseBlock(_ block: Block) -> ScriptNode {
        let headerToken = current
        let nesting = open.filter { $0 != .procedure }.count + 1
        if nesting > limits.maxBlockNesting {
            return skipBlock(headerToken, "Blocks may be nested at most \(limits.maxBlockNesting) deep (CharacterScript.md §17).")
        }
        if block == .parallel && parallelDepth + 1 > limits.maxParallelNesting {
            return skipBlock(headerToken, "Parallel blocks may be nested at most \(limits.maxParallelNesting) deep (CharacterScript.md §9.4).")
        }
        open.append(block)
        if block == .parallel { parallelDepth += 1 }
        defer {
            open.removeLast()
            if block == .parallel { parallelDepth -= 1 }
        }
        switch block {
        case .if: return parseIfBlock()
        case .select: return parseSelect()
        case .for: return parseFor()
        case .do: return parseDo()
        case .while: return parseWhile()
        case .with: return parseWith()
        default: return parseParallel()
        }
    }

    /// Reports `nesting-too-deep` and keeps the whole block (up to its matching end) as one invalid statement without parsing it, so that
    /// hostile nesting cannot exhaust the parser's stack.
    private func skipBlock(_ headerToken: ScriptToken, _ message: String) -> InvalidStatement {
        report(C.nestingTooDeep, headerToken, message)
        var e: [ScriptSyntaxElement] = []
        var depth = 0
        while !`is`(.endOfFile) {
            if blockStart() != nil { depth += 1 }
            else if (`is`(.end) && [.if, .select, .with, .parallel].contains(peekToken(1).kind)) || `is`(.next) || `is`(.loop) || `is`(.wend) { depth -= 1 }
            else if let c = closerLine(), c == .procedure || c == .type { break }
            skipRestOfLine(&e)
            if `is`(.newLine) { e.append(take()) }
            if depth <= 0 { break }
        }
        return InvalidStatement(e)
    }

    /// Parses a block header part; on error the rest of the line is kept and the block becomes invalid.
    private func header(_ e: inout [ScriptSyntaxElement], _ action: (inout [ScriptSyntaxElement]) throws -> Void) -> Bool {
        let count = e.count, start = pos
        do {
            try action(&e)
            try endLine(&e)
            return true
        } catch {
            e.removeSubrange(count...)
            pos = start
            skipRestOfLine(&e)
            if `is`(.newLine) { e.append(take()) }
            return false
        }
    }

    /// Consumes the end of a block (`first` [`second`]); reports `block-mismatch` when another line stands there.
    private func close(_ e: inout [ScriptSyntaxElement], _ first: K, _ second: K?, _ text: String) -> Bool {
        if `is`(first) && (second == nil || peekToken(1).kind == second) {
            e.append(take())
            if second != nil { e.append(take()) }
            return true
        }
        report(C.blockMismatch, current, "'\(text)' expected.")
        if isBlockEndLine() {
            // decision I.1: the wrong block end closes the innermost block (which becomes invalid)
            skipRestOfLine(&e)
            if `is`(.newLine) { e.append(take()) }
        }
        return false
    }

    /// True on a line that ends a block statement: `End If|Select|With|Parallel`, `Next`, `Loop`, `Wend`.
    private func isBlockEndLine() -> Bool {
        `is`(.next) || `is`(.loop) || `is`(.wend) || (`is`(.end) && [.if, .select, .with, .parallel].contains(peekToken(1).kind))
    }

    private func parseIfBlock() -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        var condition: ScriptExpression?
        var ok = header(&e) { e in
            e.append(take()); let c = try parseTopExpression(); condition = c; e.append(c); try expect(&e, .then, "'Then'")
        }
        let body = parseBody(&e)
        var elseIfs: [ElseIfClause] = []
        var elseClause: ElseClause?
        while `is`(.elseIf) && elseClause == nil {
            var ce: [ScriptSyntaxElement] = []
            var c: ScriptExpression?
            let cok = header(&ce) { ce in
                ce.append(take()); let x = try parseTopExpression(); c = x; ce.append(x); try expect(&ce, .then, "'Then'")
            }
            let cbody = parseBody(&ce)
            if cok, let c { let clause = ElseIfClause(ce, c, cbody); elseIfs.append(clause); e.append(clause) }
            else { ok = false; e.append(InvalidStatement(ce)) }
        }
        if `is`(.else) {
            var ce: [ScriptSyntaxElement] = []
            let cok = header(&ce) { ce in ce.append(take()) }
            let cbody = parseBody(&ce)
            if cok { let clause = ElseClause(ce, body: cbody); elseClause = clause; e.append(clause) }
            else { ok = false; e.append(InvalidStatement(ce)) }
            if `is`(.elseIf) || `is`(.else) { report(C.blockMismatch, current, "'End If' expected: Else must be the last clause."); ok = false }
        }
        if close(&e, .end, .if, "End If") { ok = header(&e) { _ in } && ok }
        guard ok, let condition else { return InvalidStatement(e) }
        return IfBlock(e, condition, body, elseIfs, elseClause)
    }

    private func parseSelect() -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        var selector: ScriptExpression?
        var ok = header(&e) { e in
            e.append(take()); try expect(&e, .case, "'Case'"); let s = try parseTopExpression(); selector = s; e.append(s)
        }
        var cases: [CaseClause] = []
        var elseClause: CaseElseClause?
        if !`is`(.case) && !(`is`(.end) && peekToken(1).kind == .select) && !`is`(.endOfFile) {
            report(C.unexpectedToken, current, "'Case' expected: nothing may stand between Select Case and the first Case (CharacterScript.md §15.3).")
            ok = false
            var junk: [ScriptSyntaxElement] = []
            var items: [ScriptNode] = []
            while !`is`(.case) && !`is`(.endOfFile) && !(closerLine().map { open.contains($0) } ?? false) { parseBodyLine(&junk, &items) }
            e.append(InvalidStatement(junk))
        }
        while `is`(.case) {
            var ce: [ScriptSyntaxElement] = []
            let isElse = peekToken(1).kind == .else
            var caseItems: [ScriptNode] = []
            let cok = header(&ce) { ce in
                ce.append(take())
                if isElse { ce.append(take()); return }
                while true {
                    let item = try parseCaseItem(); caseItems.append(item); ce.append(item)
                    if !`is`(.comma) { break }
                    ce.append(take())
                }
            }
            let body = parseBody(&ce)
            if !cok { ok = false; e.append(InvalidStatement(ce)) }
            else if elseClause != nil {
                ok = false
                if let first = ce.first?.firstToken { report(C.blockMismatch, first, "'End Select' expected: Case Else must be the last clause.") }
                e.append(InvalidStatement(ce))
            } else if isElse { let clause = CaseElseClause(ce, body: body); elseClause = clause; e.append(clause) }
            else { let clause = CaseClause(ce, caseItems, body); cases.append(clause); e.append(clause) }
        }
        if close(&e, .end, .select, "End Select") { ok = header(&e) { _ in } && ok }
        guard ok, let selector else { return InvalidStatement(e) }
        return SelectBlock(e, selector, cases, elseClause)
    }

    private func parseCaseItem() throws -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        if `is`(.is) {
            e.append(take())
            guard [.equals, .notEquals, .less, .greater, .lessOrEqual, .greaterOrEqual].contains(current.kind) else {
                throw unexpected("A comparison operator (= <> < > <= >=)")
            }
            let op = take(); e.append(op)
            let value = try parseTopExpression(); e.append(value)
            return CaseIsItem(e, op, value)
        }
        let first = try parseTopExpression(); e.append(first)
        if !`is`(.to) { return CaseValueItem(e, first) }
        e.append(take())
        let upper = try parseTopExpression(); e.append(upper)
        return CaseRangeItem(e, first, upper)
    }

    private func parseFor() -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        var variable: ScriptToken?
        var start: ScriptExpression?, end: ScriptExpression?, step: ScriptExpression?
        var ok = header(&e) { e in
            e.append(take())
            if `is`(.each) { throw fail(C.notSupported, current, Keywords.unsupported(.each)!) }
            variable = try expectName(&e, "A loop variable")
            try expect(&e, .equals, "'='")
            let s = try parseTopExpression(); start = s; e.append(s)
            try expect(&e, .to, "'To'")
            let x = try parseTopExpression(); end = x; e.append(x)
            if `is`(.step) { e.append(take()); let st = try parseTopExpression(); step = st; e.append(st) }
        }
        let body = parseBody(&e)
        var next: ScriptToken?
        if close(&e, .next, nil, "Next") {
            ok = header(&e) { e in
                if `is`(.identifier) {
                    let n = take(); next = n; e.append(n)
                    if let variable, !ASCII.equalsIgnoringCase(n.text, variable.text) {
                        throw fail(C.blockMismatch, n, "'Next \(variable.text)' expected: Next names the variable of the innermost For.")
                    }
                }
            } && ok
        }
        guard ok, let variable, let start, let end else { return InvalidStatement(e) }
        return ForBlock(e, variable, start, end, step, body, next)
    }

    private func parseLoopCondition() throws -> LoopCondition? {
        if !`is`(.while) && !`is`(.until) { return nil }
        var e: [ScriptSyntaxElement] = []
        let keyword = take(); e.append(keyword)
        let condition = try parseTopExpression(); e.append(condition)
        return LoopCondition(e, keyword.kind == .until, condition)
    }

    private func parseDo() -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        var doCondition: LoopCondition?, loopCondition: LoopCondition?
        var ok = header(&e) { e in
            e.append(take()); doCondition = try parseLoopCondition(); if let d = doCondition { e.append(d) }
        }
        let body = parseBody(&e)
        if close(&e, .loop, nil, "Loop") {
            ok = header(&e) { e in
                if (`is`(.while) || `is`(.until)) && doCondition != nil {
                    throw fail(C.unexpectedToken, current, "A Do loop has a condition at one end at most (CharacterScript.md §7.2).")
                }
                loopCondition = try parseLoopCondition(); if let l = loopCondition { e.append(l) }
            } && ok
        }
        return ok ? DoBlock(e, doCondition, body, loopCondition) : InvalidStatement(e)
    }

    private func parseWhile() -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        var condition: ScriptExpression?
        var ok = header(&e) { e in e.append(take()); let c = try parseTopExpression(); condition = c; e.append(c) }
        let body = parseBody(&e)
        if close(&e, .wend, nil, "Wend") { ok = header(&e) { _ in } && ok }
        guard ok, let condition else { return InvalidStatement(e) }
        return WhileBlock(e, condition, body)
    }

    private func parseWith() -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        var expression: ScriptExpression?
        var ok = header(&e) { e in e.append(take()); let x = try parseTopExpression(); expression = x; e.append(x) }
        let body = parseBody(&e)
        if close(&e, .end, .with, "End With") { ok = header(&e) { _ in } && ok }
        guard ok, let expression else { return InvalidStatement(e) }
        return WithBlock(e, expression, body)
    }

    private func parseParallel() -> ScriptNode {
        var e: [ScriptSyntaxElement] = []
        var any = false
        var ok = header(&e) { e in e.append(take()); if `is`(.any) { any = true; e.append(take()) } }
        var branches: [BranchClause] = []
        if !`is`(.branch) && !`is`(.endOfFile) {
            report(C.unexpectedToken, current, "'Branch' expected: nothing may stand between Parallel and the first Branch (CharacterScript.md §9.4).")
            ok = false
            var junk: [ScriptSyntaxElement] = []
            var items: [ScriptNode] = []
            while !`is`(.branch) && !`is`(.endOfFile) && !(closerLine().map { open.contains($0) } ?? false) { parseBodyLine(&junk, &items) }
            e.append(InvalidStatement(junk))
        }
        while `is`(.branch) {
            var ce: [ScriptSyntaxElement] = []
            let cok = header(&ce) { ce in ce.append(take()) }
            let body = parseBody(&ce)
            if cok { let branch = BranchClause(ce, body: body); branches.append(branch); e.append(branch) }
            else { ok = false; e.append(InvalidStatement(ce)) }
        }
        if `is`(.end) && peekToken(1).kind == .parallel && branches.count < 2 && ok {
            report(C.unexpectedToken, current, "A Parallel block needs at least two Branch sections (CharacterScript.md §9.4).")
            ok = false
        }
        if close(&e, .end, .parallel, "End Parallel") { ok = header(&e) { _ in } && ok }
        return ok ? ParallelBlock(e, any, branches) : InvalidStatement(e)
    }

    // ───────────────────────────── statements ─────────────────────────────

    /// `statement-list`: simple statements separated by `:`, possibly ending in a single-line `If`. A trailing `:` (for example before a
    /// `Rem` comment) is allowed.
    private func parseStatementList(_ e: inout [ScriptSyntaxElement], _ items: inout [ScriptNode]) throws {
        while true {
            let statement: ScriptStatement = `is`(.if) ? try parseSingleLineIf() : try parseSimpleStatement()
            e.append(statement); items.append(statement)
            if statement is SingleLineIfStatement { return }
            if !`is`(.colon) { return }
            e.append(take())
            if Parser.isLineEnd(current.kind) { return }
        }
    }

    private func parseSingleLineIf() throws -> SingleLineIfStatement {
        if singleLineIf { throw fail(C.nestedSingleLineIf, current, "A single-line If cannot contain another If; use a block If (CharacterScript.md §15.5).") }
        var e: [ScriptSyntaxElement] = [take()]
        let condition = try parseTopExpression(); e.append(condition)
        try expect(&e, .then, "'Then'")
        singleLineIf = true
        defer { singleLineIf = false }
        let thenStatements = try parseInlineList(&e)
        var elseStatements: [ScriptStatement]?
        if `is`(.else) { e.append(take()); elseStatements = try parseInlineList(&e) }
        if !Parser.isLineEnd(current.kind) { throw unexpected("The end of the line") }
        return SingleLineIfStatement(e, condition, thenStatements, elseStatements)
    }

    private func parseInlineList(_ e: inout [ScriptSyntaxElement]) throws -> [ScriptStatement] {
        var list: [ScriptStatement] = []
        while true {
            if `is`(.if) { throw fail(C.nestedSingleLineIf, current, "A single-line If cannot contain another If; use a block If (CharacterScript.md §15.5).") }
            let s = try parseSimpleStatement(); list.append(s); e.append(s)
            if !`is`(.colon) { return list }
            e.append(take())
            if Parser.isLineEnd(current.kind) { return list }
        }
    }

    private func parseSimpleStatement() throws -> ScriptStatement {
        let t = current
        switch t.kind {
        case .dim: return try parseDim(moduleLevel: false)
        case .static:
            var e: [ScriptSyntaxElement] = [take()]
            let v = try parseVariableList(&e)
            return StaticStatement(e, v)
        case .const: return try parseConst(moduleLevel: false)
        case .reDim: return try parseReDim()
        case .erase:
            var e: [ScriptSyntaxElement] = [take()]
            var targets: [ScriptExpression] = []
            while true { let d = try parseTopDesignator(); targets.append(d); e.append(d); if !`is`(.comma) { break }; e.append(take()) }
            return EraseStatement(e, targets)
        case .let:
            var e: [ScriptSyntaxElement] = [take()]
            let target = try parseTopDesignator(); e.append(target)
            try expect(&e, .equals, "'='")
            let value = try parseTopExpression(); e.append(value)
            return AssignmentStatement(e, true, target, value)
        case .set:
            var e: [ScriptSyntaxElement] = [take()]
            let target = try parseTopDesignator(); e.append(target)
            try expect(&e, .equals, "'='")
            if `is`(.new) { throw fail(C.notSupported, current, Keywords.unsupported(.new)!) }
            let value = try parseTopExpression(); e.append(value)
            return SetStatement(e, target, value)
        case .call: return try parseCallKeyword()
        case .exit:
            var e: [ScriptSyntaxElement] = [take()]
            guard [.do, .for, .sub, .function].contains(current.kind) else { throw unexpected("Do, For, Sub or Function") }
            let target = take(); e.append(target)
            return ExitStatement(e, target)
        case .on: return try parseOnError()
        case .resume:
            var e: [ScriptSyntaxElement] = [take()]
            if `is`(.next) { e.append(take()); return ResumeStatement(e, nil) }
            if `is`(.identifier) { let label = take(); label.tokenClass = .label; e.append(label); return ResumeStatement(e, label) }
            if atStatementEnd || (`is`(.integerLiteral) && current.text == "0") {
                throw fail(C.notSupported, t, "Resume without Next or a label (retrying the failed statement) is deferred; use Resume Next or Resume label (CharacterScript.md §12.2).")
            }
            throw unexpected("Next or a label")
        case .raiseEvent:
            var e: [ScriptSyntaxElement] = [take()]
            let name = try expect(&e, .identifier, "An event name")
            var args: [ArgumentNode] = []
            if `is`(.openParen) {
                e.append(take())
                args = `is`(.closeParen) ? [] : try parseArgumentList(&e, nested: false)
                try expect(&e, .closeParen, "')'")
            }
            return RaiseEventStatement(e, name, args)
        case .sleep:
            var e: [ScriptSyntaxElement] = [take()]
            let duration = try parseTopExpression(); e.append(duration)
            return SleepStatement(e, duration)
        case .wait: return try parseWaitFor()
        case .unload:
            var e: [ScriptSyntaxElement] = [take()]
            let target = try parseTopExpression(); e.append(target)
            return UnloadStatement(e, target)
        case .doEvents: return DoEventsStatement([take()])
        case .end:
            if [.if, .select, .sub, .function, .with, .type, .parallel].contains(peekToken(1).kind) {
                throw fail(C.blockMismatch, t, "'End \(peekToken(1).text)' must stand on its own line after the block it ends.")
            }
            return EndStatement([take()])
        case .identifier, .dot, .stringFunctionName, .string: return try parseCallOrAssignment()
        case .if, .select, .for, .do, .while, .with, .parallel:
            throw fail(C.unexpectedToken, t, "A block statement must start its own line (CharacterScript.md §15.3).")
        default:
            if closerLine() != nil { throw fail(C.blockMismatch, t, "'\(t.text)' must stand on its own line.") }
            throw unexpected("A statement")
        }
    }

    private func parseReDim() throws -> ReDimStatement {
        var e: [ScriptSyntaxElement] = [take()]
        var preserve = false
        if `is`(.preserve) { preserve = true; e.append(take()) }
        var items: [ReDimItem] = []
        while true {
            var ie: [ScriptSyntaxElement] = []
            beginExpression()
            var target: ScriptExpression = `is`(.dot) ? try member([], nil) : try name([])
            while `is`(.dot) { target = try member([target], target) }
            ie.append(target)
            try expect(&ie, .openParen, "'(' and the new bounds")
            let bounds = try parseDimList(&ie)
            try expect(&ie, .closeParen, "')'")
            let type = try parseAsType(&ie, allowMissing: true)
            let item = ReDimItem(ie, target, bounds, type)
            items.append(item); e.append(item)
            if !`is`(.comma) { break }
            e.append(take())
        }
        return ReDimStatement(e, preserve, items)
    }

    private func parseOnError() throws -> OnErrorStatement {
        var e: [ScriptSyntaxElement] = [take()]
        try expect(&e, .error, "'Error'")
        if `is`(.goTo) {
            e.append(take())
            if `is`(.integerLiteral), let v = current.value, v.exactInteger == 0, current.text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
                e.append(take()); return OnErrorStatement(e, .disable, nil)
            }
            if `is`(.identifier) { let label = take(); label.tokenClass = .label; e.append(label); return OnErrorStatement(e, .goTo, label) }
            throw unexpected("A label or 0")
        }
        if `is`(.resume) {
            e.append(take())
            try expect(&e, .next, "'Next'")
            return OnErrorStatement(e, .resumeNext, nil)
        }
        throw unexpected("GoTo or Resume Next")
    }

    private func parseWaitFor() throws -> WaitForStatement {
        var e: [ScriptSyntaxElement] = [take()]
        try expect(&e, .for, "'For' (Wait at the start of a statement is Wait For; the character method is written Owl.Wait)")
        let source = try expect(&e, .identifier, "A WithEvents variable")
        try expect(&e, .dot, "'.'")
        if current.kind != .identifier && !current.isKeyword { throw unexpected("An event name") }
        let eventName = take(); eventName.tokenClass = .member; e.append(eventName)
        var captures: [ScriptToken] = []
        if `is`(.openParen) {
            e.append(take())
            while true {
                captures.append(try expectName(&e, "A variable that receives an event argument"))
                if !`is`(.comma) { break }
                e.append(take())
            }
            try expect(&e, .closeParen, "')'")
        }
        return WaitForStatement(e, source, eventName, captures)
    }

    private func parseCallKeyword() throws -> CallStatement {
        var e: [ScriptSyntaxElement] = [take()]
        beginExpression()
        let designator = try parseDesignator()
        if !atStatementEnd { throw unexpected("The end of the statement (with Call, the arguments are written in parentheses: Call Name(a, b))") }
        if let invocation = designator as? InvocationExpression {
            let callee = invocation.target
            e.append(callee)
            e += invocation.elements.dropFirst()
            return CallStatement(e, true, callee, invocation.arguments)
        }
        e.append(designator)
        return CallStatement(e, true, designator, [])
    }

    /// §15.5 rules 1, 2 and 4: an assignment when the designator is followed by `=`; otherwise a call whose callee is the designator
    /// without its final parenthesized group, and whose arguments are the rest of the statement.
    private func parseCallOrAssignment() throws -> ScriptStatement {
        let start = pos
        beginExpression()
        let designator = try parseDesignator()
        if `is`(.equals) {
            var e: [ScriptSyntaxElement] = [designator, take()]
            let value = try parseTopExpression(); e.append(value)
            return AssignmentStatement(e, false, designator, value)
        }
        if atStatementEnd {
            guard let invocation = designator as? InvocationExpression else { return CallStatement([designator], false, designator, []) }
            let callee = invocation.target
            if invocation.arguments.isEmpty {
                return CallStatement([callee] + invocation.elements.dropFirst(), false, callee, [])
            }
            if invocation.arguments.count > 1 || invocation.arguments[0].name != nil {
                let calleeText = Parser.trimmed(callee.toFullString())
                throw fail(C.callParentheses, invocation.elements[1].firstToken!,
                           "A call statement does not put its arguments in parentheses: write '\(calleeText) a, b' or 'Call \(calleeText)(a, b)' (CharacterScript.md §7.3).")
            }
            // Name (x): one parenthesized argument (a temporary, §7.4)
            let openToken = invocation.elements[1] as! ScriptToken
            let argument = invocation.arguments[0]
            let closeToken = invocation.elements[invocation.elements.count - 1] as! ScriptToken
            let inner = argument.value
            let paren = try track(ParenthesizedExpression([openToken, inner, closeToken], inner), [inner])
            let arg = ArgumentNode([paren], nil, paren)
            return CallStatement([callee, arg], false, callee, [arg])
        }
        // more tokens follow: strip a final parenthesized group and read the arguments from its '('
        var calleeNode: ScriptExpression = designator
        if let last = designator as? InvocationExpression {
            calleeNode = last.target
            let openToken = last.elements[1] as! ScriptToken
            if let index = tokens[start...].firstIndex(where: { $0 === openToken }) { pos = index }
        }
        var ce: [ScriptSyntaxElement] = [calleeNode]
        let args = try parseArgumentList(&ce, nested: false)
        if !atStatementEnd { throw unexpected("',' or the end of the statement") }
        return CallStatement(ce, false, calleeNode, args)
    }

    /// `String.Trim()` of .NET for the message text (white space at both ends).
    private static func trimmed(_ s: String) -> String {
        let scalars = Array(s.unicodeScalars)
        var a = 0, b = scalars.count
        while a < b && scalars[a].properties.isWhitespace { a += 1 }
        while b > a && scalars[b - 1].properties.isWhitespace { b -= 1 }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: scalars[a..<b])
        return String(result)
    }

    /// `arg-list`: positional arguments first, then named ones (§7.3). In a call statement (`nested` false) every argument is a top-level
    /// expression for the expression limits.
    private func parseArgumentList(_ e: inout [ScriptSyntaxElement], nested: Bool) throws -> [ArgumentNode] {
        var args: [ArgumentNode] = []
        var namedSeen = false
        while true {
            var ae: [ScriptSyntaxElement] = []
            var name: ScriptToken?
            if `is`(.identifier) && peekToken(1).kind == .colonEquals {
                let n = take(); name = n; ae.append(n); ae.append(take()); namedSeen = true
            } else if namedSeen {
                throw fail(C.unexpectedToken, current, "Positional arguments must come before named arguments (CharacterScript.md §7.3).")
            }
            let value = nested ? try parseExpression() : try parseTopExpression()
            ae.append(value)
            let arg = ArgumentNode(ae, name, value)
            args.append(arg); e.append(arg)
            if !`is`(.comma) { break }
            e.append(take())
        }
        return args
    }

    // ───────────────────────────── expressions ─────────────────────────────

    private func beginExpression() { expressionStart = current; expressionRecursion = 0 }

    private func parseTopExpression() throws -> ScriptExpression { beginExpression(); return try parseExpression() }
    private func parseTopDesignator() throws -> ScriptExpression { beginExpression(); return try parseDesignator() }

    /// Records the size of a new expression node and enforces the limits of §17 (depth 32, 256 nodes per top-level expression):
    /// `children` are its direct sub-expressions.
    private func track<T: ScriptExpression>(_ node: T, _ children: [ScriptExpression?] = []) throws -> T {
        var depth = 0, count = 1
        for c in children { if let c { depth = max(depth, c.treeDepth); count += c.treeNodes } }
        node.treeDepth = depth + 1; node.treeNodes = count
        if node.treeDepth > limits.maxExpressionDepth || node.treeNodes > limits.maxExpressionNodes { throw tooComplex() }
        return node
    }

    private func tooComplex() -> SyntaxError {
        fail(C.expressionTooComplex, expressionStart ?? current,
             "An expression may have at most depth \(limits.maxExpressionDepth) and \(limits.maxExpressionNodes) nodes (CharacterScript.md §17).")
    }

    private func enter() throws { expressionRecursion += 1; if expressionRecursion > limits.maxExpressionDepth { throw tooComplex() } }
    private func leave() { expressionRecursion -= 1 }

    // The left-associative binary levels of §15.4 are parsed by precedence climbing over these tables rather than one function per level,
    // which keeps the native frames per parenthesis level small (the trees are the same as with one function per level).
    private static let logicalLevels: [[K]] = [[.imp], [.eqv], [.xor], [.or], [.and]]
    private static let arithmeticLevels: [[K]] = [[.ampersand], [.plus, .minus], [.mod], [.backslash], [.asterisk, .slash]]

    private static func level(_ kind: K, _ levels: [[K]]) -> Int? { levels.firstIndex { $0.contains(kind) } }

    private func parseExpression() throws -> ScriptExpression { try parseLogical(0) }

    /// `Imp` … `And` at or above level `minimum` of `logicalLevels`; the operands are `Not` expressions.
    private func parseLogical(_ minimum: Int) throws -> ScriptExpression {
        var left = try parseNot()
        while let level = Self.level(current.kind, Self.logicalLevels), level >= minimum {
            let op = take()
            let right = level + 1 < Self.logicalLevels.count ? try parseLogical(level + 1) : try parseNot()
            left = try track(BinaryExpression([left, op, right], left, op, right), [left, right])
        }
        return left
    }

    /// `&` … `*` `/` at or above level `minimum` of `arithmeticLevels`; the operands are negations.
    private func parseArithmetic(_ minimum: Int) throws -> ScriptExpression {
        var left = try parseNegation()
        while let level = Self.level(current.kind, Self.arithmeticLevels), level >= minimum {
            let op = take()
            let right = level + 1 < Self.arithmeticLevels.count ? try parseArithmetic(level + 1) : try parseNegation()
            left = try track(BinaryExpression([left, op, right], left, op, right), [left, right])
        }
        return left
    }

    private func parseNot() throws -> ScriptExpression {
        if !`is`(.not) { return try parseComparison() }
        try enter()
        let op = take()
        let operand = try parseNot()
        leave()
        return try track(UnaryExpression([op, operand], op, operand), [operand])
    }

    private func parseComparison() throws -> ScriptExpression {
        if `is`(.like) { throw fail(C.notSupported, current, Keywords.unsupported(.like)!) }
        var left = try parseArithmetic(0)
        while [.equals, .notEquals, .less, .greater, .lessOrEqual, .greaterOrEqual, .is, .like].contains(current.kind) {
            if `is`(.like) { throw fail(C.notSupported, current, Keywords.unsupported(.like)!) }
            let op = take()
            let right = try parseArithmetic(0)
            left = try track(BinaryExpression([left, op, right], left, op, right), [left, right])
        }
        return left
    }

    private func parseNegation() throws -> ScriptExpression {
        if !`is`(.minus) { return try parsePower() }
        try enter()
        let op = take()
        let operand = try parseNegation()
        leave()
        return try track(UnaryExpression([op, operand], op, operand), [operand])
    }

    private func parsePower() throws -> ScriptExpression {
        var left = try parsePrimary()
        while `is`(.caret) {
            let op = take()
            let right = try parsePowerOperand()
            left = try track(BinaryExpression([left, op, right], left, op, right), [left, right])
        }
        return left
    }

    private func parsePowerOperand() throws -> ScriptExpression {
        if !`is`(.minus) { return try parsePrimary() }
        try enter()
        let op = take()
        let operand = try parsePowerOperand()
        leave()
        return try track(UnaryExpression([op, operand], op, operand), [operand])
    }

    private func parsePrimary() throws -> ScriptExpression {
        let t = current
        switch t.kind {
        case .integerLiteral, .floatLiteral:
            if t.value == nil { throw SyntaxError() }   // invalid-number already reported by the lexer
            return try track(LiteralExpression([take()], t))
        case .stringLiteral, .true, .false, .nothing:
            return try track(LiteralExpression([take()], t))
        case .openParen:
            try enter()
            let openToken = take()
            let inner = try parseExpression()
            var e: [ScriptSyntaxElement] = [openToken, inner]
            try expect(&e, .closeParen, "')'")
            leave()
            return try track(ParenthesizedExpression(e, inner), [inner])
        case .identifier, .stringFunctionName, .string, .dot:
            return try parseDesignator()
        default:
            throw unexpected("An expression")
        }
    }

    private func name(_ e: [ScriptSyntaxElement]) throws -> NameExpression {
        var e = e
        let t = current
        if t.kind != .identifier && t.kind != .stringFunctionName && t.kind != .string {
            if t.isKeyword, let alternative = Keywords.unsupported(t.kind) { throw fail(C.notSupported, t, alternative) }
            throw unexpected("A name")
        }
        if t.kind == .string && peekToken(1).kind != .openParen { throw unexpected("A name") }
        e.append(take())
        return try track(NameExpression(e, t))
    }

    private func member(_ e: [ScriptSyntaxElement], _ target: ScriptExpression?) throws -> MemberAccessExpression {
        var e = e
        e.append(take())
        let m = current
        if m.kind != .identifier && !m.isKeyword { throw unexpected("A member name") }
        m.tokenClass = .member
        e.append(take())
        return try track(MemberAccessExpression(e, target, m), [target])
    }

    /// `designator` of §15.4: a name, string-function name or (inside `With`) `.member`, followed by member accesses and parenthesized
    /// argument groups. `Rnd` with arguments is `not-supported` (§11.5).
    private func parseDesignator() throws -> ScriptExpression {
        var node: ScriptExpression = `is`(.dot) ? try member([], nil) : try name([])
        while true {
            if `is`(.dot) { node = try member([node], node) }
            else if `is`(.openParen) {
                try enter()
                var e: [ScriptSyntaxElement] = [node, take()]
                let args = `is`(.closeParen) ? [] : try parseArgumentList(&e, nested: true)
                try expect(&e, .closeParen, "')'")
                leave()
                if let n = node as? NameExpression, n.name.kind == .identifier, ASCII.equalsIgnoringCase(n.name.text, "Rnd"), !args.isEmpty {
                    throw fail(C.notSupported, n.name, "Rnd(n) is deferred; use Randomize seed to restart a sequence (CharacterScript.md §11.5).")
                }
                var children: [ScriptExpression?] = [node]
                for a in args { children.append(a.value) }
                node = try track(InvocationExpression(e, node, args), children)
            } else {
                return node
            }
        }
    }
}
