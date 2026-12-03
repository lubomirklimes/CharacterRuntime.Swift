// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeAcs
import CharacterRuntimeCore

/// An opened CharacterPack package (CharacterPack.md §12): the verified archive structure and manifest, with lazy, verified reads of its
/// characters, scripts and resources.
///
/// Opening reads the end record, the central directory, the local headers and data descriptors, and inflates the manifest only (§10.1,
/// §10.3); nothing else is inflated or decoded until it is requested. Nothing is ever written to a file system, so a pack works in
/// sandboxed iOS applications.
///
/// Every entry read inflates with the system zlib, bounded on both sides, and verifies size, CRC-32, SHA-256 and the content check of
/// its media type (§10.2). A failed read makes only that entry unavailable; the package stays usable. Problems in the package are values
/// (`PackDiagnostic`); only failures of the input itself (a file that cannot be opened or read) and reads after `close()` throw
/// (`PackInputError`).
///
/// A pack is immutable and safe to use from several threads. `close()` releases the input; characters, scripts and resources already
/// returned stay valid (they own their bytes). The input is also released when the pack is deallocated.
public final class CharacterPack: @unchecked Sendable {
    // @unchecked: the only mutable state (`closed`, `inflated`) is guarded by `gate`; the input is thread-safe.
    private let input: PackInput
    let directory: ZipDirectory
    let options: PackOptions
    let unavailableResources: [PackResourceEntry]
    let undeclaredEntries: [ZipEntry]
    private let gate = NSLock()
    private var closed = false
    private var inflated = 1

    /// The parsed manifest.
    public let manifest: PackManifest
    /// The package digest (§11.2): SHA-256 of the manifest's canonical serialization (Conformance.md §3.2), lowercase hex.
    public let digest: String
    /// Warnings found by opening (§14).
    public let warnings: [PackDiagnostic]
    public var characters: [PackCharacterEntry] { manifest.characters }
    public var scripts: [PackScriptEntry] { manifest.scripts }
    public var resources: [PackResourceEntry] { manifest.resources }

    private init(input: PackInput, directory: ZipDirectory, options: PackOptions, manifest: PackManifest, digest: String, warnings: [PackDiagnostic],
                 unavailableResources: [PackResourceEntry], undeclaredEntries: [ZipEntry]) {
        self.input = input; self.directory = directory; self.options = options; self.manifest = manifest; self.digest = digest
        self.warnings = warnings; self.unavailableResources = unavailableResources; self.undeclaredEntries = undeclaredEntries
    }

    deinit { input.dispose() }

    /// Number of entries inflated so far (the manifest included); lets tests prove lazy loading.
    var inflatedEntries: Int { gate.lock(); defer { gate.unlock() }; return inflated }

    // MARK: Opening

    /// Opens a package file. The file stays open (read-only, positional reads) until `close()` or deallocation.
    /// - Throws: `PackInputError.io` when the file cannot be opened or read; `InvalidArgumentError` for limits above the defaults.
    public static func open(contentsOf url: URL, options: PackOptions = .default) throws -> PackOpenResult {
        try options.limits.validate()
        return try open(DescriptorInput.open(url: url), options)
    }

    /// Opens a package held in memory (not copied).
    public static func open(_ data: Data, options: PackOptions = .default) throws -> PackOpenResult {
        try options.limits.validate()
        return try open(MemoryInput(data), options)
    }

    /// Opens a package held in a byte array (not copied).
    public static func open(_ bytes: [UInt8], options: PackOptions = .default) throws -> PackOpenResult {
        try options.limits.validate()
        return try open(MemoryInput(bytes), options)
    }

