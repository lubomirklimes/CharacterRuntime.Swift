// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The result of reading a manifest: the model (nil when the format version is refused) and every diagnostic found, in the order of the
/// checks of CharacterPack.md §10.3 (then document order).
struct ManifestResult {
    let manifest: PackManifest?
    let diagnostics: [PackDiagnostic]
    let unavailableResources: [PackResourceEntry]
    let undeclaredEntries: [ZipEntry]
    var firstError: PackDiagnostic? { diagnostics.first { $0.isError } }
}

/// Reads and checks the manifest against the prose rules of CharacterPack.md §5–§6, §10.3 and §14 (the JSON Schema of §16 is not used).
/// Diagnostics are grouped in the order of the §10.3 table: version, members and values (with `unknown-member`, `unsupported-media-type`
/// and `empty-package`), duplicates, entry existence, undeclared entries, reserved paths, variant rules, references.
final class ManifestReader {
    static let mediaTypes: [String] = ["image/png", "image/jpeg", "audio/wav", "audio/mpeg", "text/plain", "text/markdown", "application/json"]
    static func isMediaType(_ type: String) -> Bool { mediaTypes.contains { $0.same(type) } }
    static let maxDeclaredSize = Int64(PackLimits.defaultEntryBytes)
    static let maxDurationMs: Int64 = 600_000

    enum Phase: Int { case version, members, duplicates, entries, undeclared, reserved, variants, references }
    private var diagnostics: [(phase: Phase, order: Int, diagnostic: PackDiagnostic)] = []
    private let limits: PackLimits
    private let directory: ZipDirectory
    private var newer = false
    private var languages: [String] = []
    /// Valid paths of every manifest item, including items with other errors: their entries are declared (no follow-on `undeclared-entry`).
    private var namedPaths = Set<Ordinal>()
    private var languagesDeclared = false

    private init(_ limits: PackLimits, _ directory: ZipDirectory) { self.limits = limits; self.directory = directory }

    private func add(_ phase: Phase, _ code: String, _ pointer: String, _ message: String) {
        diagnostics.append((phase, diagnostics.count, .make(code, pointer, message)))
    }
    private func warn(_ phase: Phase, _ code: String, _ pointer: String, _ message: String) {
        diagnostics.append((phase, diagnostics.count, .warning(code, pointer, message)))
    }
    private func invalid(_ pointer: String, _ message: String) { add(.members, PackCodes.manifestInvalid, pointer, message) }

    /// RFC 6901 reference token: `~` → `~0`, `/` → `~1`.
    static func ptr(_ parent: String, _ member: String) -> String {
        var out = String.UnicodeScalarView()
        for s in member.unicodeScalars {
            if s == "~" { out.append(contentsOf: "~0".unicodeScalars) } else if s == "/" { out.append(contentsOf: "~1".unicodeScalars) } else { out.append(s) }
        }
        return parent + "/" + String(out)
    }
    static func ptr(_ parent: String, _ index: Int) -> String { parent + "/" + String(index) }

    static func read(_ root: JValue, _ directory: ZipDirectory, _ limits: PackLimits) -> ManifestResult {
        let reader = ManifestReader(limits, directory)
        let (manifest, unavailable, undeclared) = reader.readRoot(root)
        let ordered = reader.diagnostics.sorted { $0.phase.rawValue != $1.phase.rawValue ? $0.phase.rawValue < $1.phase.rawValue : $0.order < $1.order }
        return ManifestResult(manifest: manifest, diagnostics: ordered.map(\.diagnostic), unavailableResources: unavailable, undeclaredEntries: undeclared)
    }

