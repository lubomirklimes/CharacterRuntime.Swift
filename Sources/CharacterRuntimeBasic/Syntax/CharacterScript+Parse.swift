// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The language-neutral operations of CharacterScript.md §10.1 that need no host: `parse`, `validate` and the facts the CharacterPack
/// script checker needs (CharacterPack.md §12.2). None of them throws for problems in the script text.
public enum CharacterScript {
    /// The highest language version this implementation supports (§3.1).
    public static let supportedMajor = 1, supportedMinor = 0

    /// Parses text (§10.1) with the default limits. A leading U+FEFF is ignored like a UTF-8 byte-order mark; the size limit applies to
    /// the UTF-8 length.
    public static func parse(_ text: String) -> ScriptParseResult { parseText(text, .default) }

    /// Parses text (§10.1) with host limits. Throws `ScriptLimits.OutOfRange` (misuse of the API, never a problem of the script) when
    /// `limits` fails `ScriptLimits.validate()`.
    public static func parse(_ text: String, limits: ScriptLimits) throws -> ScriptParseResult {
        try limits.validate()
        return parseText(text, limits)
    }

    /// Parses UTF-8 bytes (§4.1) with the default limits: a leading byte-order mark is ignored; invalid UTF-8 is `invalid-encoding` at
    /// the first invalid byte.
    public static func parse(utf8 bytes: [UInt8]) -> ScriptParseResult { parseBytes(bytes, .default) }

    /// Parses UTF-8 bytes (§4.1) with host limits. Throws `ScriptLimits.OutOfRange` when `limits` fails `ScriptLimits.validate()`.
    public static func parse(utf8 bytes: [UInt8], limits: ScriptLimits) throws -> ScriptParseResult {
        try limits.validate()
        return parseBytes(bytes, limits)
    }

    private static func parseText(_ text: String, _ limits: ScriptLimits) -> ScriptParseResult {
        var text = text
        if text.unicodeScalars.first == "\u{FEFF}" { text = String(text.unicodeScalars.dropFirst()) }
        let bytes = text.utf8.count
        return bytes > limits.maxScriptBytes ? tooLarge(bytes, limits) : parseValid(text, limits)
    }

    private static func parseBytes(_ bytes: [UInt8], _ limits: ScriptLimits) -> ScriptParseResult {
        if bytes.count > limits.maxScriptBytes { return tooLarge(bytes.count, limits) }
        var body = bytes[...]
        if body.starts(with: [0xEF, 0xBB, 0xBF]) { body = body.dropFirst(3) }
        if let invalid = firstInvalidUTF8(body) {
            let prefix = String(decoding: body[body.startIndex..<invalid], as: UTF8.self)
            let source = SourceText(prefix)
            let index = invalid - body.startIndex
            return failed(ScriptDiagnostic(ScriptDiagnosticCodes.invalidEncoding, .error, source.span(source.length, source.length),
                                           "Invalid UTF-8 at byte \(index) (CharacterScript.md §4.1)."))
        }
        return parseValid(String(decoding: body, as: UTF8.self), limits)
    }

    /// The index of the first byte of the first ill-formed sequence (Unicode Table 3-7), or nil.
    static func firstInvalidUTF8(_ bytes: ArraySlice<UInt8>) -> Int? {
        var i = bytes.startIndex
        let end = bytes.endIndex
        func cont(_ j: Int, _ lo: UInt8 = 0x80, _ hi: UInt8 = 0xBF) -> Bool { j < end && bytes[j] >= lo && bytes[j] <= hi }
        while i < end {
            let b = bytes[i]
            switch b {
            case 0x00...0x7F: i += 1
            case 0xC2...0xDF: guard cont(i + 1) else { return i }; i += 2
            case 0xE0: guard cont(i + 1, 0xA0, 0xBF), cont(i + 2) else { return i }; i += 3
            case 0xE1...0xEC, 0xEE...0xEF: guard cont(i + 1), cont(i + 2) else { return i }; i += 3
            case 0xED: guard cont(i + 1, 0x80, 0x9F), cont(i + 2) else { return i }; i += 3
            case 0xF0: guard cont(i + 1, 0x90, 0xBF), cont(i + 2), cont(i + 3) else { return i }; i += 4
            case 0xF1...0xF3: guard cont(i + 1), cont(i + 2), cont(i + 3) else { return i }; i += 4
            case 0xF4: guard cont(i + 1, 0x80, 0x8F), cont(i + 2), cont(i + 3) else { return i }; i += 4
            default: return i
            }
        }
        return nil
    }