    /// Opens a package from a file handle. A seekable handle is read with positional reads from its current offset to its end; a
    /// non-seekable one (a pipe) is buffered in memory up to the package size limit (`size-limit` beyond it). The handle is closed with
    /// the pack (or at once when opening fails) only when `closeOnDispose` is true.
    public static func open(_ handle: FileHandle, options: PackOptions = .default, closeOnDispose: Bool = false) throws -> PackOpenResult {
        do { try options.limits.validate() } catch { if closeOnDispose { try? handle.close() }; throw error }
        if let seekable = DescriptorInput.seekable(handle, closeOnDispose: closeOnDispose) { return try open(seekable, options) }
        let buffered: [UInt8]?
        do { buffered = try BufferedHandle.read(handle, limit: options.limits.maxPackageBytes) }
        catch { if closeOnDispose { try? handle.close() }; throw error }
        if closeOnDispose { try? handle.close() }
        guard let buffered else {
            return PackOpenResult(nil, [.make(PackCodes.sizeLimit, "", "The file handle holds more than the package limit of \(options.limits.maxPackageBytes) bytes.")])
        }
        return try open(MemoryInput(buffered), options)
    }

    private static func open(_ input: PackInput, _ options: PackOptions) throws -> PackOpenResult {
        var success = false
        defer { if !success { input.dispose() } }
        let result = try load(input, options)
        success = result.succeeded
        return result
    }

    private static func load(_ input: PackInput, _ options: PackOptions) throws -> PackOpenResult {
        let limits = options.limits
        let directory: ZipDirectory
        switch try ZipReader.read(input, limits) {
        case .failure(let error): return PackOpenResult(nil, [error])
        case .success(let d): directory = d
        }
        guard let manifestEntry = directory.find(PackPaths.manifest) else {
            return PackOpenResult(nil, [.make(PackCodes.missingManifest, PackPaths.manifest, "The archive has no characterpack.json at its root.")])
        }
        if manifestEntry.uncompressedSize > limits.maxManifestBytes {
            return PackOpenResult(nil, [.make(PackCodes.manifestSyntax, PackPaths.manifest,
                                              "The manifest's declared size \(manifestEntry.uncompressedSize) exceeds \(limits.maxManifestBytes) bytes.")])
        }
        let manifestBytes: [UInt8]
        switch try EntryInflater.read(input, manifestEntry) {
        case .failure(let error): return PackOpenResult(nil, [error])
        case .success(let bytes): manifestBytes = bytes
        }
        let root: JValue
        do { root = try StrictJson.parse(manifestBytes, maxDepth: limits.maxJsonDepth) }
        catch let e as JsonSyntaxError { return PackOpenResult(nil, [.make(PackCodes.manifestSyntax, PackPaths.manifest, e.message)]) }
        let read = ManifestReader.read(root, directory, limits)
        guard read.firstError == nil, let manifest = read.manifest else { return PackOpenResult(nil, read.diagnostics) }
        let pack = CharacterPack(input: input, directory: directory, options: options, manifest: manifest, digest: CanonicalJson.digest(root),
                                 warnings: read.diagnostics, unavailableResources: read.unavailableResources, undeclaredEntries: read.undeclaredEntries)
        return PackOpenResult(pack, read.diagnostics)
    }

    // MARK: Language selection (§9)

    /// The variant of script `id` that §9 selects for `languages` (default: the package's languages), or nil when no script has the id.
    public func selectScript(_ id: String, languages: [String]? = nil) -> PackScriptEntry? {
        select(scripts.filter { $0.id.same(id) }, \.language, languages)
    }

    /// The variant of resource `id` that §9 selects for `languages`, or nil.
    public func selectResource(_ id: String, languages: [String]? = nil) -> PackResourceEntry? {
        select(resources.filter { $0.id.same(id) }, \.language, languages)
    }

    /// RFC 4647 lookup of each preferred tag in order; the language-neutral variant; the variant whose language comes first in the
    /// package's `languages`; otherwise none.
    func select<T>(_ variants: [T], _ language: (T) -> String?, _ languages: [String]?) -> T? {
        if variants.isEmpty { return nil }
        let tags = variants.map { language($0) ?? "" }
        for preferred in languages ?? manifest.languages {
            if let k = LanguageTags.lookup(preferred, tags) { return variants[k] }
        }
        if let neutral = variants.first(where: { language($0) == nil }) { return neutral }
        for packageLanguage in manifest.languages {
            if let v = variants.first(where: { LanguageTags.areEqual(language($0), packageLanguage) }) { return v }
        }
        return nil
    }

    // MARK: Reads

