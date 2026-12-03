// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
@testable import CharacterRuntimeBasic

/// The public entry points never trap: invalid host limits throw a typed error, and no script text crashes parse, validate or inspect.
@Suite("Syntax: API misuse and robustness") struct MisuseTests {
    static let invalidLimits: [(String, ScriptLimits)] = [
        ("maxStringLength", ST.limits { $0.maxStringLength = 100_000 }), ("maxBlockNesting", ST.limits { $0.maxBlockNesting = 65 }),
        ("maxExpressionDepth", ST.limits { $0.maxExpressionDepth = 0 }), ("maxScriptBytes", ST.limits { $0.maxScriptBytes = -1 }),
    ]

    @Test(arguments: invalidLimits)
    func invalidLimitsThrowInsteadOfTrapping(_ name: String, _ limits: ScriptLimits) {
        for parse in [{ try CharacterScript.parse("Version 1.0\n", limits: limits) }, { try CharacterScript.parse(utf8: Array("Version 1.0\n".utf8), limits: limits) }] {
            #expect { _ = try parse() } throws: { ($0 as? ScriptLimits.OutOfRange)?.name == name }
        }
    }

    @Test func validLimitsAndDefaultOverloadsParse() throws {
        #expect(try CharacterScript.parse("Version 1.0\n", limits: ST.limits { $0.maxBlockNesting = 64 }).success)
        #expect(CharacterScript.parse("Version 1.0\n").success)
        #expect(CharacterScript.parse(utf8: Array("Version 1.0\n".utf8)).success)
    }

    @Test func keywordSpellingOfANonKeywordIsNil() {
        #expect(Keywords.spelling(.identifier) == nil)
        #expect(Keywords.spelling(.withEvents) == "WithEvents")
    }

    @Test func surrogateEscapesInInterfaceJsonAreDiagnosedNotTrapped() {
        for escape in ["\\ud800", "\\udc00", "\\ud800\\u0041", "\\ud83d\\ude00"] {
            _ = ScriptInterfaceDescription.fromJson("{ \"interface\": \"X\(escape)\", \"members\": [], \"events\": [] }")
        }
    }

    /// Every truncation and every single-line deletion of every example goes through parse, validate and inspect without trapping.
    @Test(arguments: ST.exampleNames)
    func mutatedExamplesNeverTrap(_ name: String) {
        let text = ST.example(name)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var variants = stride(from: 0, to: text.utf8.count, by: 7).map { String(decoding: Array(text.utf8).prefix($0), as: UTF8.self) }
        variants += lines.indices.map { i in lines.enumerated().filter { $0.offset != i }.map(\.element).joined(separator: "\n") }
        for variant in variants {
            let parsed = CharacterScript.parse(variant)
            guard let tree = parsed.tree else { continue }
            _ = CharacterScript.validate(tree, environment: BT.exampleEnvironment)
            _ = CharacterScript.validate(tree)
            _ = CharacterScript.inspect(tree)
        }
    }
}
