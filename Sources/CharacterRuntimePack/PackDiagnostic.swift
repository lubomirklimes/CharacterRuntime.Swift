// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Severity of a `PackDiagnostic` (CharacterPack.md §15: fixed by the code).
public enum PackSeverity: Sendable, Hashable { case error, warning }

/// One CharacterPack diagnostic (CharacterPack.md §15): a code, its fixed severity, the entry path or manifest JSON pointer it concerns
/// and a non-normative message.
public struct PackDiagnostic: Error, Sendable, Hashable, CustomStringConvertible {
    /// A code of `PackCodes`, or, for a CharacterScript warning passed through by validation, the CharacterScript code.
    public let code: String
    public let severity: PackSeverity
    /// An archive entry path (no leading `/`), a manifest JSON pointer (RFC 6901, `""` or starting with `/`), or `""` for the archive.
    public let path: String
    public let message: String
    /// The code of the component that refused the content: the ACS reader's code for `character-invalid`, the CharacterScript code for
    /// `script-invalid` and passed-through script warnings; otherwise nil.
    public let detail: String?
    /// 1-based line of a script diagnostic (CharacterScript.md §16.3), otherwise 0.
    public let line: Int
    /// 1-based column of a script diagnostic, otherwise 0.
    public let column: Int

    public init(code: String, severity: PackSeverity, path: String, message: String, detail: String? = nil, line: Int = 0, column: Int = 0) {
        self.code = code; self.severity = severity; self.path = path; self.message = message; self.detail = detail; self.line = line; self.column = column
    }

    /// A diagnostic with the severity fixed by `code` (CharacterPack.md §15).
    static func make(_ code: String, _ path: String, _ message: String, detail: String? = nil, line: Int = 0, column: Int = 0) -> PackDiagnostic {
        PackDiagnostic(code: code, severity: PackCodes.severity(of: code), path: path, message: message, detail: detail, line: line, column: column)
    }
    /// The newer-minor warning forms of `undeclared-entry` and `unsupported-media-type` (§14).
    static func warning(_ code: String, _ path: String, _ message: String) -> PackDiagnostic {
        PackDiagnostic(code: code, severity: .warning, path: path, message: message)
    }

    public var isError: Bool { severity == .error }
    public var description: String { "\(code) (\(isError ? "error" : "warning")) at '\(path)': \(message)" }
}

/// The diagnostic codes of CharacterPack.md §15 and their fixed severities.
public enum PackCodes {
    public static let archiveStructure = "archive-structure"
    public static let unsupportedArchiveFeature = "unsupported-archive-feature"
    public static let entryLimit = "entry-limit"
    public static let sizeLimit = "size-limit"
    public static let invalidPath = "invalid-path"
    public static let invalidEntry = "invalid-entry"
    public static let symlink = "symlink"
    public static let duplicateEntry = "duplicate-entry"
    public static let overlappingEntries = "overlapping-entries"
    public static let decompression = "decompression"
    public static let integrity = "integrity"
    public static let missingManifest = "missing-manifest"
    public static let manifestSyntax = "manifest-syntax"
    public static let unsupportedVersion = "unsupported-version"
    public static let manifestInvalid = "manifest-invalid"
    public static let unknownMember = "unknown-member"
    public static let duplicateId = "duplicate-id"
    public static let duplicatePath = "duplicate-path"
    public static let missingEntry = "missing-entry"
    public static let sizeMismatch = "size-mismatch"
    public static let undeclaredEntry = "undeclared-entry"
    public static let unknownId = "unknown-id"
    public static let invalidReference = "invalid-reference"
    public static let unsupportedMediaType = "unsupported-media-type"
    public static let contentTypeMismatch = "content-type-mismatch"
    public static let emptyPackage = "empty-package"
    public static let characterInvalid = "character-invalid"
    public static let characterMismatch = "character-mismatch"
    public static let scriptInvalid = "script-invalid"
    public static let scriptReference = "script-reference"
    public static let scriptEntries = "script-entries"
    public static let scriptVersion = "script-version"
    public static let scriptRequirements = "script-requirements"
    public static let scriptVariantMismatch = "script-variant-mismatch"
    public static let scriptUnsupported = "script-unsupported"
    public static let scriptUnchecked = "script-unchecked"
    public static let pathCollision = "path-collision"
    public static let reservedPath = "reserved-path"
    public static let audioDurationMismatch = "audio-duration-mismatch"

    /// Every code of CharacterPack.md §15, in the order the section lists them.
    public static let all: [String] = [
        archiveStructure, unsupportedArchiveFeature, entryLimit, sizeLimit, invalidPath, invalidEntry, symlink, duplicateEntry,
        overlappingEntries, decompression, integrity, missingManifest, manifestSyntax, unsupportedVersion, manifestInvalid, unknownMember,
        duplicateId, duplicatePath, missingEntry, sizeMismatch, undeclaredEntry, unknownId, invalidReference, unsupportedMediaType,
        contentTypeMismatch, emptyPackage, characterInvalid, characterMismatch, scriptInvalid, scriptReference, scriptEntries,
        scriptVersion, scriptRequirements, scriptVariantMismatch, scriptUnsupported, scriptUnchecked, pathCollision, reservedPath,
        audioDurationMismatch,
    ]
    private static let allSet = Set(all.map { Array($0.utf8) })

    /// The fixed severity of a code (§15): the warnings are `unknown-member`, `script-variant-mismatch`, `script-unchecked` and
    /// `audio-duration-mismatch`; every other pack code is an error. `undeclared-entry` and `unsupported-media-type` are warnings only
    /// under the newer-minor rule of §14. Codes that are not pack codes (passed-through CharacterScript warnings) are warnings.
    public static func severity(of code: String) -> PackSeverity {
        let bytes = Array(code.utf8)
        for w in [unknownMember, scriptVariantMismatch, scriptUnchecked, audioDurationMismatch] where bytes.elementsEqual(w.utf8) { return .warning }
        return allSet.contains(bytes) ? .error : .warning
    }
}
