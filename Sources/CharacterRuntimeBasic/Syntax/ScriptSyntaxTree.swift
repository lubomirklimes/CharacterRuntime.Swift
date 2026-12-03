// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A parsed script (CharacterScript.md §16.1): the concrete tree with every token and trivia (`toFullString()` reproduces the decoded
/// text exactly; a leading byte-order mark is not part of the text), the parse diagnostics, the limits it was parsed with, and the
/// statements by id.
public final class ScriptSyntaxTree {
    package let source: SourceText
    public let root: ScriptRoot
    /// The parse diagnostics (sorted by position, at most 100).
    public let diagnostics: [ScriptDiagnostic]
    public let limits: ScriptLimits
    /// Statement and clause nodes indexed by statement id (§16.1): `statements[id].statementId == id`.
    public let statements: [ScriptNode]

    init(_ source: SourceText, _ root: ScriptRoot, _ diagnostics: [ScriptDiagnostic], _ limits: ScriptLimits, _ statements: [ScriptNode]) {
        self.source = source; self.root = root; self.diagnostics = diagnostics; self.limits = limits; self.statements = statements
    }

    /// The decoded source text.
    public var text: String { source.text }
    public var hasErrors: Bool { diagnostics.contains { $0.isError } }

    /// The exact source text (trivia included).
    public func toFullString() -> String { root.toFullString() }
    /// The canonical form (§16.1) as a value of the Conformance.md §3.1 model.
    public func toCanonical() -> ScriptCanonicalValue { ScriptCanonicalForm.of(root) }
    /// The canonical JSON text (Conformance.md §3.2) of `toCanonical()`.
    public func toCanonicalJson() -> String { toCanonical().json }
    /// The 1-based line and column of a UTF-16 offset (decision B.5).
    public func position(_ offset: Int) -> (line: Int, column: Int) { source.position(offset) }

    /// The innermost statement or clause whose span contains the offset, or nil.
    public func statement(at offset: Int) -> ScriptNode? {
        var found: ScriptNode?
        for s in statements {
            let span = s.span
            if span.start <= offset && offset < max(span.end, span.start + 1) { found = s }
        }
        return found
    }
}

/// The result of `CharacterScript.parse` (§10.1): the tree (nil when the text could not be read as a script at all:
/// `invalid-encoding`, `document-too-large`, `unsupported-version`) and the parse diagnostics.
public struct ScriptParseResult {
    public let tree: ScriptSyntaxTree?
    public let diagnostics: [ScriptDiagnostic]
    /// True when there is a tree and no parse error.
    public var success: Bool { tree != nil && !diagnostics.contains { $0.isError } }
}
