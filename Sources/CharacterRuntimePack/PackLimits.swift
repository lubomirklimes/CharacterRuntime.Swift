// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeAcs

/// The limits of CharacterPack.md §13. Hosts may lower them; a value above the default (or below its minimum) is refused with
/// `InvalidArgumentError` by every open.
public struct PackLimits: Sendable, Hashable {
    public static let defaultPackageBytes = 512 * 1024 * 1024
    public static let defaultEntries = 2048
    public static let defaultEntryBytes = 128 * 1024 * 1024
    public static let defaultTotalBytes = 1024 * 1024 * 1024
    public static let defaultManifestBytes = 1024 * 1024
    public static let defaultJsonDepth = 16
    public static let defaultCharacters = 256, defaultScripts = 1024, defaultResources = 2048

    /// Package (archive) size in bytes (`size-limit`). A non-seekable file handle is buffered up to this size.
    public var maxPackageBytes = defaultPackageBytes
    /// Archive entries (`entry-limit`).
    public var maxEntries = defaultEntries
    /// Uncompressed size of one entry (`size-limit`).
    public var maxEntryBytes = defaultEntryBytes
    /// Sum of the uncompressed sizes (`size-limit`).
    public var maxTotalBytes = defaultTotalBytes
    /// Declared size of `characterpack.json` (`manifest-syntax`).
    public var maxManifestBytes = defaultManifestBytes
    /// JSON nesting depth of the manifest (`manifest-syntax`).
    public var maxJsonDepth = defaultJsonDepth
    /// Character, script and resource entries of the manifest (`manifest-invalid`).
    public var maxCharacters = defaultCharacters
    public var maxScripts = defaultScripts
    public var maxResources = defaultResources

    public init() {}
    /// The defaults of §13.
    public static let `default` = PackLimits()

    /// Refuses a limit above its default or below its minimum (misuse).
    public func validate() throws {
        func check(_ value: Int, _ min: Int, _ max: Int, _ name: String) throws {
            if value < min || value > max {
                throw InvalidArgumentError("\(name) must be between \(min) and \(max) (hosts may only lower the CharacterPack limits).")
            }
        }
        try check(maxPackageBytes, 22, PackLimits.defaultPackageBytes, "maxPackageBytes")
        try check(maxEntries, 1, PackLimits.defaultEntries, "maxEntries")
        try check(maxEntryBytes, 0, PackLimits.defaultEntryBytes, "maxEntryBytes")
        try check(maxTotalBytes, 0, PackLimits.defaultTotalBytes, "maxTotalBytes")
        try check(maxManifestBytes, 2, PackLimits.defaultManifestBytes, "maxManifestBytes")
        try check(maxJsonDepth, 1, PackLimits.defaultJsonDepth, "maxJsonDepth")
        try check(maxCharacters, 0, PackLimits.defaultCharacters, "maxCharacters")
        try check(maxScripts, 0, PackLimits.defaultScripts, "maxScripts")
        try check(maxResources, 0, PackLimits.defaultResources, "maxResources")
    }
}

/// Options of `CharacterPack.open`.
public struct PackOptions: Sendable {
    /// The package limits (§13).
    public var limits: PackLimits
    /// The decode policy passed to the ACS readers when a character is opened or validated (ACS.md §10).
    public var characterLimits: DecodeLimits
    public init(limits: PackLimits = .default, characterLimits: DecodeLimits = DecodeLimits()) {
        self.limits = limits; self.characterLimits = characterLimits
    }
    public static let `default` = PackOptions()
}

/// A `major.minor` version (the `characterpack` member, `requires.characterScript`, a script's `Version` header and a script checker's
/// supported version), compared numerically.
public struct PackVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public init(major: Int, minor: Int) { self.major = major; self.minor = minor }

    /// The CharacterPack format version this reader implements.
    public static let reader = PackVersion(major: 1, minor: 0)

    /// Parses `major "." minor`: each a decimal integer of one to three digits without leading zeros (`0` itself is allowed), so
    /// `"1.00"` and `"01.0"` are refused.
    public init?(_ text: String) {
        let u = Array(text.utf8)
        guard let dot = u.firstIndex(of: UInt8(ascii: ".")) else { return nil }
        let after = u.count - dot - 1
        if dot < 1 || dot > 3 || after < 1 || after > 3 { return nil }
        var major = 0, minor = 0
        for i in 0..<u.count where i != dot {
            let c = u[i]
            if c < UInt8(ascii: "0") || c > UInt8(ascii: "9") { return nil }
            let first = i == 0 || i == dot + 1, last = i == dot - 1 || i == u.count - 1
            if c == UInt8(ascii: "0") && first && !last { return nil }
            if i < dot { major = major * 10 + Int(c - 48) } else { minor = minor * 10 + Int(c - 48) }
        }
        self.major = major; self.minor = minor
    }

    public static func < (a: PackVersion, b: PackVersion) -> Bool { a.major != b.major ? a.major < b.major : a.minor < b.minor }
    public var description: String { "\(major).\(minor)" }
}
