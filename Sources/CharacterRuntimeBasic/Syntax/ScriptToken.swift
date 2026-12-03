// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Token kinds (CharacterScript.md §4.2, §15.1). Keywords (§4.3) have one kind each; `Keywords.spelling` gives the canonical spelling.
public enum ScriptTokenKind: Int, Sendable, Hashable, CaseIterable {
    case endOfFile, newLine, identifier, stringFunctionName, integerLiteral, floatLiteral, stringLiteral
    case plus, minus, asterisk, slash, backslash, caret, ampersand, equals, notEquals, less, greater, lessOrEqual, greaterOrEqual
    case openParen, closeParen, comma, dot, colonEquals, colon
    // keywords (§4.3), in the order of Keywords.spellings
    case and, any, `as`, boolean, branch, byte, byRef, byVal, call, `case`, const, declare, dim, `do`, doEvents, double, each, `else`, elseIf, end
    case eqv, erase, error, event, exit, `false`, `for`, function, global, goSub, goTo, `if`, imp, `in`, integer, `is`, `let`, like, local, long, loop
    case me, mod, new, next, not, nothing, object, on, option, optional, or, parallel, paramArray, preserve, `private`, property, `public`
    case raiseEvent, reDim, rem, resume, select, set, shared, single, sleep, `static`, step, stop, string, sub, then, to, `true`, type, unload
    case until, variant, version, wait, wend, `while`, with, withEvents, xor

    /// True for keywords (§4.3).
    public var isKeyword: Bool { rawValue >= ScriptTokenKind.and.rawValue }
}

/// Highlighting classes of tokens (CharacterScript.md §16.2). The lexer assigns the lexical class; the parser refines identifiers that
/// are member names, labels or type names.
public enum ScriptTokenClass: Sendable, Hashable {
    case none, keyword, typeName, identifier, member, label, integerLiteral, floatLiteral, stringLiteral, `operator`, punctuation
}

/// Trivia kinds: everything between tokens that is not a token (CharacterScript.md §16.1).
public enum ScriptTriviaKind: Sendable, Hashable {
    /// Spaces and tabs.
    case whitespace
    /// The line end of a physical line that does not end a logical line (a blank or comment-only line).
    case endOfLine
    /// A line continuation: `_` and the following line end (§4.1); the whitespace before `_` is separate trivia.
    case lineContinuation
    /// A `'` comment up to the line end.
    case comment
    /// A `Rem` comment up to the line end.
    case remComment
    /// Characters the lexer refused (an `invalid-character` or a `type-suffix`); always with a parse diagnostic.
    case skipped
}

/// One piece of trivia with its text and UTF-16 offset.
public struct ScriptTrivia: Sendable, Hashable {
    public let kind: ScriptTriviaKind
    public let text: String
    public let offset: Int
}

/// An element of the concrete syntax tree: a token or a node.
public class ScriptSyntaxElement {
    init() {}
    /// The span of the element's tokens without the leading trivia of the first one.
    public var span: SourceSpan { fatalError("abstract") }
    /// The span including the leading trivia of the first token.
    public var fullSpan: SourceSpan { fatalError("abstract") }
    /// Appends the exact source text of the element (trivia included).
    public func write(to text: inout String) { fatalError("abstract") }
    var firstToken: ScriptToken? { fatalError("abstract") }
    var lastToken: ScriptToken? { fatalError("abstract") }
    /// The exact source text of the element (trivia included).
    public func toFullString() -> String { var text = ""; write(to: &text); return text }
}

/// A token of the concrete tree (CharacterScript.md §16.1): kind, exact text, UTF-16 offset and leading trivia (every piece of trivia
/// between two tokens belongs to the second; the end-of-file token holds the final trivia). Literal tokens carry their value: `value` is
/// the typed value of numeric literals (Integer, Long or Double, §4.2) and `stringValue` the content of strings.
public final class ScriptToken: ScriptSyntaxElement, CustomStringConvertible {
    let source: SourceText
    public let kind: ScriptTokenKind
    /// The exact source text (for a string literal including the quotes).
    public let text: String
    /// The UTF-16 offset of the first code unit.
    public let offset: Int
    /// The length in UTF-16 code units.
    public let length: Int
    public let leadingTrivia: [ScriptTrivia]
    /// The highlighting class (§16.2).
    public internal(set) var tokenClass: ScriptTokenClass
    /// The literal value of an integer or floating literal (§4.2); nil for other tokens and for invalid numbers.
    public internal(set) var value: ScriptValue?
    /// The content of a string literal (doubled quotes reduced); nil for other tokens.
    public internal(set) var stringValue: String?

