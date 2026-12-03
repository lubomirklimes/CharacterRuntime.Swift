// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeCore
import CharacterRuntimePack

/// The fixture kinds of the CharacterPack suite (Conformance.md §14): `pack-open`, `pack-read` and `pack-validate` through the public
/// CharacterPack API (CP §12), with the pack bridge's script checker (CP §12.2) for `pack-validate`. Expected failures are results
/// (`{"error": code}`, diagnostics); the runner adds no behavior.
enum PackKinds {
    /// The seam of the pack bridge: makes the bridge's script checker declaring `supportedVersion` (Conformance.md §14.4). Until the
    /// CharacterRuntimeScriptPack bridge is wired in here, a fixture whose validation actually calls the checker is a runner error
    /// (`not-implemented`), so that such fixtures are visibly pending rather than silently unchecked.
    static var makeScriptChecker: ((PackVersion) -> PackScriptChecker)? = ScriptPackWiring.makeScriptChecker

    static func handles(_ kind: String) -> Bool { kind == "pack-open" || kind == "pack-read" || kind == "pack-validate" }

    static func execute(_ kind: String, _ input: [String: CValue], named: @escaping (String) throws -> [UInt8]) throws -> CValue {
        switch kind {
        case "pack-open": return try open(input, named)
        case "pack-read": return try read(input, named)
        case "pack-validate": return try validate(input, named)
        default: throw ConformanceError("fixture-kind", "Unknown fixture kind: " + kind)
        }
    }

    // MARK: pack-open (CF §14.2)

    static func open(_ input: [String: CValue], _ named: (String) throws -> [UInt8]) throws -> CValue {
        try In.members(input, "pack-open", "archive", "archiveSha256", "mutations", "limits")
        let opened = try openArchive(input, named)
        guard let pack = opened.pack else { return error(opened.error!) }
        defer { pack.close() }
        let warnings = opened.warnings.stableSorted { a, b in
            a.path.ordinalPrecedes(b.path) || (a.path.same(b.path) && a.code.ordinalPrecedes(b.code))
        }
        return .object([
            "digest": .string(pack.digest),
            "characters": .list(pack.characters.map { .object(["id": .string($0.id), "path": .string($0.path), "size": .int(Int64($0.size))]) }),
            "scripts": .list(pack.scripts.map { .object(["id": .string($0.id), "language": text($0.language), "entries": .list($0.entries.map(CValue.string))]) }),
            "resources": .list(pack.resources.map {
                .object(["id": .string($0.id), "language": text($0.language), "type": .string($0.type), "size": .int(Int64($0.size)),
                         "durationMs": $0.durationMs.map { .int(Int64($0)) } ?? .null])
            }),
            "warnings": .list(warnings.map { .object(["code": .string($0.code), "path": .string($0.path)]) }),
        ])
    }

    // MARK: pack-read (CF §14.3)

    static func read(_ input: [String: CValue], _ named: (String) throws -> [UInt8]) throws -> CValue {
        try In.members(input, "pack-read", "archive", "archiveSha256", "mutations", "limits", "reads")
        let reads = try In.list(.object(input), "reads").map { r -> [String: CValue] in
            guard let o = r.object else { throw ConformanceError("fixture", "A read is an object.") }
            return o
        }
        let opened = try openArchive(input, named)
        guard let pack = opened.pack else { return error(opened.error!) }
        defer { pack.close() }
        return .object(["reads": .list(try reads.map { try readOne(pack, $0) })])
    }

    static func readOne(_ pack: CharacterPack, _ read: [String: CValue]) throws -> CValue {
        for key in read.keys where key != "kind" && key != "id" && key != "languages" { throw ConformanceError("fixture", "'\(key)' is not a member of a read.") }
        let id = try In.text(.object(read), "id")
        var languages: [String]?
        if read["languages"] != nil {
            languages = try In.list(.object(read), "languages").map { l -> String in
                guard let s = l.string else { throw ConformanceError("fixture", "'languages' lists language tags.") }
                return s
            }
        }
        switch try In.text(.object(read), "kind") {
        case "character":
            if languages != nil { throw ConformanceError("fixture", "A character read has no languages.") }
            let c = try pack.openCharacter(id)
            if let e = c.error { return error(e) }
            let type: String
            switch c.format {
            case .acs2: type = "acs2"
            case .acs15: type = "acs15"
            case .unknown: throw ConformanceError("fixture", "Unknown character format.")
            }
            return got(id, nil, type, c.entry!.sha256)   // the entry is verified against this hash (CP §10.2)
        case "script":
            let s = try pack.readScript(id, languages: languages)
            if let e = s.error { return error(e) }
            return got(id, s.language, "text/x-charscript", SHA256.hex(s.bytes))
        case "resource":
            let r = try pack.readResource(id, languages: languages)
            if let e = r.error { return error(e) }
            return got(id, r.language, r.type!, SHA256.hex(r.bytes))
        default: throw ConformanceError("fixture", "A read's kind is character, script or resource.")
        }
    }

    static func got(_ id: String, _ language: String?, _ type: String, _ sha256: String) -> CValue {
        .object(["id": .string(id), "language": text(language), "type": .string(type), "sha256": .string(sha256)])
    }

