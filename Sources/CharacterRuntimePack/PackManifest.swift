// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Localized text (CharacterPack.md §5.1): a string, or language tags mapped to strings (the object form contains the package's first
/// language).
public struct LocalizedText: Sendable {
    /// The string form, or nil for the object form.
    public let text: String?
    /// The object form in document order (empty for the string form).
    public let translations: [(language: String, text: String)]
    let fallbackLanguage: String

    init(text: String?, translations: [(language: String, text: String)], fallbackLanguage: String) {
        self.text = text; self.translations = translations; self.fallbackLanguage = fallbackLanguage
    }

    /// The text for `languages` (RFC 4647 lookup, §9); otherwise the package's first language.
    public func resolve(_ languages: [String] = []) -> String {
        if let text { return text }
        if translations.isEmpty { return "" }
        let keys = translations.map(\.language)
        for preferred in languages { if let k = LanguageTags.lookup(preferred, keys) { return translations[k].text } }
        return translations[LanguageTags.lookup(fallbackLanguage, keys) ?? 0].text
    }
}

/// An author (§5.2; URLs are never fetched).
public struct PackAuthor: Sendable, Hashable {
    public let name: String
    public let url: String?
    public let email: String?
}

/// A `HostObject` binding a script needs: its name and interface (§5.4).
public struct PackHostObject: Sendable, Hashable {
    public let name: String
    public let interface: String
    public init(name: String, interface: String) { self.name = name; self.interface = interface }
    /// Name ordinal, interface ignoring ASCII case (§5.4).
    var key: String { name + "\n" + interface.asciiLowercased }
}

/// Members shared by every declared entry: path, uncompressed size and SHA-256 (§5.3–§5.5, §11.1).
public protocol PackEntry: AnyObject, Sendable {
    var id: String { get }
    var path: String { get }
    var size: Int { get }
    var sha256: String { get }
    /// The JSON pointer of this entry in the manifest (for example `/scripts/2`).
    var pointer: String { get }
}

/// A character entry (§5.3).
public final class PackCharacterEntry: PackEntry {
    public let id: String, path: String, size: Int, sha256: String, pointer: String
    public let name: LocalizedText?
    public let description: LocalizedText?
    public let languages: [String]
    public let preview: String?
    public let icon: String?
    /// The ACS GUID in lowercase text form, when declared.
    public let guid: String?
    init(id: String, path: String, size: Int, sha256: String, pointer: String, name: LocalizedText?, description: LocalizedText?, languages: [String],
         preview: String?, icon: String?, guid: String?) {
        self.id = id; self.path = path; self.size = size; self.sha256 = sha256; self.pointer = pointer; self.name = name; self.description = description
        self.languages = languages; self.preview = preview; self.icon = icon; self.guid = guid
    }
}

/// A script entry: one language variant of a script id (§5.4).
public final class PackScriptEntry: PackEntry {
    public let id: String, path: String, size: Int, sha256: String, pointer: String
    /// The BCP 47 tag as written, or nil for the language-neutral variant.
    public let language: String?
    /// The `Public Sub` names in their declared spelling (compared ignoring case).
    public let entries: [String]
    public let title: LocalizedText?
    public let hostCharacters: [String]
    public let hostObjects: [PackHostObject]
    init(id: String, path: String, size: Int, sha256: String, pointer: String, language: String?, entries: [String], title: LocalizedText?,
         hostCharacters: [String], hostObjects: [PackHostObject]) {
        self.id = id; self.path = path; self.size = size; self.sha256 = sha256; self.pointer = pointer; self.language = language
        self.entries = entries; self.title = title; self.hostCharacters = hostCharacters; self.hostObjects = hostObjects
    }
}

/// A resource entry: one language variant of a resource id (§5.5).
public final class PackResourceEntry: PackEntry {
    public let id: String, path: String, size: Int, sha256: String, pointer: String
    public let language: String?
    /// The media type (§8).
    public let type: String
    /// The declared logical duration of an `audio/mpeg` recording (§8.1); nil for other types.
    public let durationMs: Int?
    public let description: LocalizedText?
    init(id: String, path: String, size: Int, sha256: String, pointer: String, language: String?, type: String, durationMs: Int?, description: LocalizedText?) {
        self.id = id; self.path = path; self.size = size; self.sha256 = sha256; self.pointer = pointer; self.language = language; self.type = type
        self.durationMs = durationMs; self.description = description
    }
}

/// The parsed manifest of an opened package (§5). Every member satisfied the rules of §5–§6 and §10.3.
public struct PackManifest: Sendable {
    /// The `characterpack` format version.
    public let formatVersion: PackVersion
    public let id: String
    /// The SemVer content version (informational, §4).
    public let version: String
    public let name: LocalizedText
    public let description: LocalizedText?
    public let authors: [PackAuthor]
    public let copyright: String?
    public let license: String?
    public let licenseText: String?
    /// The content languages, preferred first; `["und"]` when the manifest declares none (§5.2).
    public let languages: [String]
    public let preview: String?
    public let icon: String?
    public let defaultCharacter: String?
    public let defaultScript: String?
    /// `requires.characterScript`; nil when the package has no scripts and declares no requirement.
    public let requiredScriptVersion: PackVersion?
    public let characters: [PackCharacterEntry]
    public let scripts: [PackScriptEntry]
    /// The resources of supported media types. In a package of a newer minor version, resources of media types this reader does not know
    /// are left out (they are unavailable, §14).
    public let resources: [PackResourceEntry]
    /// True when the format's minor version is newer than this reader's (§14).
    public var isNewerMinorVersion: Bool { formatVersion.minor > PackVersion.reader.minor }
}
