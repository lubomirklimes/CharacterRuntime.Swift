// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The lexer (CharacterScript.md §4, §15.1). Produces every token with its leading trivia, so that the tokens reproduce the text exactly.
/// A `.newLine` token ends each logical line that contains a token; blank lines, comment-only lines, comments, `Rem` comments, whitespace
/// and line continuations are trivia. Refused characters become `.skipped` trivia with a diagnostic, so the parser never sees them. Works
/// on UTF-16 code units (the offsets of §16.1).
struct Lexer {
    /// Line continuations allowed in one logical line (§4.1).
    static let maxContinuations = 24
    /// Identifier length (§4.2).
    static let maxIdentifierLength = 255

    private let source: SourceText
    private let text: [UInt16]
    private let limits: ScriptLimits
    private var diagnostics: [ScriptDiagnostic] = []
    private var tokens: [ScriptToken] = []
    private var trivia: [ScriptTrivia] = []
    private var position = 0
    private var lineHasTokens = false
    private var statementStart = true
    private var continuations = 0

    private init(_ source: SourceText, _ limits: ScriptLimits) { self.source = source; text = source.units; self.limits = limits }

    static func tokenize(_ source: SourceText, _ limits: ScriptLimits, _ diagnostics: inout [ScriptDiagnostic]) -> [ScriptToken] {
        var lexer = Lexer(source, limits)
        lexer.checkLineLengths()
        lexer.run()
        diagnostics += lexer.diagnostics
        return lexer.tokens
    }

    private mutating func report(_ code: String, _ start: Int, _ end: Int, _ message: String) {
        diagnostics.append(ScriptDiagnostic(code, .error, source.span(start, end), message))
    }

    private static func utf8Count(_ units: ArraySlice<UInt16>) -> Int {
        var n = 0
        for u in units {
            switch u {
            case 0..<0x80: n += 1
            case 0x80..<0x800: n += 2
            case 0xD800..<0xDC00: n += 4   // with its low surrogate (the text is well-formed)
            case 0xDC00..<0xE000: break
            default: n += 3
            }
        }
        return n
    }

    private mutating func checkLineLengths() {
        var lineStart = 0
        var i = 0
        while i <= text.count {
            if i < text.count && text[i] != lf { i += 1; continue }
            let end = i > lineStart && text[i - 1] == cr && i < text.count ? i - 1 : i
            let bytes = Lexer.utf8Count(text[lineStart..<end])
            if bytes > limits.maxLineBytes {
                report(ScriptDiagnosticCodes.lineTooLong, lineStart, end, "A physical line has \(bytes) bytes; at most \(limits.maxLineBytes) are allowed (CharacterScript.md §4.1).")
            }
            lineStart = i + 1
            i += 1
        }
    }

    private func peek(_ ahead: Int = 0) -> UInt16 { position + ahead < text.count ? text[position + ahead] : 0 }
    private func atLineEnd(_ index: Int) -> Bool {
        index >= text.count || text[index] == lf || (text[index] == cr && index + 1 < text.count && text[index + 1] == lf)
    }
    private func lineEndLength(_ index: Int) -> Int { index >= text.count ? 0 : text[index] == lf ? 1 : 2 }

    private mutating func addTrivia(_ kind: ScriptTriviaKind, _ start: Int) {
        trivia.append(ScriptTrivia(kind: kind, text: source.slice(start, position), offset: start))
    }

    private mutating func emit(_ kind: ScriptTokenKind, _ start: Int, _ tokenClass: ScriptTokenClass) {
        let token = ScriptToken(source, kind, start, position, trivia, tokenClass)
        trivia.removeAll()
        tokens.append(token)
        if kind != .newLine && kind != .endOfFile { lineHasTokens = true }
        statementStart = kind == .colon || kind == .newLine || kind == .then || kind == .else
    }

    private var last: ScriptToken { tokens[tokens.count - 1] }

