// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CryptoKit

/// SHA-256 (CryptoKit) as 64 lowercase hexadecimal digits.
enum Sha256 {
    static func hex(_ bytes: [UInt8]) -> String {
        let table = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(64)
        for b in SHA256.hash(data: bytes) { out.append(table[Int(b >> 4)]); out.append(table[Int(b & 15)]) }
        return String(decoding: out, as: UTF8.self)
    }
}

@inline(__always) func isAsciiLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
@inline(__always) func isAsciiDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
@inline(__always) func isAsciiLetterOrDigit(_ c: UInt8) -> Bool { isAsciiLetter(c) || isAsciiDigit(c) }

/// Value syntaxes of the manifest (CharacterPack.md §5–§6, §16). Every rule accepts ASCII only, so it works on UTF-8 bytes.
enum ManifestSyntax {
    /// Character, script and resource ids: `[a-z][a-z0-9-]{0,63}` (§6.2).
    static func isId(_ s: String) -> Bool { isId(Array(s.utf8)[...]) }
    static func isId(_ s: ArraySlice<UInt8>) -> Bool {
        guard let first = s.first, s.count <= 64, first >= 0x61 && first <= 0x7A else { return false }
        return s.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || isAsciiDigit($0) || $0 == UInt8(ascii: "-") }
    }

    /// Package id: ids (§6.2) joined by `.`, at most 128 characters.
    static func isPackageId(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return !u.isEmpty && u.count <= 128 && u.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false).allSatisfy(isId)
    }

    /// A procedure or interface name of CharacterScript (CharacterScript.md §4.2): `[A-Za-z][A-Za-z0-9_]{0,254}`.
    static func isScriptName(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard let first = u.first, u.count <= 255, isAsciiLetter(first) else { return false }
        return u.allSatisfy { isAsciiLetterOrDigit($0) || $0 == UInt8(ascii: "_") }
    }

    private static func isLowerHex(_ c: UInt8) -> Bool { isAsciiDigit(c) || (c >= 0x61 && c <= 0x66) }

    /// 64 lowercase hexadecimal digits (§11.1).
    static func isSha256(_ s: String) -> Bool { s.utf8.count == 64 && s.utf8.allSatisfy(isLowerHex) }

    /// An ACS GUID in lowercase text form (8-4-4-4-12 hexadecimal digits, §5.3).
    static func isGuid(_ s: String) -> Bool {
        let u = Array(s.utf8)
        if u.count != 36 { return false }
        for i in 0..<36 {
            let dash = i == 8 || i == 13 || i == 18 || i == 23
            if dash ? u[i] != UInt8(ascii: "-") : !isLowerHex(u[i]) { return false }
        }
        return true
    }

    /// A SemVer 2.0.0 version (major.minor.patch with optional pre-release and build metadata; numeric identifiers without leading zeros;
    /// no empty identifiers), at most 64 characters.
    static func isSemVer(_ s: String) -> Bool {
        let u = Array(s.utf8)
        if u.isEmpty || u.count > 64 { return false }
        var core = u[...], pre = [UInt8]()[...], build = [UInt8]()[...]
        if let plus = u.firstIndex(of: UInt8(ascii: "+")) {
            build = u[(plus + 1)...]; core = u[..<plus]
            if build.isEmpty { return false }
        }
        if let dash = core.firstIndex(of: UInt8(ascii: "-")) {
            pre = core[(dash + 1)...]; core = core[..<dash]
            if pre.isEmpty { return false }
        }
        func isNumeric(_ id: ArraySlice<UInt8>) -> Bool { !id.isEmpty && id.allSatisfy(isAsciiDigit) && (id.count == 1 || id.first != UInt8(ascii: "0")) }
        func isIdentifier(_ id: ArraySlice<UInt8>) -> Bool { !id.isEmpty && id.allSatisfy { isAsciiLetterOrDigit($0) || $0 == UInt8(ascii: "-") } }
        let numbers = core.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        if numbers.count != 3 || !numbers.allSatisfy(isNumeric) { return false }
        let dot = UInt8(ascii: ".")
        if !pre.isEmpty && !pre.split(separator: dot, omittingEmptySubsequences: false).allSatisfy({ isIdentifier($0) && (!$0.allSatisfy(isAsciiDigit) || isNumeric($0)) }) {
            return false
        }
        if !build.isEmpty && !build.split(separator: dot, omittingEmptySubsequences: false).allSatisfy(isIdentifier) { return false }
        return true
    }

    /// A URL of an author (§5.2; never fetched): `https://` followed by at least one character.
    static func isHttpsUrl(_ s: String) -> Bool { s.utf8.starts(with: "https://".utf8) && s.utf16.count > 8 }

    /// Number of Unicode scalar values (the unit of the length limits of §5 and §16).
    static func length(_ s: String) -> Int { s.unicodeScalars.count }

    /// An SPDX license expression (SPDX 2.3 Annex D): license ids (`[A-Za-z0-9.-]+`, optionally followed by `+`), `LicenseRef-` and
    /// `DocumentRef-…:LicenseRef-…` references, `WITH` exceptions, `AND`, `OR` (all upper or all lower case) and parentheses. Ids are not
    /// checked against the SPDX list.
    static func isSpdxExpression(_ s: String) -> Bool {
        var tokens = [String]()
        var current = [UInt8]()
        for c in s.utf8 {
            if c == 0x20 || c == 0x09 || c == UInt8(ascii: "(") || c == UInt8(ascii: ")") {
                if !current.isEmpty { tokens.append(String(decoding: current, as: UTF8.self)); current = [] }
                if c == UInt8(ascii: "(") || c == UInt8(ascii: ")") { tokens.append(String(decoding: [c], as: UTF8.self)) }
            } else { current.append(c) }
        }
        if !current.isEmpty { tokens.append(String(decoding: current, as: UTF8.self)) }
        var p = 0, depth = 0
        return !tokens.isEmpty && compound(tokens, &p, &depth) && p == tokens.count
    }

    private static func isOperator(_ t: String, _ name: String) -> Bool { t.same(name) || t.same(name.asciiLowercased) }
    private static func isAnyOperator(_ t: String) -> Bool { isOperator(t, "AND") || isOperator(t, "OR") || isOperator(t, "WITH") }

    private static func compound(_ t: [String], _ p: inout Int, _ depth: inout Int) -> Bool {
        if !andExpression(t, &p, &depth) { return false }
        while p < t.count && isOperator(t[p], "OR") { p += 1; if !andExpression(t, &p, &depth) { return false } }
        return true
    }

    private static func andExpression(_ t: [String], _ p: inout Int, _ depth: inout Int) -> Bool {
        if !primary(t, &p, &depth) { return false }
        while p < t.count && isOperator(t[p], "AND") { p += 1; if !primary(t, &p, &depth) { return false } }
        return true
    }

    private static func primary(_ t: [String], _ p: inout Int, _ depth: inout Int) -> Bool {
        if p >= t.count { return false }
        if t[p].same("(") {
            depth += 1
            if depth > 32 { return false }
            p += 1
            if !compound(t, &p, &depth) || p >= t.count || !t[p].same(")") { return false }
            p += 1; depth -= 1
            return true
        }
        if !license(t[p]) { return false }
        p += 1
        if p < t.count && isOperator(t[p], "WITH") {
            p += 1
            if p >= t.count || !idString(Array(t[p].utf8)[...]) || isAnyOperator(t[p]) { return false }
            p += 1
        }
        return true
    }

    private static func license(_ token: String) -> Bool {
        if isAnyOperator(token) || token.same("(") || token.same(")") { return false }
        let u = Array(token.utf8)
        let documentRef = Array("DocumentRef-".utf8), licenseRef = Array("LicenseRef-".utf8)
        if u.starts(with: documentRef) {
            guard let colon = u.firstIndex(of: UInt8(ascii: ":")) else { return false }
            let rest = u[(colon + 1)...]
            return colon > documentRef.count && idString(u[documentRef.count..<colon]) && rest.starts(with: licenseRef)
                && idString(rest.dropFirst(licenseRef.count))
        }
        if u.starts(with: licenseRef) { return idString(u[licenseRef.count...]) }
        return idString(u.last == UInt8(ascii: "+") ? u.dropLast() : u[...])
    }

    private static func idString(_ s: ArraySlice<UInt8>) -> Bool {
        !s.isEmpty && s.allSatisfy { isAsciiLetterOrDigit($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") }
    }
}

/// BCP 47 language tags (CharacterPack.md §5.1, §6.2, §9): syntax, case-insensitive comparison and RFC 4647 lookup.
enum LanguageTags {
    /// Longest accepted tag (CharacterPack.md §16, RFC 5646 §4.4.1).
    static let maxLength = 35

    /// The regular grandfathered tags of RFC 5646 §2.2.8: they match the `langtag` production but are not langtags.
    private static let regularGrandfathered = ["art-lojban", "cel-gaulish", "no-bok", "no-nyn", "zh-guoyu", "zh-hakka", "zh-min", "zh-min-nan", "zh-xiang"]

    /// True for a well-formed RFC 5646 `langtag` (not grandfathered or private-use-only) of at most 35 characters, without a repeated
    /// variant or extension singleton. Validity against the IANA registry is not checked.
    static func isWellFormed(_ tag: String?) -> Bool {
        guard let tag, !tag.isEmpty, tag.utf16.count <= maxLength else { return false }
        if regularGrandfathered.contains(where: { tag.sameIgnoringAsciiCase($0) }) { return false }
        let parts = Array(tag.utf8).split(separator: UInt8(ascii: "-"), omittingEmptySubsequences: false).map { Array($0) }
        for p in parts where p.isEmpty || p.count > 8 || !p.allSatisfy(isAsciiLetterOrDigit) { return false }
        func alpha(_ s: [UInt8]) -> Bool { s.allSatisfy(isAsciiLetter) }
        func digit(_ s: [UInt8]) -> Bool { s.allSatisfy(isAsciiDigit) }
        func isVariant(_ s: [UInt8]) -> Bool { (s.count >= 5 && s.count <= 8) || (s.count == 4 && isAsciiDigit(s[0])) }
        func lower(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 32 : c }
        // language: 2–3 letters with up to three 3-letter extlangs, or 4–8 letters.
        if !alpha(parts[0]) || parts[0].count < 2 { return false }
        let shortLanguage = parts[0].count <= 3
        var i = 1
        if shortLanguage {
            var extlangs = 0
            while i < parts.count && extlangs < 3 && parts[i].count == 3 && alpha(parts[i]) { i += 1; extlangs += 1 }
        }
        if i < parts.count && parts[i].count == 4 && alpha(parts[i]) { i += 1 }                                            // script
        if i < parts.count && ((parts[i].count == 2 && alpha(parts[i])) || (parts[i].count == 3 && digit(parts[i]))) { i += 1 } // region
        var variants = Set<[UInt8]>()
        while i < parts.count && isVariant(parts[i]) {
            if !variants.insert(parts[i].map(lower)).inserted { return false }
            i += 1
        }
        var singletons = Set<UInt8>()
        while i < parts.count && parts[i].count == 1 && lower(parts[i][0]) != UInt8(ascii: "x") {
            if !singletons.insert(lower(parts[i][0])).inserted { return false }
            i += 1
            let start = i
            while i < parts.count && parts[i].count >= 2 { i += 1 }
            if i == start { return false }
        }
        if i < parts.count && parts[i].count == 1 && lower(parts[i][0]) == UInt8(ascii: "x") {
            i += 1
            if i == parts.count { return false }
            i = parts.count   // private-use subtags: 1–8 alphanumerics each (checked above)
        }
        return i == parts.count
    }

    /// True for `und` in any case (CharacterPack.md §6.2: not allowed as a variant language).
    static func isUndetermined(_ tag: String) -> Bool { tag.sameIgnoringAsciiCase("und") }

    /// Tags are compared ignoring ASCII case (§6.2).
    static func areEqual(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let x?, let y?): return x.sameIgnoringAsciiCase(y)
        default: return false
        }
    }

    /// The RFC 4647 §3.4 lookup of one preferred tag among `available`: the tag itself, then repeatedly the tag with its last subtag
    /// removed (and a single-character subtag left at the end removed with it), compared ignoring case. A wildcard `*` matches nothing.
    /// Returns the index of the match or nil.
    static func lookup(_ preferred: String, _ available: [String]) -> Int? {
        if preferred.isEmpty || preferred.same("*") { return nil }
        var range = Array(preferred.utf8)
        let dash = UInt8(ascii: "-")
        while true {
            // §9 rule 1 compares with variants' languages: a range truncated to nothing (a malformed tag such as "-cs") matches no
            // variant, and the language-neutral variant is rule 2, never a rule-1 match.
            if range.isEmpty { return nil }
            let text = String(decoding: range, as: UTF8.self)
            if let k = available.firstIndex(where: { !$0.isEmpty && $0.sameIgnoringAsciiCase(text) }) { return k }
            guard let last = range.lastIndex(of: dash) else { return nil }
            range = Array(range[..<last])
            if let previous = range.lastIndex(of: dash), range.count - previous - 1 == 1 { range = Array(range[..<previous]) }
        }
    }
}