    /// Reads and verifies character `id` (§10.2), then opens it with the existing ACS readers (ACS 2.x or ACS 1.5 by signature, §7).
    /// Errors: `unknown-id`, `decompression`, `integrity`, `character-invalid` (with the reader's code in `detail`), `character-mismatch`.
    public func openCharacter(_ id: String) throws -> PackCharacterResult {
        try checkOpen()
        guard let entry = characters.first(where: { $0.id.same(id) }) else {
            return PackCharacterResult(entry: nil, source: nil, format: .unknown, error: .make(PackCodes.unknownId, "", "No character has the id \"\(id)\"."))
        }
        return try openCharacterEntry(entry)
    }

    func openCharacterEntry(_ entry: PackCharacterEntry) throws -> PackCharacterResult {
        let bytes: [UInt8]
        switch try readEntry(entry, mediaType: nil) {
        case .failure(let error): return PackCharacterResult(entry: entry, source: nil, format: .unknown, error: error)
        case .success(let b): bytes = b
        }
        let format = CharacterFile.detect(bytes)
        let source: CharacterSource
        switch openSource(bytes, format, sourceName(entry)) {
        case .failure(let failure): return PackCharacterResult(entry: entry, source: nil, format: format, error: CharacterPack.characterFailure(entry, failure))
        case .success(let s): source = s
        }
        if let guid = entry.guid, !source.character.id.description.same(guid) {
            return PackCharacterResult(entry: entry, source: nil, format: format, error: .make(PackCodes.characterMismatch, entry.path,
                "The ACS GUID \(source.character.id) differs from the manifest's guid \(guid)."))
        }
        return PackCharacterResult(entry: entry, source: source, format: format, error: nil)
    }

    func sourceName(_ entry: PackCharacterEntry) -> String { manifest.id + "/" + entry.id }

    static func characterFailure(_ entry: PackCharacterEntry, _ failure: AcsFormatError) -> PackDiagnostic {
        .make(PackCodes.characterInvalid, entry.path, "The ACS reader refuses the character (\(failure.code)): \(failure.message)", detail: failure.code)
    }

    /// Opens a verified character with the existing readers. The readers face untrusted bytes: a refusal is their `AcsFormatError`; any
    /// other failure of theirs is reported with the code `malformed`.
    func openSource(_ bytes: [UInt8], _ format: CharacterFormat, _ name: String) -> Result<CharacterSource, AcsFormatError> {
        do {
            switch format {
            case .acs15: return .success(Acs15CharacterSource(try Acs15Document(bytes: bytes, source: name, limits: options.characterLimits)))
            case .acs2: return .success(AcsCharacterSource(try AcsDocument(bytes: bytes, source: name, limits: options.characterLimits)))
            case .unknown: return .failure(AcsFormatError("signature", "The entry is neither an ACS 2.x file (C3 AB CD AB) nor an ACS 1.5 compound file."))
            }
        } catch let e as AcsFormatError { return .failure(e) }
        catch { return .failure(AcsFormatError("malformed", "\(error)")) }
    }

    /// Reads and verifies the variant of script `id` that §9 selects for `languages`. Errors: `unknown-id`, `decompression`,
    /// `integrity`. Parsing is the CharacterScript module's job (§12).
    public func readScript(_ id: String, languages: [String]? = nil) throws -> PackScriptResult {
        try checkOpen()
        guard let entry = selectScript(id, languages: languages) else {
            return PackScriptResult(entry: nil, language: nil, text: nil, bytes: [], error: .make(PackCodes.unknownId, "", "No script has the id \"\(id)\"."))
        }
        switch try readEntry(entry, mediaType: nil) {
        case .failure(let error): return PackScriptResult(entry: entry, language: entry.language, text: nil, bytes: [], error: error)
        case .success(let bytes): return PackScriptResult(entry: entry, language: entry.language, text: CharacterPack.decodeText(bytes), bytes: bytes, error: nil)
        }
    }