    private func readRoot(_ root: JValue) -> (PackManifest?, [PackResourceEntry], [ZipEntry]) {
        guard case .object(let o) = root else { invalid("", "The manifest is \(root.kindName), not an object."); return (nil, [], []) }
        // Version (§14) decides how everything else is read.
        guard let formatValue = o["characterpack"] else { invalid("/characterpack", "The required member is missing."); return (nil, [], []) }
        guard let formatText = formatValue.string, let format = PackVersion(formatText) else {
            invalid("/characterpack", "The format version must be a string \"major.minor\"."); return (nil, [], [])
        }
        if format.major != PackVersion.reader.major {
            add(.version, PackCodes.unsupportedVersion, "/characterpack", "Format \(format) is not supported (this reader implements \(PackVersion.reader)).")
            return (nil, [], [])
        }
        newer = format.minor > PackVersion.reader.minor

        members(o, "", ["characterpack", "id", "version", "name", "description", "authors", "copyright", "license", "licenseText", "languages",
                        "preview", "icon", "defaultCharacter", "defaultScript", "requires", "characters", "scripts", "resources"])
        // languages first: localized text depends on the first language.
        if let languagesValue = o["languages"] {
            languagesDeclared = true
            if let list = array(languagesValue, "/languages", 1, 64) {
                var seen = Set<String>()
                for (i, item) in list.enumerated() {
                    let pointer = ManifestReader.ptr("/languages", i)
                    guard let tag = tag(item, pointer) else { continue }
                    if LanguageTags.isUndetermined(tag) { invalid(pointer, "\"und\" is not allowed."); continue }
                    if !seen.insert(tag.asciiLowercased).inserted { invalid(pointer, "The language \"\(tag)\" is listed twice."); continue }
                    languages.append(tag)
                }
            }
        }
        let id = required(o, "", "id", ManifestSyntax.isPackageId, "a package id (ids joined by '.', at most 128 characters)") ?? ""
        let version = required(o, "", "version", ManifestSyntax.isSemVer, "a SemVer 2.0.0 version of at most 64 characters") ?? ""
        var name: LocalizedText?
        if let nameValue = o["name"] { name = text(nameValue, "/name", 200, nonEmpty: true) } else { invalid("/name", "The required member is missing.") }
        let description = o["description"].flatMap { text($0, "/description", 4000, nonEmpty: false) }
        var authors = [PackAuthor]()
        if let authorsValue = o["authors"], let authorList = array(authorsValue, "/authors", 0, 32) {
            for (i, item) in authorList.enumerated() { if let a = author(item, ManifestReader.ptr("/authors", i)) { authors.append(a) } }
        }
        let copyright = optional(o, "", "copyright", { ManifestSyntax.length($0) <= 500 }, "a string of at most 500 characters")
        let license = optional(o, "", "license", { $0.utf16.count <= 200 && ManifestSyntax.isSpdxExpression($0) }, "an SPDX license expression of at most 200 characters")
        let licenseText = optional(o, "", "licenseText", ManifestSyntax.isId, "a resource id")
        let preview = optional(o, "", "preview", ManifestSyntax.isId, "a resource id")
        let icon = optional(o, "", "icon", ManifestSyntax.isId, "a resource id")
        let defaultCharacter = optional(o, "", "defaultCharacter", ManifestSyntax.isId, "a character id")
        let defaultScript = optional(o, "", "defaultScript", ManifestSyntax.isId, "a script id")
        var requires: PackVersion?
        if let requiresValue = o["requires"] {
            if case .object(let r) = requiresValue {
                members(r, "/requires", ["characterScript"])
                if let level = required(r, "/requires", "characterScript", { PackVersion($0) != nil }, "a version \"major.minor\" (1–3 digits each)") {
                    requires = PackVersion(level)
                }
            } else { invalid("/requires", "The member must be an object.") }
        }

        var characters = [PackCharacterEntry]()
        let characterList = o["characters"].flatMap { array($0, "/characters", 0, Int.max) }
        if o["characters"] == nil { invalid("/characters", "The required member is missing.") }
        if let characterList {
            if characterList.count > limits.maxCharacters { invalid("/characters", "\(characterList.count) characters exceed the limit of \(limits.maxCharacters).") }
            for (i, item) in characterList.enumerated() { if let c = character(item, ManifestReader.ptr("/characters", i)) { characters.append(c) } }
        }
        var scripts = [PackScriptEntry]()
        let scriptList = o["scripts"].flatMap { array($0, "/scripts", 0, Int.max) }
        if let scriptList {
            if scriptList.count > limits.maxScripts { invalid("/scripts", "\(scriptList.count) scripts exceed the limit of \(limits.maxScripts).") }
            for (i, item) in scriptList.enumerated() { if let s = script(item, ManifestReader.ptr("/scripts", i)) { scripts.append(s) } }
        }
        var resources = [PackResourceEntry]()
        let resourceList = o["resources"].flatMap { array($0, "/resources", 0, Int.max) }
        if let resourceList {
            if resourceList.count > limits.maxResources { invalid("/resources", "\(resourceList.count) resources exceed the limit of \(limits.maxResources).") }
            for (i, item) in resourceList.enumerated() { if let r = resource(item, ManifestReader.ptr("/resources", i)) { resources.append(r) } }
        }
        if let characterList, characterList.isEmpty, scriptList?.isEmpty ?? true {
            add(.members, PackCodes.emptyPackage, "/characters", "The package declares no character and no script.")
        }

        let entries: [any PackEntry] = characters + scripts + resources
        // Duplicates (§5.3–§5.5, §6.2): ids per kind (scripts and resources per language), paths across all entries.
        duplicates(characters.map { ($0.id, $0.pointer) }, "id")
        duplicates(scripts.map { ($0.id + "\n" + ($0.language?.asciiLowercased ?? ""), $0.pointer) }, "(id, language)")
        duplicates(resources.map { ($0.id + "\n" + ($0.language?.asciiLowercased ?? ""), $0.pointer) }, "(id, language)")
        var paths = Set<Ordinal>()
        for e in entries where !paths.insert(Ordinal(e.path)).inserted {
            add(.duplicates, PackCodes.duplicatePath, e.pointer + "/path", "The path \"\(e.path)\" is declared twice.")
        }

        // Entries exist with the declared size (§10.3).
        for e in entries {
            if let zip = directory.find(e.path) {
                if zip.uncompressedSize != e.size {
                    add(.entries, PackCodes.sizeMismatch, e.pointer + "/size", "The declared size \(e.size) differs from the archive's \(zip.uncompressedSize).")
                }
            } else { add(.entries, PackCodes.missingEntry, e.pointer + "/path", "The archive has no entry \"\(e.path)\".") }
        }

        // Undeclared entries (§10.3; a warning under the newer-minor rule of §14) and reserved paths (§6.1).
        var undeclared = [ZipEntry]()
        for zip in directory.entries {
            let key = Ordinal(zip.name)
            if zip.isDirectory || zip.name.same(PackPaths.manifest) || paths.contains(key) || namedPaths.contains(key) { continue }
            if newer { undeclared.append(zip); warn(.undeclared, PackCodes.undeclaredEntry, zip.name, "The entry is not declared by any member this reader knows; it is ignored.") }
            else if !PackPaths.isReserved(zip.name) { add(.undeclared, PackCodes.undeclaredEntry, zip.name, "The entry is not declared in the manifest.") }
        }
        for e in entries where PackPaths.isReserved(e.path) { add(.reserved, PackCodes.reservedPath, e.pointer + "/path", "Paths under signatures/ are reserved.") }
        if !newer {
            for zip in directory.entries where PackPaths.isReserved(zip.name) { add(.reserved, PackCodes.reservedPath, zip.name, "A 1.0 package has no entry under signatures/.") }
        }

        // Variant rules, requires, durationMs (§5.2, §5.4, §5.5, §6.2).
        if o["scripts"] != nil && o["requires"] == nil { add(.variants, PackCodes.manifestInvalid, "/requires", "\"requires\" is required when \"scripts\" is present.") }
        let variants: [(language: String?, pointer: String)] = scripts.map { ($0.language, $0.pointer) } + resources.map { ($0.language, $0.pointer) }
        for e in variants {
            guard let language = e.language else { continue }
            if LanguageTags.isUndetermined(language) {
                add(.variants, PackCodes.manifestInvalid, e.pointer + "/language", "\"und\" is not allowed; a language-neutral variant omits \"language\".")
            } else if !languages.contains(where: { LanguageTags.areEqual($0, language) }) {
                add(.variants, PackCodes.manifestInvalid, e.pointer + "/language", "The language \"\(language)\" is not listed in the package's \"languages\".")
            }
        }
        for group in ManifestReader.groups(scripts, \.id) {
            let first = group[0]
            for s in group.dropFirst() {
                if Set(s.entries.map(\.asciiLowercased)) != Set(first.entries.map(\.asciiLowercased)) {
                    add(.variants, PackCodes.manifestInvalid, s.pointer + "/entries", "The variants of script \"\(s.id)\" declare different entries.")
                }
                if Set(s.hostCharacters.map(Ordinal.init)) != Set(first.hostCharacters.map(Ordinal.init)) {
                    add(.variants, PackCodes.manifestInvalid, s.pointer + "/hostCharacters", "The variants of script \"\(s.id)\" declare different host characters.")
                }
                if Set(s.hostObjects.map { Ordinal($0.key) }) != Set(first.hostObjects.map { Ordinal($0.key) }) {
                    add(.variants, PackCodes.manifestInvalid, s.pointer + "/hostObjects", "The variants of script \"\(s.id)\" declare different host objects.")
                }
            }
        }
        for group in ManifestReader.groups(resources, \.id) {
            let first = group[0]
            for r in group.dropFirst() where !r.type.same(first.type) {
                add(.variants, PackCodes.manifestInvalid, r.pointer + "/type", "The variants of resource \"\(r.id)\" have different types.")
            }
        }
        for r in resources where ManifestReader.isMediaType(r.type) {
            let mpeg = r.type.same("audio/mpeg")
            if mpeg && r.durationMs == nil { add(.variants, PackCodes.manifestInvalid, r.pointer + "/durationMs", "An audio/mpeg resource requires \"durationMs\".") }
            if !mpeg && r.durationMs != nil { add(.variants, PackCodes.manifestInvalid, r.pointer + "/durationMs", "\"durationMs\" is allowed only on audio/mpeg resources.") }
        }

        // References (§6.3, §10.3): unknown-id when no item of the referenced kind has the id (whatever other kinds have it);
        // invalid-reference only when a resource with the id exists and has a media type the member does not allow.
        let characterIds = Set(characters.map { Ordinal($0.id) })
        let scriptIds = Set(scripts.map { Ordinal($0.id) })
        var resourceTypes = [Ordinal: String]()
        for r in resources where resourceTypes[Ordinal(r.id)] == nil { resourceTypes[Ordinal(r.id)] = r.type }
        func reference(_ reference: String?, _ pointer: String, _ kind: String, _ ids: Set<Ordinal>?, _ types: [String]) {
            guard let reference else { return }
            if let ids {
                if !ids.contains(Ordinal(reference)) { add(.references, PackCodes.unknownId, pointer, "No \(kind) has the id \"\(reference)\".") }
                return
            }
            if let type = resourceTypes[Ordinal(reference)] {
                if types.contains(where: { $0.same(type) }) || !ManifestReader.isMediaType(type) { return }
                add(.references, PackCodes.invalidReference, pointer, "Resource \"\(reference)\" has type \(type); expected \(types.joined(separator: " or ")).")
                return
            }
            add(.references, PackCodes.unknownId, pointer, "No resource has the id \"\(reference)\".")
        }
        let images = ["image/png", "image/jpeg"], texts = ["text/plain", "text/markdown"]
        reference(defaultCharacter, "/defaultCharacter", "character", characterIds, [])
        reference(defaultScript, "/defaultScript", "script", scriptIds, [])
        reference(preview, "/preview", "resource", nil, images)
        reference(icon, "/icon", "resource", nil, images)
        reference(licenseText, "/licenseText", "resource", nil, texts)
        for c in characters {
            reference(c.preview, c.pointer + "/preview", "resource", nil, images)
            reference(c.icon, c.pointer + "/icon", "resource", nil, images)
        }

        let manifest = PackManifest(
            formatVersion: format, id: id, version: version, name: name ?? LocalizedText(text: "", translations: [], fallbackLanguage: "und"),
            description: description, authors: authors, copyright: copyright, license: license, licenseText: licenseText,
            languages: languagesDeclared ? languages : ["und"], preview: preview, icon: icon, defaultCharacter: defaultCharacter,
            defaultScript: defaultScript, requiredScriptVersion: requires, characters: characters, scripts: scripts,
            resources: resources.filter { ManifestReader.isMediaType($0.type) })
        return (manifest, resources.filter { !ManifestReader.isMediaType($0.type) }, undeclared)
    }

