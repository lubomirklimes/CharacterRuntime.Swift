// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeCore

/// The result of `CharacterPack.open`: the pack, or the first error in the order of CharacterPack.md §10 (§15).
public struct PackOpenResult: Sendable {
    /// The opened package, or nil when `error` is set.
    public let pack: CharacterPack?
    /// The first error (open stops at it), or nil.
    public let error: PackDiagnostic?
    /// Warnings of opening (`unknown-member`, and under the newer-minor rule `undeclared-entry` and `unsupported-media-type`, §14).
    public let warnings: [PackDiagnostic]
    /// Everything opening found: for an archive that passed §10.1, every manifest diagnostic; otherwise the one structural error.
    public let diagnostics: [PackDiagnostic]
    public var succeeded: Bool { pack != nil }

    init(_ pack: CharacterPack?, _ diagnostics: [PackDiagnostic]) {
        self.pack = pack; self.diagnostics = diagnostics
        error = diagnostics.first { $0.isError }
        warnings = diagnostics.filter { !$0.isError }
    }

    /// Validates at `level` (§12.1). A package that could not be opened is `invalid` with the diagnostics opening found.
    public func validate(_ level: PackValidationLevel, scriptChecker: PackScriptChecker? = nil, interfaceDescriptions: [String] = []) throws -> PackValidationReport {
        if let pack { return try pack.validate(level, scriptChecker: scriptChecker, interfaceDescriptions: interfaceDescriptions) }
        return PackValidationReport.make(diagnostics, uncheckedParts: false)
    }
}

/// The result of `CharacterPack.openCharacter`.
public struct PackCharacterResult: @unchecked Sendable {
    public let entry: PackCharacterEntry?
    /// The opened character, ready for any `AgentHost`; nil on error.
    public let source: CharacterSource?
    public let format: CharacterFormat
    public let error: PackDiagnostic?
    public var succeeded: Bool { source != nil }
}

/// The result of `CharacterPack.readScript`: the verified script of the selected language variant.
public struct PackScriptResult: Sendable {
    public let entry: PackScriptEntry?
    /// The variant's language, or nil for the language-neutral variant.
    public let language: String?
    /// The bytes decoded as UTF-8 without a leading BOM (invalid sequences replaced by U+FFFD; the parser checks the encoding on `bytes`).
    public let text: String?
    public let bytes: [UInt8]
    public let error: PackDiagnostic?
    public var succeeded: Bool { error == nil }
}

/// The result of `CharacterPack.readResource`: the verified bytes of the selected language variant.
public struct PackResourceResult: Sendable {
    public let entry: PackResourceEntry?
    public let type: String?
    public let language: String?
    public let bytes: [UInt8]
    public let error: PackDiagnostic?
    public var succeeded: Bool { error == nil }
}

/// The result of a validation (§12.1).
public enum PackValidationResult: Sendable {
    /// No error and everything was checked.
    case valid
    /// At least one error.
    case invalid
    /// No error, but some part could not be checked (scripts without a usable checker, host members without interfaces).
    case validUnchecked
}

/// A validation report: the result and at most `maxDiagnostics` diagnostics (§15).
public struct PackValidationReport: Sendable {
    public let result: PackValidationResult
    public let diagnostics: [PackDiagnostic]
    /// The number of diagnostics found, including those beyond `maxDiagnostics`.
    public let totalDiagnostics: Int
    public static let maxDiagnostics = 1000
    /// True when more diagnostics were found than the report lists.
    public var isTruncated: Bool { totalDiagnostics > diagnostics.count }

    static func make(_ found: [PackDiagnostic], uncheckedParts: Bool) -> PackValidationReport {
        let result: PackValidationResult = found.contains { $0.isError } ? .invalid
            : uncheckedParts || found.contains { $0.code.same(PackCodes.scriptUnchecked) } ? .validUnchecked : .valid
        return PackValidationReport(result: result, diagnostics: Array(found.prefix(maxDiagnostics)), totalDiagnostics: found.count)
    }
}
