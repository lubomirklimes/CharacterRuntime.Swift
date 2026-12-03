// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): ConformanceSuite.cs and the manifest of ConformanceFixture.cs.

import Foundation

/// One suite of the conformance repository (Conformance.md §2, §12.1): the runtime suite at the root, the CharacterScript suite in
/// `script/` and the CharacterPack suite in `pack/`. Each has its own manifest, fixture format, result file format and digest; file
/// paths in every manifest are relative to the repository root.
public struct ConformanceSuite: Sendable, Hashable, CustomStringConvertible {
    public let name: String
    /// The suite's folder relative to the repository root ("" for the runtime suite, otherwise ending in "/").
    public let root: String
    public let fixtureFormat: String
    public let resultFormat: String

    public static let runtime = ConformanceSuite(name: "runtime", root: "", fixtureFormat: "characterruntime-conformance/1",
                                                 resultFormat: "characterruntime-conformance-result/1")
    public static let script = ConformanceSuite(name: "script", root: "script/", fixtureFormat: "characterscript-conformance/1",
                                                resultFormat: "characterscript-conformance-result/1")
    public static let pack = ConformanceSuite(name: "pack", root: "pack/", fixtureFormat: "characterpack-conformance/1",
                                              resultFormat: "characterpack-conformance-result/1")
    public static let all: [ConformanceSuite] = [.runtime, .script, .pack]

    /// The manifest's path relative to the repository root.
    public var manifestPath: String { root + ConformanceManifest.fileName }
    public var description: String { name }

    /// The suite named `name` (`runtime`, `script`, `pack`; a trailing `/` is allowed), or nil.
    public static func named(_ name: String) -> ConformanceSuite? {
        var n = Substring(name)
        while n.hasSuffix("/") { n = n.dropLast() }
        return all.first { $0.name == n }
    }
    /// The suite whose fixtures and manifest carry `format`, or nil.
    public static func of(format: String) -> ConformanceSuite? { all.first { $0.fixtureFormat == format } }
}

/// A named, frozen subset of the runtime suite (Conformance.md §2.1): the fixtures of `groups`, their number and the suite digest over
/// their expected hashes.
public struct SuiteBaseline: Sendable, Hashable {
    public let name: String
    public let groups: [String]
    public let fixtures: Int
    public let suiteSha256: String

    /// The group of a runtime fixture id ("C01-…" → "C1").
    public static func groupOf(_ id: String) throws -> String {
        let u = Array(id.utf8)
        if u.count > 3, u[0] == UInt8(ascii: "C"), u[3] == UInt8(ascii: "-"), let n = Int(String(decoding: u[1..<3], as: UTF8.self)), n >= 0 {
            return "C" + String(n)
        }
        throw ConformanceError("manifest", "A fixture id does not name its group: " + id)
    }
}

/// One fixture entry of a manifest.
public struct ManifestFixture: Sendable, Hashable {
    public let id: String
    public let file: String
    public let sha256: String
}

/// One named input of a manifest (the decoded bytes' SHA-256 and length).
public struct ManifestInput: Sendable, Hashable {
    public let name: String
    public let file: String
    public let sha256: String
    public let length: Int64
}

/// The committed fixture set of one suite: its `manifest.json` lists every fixture file and every input file with its SHA-256, and (for
/// the runtime suite) the baselines it keeps.
public struct ConformanceManifest: Sendable {
    public static let fileName = "manifest.json"
    public let suite: ConformanceSuite
    public let fixtures: [ManifestFixture]
    public let inputs: [ManifestInput]
    public let baselines: [SuiteBaseline]
    /// The digest a conforming implementation reproduces (Conformance.md §8), verified against the fixture list.
    public let suiteSha256: String

    /// The manifest entry of a named input, or nil.
    public func input(named name: String) -> ManifestInput? { inputs.first { $0.name == name } }
    /// The file of a named input (Conformance.md §2, §12.1), or the runtime rule `inputs/<name>.b64` for a name the manifest does not list.
    public func inputFile(_ name: String) -> String { input(named: name)?.file ?? FixtureInputs.pathOf(name) }