    /// Groups in order of first appearance (like .NET `GroupBy`), keyed ordinally.
    static func groups<T>(_ items: [T], _ key: (T) -> String) -> [[T]] {
        var index = [Ordinal: Int]()
        var result = [[T]]()
        for item in items {
            let k = Ordinal(key(item))
            if let i = index[k] { result[i].append(item) } else { index[k] = result.count; result.append([item]) }
        }
        return result
    }

    private func duplicates(_ items: [(key: String, pointer: String)], _ what: String) {
        var seen = Set<Ordinal>()
        for item in items where !seen.insert(Ordinal(item.key)).inserted {
            add(.duplicates, PackCodes.duplicateId, item.pointer + "/id", "Another entry of this kind has the same \(what).")
        }
    }

    /// Unknown members: errors for a minor version up to the reader's, warnings (`unknown-member`) for a newer one (§14).
    private func members(_ o: JObject, _ pointer: String, _ known: [String]) {
        for member in o.members where !known.contains(where: { $0.same(member.key) }) {
            if newer {
                warn(.members, PackCodes.unknownMember, ManifestReader.ptr(pointer, member.key), "Unknown member \"\(member.key)\" (ignored: the package's minor version is newer).")
            } else { invalid(ManifestReader.ptr(pointer, member.key), "Unknown member \"\(member.key)\".") }
        }
    }

