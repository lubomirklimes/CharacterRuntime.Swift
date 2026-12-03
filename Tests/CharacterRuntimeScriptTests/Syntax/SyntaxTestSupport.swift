// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic

/// Helpers shared by the syntax and binding tests.
enum ST {
    static var exampleNames: [String] { ScriptExamples.all.map(\.name) }
    static func example(_ name: String) -> String { ScriptExamples.all.first { $0.name == name }!.text }

    /// Parses a script; the text gets a version line unless it starts with one.
    static func parse(_ body: String, addVersion: Bool = true, limits: ScriptLimits = .default) -> ScriptParseResult {
        let trimmed = body.trimmingASCIIWhitespace()
        let hasVersion = trimmed.utf8.count >= 7 && ASCII.equalsIgnoringCase(String(trimmed.prefix(7)), "Version")
        return try! CharacterScript.parse(addVersion && !hasVersion ? "Version 1.0\n" + body : body, limits: limits)   // test limits are valid
    }

    /// A tree that must parse without diagnostics.
    static func tree(_ body: String, sourceLocation: SourceLocation = #_sourceLocation) -> ScriptSyntaxTree {
        let result = parse(body)
        #expect(result.diagnostics.isEmpty, "\(result.diagnostics)", sourceLocation: sourceLocation)
        return result.tree!
    }

    /// The codes of the parse diagnostics.
    static func parseCodes(_ body: String, addVersion: Bool = true, limits: ScriptLimits = .default) -> [String] {
        parse(body, addVersion: addVersion, limits: limits).diagnostics.map(\.code)
    }

    /// The canonical form of the first statement of `Main` in `Public Sub Main() … End Sub`.
    static func firstStatement(_ statements: String) -> ScriptCanonicalValue {
        let tree = tree("Public Sub Main()\n" + statements + "\nEnd Sub\n")
        let proc = tree.root.members[0] as! ProcedureDeclaration
        return ScriptCanonicalForm.of(proc.body[0])
    }

    static func stripPositions(_ value: ScriptCanonicalValue) -> ScriptCanonicalValue {
        switch value {
        case .object(let map):
            var result: [String: ScriptCanonicalValue] = [:]
            for (k, v) in map where k != "line" && k != "column" && k != "id" { result[k] = stripPositions(v) }
            return .object(result)
        case .list(let items): return .list(items.map(stripPositions))
        default: return value
        }
    }

    static func found(_ body: String) -> [String] {
        parse(body).diagnostics.map { "\($0.code) \($0.span.startLine):\($0.span.startColumn)" }
    }

    static func limits(_ change: (inout ScriptLimits) -> Void) -> ScriptLimits { var l = ScriptLimits.default; change(&l); return l }
}

extension ScriptCanonicalValue {
    subscript(_ key: String) -> ScriptCanonicalValue? { if case .object(let m) = self { return m[key] } else { return nil } }
    var string: String? { if case .string(let s) = self { return s } else { return nil } }
    var items: [ScriptCanonicalValue] { if case .list(let l) = self { return l } else { return [] } }
}