    init(_ source: SourceText, _ kind: ScriptTokenKind, _ offset: Int, _ end: Int, _ leading: [ScriptTrivia], _ tokenClass: ScriptTokenClass) {
        self.source = source; self.kind = kind; self.offset = offset; self.length = end - offset
        self.text = source.slice(offset, end); self.leadingTrivia = leading; self.tokenClass = tokenClass
    }

    public var isKeyword: Bool { kind.isKeyword }
    /// The identifier text as written, or the keyword's canonical spelling.
    package var canonicalText: String { Keywords.spelling(kind) ?? text }
    package var end: Int { offset + length }

    public override var span: SourceSpan { source.span(offset, offset + length) }
    public override var fullSpan: SourceSpan { source.span(leadingTrivia.first?.offset ?? offset, offset + length) }
    public override func write(to text: inout String) { for t in leadingTrivia { text += t.text }; text += self.text }
    override var firstToken: ScriptToken? { self }
    override var lastToken: ScriptToken? { self }
    public var description: String { "\(kind) '\(text)'" }
}

/// Reserved words (CharacterScript.md §4.3), the string-function names (§4.2, §11) and their canonical spellings.
public enum Keywords {
    static let spellings: [String] = [
        "And", "Any", "As", "Boolean", "Branch", "Byte", "ByRef", "ByVal", "Call", "Case", "Const", "Declare", "Dim", "Do", "DoEvents",
        "Double", "Each", "Else", "ElseIf", "End", "Eqv", "Erase", "Error", "Event", "Exit", "False", "For", "Function", "Global", "GoSub",
        "GoTo", "If", "Imp", "In", "Integer", "Is", "Let", "Like", "Local", "Long", "Loop", "Me", "Mod", "New", "Next", "Not", "Nothing",
        "Object", "On", "Option", "Optional", "Or", "Parallel", "ParamArray", "Preserve", "Private", "Property", "Public", "RaiseEvent",
        "ReDim", "Rem", "Resume", "Select", "Set", "Shared", "Single", "Sleep", "Static", "Step", "Stop", "String", "Sub", "Then", "To",
        "True", "Type", "Unload", "Until", "Variant", "Version", "Wait", "Wend", "While", "With", "WithEvents", "Xor",
    ]
    static let words: [String: ScriptTokenKind] = {
        var map: [String: ScriptTokenKind] = [:]
        let first = ScriptTokenKind.and.rawValue
        for (i, s) in spellings.enumerated() { map[ASCII.lower(s)] = ScriptTokenKind(rawValue: first + i)! }
        return map
    }()

    /// The keyword kind of a word (ASCII case ignored), or nil when it is not reserved.
    public static func lookup(_ word: String) -> ScriptTokenKind? { words[ASCII.lower(word)] }
    /// The canonical spelling of a keyword kind (§4.3), or nil when `kind` is not a keyword.
    public static func spelling(_ kind: ScriptTokenKind) -> String? {
        guard kind.isKeyword else { return nil }
        let index = kind.rawValue - ScriptTokenKind.and.rawValue
        return spellings.indices.contains(index) ? spellings[index] : nil
    }

    /// The names of §11 marked "$ form" in canonical spelling (without `$`).
    public static let stringFunctionNames: [String] = ["Left", "Right", "Mid", "UCase", "LCase", "Trim", "LTrim", "RTrim", "Space", "String", "Chr", "Str", "Hex", "Oct"]
    static let stringFunctions: Set<String> = Set(stringFunctionNames.map(ASCII.lower))
    static func isStringFunction(_ name: String) -> Bool { stringFunctions.contains(ASCII.lower(name)) }

    /// Reserved words without a meaning in version 1 (§4.3), with the alternative a `not-supported` diagnostic names.
    static func unsupported(_ kind: ScriptTokenKind) -> String? {
        switch kind {
        case .declare: "Declare is not available: scripts cannot call native code; use a host object (CharacterScript.md §10.2)."
        case .each: "For Each is not available; use For with LBound and UBound."
        case .goSub: "GoSub is not available; call a Sub procedure."
        case .like: "Like is not available in version 1; use InStr or compare strings."
        case .local, .shared, .global: "This declaration form is not available; use Dim (module or procedure) or Static."
        case .me: "Me is not available: a script is one module, not a class."
        case .new: "New is not available: there are no classes; obtain objects with LoadCharacter, HostCharacter, HostObject or LoadResource."
        case .object: "Object is not available; declare the specific type (Character, Resource or a host interface)."
        case .paramArray: "ParamArray is not available; pass an array parameter."
        case .property: "Property procedures are not available; use Sub and Function."
        case .stop: "Stop is not available; use a debugger breakpoint."
        case .variant: "Variant is not available; declare a specific type."
        case .in: "For Each … In is not available; use For with LBound and UBound."
        case .goTo: "GoTo is available only in On Error GoTo."
        default: nil
        }
    }
}