    private func array(_ value: JValue, _ pointer: String, _ min: Int, _ max: Int) -> [JValue]? {
        guard case .array(let a) = value else { invalid(pointer, "The member must be an array, not \(value.kindName)."); return nil }
        if a.count < min { invalid(pointer, "The array must have at least \(min) item(s)."); return nil }
        if a.count > max { invalid(pointer, "The array must have at most \(max) items."); return nil }
        return a
    }

    private func readString(_ value: JValue, _ pointer: String, _ rule: (String) -> Bool, _ expected: String) -> String? {
        if let s = value.string, rule(s) { return s }
        invalid(pointer, value.string != nil ? "The value must be \(expected)." : "The value must be \(expected), not \(value.kindName).")
        return nil
    }

    private func required(_ o: JObject, _ pointer: String, _ member: String, _ rule: (String) -> Bool, _ expected: String) -> String? {
        if let v = o[member] { return readString(v, ManifestReader.ptr(pointer, member), rule, expected) }
        invalid(ManifestReader.ptr(pointer, member), "The required member is missing.")
        return nil
    }

    private func optional(_ o: JObject, _ pointer: String, _ member: String, _ rule: (String) -> Bool, _ expected: String) -> String? {
        o[member].flatMap { readString($0, ManifestReader.ptr(pointer, member), rule, expected) }
    }