    // MARK: pack-validate (CF §14.4)

    /// Stands in for the bridge's checker until it is wired in (`makeScriptChecker`); records whether validation needed it.
    final class PendingChecker: PackScriptChecker {
        let supportedVersion: PackVersion
        var called = false
        init(_ version: PackVersion) { supportedVersion = version }
        func check(_ request: ScriptCheckRequest) -> ScriptCheckResult { called = true; return ScriptCheckResult(diagnostics: [], facts: nil) }
    }

    static func validate(_ input: [String: CValue], _ named: (String) throws -> [UInt8]) throws -> CValue {
        try In.members(input, "pack-validate", "archive", "archiveSha256", "mutations", "limits", "level", "scriptChecker", "interfaces")
        let level: PackValidationLevel
        switch try In.text(.object(input), "level") {
        case "structure": level = .structure
        case "content": level = .content
        case "deep": level = .deep
        default: throw ConformanceError("fixture", "'level' is structure, content or deep.")
        }
        var checker: PackScriptChecker?
        var pending: PendingChecker?
        if input["scriptChecker"]?.string == "none" { checker = nil }
        else if let c = input["scriptChecker"]?.object, c.count == 1, let version = c["supportedVersion"]?.string.flatMap({ PackVersion($0) }) {
            if let make = makeScriptChecker { checker = make(version) } else { pending = PendingChecker(version); checker = pending }
        } else { throw ConformanceError("fixture", "'scriptChecker' is \"none\" or {\"supportedVersion\": \"M.m\"}.") }
        let interfaces = try In.listOrEmpty(.object(input), "interfaces").map { i -> String in
            guard case .object = i else { throw ConformanceError("fixture", "'interfaces' lists interface descriptions (objects).") }
            return Canonical.serialize(i)
        }
        let opened = try openArchive(input, named)
        defer { opened.pack?.close() }
        let report = try opened.validate(level, scriptChecker: checker, interfaceDescriptions: interfaces)
        if pending?.called == true { throw ConformanceError("not-implemented", "The fixture needs the ScriptPack bridge's script checker.") }
        let result: String
        switch report.result {
        case .valid: result = "valid"
        case .invalid: result = "invalid"
        case .validUnchecked: result = "valid-unchecked"
        }
        let rows = report.diagnostics.map { d in (d: d, scriptCode: d.code == PackCodes.scriptInvalid ? d.detail : nil) }
        let sorted = rows.stableSorted { a, b in
            if !a.d.path.same(b.d.path) { return a.d.path.ordinalPrecedes(b.d.path) }
            if !a.d.code.same(b.d.code) { return a.d.code.ordinalPrecedes(b.d.code) }
            switch (a.scriptCode, b.scriptCode) {
            case (nil, nil): return false
            case (nil, _): return true
            case (_, nil): return false
            case (let x?, let y?): return x.ordinalPrecedes(y)
            }
        }
        return .object(["result": .string(result), "diagnostics": .list(sorted.map { row in
            var o: [String: CValue] = ["code": .string(row.d.code), "severity": .string(row.d.severity == .error ? "error" : "warning"), "path": .string(row.d.path)]
            if let code = row.scriptCode { o["scriptCode"] = .string(code) }   // the CharacterScript code of script-invalid (CF §14.4)
            return .object(o)
        })])
    }

    // MARK: Common input members (CF §14.1)

    static func openArchive(_ input: [String: CValue], _ named: (String) throws -> [UInt8]) throws -> PackOpenResult {
        let name = try In.text(.object(input), "archive")
        var bytes = try named(name)
        if try In.text(.object(input), "archiveSha256") != SHA256.hex(bytes) {
            throw ConformanceError("input-hash", "Input '\(name)' does not have the SHA-256 the fixture names.")
        }
        bytes = try ConformanceRunner.mutate(bytes, input["mutations"]?.list)
        return try CharacterPack.open(bytes, options: PackOptions(limits: try limits(In.map(.object(input), "limits"))))
    }

    /// The lower limits of CP §13 a fixture may set: `packageSize`, `entries`, `entrySize`, `totalSize`.
    static func limits(_ members: [String: CValue]?) throws -> PackLimits {
        var limits = PackLimits.default
        guard let members else { return limits }
        for (key, value) in members {
            guard let n = value.int, n >= 1 else { throw ConformanceError("fixture", "Pack limit '\(key)' is not a positive integer.") }
            switch key {
            case "packageSize" where n <= Int64(PackLimits.defaultPackageBytes): limits.maxPackageBytes = Int(n)
            case "entries" where n <= Int64(PackLimits.defaultEntries): limits.maxEntries = Int(n)
            case "entrySize" where n <= Int64(PackLimits.defaultEntryBytes): limits.maxEntryBytes = Int(n)
            case "totalSize" where n <= Int64(PackLimits.defaultTotalBytes): limits.maxTotalBytes = Int(n)
            default: throw ConformanceError("fixture", "'\(key)' = \(n) is not a lower pack limit of CP §13.")
            }
        }
        return limits
    }

    static func text(_ s: String?) -> CValue { s.map(CValue.string) ?? .null }
    static func error(_ e: PackDiagnostic) -> CValue { .object(["error": .string(e.code)]) }
}
