// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
@testable import CharacterRuntimeBasic

/// §17 work units: a call of a string built-in is one bulk operation whose n is the result's length plus the length of every string
/// argument (in scalar values), so strings shorter than 1,024 count too. The per-time limit (100,000 units) shows the cost per call.
@Suite struct ExecStringWorkTests {
    static func loop(_ setup: String, _ body: String, _ count: Int) throws -> ScriptEvalResult {
        try Exec.evalMain("Dim s As String, t As String, i As Long\n\(setup)\nFor i = 1 To \(count)\n    \(body)\nNext")
    }

    @Test
    func left_1500CharsTo1000_CostsTwoUnits() throws {
        // n = 1,500 + 1,000 = 2,500: 2 units; with the For header and the assignment 4 units per iteration
        let fits = try Self.loop("s = String$(1500, \"x\")", "t = Left$(s, 1000)", 24_000)
        #expect(fits.isCompleted, "\(fits.summary)")
        let fails = try Self.loop("s = String$(1500, \"x\")", "t = Left$(s, 1000)", 26_000)
        #expect(fails.status == "failed")
        #expect(fails.error?.number == 1050)
    }

    @Test
    func replace_1000Chars_CostsOneUnit() throws {
        // n = 1,000 + 1 + 1 + 1,000 = 2,002: 1 unit; 3 units per iteration
        let fits = try Self.loop("s = String$(1000, \"a\")", "t = Replace(s, \"a\", \"b\")", 32_000)
        #expect(fits.isCompleted, "\(fits.summary)")
        let fails = try Self.loop("s = String$(1000, \"a\")", "t = Replace(s, \"a\", \"b\")", 34_000)
        #expect(fails.status == "failed")
        #expect(fails.error?.number == 1050)
    }

    @Test
    func shortStrings_Totalling_Under1024_CostNothing() throws {
        // n = 500 + 500 = 1,000: 0 units; 2 units per iteration (For header, assignment), so 45,000 iterations fit
        let fits = try Self.loop("s = String$(500, \"x\")", "t = Left$(s, 500)", 45_000)
        #expect(fits.isCompleted, "\(fits.summary)")
    }
}