    private func tag(_ value: JValue, _ pointer: String) -> String? {
        readString(value, pointer, { LanguageTags.isWellFormed($0) }, "a well-formed BCP 47 language tag of at most 35 characters")
    }

    private func size(_ o: JObject, _ pointer: String) -> Int? {
        let p = ManifestReader.ptr(pointer, "size")
        guard let v = o["size"] else { invalid(p, "The required member is missing."); return nil }
        if let n = v.integer, n >= 0 && n <= ManifestReader.maxDeclaredSize { return Int(n) }
        invalid(p, "The size must be an integer from 0 to \(ManifestReader.maxDeclaredSize).")
        return nil
    }

    /// Localized text (§5.1): a string, or an object of language tags (well-formed, not `und`, unique ignoring case) to strings that
    /// contains the package's first language. Lengths count Unicode scalar values.
    private func text(_ value: JValue, _ pointer: String, _ max: Int, nonEmpty: Bool) -> LocalizedText? {
        func fits(_ s: String) -> Bool { let n = ManifestSyntax.length(s); return n <= max && (!nonEmpty || n > 0) }
        let first = languagesDeclared && !languages.isEmpty ? languages[0] : "und"
        let limit = nonEmpty ? "1 to \(max) characters" : "at most \(max) characters"
        if let single = value.string {
            if fits(single) { return LocalizedText(text: single, translations: [], fallbackLanguage: first) }
            invalid(pointer, "The text must have \(limit).")
            return nil
        }
        guard case .object(let o) = value else { invalid(pointer, "Localized text must be a string or an object, not \(value.kindName)."); return nil }
        if o.members.isEmpty { invalid(pointer, "Localized text must have at least one language."); return nil }
        var ok = true
        var seen = Set<String>()
        for (key, text) in o.members {
            let p = ManifestReader.ptr(pointer, key)
            if !LanguageTags.isWellFormed(key) || LanguageTags.isUndetermined(key) {
                invalid(p, "\"\(key)\" is not a language tag (well-formed BCP 47, not \"und\")."); ok = false
            } else if !seen.insert(key.asciiLowercased).inserted {
                invalid(p, "The language \"\(key)\" appears twice (tags are compared ignoring case)."); ok = false
            }
            if !(text.string.map(fits) ?? false) { invalid(p, "The text must be a string of \(limit)."); ok = false }
        }
        if ok && !seen.contains(first.asciiLowercased) {
            invalid(pointer, languagesDeclared ? "Localized text must contain the package's first language \"\(first)\"."
                : "The package declares no languages, so localized text must be a string.")
            ok = false
        }
        return ok ? LocalizedText(text: nil, translations: o.members.map { ($0.key, $0.value.string ?? "") }, fallbackLanguage: first) : nil
    }