    private static func failed(_ diagnostic: ScriptDiagnostic) -> ScriptParseResult { ScriptParseResult(tree: nil, diagnostics: [diagnostic]) }

    private static func tooLarge(_ bytes: Int, _ limits: ScriptLimits) -> ScriptParseResult {
        failed(ScriptDiagnostic(ScriptDiagnosticCodes.documentTooLarge, .error, .origin,
                                "The script has \(bytes) bytes; at most \(limits.maxScriptBytes) are allowed (CharacterScript.md §17)."))
    }

    /// Decision I.1: after a parse error the rest of the logical line is skipped, so a logical line has at most one parse diagnostic: the
    /// first by position. Logical lines end at line ends that are not part of a line continuation.
    private static func firstPerLogicalLine(_ source: SourceText, _ tokens: [ScriptToken], _ diagnostics: [ScriptDiagnostic]) -> [ScriptDiagnostic] {
        var continued = Set<Int>()
        for token in tokens {
            for trivia in token.leadingTrivia where trivia.kind == .lineContinuation {
                if let i = trivia.text.utf16.firstIndex(of: 0x0A) { continued.insert(trivia.offset + trivia.text.utf16.distance(from: trivia.text.utf16.startIndex, to: i)) }
                else { continued.insert(trivia.offset - 1) }   // IndexOf = −1 (a continuation at the end of the text)
            }
        }
        var ends: [Int] = []
        for (i, u) in source.units.enumerated() where u == 0x0A && !continued.contains(i) { ends.append(i) }
        var seen = Set<Int>()
        var kept: [ScriptDiagnostic] = []
        let ordered = diagnostics.enumerated().sorted { $0.element.span.start != $1.element.span.start ? $0.element.span.start < $1.element.span.start : $0.offset < $1.offset }
        for (_, d) in ordered {
            // the first line end ≥ the diagnostic's start (List.BinarySearch: exact match or insertion point)
            var lo = 0, hi = ends.count
            while lo < hi { let mid = (lo + hi) / 2; if ends[mid] < d.span.start { lo = mid + 1 } else { hi = mid } }
            if seen.insert(lo).inserted { kept.append(d) }
        }
        return kept
    }

    private static func parseValid(_ text: String, _ limits: ScriptLimits) -> ScriptParseResult {
        let source = SourceText(text)
        var diagnostics: [ScriptDiagnostic] = []
        let tokens = Lexer.tokenize(source, limits, &diagnostics)
        let (root, consumedEnd) = Parser.parse(source, tokens, limits, &diagnostics)
        guard let root else {
            let kept = diagnostics.filter { $0.span.start < consumedEnd || $0.code == ScriptDiagnosticCodes.unsupportedVersion }
            return ScriptParseResult(tree: nil, diagnostics: ScriptDiagnosticCodes.normalize(kept))
        }
        var statements: [ScriptNode] = []
        for member in root.members {
            guard let procedure = member as? ProcedureDeclaration else { continue }
            for node in procedure.descendantsAndSelf() where node.isStatement {
                node.statementId = statements.count
                statements.append(node)
            }
        }
        let normalized = ScriptDiagnosticCodes.normalize(firstPerLogicalLine(source, tokens, diagnostics))
        return ScriptParseResult(tree: ScriptSyntaxTree(source, root, normalized, limits, statements), diagnostics: normalized)
    }
}