    private mutating func run() {
        while position < text.count {
            let c = text[position]
            let start = position
            if c == space || c == tab {
                while peek() == space || peek() == tab { position += 1 }
                addTrivia(.whitespace, start)
            } else if c == lf || (c == cr && peek(1) == lf) {
                position += c == lf ? 1 : 2
                if lineHasTokens { emit(.newLine, start, .none); lineHasTokens = false }
                else { addTrivia(.endOfLine, start); statementStart = true }
                continuations = 0
            } else if c == apostrophe {
                skipToLineEnd(); addTrivia(.comment, start)
            } else if c == underscore && position > 0 && (text[position - 1] == space || text[position - 1] == tab) && atLineEnd(position + 1) {
                position += 1 + lineEndLength(position + 1)
                addTrivia(.lineContinuation, start)
                continuations += 1
                if continuations == Lexer.maxContinuations + 1 {
                    let ls = lineStartOf(start)
                    report(ScriptDiagnosticCodes.lineTooLong, ls, ls, "A logical line may have at most \(Lexer.maxContinuations) line continuations (CharacterScript.md §4.1).")
                }
            } else if Lexer.isLetter(c) { lexWord(start) }
            else if Lexer.isDigit(c) || (c == dot && Lexer.isDigit(peek(1))) { lexNumber(start) }
            else if c == ampersand && [0x48, 0x68, 0x4F, 0x6F].contains(peek(1)) { lexRadix(start) }
            else if c == quote { lexString(start) }
            else if !lexOperator(start) {
                let pair = c >= 0xD800 && c < 0xDC00 && peek(1) >= 0xDC00 && peek(1) < 0xE000
                position += pair ? 2 : 1
                addTrivia(.skipped, start)
                let message: String
                if c > 127 || c < 0x20 || c == 0x7F {
                    let scalar = pair ? 0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(text[start + 1]) - 0xDC00) : UInt32(c)
                    message = "The character U+\(Lexer.hex4(scalar)) is not allowed outside strings and comments; only ASCII is (CharacterScript.md §4.1)."
                } else {
                    message = "The character '\(source.slice(start, position))' cannot start a token (CharacterScript.md §4.2)."
                }
                report(ScriptDiagnosticCodes.invalidCharacter, start, position, message)
            }
        }
        if lineHasTokens { emit(.newLine, position, .none) }
        emit(.endOfFile, position, .none)
    }

    private static func hex4(_ v: UInt32) -> String {
        let s = String(v, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 4 - s.count)) + s
    }

    /// Skips a comment to the end of its line; a CR not followed by LF is `invalid-character` there too (§4.1).
    private mutating func skipToLineEnd() {
        while !atLineEnd(position) {
            reportLoneCarriageReturn(position)
            position += 1
        }
    }

    private mutating func reportLoneCarriageReturn(_ index: Int) {
        if text[index] == cr { report(ScriptDiagnosticCodes.invalidCharacter, index, index + 1, "A CR that is not followed by LF is not a line end (CharacterScript.md §4.1).") }
    }

    /// The offset of the start of the physical line containing `index` (`line-too-long` is reported at column 1, §16.3).
    private func lineStartOf(_ index: Int) -> Int {
        var i = index
        while i > 0 && text[i - 1] != lf { i -= 1 }
        return i
    }

    static func isLetter(_ c: UInt16) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    static func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }
    static func isWordChar(_ c: UInt16) -> Bool { isLetter(c) || isDigit(c) || c == 0x5F }
    static func isHex(_ c: UInt16) -> Bool { isDigit(c) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66) }

    private mutating func lexWord(_ start: Int) {
        while Lexer.isWordChar(peek()) { position += 1 }
        let word = source.slice(start, position)
        if peek() == dollar && Keywords.isStringFunction(word) {
            position += 1
            emit(.stringFunctionName, start, .identifier)
            return
        }
        let keyword = Keywords.lookup(word)
        if keyword == .rem && statementStart && (peek() == space || peek() == tab || atLineEnd(position)) {
            skipToLineEnd()
            addTrivia(.remComment, start)
            return
        }
        if let k = keyword {
            let isType = [.boolean, .byte, .double, .integer, .long, .single, .string].contains(k)
            emit(k, start, isType ? .typeName : .keyword)
            return
        }
        let length = position - start
        if length > Lexer.maxIdentifierLength {
            report(ScriptDiagnosticCodes.unexpectedToken, start, position, "An identifier has \(length) characters; at most \(Lexer.maxIdentifierLength) are allowed (CharacterScript.md §4.2).")
        }
        emit(.identifier, start, .identifier)
        checkSuffix()
    }

    /// A type-suffix character directly after an identifier or a number (§4.2). `%`, `!`, `#`, `@` and `$` always are; `&` and `^` only
    /// when the next character cannot begin an operand (otherwise they are the operators, as in `2^3` and `a&b`).
    private mutating func checkSuffix() {
        let c = peek()
        var suffix = c == 0x25 || c == 0x21 || c == 0x23 || c == 0x40 || c == dollar
        if c == ampersand || c == 0x5E {
            let next = peek(1)
            suffix = !(Lexer.isLetter(next) || Lexer.isDigit(next) || next == dot || next == quote || next == 0x28 || next == 0x2D || next == ampersand)
        }
        if !suffix { return }
        let start = position
        position += 1
        addTrivia(.skipped, start)
        report(ScriptDiagnosticCodes.typeSuffix, start, position, c == dollar
            ? "'$' may follow only the string-function names of CharacterScript.md §11 (Left$, Mid$, …); declare the type with As."
            : "Type suffixes such as '\(source.slice(start, position))' are not part of CharacterScript; declare the type with As (CharacterScript.md §4.2).")
    }

    private mutating func lexNumber(_ start: Int) {
        var floating = false
        while Lexer.isDigit(peek()) { position += 1 }
        if peek() == dot { floating = true; position += 1; while Lexer.isDigit(peek()) { position += 1 } }
        if (peek() == 0x45 || peek() == 0x65) && (Lexer.isDigit(peek(1)) || ((peek(1) == 0x2B || peek(1) == 0x2D) && Lexer.isDigit(peek(2)))) {
            floating = true; position += 2
            while Lexer.isDigit(peek()) { position += 1 }
        }
        var malformed = false
        if Lexer.isWordChar(peek()) || peek() == dot {
            malformed = true
            while Lexer.isWordChar(peek()) || peek() == dot { position += 1 }
        }
        let literal = source.slice(start, position)
        emit(floating ? .floatLiteral : .integerLiteral, start, floating ? .floatLiteral : .integerLiteral)
        if malformed { report(ScriptDiagnosticCodes.invalidNumber, start, position, "'\(literal)' is not a number (CharacterScript.md §4.2)."); return }
        if floating {
            if let d = ScriptFormatting.parseFloatLiteral(literal), let v = ScriptValue.double(d) { last.value = v }
            else { report(ScriptDiagnosticCodes.invalidNumber, start, position, "The literal \(literal) is too large for a Double (CharacterScript.md §4.2).") }
        } else {
            let digits = literal.utf8.drop { $0 == UInt8(ascii: "0") }
            var n: Int64 = 0
            if digits.count <= 10 { for d in digits { n = n * 10 + Int64(d - 0x30) } }
            if digits.count <= 10 && n <= Int64(Int32.max) {
                last.value = n <= Int64(Int16.max) ? .integer(Int16(n)) : .long(Int32(n))
            } else if let d = ScriptFormatting.parseFloatLiteral(literal + "."), let v = ScriptValue.double(d) {
                last.value = v
            } else {
                report(ScriptDiagnosticCodes.invalidNumber, start, position, "The literal \(literal) is too large for a Double (CharacterScript.md §4.2).")
            }
        }
        checkSuffix()
    }

    private mutating func lexRadix(_ start: Int) {
        let hex = peek(1) == 0x48 || peek(1) == 0x68
        position += 2
        let digitsStart = position
        while hex ? Lexer.isHex(peek()) : (peek() >= 0x30 && peek() <= 0x37) { position += 1 }
        let count = position - digitsStart
        let malformed = Lexer.isWordChar(peek())
        while Lexer.isWordChar(peek()) { position += 1 }
        emit(.integerLiteral, start, .integerLiteral)
        let literal = source.slice(start, position)
        var value: UInt64 = 0
        var tooLarge = false
        if !malformed && count > 0 {
            for i in digitsStart..<(digitsStart + count) {
                let d = text[i]
                let digit: UInt64 = Lexer.isDigit(d) ? UInt64(d - 0x30) : UInt64((d | 0x20) - 0x61 + 10)
                value = value * (hex ? 16 : 8) + digit
                if value > UInt64(UInt32.max) { tooLarge = true; break }
            }
        }
        if malformed || count == 0 || count > (hex ? 8 : 11) || tooLarge {
            report(ScriptDiagnosticCodes.invalidNumber, start, position, hex
                ? "'\(literal)' is not a hexadecimal literal: &H needs 1 to 8 hexadecimal digits (CharacterScript.md §4.2)."
                : "'\(literal)' is not an octal literal: &O needs 1 to 11 octal digits with a value below 2^32 (CharacterScript.md §4.2).")
            return
        }
        last.value = .long(Int32(bitPattern: UInt32(value)))
        checkSuffix()
    }

    private mutating func lexString(_ start: Int) {
        position += 1
        var content: [UInt16] = []
        var closed = false
        while !atLineEnd(position) {
            let c = text[position]
            if c == quote {
                if peek(1) == quote { content.append(quote); position += 2; continue }
                position += 1; closed = true; break
            }
            reportLoneCarriageReturn(position)
            content.append(c); position += 1
        }
        emit(.stringLiteral, start, .stringLiteral)
        last.stringValue = String(decoding: content, as: UTF16.self)
        if !closed { report(ScriptDiagnosticCodes.unterminatedString, start, position, "A string literal must end with \" on the same line (CharacterScript.md §4.2).") }
    }

    private mutating func lexOperator(_ start: Int) -> Bool {
        let c = text[position], n = peek(1)
        let kind: ScriptTokenKind
        var length = 1
        switch c {
        case 0x2B: kind = .plus
        case 0x2D: kind = .minus
        case 0x2A: kind = .asterisk
        case 0x2F: kind = .slash
        case 0x5C: kind = .backslash
        case 0x5E: kind = .caret
        case ampersand: kind = .ampersand
        case 0x3D: kind = .equals
        case 0x3C:
            if n == 0x3E { kind = .notEquals; length = 2 } else if n == 0x3D { kind = .lessOrEqual; length = 2 } else { kind = .less }
        case 0x3E:
            if n == 0x3D { kind = .greaterOrEqual; length = 2 } else { kind = .greater }
        case 0x28: kind = .openParen
        case 0x29: kind = .closeParen
        case 0x2C: kind = .comma
        case dot: kind = .dot
        case 0x3A:
            if n == 0x3D { kind = .colonEquals; length = 2 } else { kind = .colon }
        default: return false
        }
        position += length
        let punctuation = kind == .openParen || kind == .closeParen || kind == .comma || kind == .dot || kind == .colon
        emit(kind, start, punctuation ? .punctuation : .operator)
        return true
    }
}

private let lf: UInt16 = 0x0A, cr: UInt16 = 0x0D, space: UInt16 = 0x20, tab: UInt16 = 0x09, apostrophe: UInt16 = 0x27
private let underscore: UInt16 = 0x5F, dot: UInt16 = 0x2E, ampersand: UInt16 = 0x26, quote: UInt16 = 0x22, dollar: UInt16 = 0x24