    /// The digest and count of the fixtures of a baseline's groups.
    public func digestOf(groups: [String]) throws -> (sha256: String, count: Int) {
        let members = try fixtures.filter { groups.contains(try SuiteBaseline.groupOf($0.id)) }
        return (SuiteResult.digest(members.map { ($0.id, $0.sha256) }), members.count)
    }

    /// Parses the manifest of `suite`; its `format` must be the suite's, its `suiteSha256` and every baseline must match its fixtures.
    public static func parse(_ bytes: [UInt8], suite: ConformanceSuite = .runtime) throws -> ConformanceManifest {
        guard case .object(let o) = try Canonical.parse(bytes), o["format"]?.string == suite.fixtureFormat else {
            throw ConformanceError("manifest", "Not a conformance manifest of format \(suite.fixtureFormat).")
        }
        guard let list = o["fixtures"]?.list else { throw ConformanceError("manifest", "The manifest has no fixture list.") }
        var ids = Set<String>()
        let fixtures = try list.map { v -> ManifestFixture in
            guard let id = v["id"]?.string, let file = v["file"]?.string, let sha = v["sha256"]?.string else {
                throw ConformanceError("manifest", "Malformed fixture entry.")
            }
            if !ids.insert(id).inserted { throw ConformanceError("manifest", "Duplicate fixture id: " + id) }
            return ManifestFixture(id: id, file: file, sha256: sha)
        }
        let inputs = try (o["inputs"]?.list ?? []).map { v -> ManifestInput in
            guard let name = v["name"]?.string, let file = v["file"]?.string, let sha = v["sha256"]?.string, let length = v["length"]?.int else {
                throw ConformanceError("manifest", "Malformed input entry.")
            }
            return ManifestInput(name: name, file: file, sha256: sha, length: length)
        }
        let digest = SuiteResult.digest(fixtures.map { ($0.id, $0.sha256) })
        if o["suiteSha256"]?.string != digest { throw ConformanceError("manifest", "The manifest's suiteSha256 is missing or does not match its fixture list.") }
        let baselines = try (o["baselines"]?.list ?? []).map { v -> SuiteBaseline in
            guard let name = v["name"]?.string, let groups = v["groups"]?.list, let count = v["fixtures"]?.int, let sha = v["suiteSha256"]?.string else {
                throw ConformanceError("manifest", "Malformed baseline entry.")
            }
            return SuiteBaseline(name: name, groups: try groups.map { g in
                guard let s = g.string else { throw ConformanceError("manifest", "Malformed baseline entry.") }
                return s
            }, fixtures: Int(clamping: count), suiteSha256: sha)
        }
        let manifest = ConformanceManifest(suite: suite, fixtures: fixtures, inputs: inputs, baselines: baselines, suiteSha256: digest)
        // A changed or removed fixture of a frozen group makes the manifest invalid.
        for b in baselines {
            let d = try manifest.digestOf(groups: b.groups)
            if d.sha256 != b.suiteSha256 || d.count != b.fixtures {
                throw ConformanceError("manifest", "The baseline \(b.name) does not match the fixtures of its groups.")
            }
        }
        return manifest
    }

    /// Reads a named input through the manifest (Conformance.md §12.1): the base64 file it lists, decoded; when the manifest lists the
    /// name, the decoded bytes must have its SHA-256 and length (otherwise the runner error `input-hash`).
    public func readInput(_ name: String, readFile: (String) throws -> [UInt8]) throws -> [UInt8] {
        let bytes = try FixtureInputs.base64(String(decoding: try readFile(inputFile(name)), as: UTF8.self))
        if let entry = input(named: name), entry.length != Int64(bytes.count) || entry.sha256 != SHA256.hex(bytes) {
            throw ConformanceError("input-hash", "Input '\(name)' does not have the SHA-256 and length the manifest lists.")
        }
        return bytes
    }
}

/// Input files of a fixture set: `inputs/<name>.b64`, standard base64 text of the binary input (whitespace ignored).
public enum FixtureInputs {
    public static func pathOf(_ name: String) -> String { "inputs/" + name + ".b64" }
    public static func base64(_ text: String) throws -> [UInt8] {
        let clean = String(text.unicodeScalars.filter { !($0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0B}" || $0 == "\u{0C}") })
        guard let data = Data(base64Encoded: clean) else { throw ConformanceError("fixture", "Invalid base64.") }
        return [UInt8](data)
    }
}