    /// Reads and verifies the variant of resource `id` that §9 selects for `languages`, including the content check of its media type
    /// (§8). Errors: `unknown-id`, `unsupported-media-type` (a media type of a newer minor version, §14), `decompression`, `integrity`,
    /// `content-type-mismatch`.
    public func readResource(_ id: String, languages: [String]? = nil) throws -> PackResourceResult {
        try checkOpen()
        guard let entry = selectResource(id, languages: languages) else {
            let unavailable = unavailableResources.first { $0.id.same(id) }
            let error: PackDiagnostic = unavailable.map {
                .make(PackCodes.unsupportedMediaType, $0.pointer + "/type", "Resource \"\(id)\" has the media type \"\($0.type)\", which this reader does not support.")
            } ?? .make(PackCodes.unknownId, "", "No resource has the id \"\(id)\".")
            return PackResourceResult(entry: nil, type: nil, language: nil, bytes: [], error: error)
        }
        switch try readEntry(entry, mediaType: entry.type) {
        case .failure(let error): return PackResourceResult(entry: entry, type: entry.type, language: entry.language, bytes: [], error: error)
        case .success(let bytes): return PackResourceResult(entry: entry, type: entry.type, language: entry.language, bytes: bytes, error: nil)
        }
    }

    /// `script-unsupported` (§14) when the package requires a CharacterScript level above `supported`, otherwise nil: what the pack bridge
    /// reports, without parsing, when a host asks it to run a script it cannot run.
    public func checkScriptSupport(_ supported: PackVersion) -> PackDiagnostic? {
        guard let required = manifest.requiredScriptVersion, required > supported else { return nil }
        return .make(PackCodes.scriptUnsupported, "/requires/characterScript", "The package requires CharacterScript \(required); the installed module supports \(supported).")
    }

    /// Validates the package at `level` (§12.1) with an optional script checker (§12.2) and host interface descriptions (CharacterScript.md
    /// §10.2, JSON texts) passed through to it.
    public func validate(_ level: PackValidationLevel, scriptChecker: PackScriptChecker? = nil, interfaceDescriptions: [String] = []) throws -> PackValidationReport {
        try checkOpen()
        return try PackValidator(pack: self, level: level, checker: scriptChecker, interfaces: interfaceDescriptions).run()
    }

    /// Steps 1–4 of §10.2 for a declared entry: bounded inflation, size and CRC-32 (`decompression`), SHA-256 (`integrity`), and the
    /// content check of `mediaType` when given (`content-type-mismatch`).
    func readEntry(_ entry: any PackEntry, mediaType: String?) throws -> Result<[UInt8], PackDiagnostic> {
        guard let zip = directory.find(entry.path) else {
            return .failure(.make(PackCodes.missingEntry, entry.path, "A declared entry is missing from the archive."))   // unreachable: open checked it
        }
        let bytes: [UInt8]
        switch try inflate(zip) {
        case .failure(let error): return .failure(error)
        case .success(let b): bytes = b
        }
        if !Sha256.hex(bytes).same(entry.sha256) {
            return .failure(.make(PackCodes.integrity, entry.path, "The SHA-256 of the entry differs from the manifest's sha256."))
        }
        if let mediaType, ManifestReader.isMediaType(mediaType), let problem = ContentChecks.check(mediaType, bytes) {
            return .failure(.make(PackCodes.contentTypeMismatch, entry.path, "The content is not \(mediaType): \(problem)"))
        }
        return .success(bytes)
    }

    /// Steps 1–2 of §10.2 for any archive entry.
    func inflate(_ zip: ZipEntry) throws -> Result<[UInt8], PackDiagnostic> {
        try checkOpen()
        gate.lock(); inflated += 1; gate.unlock()
        return try EntryInflater.read(input, zip)
    }

    private func checkOpen() throws {
        gate.lock(); defer { gate.unlock() }
        if closed { throw PackInputError.closed }
    }

    static func decodeText(_ bytes: [UInt8]) -> String {
        let body = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? bytes[3...] : bytes[...]
        return String(decoding: body, as: UTF8.self)
    }

    /// Releases the input (the file, the file handle or the memory). Results already returned stay valid; later reads throw
    /// `PackInputError.closed`; the manifest and metadata stay available. Closing twice is harmless.
    public func close() {
        gate.lock(); closed = true; gate.unlock()
        input.dispose()
    }
}