    private func author(_ value: JValue, _ pointer: String) -> PackAuthor? {
        guard case .object(let o) = value else { invalid(pointer, "An author must be an object."); return nil }
        members(o, pointer, ["name", "url", "email"])
        let name = required(o, pointer, "name", { ManifestSyntax.length($0) <= 200 }, "a string of at most 200 characters")
        let url = optional(o, pointer, "url", { ManifestSyntax.length($0) <= 500 && ManifestSyntax.isHttpsUrl($0) }, "an https:// URL of at most 500 characters")
        let email = optional(o, pointer, "email", { ManifestSyntax.length($0) <= 200 }, "a string of at most 200 characters")
        return name.map { PackAuthor(name: $0, url: url, email: email) }
    }

    /// The members every entry has: id, path, size, sha256 (§5.3–§5.5, §11.1).
    private func common(_ o: JObject, _ pointer: String) -> (ok: Bool, id: String, path: String, size: Int, sha256: String) {
        let i = required(o, pointer, "id", ManifestSyntax.isId, "an id ([a-z][a-z0-9-]{0,63})")
        let p = required(o, pointer, "path", { PackPaths.isValid($0) && !$0.same(PackPaths.manifest) },
                         "a valid entry path (CharacterPack.md §6.1) other than characterpack.json")
        let n = size(o, pointer)
        let h = required(o, pointer, "sha256", ManifestSyntax.isSha256, "64 lowercase hexadecimal digits")
        if let p { namedPaths.insert(Ordinal(p)) }
        return (i != nil && p != nil && n != nil && h != nil, i ?? "", p ?? "", n ?? 0, h ?? "")
    }

    private func character(_ value: JValue, _ pointer: String) -> PackCharacterEntry? {
        guard case .object(let o) = value else { invalid(pointer, "A character entry must be an object."); return nil }
        members(o, pointer, ["id", "path", "size", "sha256", "name", "description", "languages", "preview", "icon", "guid"])
        let c = common(o, pointer)
        let name = o["name"].flatMap { text($0, pointer + "/name", 200, nonEmpty: true) }
        let description = o["description"].flatMap { text($0, pointer + "/description", 4000, nonEmpty: false) }
        var tags = [String]()
        if let lv = o["languages"], let list = array(lv, pointer + "/languages", 0, 64) {
            for (i, item) in list.enumerated() {
                let p = ManifestReader.ptr(pointer + "/languages", i)
                guard let tag = tag(item, p) else { continue }
                if LanguageTags.isUndetermined(tag) { invalid(p, "\"und\" is not allowed.") } else { tags.append(tag) }
            }
        }
        let preview = optional(o, pointer, "preview", ManifestSyntax.isId, "a resource id")
        let icon = optional(o, pointer, "icon", ManifestSyntax.isId, "a resource id")
        let guid = optional(o, pointer, "guid", ManifestSyntax.isGuid, "a GUID in lowercase text form (8-4-4-4-12 hexadecimal digits)")
        return c.ok ? PackCharacterEntry(id: c.id, path: c.path, size: c.size, sha256: c.sha256, pointer: pointer, name: name, description: description,
                                         languages: tags, preview: preview, icon: icon, guid: guid) : nil
    }

