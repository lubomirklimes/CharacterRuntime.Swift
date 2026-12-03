// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The category of a diagnostic code (CharacterScript.md §16.3).
public enum ScriptDiagnosticCategory: Sendable, Hashable { case parse, `static`, resolve, runtime, host }

/// The severity of a diagnostic (CharacterScript.md §16.3). A script with any error cannot run.
public enum ScriptDiagnosticSeverity: Sendable, Hashable { case error, warning }

/// One diagnostic (CharacterScript.md §16.3): a normative kebab-case `code`, its category and severity, the source span, the statement
/// id when the diagnostic concerns a statement, related spans and a non-normative message.
public struct ScriptDiagnostic: Sendable, Hashable, CustomStringConvertible {
    /// The normative code, e.g. `type-mismatch`.
    public let code: String
    public let category: ScriptDiagnosticCategory
    public let severity: ScriptDiagnosticSeverity
    /// The source span; conformance reports the line and column of its start (coordinator decision B.5).
    public let span: SourceSpan
    /// The id of the statement the diagnostic concerns (CharacterScript.md §16.1), when there is one.
    public let statementId: Int?
    public let relatedSpans: [SourceSpan]
    /// A human-readable explanation (not normative).
    public let message: String

    package init(_ code: String, _ severity: ScriptDiagnosticSeverity, _ span: SourceSpan, _ message: String,
                 statementId: Int? = nil, related: [SourceSpan] = []) {
        self.code = code; self.severity = severity; self.span = span; self.message = message
        self.statementId = statementId; self.relatedSpans = related
        category = ScriptDiagnosticCodes.categoryOf(code)
    }

    public var isError: Bool { severity == .error }
    public var description: String { "\(span.startLine):\(span.startColumn) \(isError ? "error" : "warning") \(code): \(message)" }
}

/// The diagnostic codes of CharacterScript.md §16.3 and their categories.
package enum ScriptDiagnosticCodes {
    package static let invalidEncoding = "invalid-encoding", invalidCharacter = "invalid-character", lineTooLong = "line-too-long",
        unterminatedString = "unterminated-string", invalidNumber = "invalid-number", typeSuffix = "type-suffix", unexpectedToken = "unexpected-token",
        missingVersion = "missing-version", unsupportedVersion = "unsupported-version", reservedWord = "reserved-word", notSupported = "not-supported",
        labelNotAlone = "label-not-alone", callParentheses = "call-parentheses", nestedSingleLineIf = "nested-single-line-if",
        blockMismatch = "block-mismatch", documentTooLarge = "document-too-large", nestingTooDeep = "nesting-too-deep",
        expressionTooComplex = "expression-too-complex"

    package static let missingType = "missing-type", duplicateDeclaration = "duplicate-declaration", shadowedName = "shadowed-name",
        unknownName = "unknown-name", unknownMember = "unknown-member", unknownType = "unknown-type", typeMismatch = "type-mismatch",
        byRefTypeMismatch = "byref-type-mismatch", arrayByVal = "array-byval", recordByVal = "record-byval", arrayFixed = "array-fixed",
        redimFixed = "redim-fixed", indexCount = "index-count", recursiveType = "recursive-type", setRequired = "set-required",
        setNotAllowed = "set-not-allowed", readOnly = "read-only", loopVariableAssigned = "loop-variable-assigned", invalidExit = "invalid-exit",
        invalidEntry = "invalid-entry", unknownLabel = "unknown-label", missingArgument = "missing-argument", unknownArgument = "unknown-argument",
        duplicateArgument = "duplicate-argument", tooManyArguments = "too-many-arguments", dynamicName = "dynamic-name", withRequired = "with-required",
        handlerSignature = "handler-signature", eventObservedTwice = "event-observed-twice", characterConflict = "character-conflict",
        branchAssignment = "branch-assignment", invalidInBranch = "invalid-in-branch", invalidDoEvents = "invalid-doevents",
        constantRequired = "constant-required", constantError = "constant-error", limitExceeded = "limit-exceeded",
        unreachableCode = "unreachable-code", unusedVariable = "unused-variable", uncheckedMember = "unchecked-member", statePreempted = "state-preempted"

    package static let characterUnresolved = "character-unresolved", characterInvalid = "character-invalid", unknownAnimation = "unknown-animation",
        unavailableAnimation = "unavailable-animation", unknownState = "unknown-state", stateUnusable = "state-unusable",
        resourceUnresolved = "resource-unresolved", resourceType = "resource-type", hostObjectMissing = "host-object-missing",
        interfaceMismatch = "interface-mismatch", unknownInterface = "unknown-interface", uncheckedName = "unchecked-name"

    package static let interfaceInvalid = "interface-invalid", hostCallFailed = "host-call-failed"

    static let parseCodes: Set<String> = [invalidEncoding, invalidCharacter, lineTooLong, unterminatedString, invalidNumber, typeSuffix,
        unexpectedToken, missingVersion, unsupportedVersion, reservedWord, notSupported, labelNotAlone, callParentheses, nestedSingleLineIf,
        blockMismatch, documentTooLarge, nestingTooDeep, expressionTooComplex]
    static let resolveCodes: Set<String> = [characterUnresolved, characterInvalid, unknownAnimation, unavailableAnimation, unknownState,
        stateUnusable, resourceUnresolved, resourceType, hostObjectMissing, interfaceMismatch, unknownInterface, uncheckedName]
    static let hostCodes: Set<String> = [interfaceInvalid, hostCallFailed]
    static let runtimeCodes: Set<String> = ["instance-busy", "instance-ended", "unknown-entry", "argument-missing", "argument-unknown", "argument-type"]

    package static func categoryOf(_ code: String) -> ScriptDiagnosticCategory {
        if parseCodes.contains(code) { return .parse }
        if resolveCodes.contains(code) { return .resolve }
        if hostCodes.contains(code) { return .host }
        if runtimeCodes.contains(code) || code.utf8.starts(with: "error-".utf8) { return .runtime }
        return .static
    }

    /// The order of reported diagnostics: by line, column and code; identical (code, position) pairs are reported once; at most `max`
    /// (CharacterScript.md §16.3: 100) are kept. The sort is stable (as LINQ `OrderBy`).
    package static func normalize(_ diagnostics: [ScriptDiagnostic], max: Int = 100) -> [ScriptDiagnostic] {
        let sorted = diagnostics.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.span.startLine != y.span.startLine { return x.span.startLine < y.span.startLine }
            if x.span.startColumn != y.span.startColumn { return x.span.startColumn < y.span.startColumn }
            if !ASCII.exactEquals(x.code, y.code) { return ASCII.ordinalLess(x.code, y.code) }
            return a.offset < b.offset
        }
        var seen = Set<String>()
        var result: [ScriptDiagnostic] = []
        for (_, d) in sorted {
            guard seen.insert(d.code + "@" + String(d.span.start)).inserted else { continue }
            result.append(d)
            if result.count == max { break }
        }
        return result
    }
}

/// The limits of CharacterScript.md §17 and coordinator decision B.6, with their defaults. A host may lower any limit or raise it up to
/// twice its default; the language does not change. Every value must lie in 1 … 2 × default (`validate()`).
public struct ScriptLimits: Sendable, Hashable {
    /// The defaults of §17.
    public static let `default` = ScriptLimits()

    // Parse limits (§17; parse diagnostics)
    /// Script size in UTF-8 bytes (`document-too-large`).
    public var maxScriptBytes = 1_048_576
    /// Bytes of one physical line without its line end (`line-too-long`).
    public var maxLineBytes = 1_000
    /// Nesting of blocks inside a procedure (`nesting-too-deep`).
    public var maxBlockNesting = 32
    /// Nesting of `Parallel` blocks (`nesting-too-deep`).
    public var maxParallelNesting = 4
    /// Depth of one expression (`expression-too-complex`).
    public var maxExpressionDepth = 32
    /// Nodes of one expression (`expression-too-complex`).
    public var maxExpressionNodes = 256