    private func script(_ value: JValue, _ pointer: String) -> PackScriptEntry? {
        guard case .object(let o) = value else { invalid(pointer, "A script entry must be an object."); return nil }
        members(o, pointer, ["id", "language", "path", "size", "sha256", "entries", "title", "hostCharacters", "hostObjects"])
        let c = common(o, pointer)
        var ok = c.ok
        let language = o["language"].flatMap { tag($0, pointer + "/language") }
        if o["language"] != nil && language == nil { ok = false }
        var entries = [String]()
        if let ev = o["entries"] {
            if let list = array(ev, pointer + "/entries", 1, 256) {
                var seen = Set<String>()
                for (i, item) in list.enumerated() {
                    let p = ManifestReader.ptr(pointer + "/entries", i)
                    guard let e = readString(item, p, ManifestSyntax.isScriptName, "a procedure name ([A-Za-z][A-Za-z0-9_]{0,254})") else { ok = false; continue }
                    if !seen.insert(e.asciiLowercased).inserted { invalid(p, "The entry \"\(e)\" is listed twice (entries are compared ignoring case)."); ok = false; continue }
                    entries.append(e)
                }
            } else { ok = false }
        } else { invalid(pointer + "/entries", "The required member is missing."); ok = false }
        let title = o["title"].flatMap { text($0, pointer + "/title", 200, nonEmpty: true) }
        var hostCharacters = [String]()
        if let hv = o["hostCharacters"], let hostList = array(hv, pointer + "/hostCharacters", 0, 64) {
            var seen = Set<Ordinal>()
            for (i, item) in hostList.enumerated() {
                let p = ManifestReader.ptr(pointer + "/hostCharacters", i)
                guard let h = readString(item, p, { (1...64).contains(ManifestSyntax.length($0)) }, "a name of 1 to 64 characters") else { continue }
                if !seen.insert(Ordinal(h)).inserted { invalid(p, "The host character \"\(h)\" is listed twice.") } else { hostCharacters.append(h) }
            }
        }
        var hostObjects = [PackHostObject]()
        if let ov = o["hostObjects"], let objectList = array(ov, pointer + "/hostObjects", 0, 64) {
            var seen = Set<Ordinal>()
            for (i, item) in objectList.enumerated() {
                let p = ManifestReader.ptr(pointer + "/hostObjects", i)
                guard case .object(let h) = item else { invalid(p, "A host object must be an object."); continue }
                members(h, p, ["name", "interface"])
                let name = required(h, p, "name", { (1...64).contains(ManifestSyntax.length($0)) }, "a name of 1 to 64 characters")
                let type = required(h, p, "interface", ManifestSyntax.isScriptName, "an interface name ([A-Za-z][A-Za-z0-9_]{0,254})")
                guard let name, let type else { continue }
                if !seen.insert(Ordinal(name)).inserted { invalid(p + "/name", "The host object \"\(name)\" is listed twice.") }
                else { hostObjects.append(PackHostObject(name: name, interface: type)) }
            }
        }
        return ok ? PackScriptEntry(id: c.id, path: c.path, size: c.size, sha256: c.sha256, pointer: pointer, language: language, entries: entries,
                                    title: title, hostCharacters: hostCharacters, hostObjects: hostObjects) : nil
    }

    private func resource(_ value: JValue, _ pointer: String) -> PackResourceEntry? {
        guard case .object(let o) = value else { invalid(pointer, "A resource entry must be an object."); return nil }
        members(o, pointer, ["id", "language", "type", "path", "size", "sha256", "durationMs", "description"])
        let c = common(o, pointer)
        var ok = c.ok
        let language = o["language"].flatMap { tag($0, pointer + "/language") }
        if o["language"] != nil && language == nil { ok = false }
        var type: String?
        if let tv = o["type"] {
            if let t = tv.string {
                type = t
                if !ManifestReader.isMediaType(t) {
                    if newer {
                        warn(.members, PackCodes.unsupportedMediaType, pointer + "/type", "The media type \"\(t)\" is not supported by this reader; the resource is unavailable.")
                    } else {
                        add(.members, PackCodes.unsupportedMediaType, pointer + "/type", "The media type \"\(t)\" is not supported (CharacterPack.md §8).")
                        ok = false
                    }
                }
            } else { invalid(pointer + "/type", "The media type must be a string, not \(tv.kindName)."); ok = false }
        } else { invalid(pointer + "/type", "The required member is missing."); ok = false }
        var duration: Int?
        if let dv = o["durationMs"] {
            if let n = dv.integer, n >= 1 && n <= ManifestReader.maxDurationMs { duration = Int(n) }
            else { invalid(pointer + "/durationMs", "The duration must be an integer from 1 to \(ManifestReader.maxDurationMs)."); ok = false }
        }
        let description = o["description"].flatMap { text($0, pointer + "/description", 4000, nonEmpty: false) }
        guard ok, let type else { return nil }
        return PackResourceEntry(id: c.id, path: c.path, size: c.size, sha256: c.sha256, pointer: pointer, language: language, type: type,
                                 durationMs: duration, description: description)
    }
}