    // Static limits (§17; static limit-exceeded)
    public var maxStatements = 10_000
    public var maxProcedures = 500
    public var maxModuleVariables = 1_000
    public var maxRecordTypes = 100
    public var maxRecordFields = 64
    public var maxParameters = 16
    public var maxBranches = 8
    public var maxHostCallArguments = 16

    // Run-time limits (§17, B.6; used by the interpreter)
    /// Elements of one array (error 7).
    public var maxArrayElements = 1_000_000
    /// Storage cells of an instance (B.6; error 7).
    public var maxStorageCells = 1_000_000
    /// String data of an instance in Unicode scalar values (B.6; error 7).
    public var maxStringData = 16_777_216
    /// Call depth including recursion and handlers (error 28).
    public var maxCallDepth = 64
    /// Statements of one execution at one logical time (error 1050).
    public var maxStatementsPerTime = 100_000
    /// String length in Unicode scalar values (error 14).
    public var maxStringLength = 65_536
    /// `Sleep` and `Wait` duration in milliseconds (error 5).
    public var maxSleepMilliseconds = 600_000
    /// Requests per execution (error 1050).
    public var maxRequestsPerExecution = 100_000
    /// Characters loaded by an instance (error 1050).
    public var maxCharactersPerInstance = 16
    /// Queued events per instance (the event is dropped).
    public var maxQueuedEvents = 64

    public init() {}

    /// A limit outside 1 … twice its default (misuse of the API).
    public struct OutOfRange: Error, Sendable, CustomStringConvertible {
        public let name: String
        public let value: Int
        public let maximum: Int
        public var description: String { "\(name) must lie in 1 … \(maximum) (CharacterScript.md §17); it is \(value)." }
    }

    /// Throws `OutOfRange` when a limit is below 1 or above twice its default (the string length can only be lowered).
    public func validate() throws {
        let d = ScriptLimits.default
        let checks: [(Int, Int, String)] = [
            (maxScriptBytes, d.maxScriptBytes, "maxScriptBytes"), (maxLineBytes, d.maxLineBytes, "maxLineBytes"),
            (maxBlockNesting, d.maxBlockNesting, "maxBlockNesting"), (maxParallelNesting, d.maxParallelNesting, "maxParallelNesting"),
            (maxExpressionDepth, d.maxExpressionDepth, "maxExpressionDepth"), (maxExpressionNodes, d.maxExpressionNodes, "maxExpressionNodes"),
            (maxStatements, d.maxStatements, "maxStatements"), (maxProcedures, d.maxProcedures, "maxProcedures"),
            (maxModuleVariables, d.maxModuleVariables, "maxModuleVariables"), (maxRecordTypes, d.maxRecordTypes, "maxRecordTypes"),
            (maxRecordFields, d.maxRecordFields, "maxRecordFields"), (maxParameters, d.maxParameters, "maxParameters"),
            (maxBranches, d.maxBranches, "maxBranches"), (maxHostCallArguments, d.maxHostCallArguments, "maxHostCallArguments"),
            (maxArrayElements, d.maxArrayElements, "maxArrayElements"), (maxStorageCells, d.maxStorageCells, "maxStorageCells"),
            (maxStringData, d.maxStringData, "maxStringData"), (maxCallDepth, d.maxCallDepth, "maxCallDepth"),
            (maxStatementsPerTime, d.maxStatementsPerTime, "maxStatementsPerTime"),
            (maxStringLength, d.maxStringLength, "maxStringLength"), (maxSleepMilliseconds, d.maxSleepMilliseconds, "maxSleepMilliseconds"),
            (maxRequestsPerExecution, d.maxRequestsPerExecution, "maxRequestsPerExecution"),
            (maxCharactersPerInstance, d.maxCharactersPerInstance, "maxCharactersPerInstance"), (maxQueuedEvents, d.maxQueuedEvents, "maxQueuedEvents"),
        ]
        for (value, def, name) in checks where value < 1 || value > 2 * def {
            throw OutOfRange(name: name, value: value, maximum: 2 * def)
        }
        // the string length can only be lowered (§17, decision N.8)
        if maxStringLength > d.maxStringLength { throw OutOfRange(name: "maxStringLength", value: maxStringLength, maximum: d.maxStringLength) }
    }
}
