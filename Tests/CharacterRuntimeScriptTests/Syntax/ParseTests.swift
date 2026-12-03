// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic

private func inMain(_ statements: String) -> String { "Public Sub InMain()\n" + statements + "\nEnd Sub\n" }
private func repeated(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }

/// The 18 approved examples parse without diagnostics, reproduce their text exactly and have a stable canonical form.
@Suite("Syntax: examples") struct ExampleParseTests {
    @Test func allEighteenExamplesArePresent() { #expect(ST.exampleNames.count == 18) }

    @Test(arguments: ST.exampleNames)
    func exampleParsesWithoutDiagnostics(_ name: String) {
        let result = CharacterScript.parse(ST.example(name))
        #expect(result.diagnostics.isEmpty, "\(name): \(result.diagnostics)")
        #expect(result.success)
    }

    @Test(arguments: ST.exampleNames)
    func exampleRoundTrips(_ name: String) {
        let text = ST.example(name)
        let tree = CharacterScript.parse(text).tree!
        #expect(tree.toFullString() == text)
        #expect(tree.root.tokens().map { $0.leadingTrivia.map(\.text).joined() + $0.text }.joined() == text)
    }

    @Test(arguments: ST.exampleNames)
    func exampleStatementIdsAreThePreOrderIndex(_ name: String) {
        let tree = CharacterScript.parse(ST.example(name)).tree!
        for (i, s) in tree.statements.enumerated() { #expect(s.statementId == i) }
        let starts = tree.statements.map(\.span.start)
        #expect(starts == starts.sorted())
    }

    @Test(arguments: ST.exampleNames)
    func canonicalFormIsIndependentOfLayoutTrivia(_ name: String) {
        let text = ST.example(name)
        let a = CharacterScript.parse(text).tree!.toCanonicalJson()
        let b = CharacterScript.parse(text.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\r\n")).tree!.toCanonicalJson()
        #expect(a == b)
        #expect(!a.contains("\"kind\":\"InvalidStatement\""))
    }
}

/// Every parse diagnostic code of CharacterScript.md §16.3, its position, and error recovery.
@Suite("Syntax: parse diagnostics") struct ParseDiagnosticTests {
    static let cases: [(String, String)] = [
        (inMain("Dim X As Long\nX = 1 ~ 2"), "invalid-character"),
        (inMain("Dim X As String\nX = \"é\" & é"), "invalid-character"),
        (inMain("Dim X As String\nX = \"abc"), "unterminated-string"),
        (inMain("Dim X As Double\nX = 1.2.3"), "invalid-number"),
        (inMain("Dim X As Double\nX = 12abc"), "invalid-number"),
        (inMain("Dim X As Double\nX = 1E999"), "invalid-number"),
        (inMain("Dim X As Long\nX = &H123456789"), "invalid-number"),
        (inMain("Dim X As Long\nX = &HG"), "invalid-number"),
        (inMain("Dim X As Long\nX = &O77777777777"), "invalid-number"),
        (inMain("Dim X As Long\nX% = 1"), "type-suffix"),
        (inMain("Dim X As Long\nX = 1#"), "type-suffix"),
        (inMain("Dim X As String\nX = Foo$"), "type-suffix"),
        (inMain("Dim X As Long\nX = 1 +"), "unexpected-token"),
        (inMain("Dim " + repeated("A", 256) + " As Long"), "unexpected-token"),
        (inMain("Dim Next As Long"), "reserved-word"),
        (inMain("GoSub There"), "not-supported"),
        (inMain("Dim X As Variant"), "not-supported"),
        (inMain("Dim O As New Character"), "not-supported"),
        (inMain("Resume"), "not-supported"),
        (inMain("Dim S As String * 5"), "not-supported"),
        ("Public X As Long\n", "not-supported"),
        ("Option Base 1\n", "not-supported"),
        ("Public Type T\nX As Long\nEnd Type\n", "not-supported"),
        ("Event E(X As Long)\n", "not-supported"),
        ("Event E(Optional ByVal X As Long)\n", "not-supported"),
        (inMain("Dim X As Double\nX = Rnd(1)"), "not-supported"),
        (inMain("Dim B As Boolean\nB = \"a\" Like \"b\""), "not-supported"),
        (inMain("Start: Sleep 1"), "label-not-alone"),
        (inMain("Dim C As Character\nC.Play(\"Wave\", True)"), "call-parentheses"),
        (inMain("If True Then If False Then Sleep 1"), "nested-single-line-if"),
        (inMain("If True Then\nSleep 1"), "block-mismatch"),
        (inMain("Sleep 1\nEnd If"), "block-mismatch"),
        (inMain("Dim I As Long, J As Long\nFor I = 1 To 2\nFor J = 1 To 2\nNext I\nNext J"), "block-mismatch"),
        (inMain("If True Then\nElse\nElseIf False Then\nEnd If"), "block-mismatch"),
        ("Public Sub InMain()\nSleep 1\n", "block-mismatch"),
        ("End Sub\n", "block-mismatch"),
    ]

    @Test(arguments: cases)
    func reportsTheCode(_ body: String, _ code: String) {
        let result = ST.parse(body)
        #expect(result.diagnostics.map(\.code).contains(code))
        #expect(result.diagnostics.allSatisfy { $0.category == .parse && $0.isError })
        #expect(!result.success)
        if let tree = result.tree { #expect(tree.toFullString() == "Version 1.0\n" + body) }
    }

    @Test func missingAndUnsupportedVersion() {
        #expect(ST.parseCodes("Public Sub InMain()\nEnd Sub\n", addVersion: false) == ["missing-version"])
        #expect(ST.parseCodes("", addVersion: false) == ["missing-version"])
        #expect(ST.parseCodes("Version 2.0\nPublic Sub InMain()\nEnd Sub\n", addVersion: false) == ["unsupported-version"])
        #expect(ST.parseCodes("Version 1.1\n", addVersion: false) == ["unsupported-version"])
        #expect(ST.parseCodes("' comment first\nVersion 1.0\n", addVersion: false).isEmpty)
        #expect(ST.parseCodes("version 1.0\n", addVersion: false).isEmpty)
    }

    @Test(arguments: ["Version 0.0", "Version 0.9", "Version 00.5", "Version 2.0", "Version 1.1", "Version 1.00000000000000000001",
                      "Version 100000000000000000001.0"])
    func unsupportedVersions(_ line: String) {
        let result = CharacterScript.parse(line + "\nPublic Sub Main()\nX = ~\nEnd Sub\n")
        #expect(result.diagnostics.map { "\($0.code) \($0.span.startLine):\($0.span.startColumn)" } == ["unsupported-version 1:9"])
        #expect(result.tree == nil)
    }

    @Test(arguments: ["Version 1.0", "Version 01.00", "Version 0000000000001.0000000000000"])
    func supportedVersions(_ line: String) throws {
        let tree = try #require(CharacterScript.parse(line + "\n").tree)
        #expect(tree.diagnostics.isEmpty)
        #expect(tree.root.version?.major == 1 && tree.root.version?.minor == 0)
    }

    @Test(arguments: ["Version 1", "Version 1.", "Version .5", "Version 1.0E0", "Version \"1.0\"", "Version", "Version -1.0"])
    func malformedVersionLines(_ line: String) { #expect(ST.parseCodes(line + "\n", addVersion: false) == ["unexpected-token"]) }

    @Test func loneCarriageReturnIsInvalidEverywhere() {
        #expect(ST.parseCodes(inMain("Dim S As String\nS = \"a\rb\"")) == ["invalid-character"])
        #expect(ST.parseCodes(inMain("Sleep 1 ' a\rb")) == ["invalid-character"])
        #expect(ST.parseCodes(inMain("Rem a\rb")) == ["invalid-character"])
        #expect(ST.found(inMain("Sleep 1 ' a\rb")) == ["invalid-character 3:12"])
    }

    @Test func longIdentifiersAndContinuations() {
        #expect(ST.parseCodes(inMain("Dim " + repeated("A", 255) + " As Long")).isEmpty)
        #expect(ST.parseCodes(inMain("Dim " + repeated("A", 256) + " As Long")) == ["unexpected-token"])
        func continued(_ n: Int) -> String { "Dim X As Long\nX = 1" + repeated(" _\n+ 1", n) }
        #expect(ST.parseCodes(inMain(continued(24))).isEmpty)
        #expect(ST.found(inMain(continued(25))) == ["line-too-long 28:1"])
        #expect(ST.parseCodes(inMain("Sleep 1 ' comment _\n+ 1")) == ["unexpected-token"])
        let limits = ST.limits { $0.maxLineBytes = 20 }
        let crlf = inMain("Sleep 1 ' 1234567890").split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\r\n")
        #expect(ST.parseCodes(crlf, limits: limits).isEmpty)
        #expect(ST.parse(inMain("Sleep 1 ' 12345678901"), limits: limits).diagnostics.map { "\($0.code) \($0.span.startLine):\($0.span.startColumn)" } == ["line-too-long 3:1"])
    }

    @Test func lineAndDocumentLimits() {
        let limits = ST.limits { $0.maxLineBytes = 40; $0.maxScriptBytes = 200 }
        #expect(ST.parseCodes(inMain("Sleep 1 ' " + repeated("x", 40)), limits: limits).contains("line-too-long"))
        #expect(ST.parseCodes(inMain("Sleep 1 ' " + repeated("x", 28)), limits: limits).isEmpty)
        #expect(ST.parseCodes(inMain(repeated("\n", 200)), limits: limits) == ["document-too-large"])
        #expect(ST.parseCodes(inMain("Sleep 1 ' " + repeated("é", 16)), limits: limits).contains("line-too-long"))
    }

    @Test func nestingLimits() {
        let limits = ST.limits { $0.maxBlockNesting = 3; $0.maxParallelNesting = 1 }
        func ifs(_ n: Int) -> String { repeated("If True Then\n", n) + "Sleep 1\n" + repeated("End If\n", n) }
        #expect(ST.parseCodes(inMain(ifs(3)), limits: limits).isEmpty)
        #expect(ST.parseCodes(inMain(ifs(4)), limits: limits) == ["nesting-too-deep"])
        let nested = "Parallel\nBranch\nParallel\nBranch\nSleep 1\nBranch\nSleep 2\nEnd Parallel\nBranch\nSleep 3\nEnd Parallel"
        #expect(ST.parseCodes(inMain(nested), limits: limits) == ["nesting-too-deep"])
        // hostile nesting does not exhaust the stack
        #expect(ST.parseCodes(inMain(ifs(5000))).contains("nesting-too-deep"))
    }

    @Test func expressionLimits() {
        let limits = ST.limits { $0.maxExpressionDepth = 4; $0.maxExpressionNodes = 7 }
        #expect(ST.parseCodes(inMain("Dim X As Long\nX = 1 + 2 + 3"), limits: limits).isEmpty)
        #expect(ST.parseCodes(inMain("Dim X As Long\nX = ((((1))))"), limits: limits) == ["expression-too-complex"])
        #expect(ST.parseCodes(inMain("Dim X As Long\nX = 1 + 2 + 3 + 4 + 5"), limits: limits) == ["expression-too-complex"])
        // hostile depth (spread over continuation lines) does not exhaust the stack
        let open = Array(repeating: repeated("(", 900), count: 10).joined(separator: " _\n")
        let close = Array(repeating: repeated(")", 900), count: 10).joined(separator: " _\n")
        #expect(ST.parseCodes(inMain("Dim X As Long\nX = " + open + " _\n1 _\n" + close)) == ["expression-too-complex"])
    }

    @Test func encoding() {
        let invalid = CharacterScript.parse(utf8: [UInt8(ascii: "V"), 0xC3, 0x28])
        #expect(invalid.diagnostics.map { "\($0.code) \($0.span.startLine):\($0.span.startColumn)" } == ["invalid-encoding 1:2"])
        #expect(invalid.tree == nil)
        #expect(CharacterScript.parse(utf8: [0xEF, 0xBB, 0xBF] + Array("Version 1.0\n".utf8)).success)
        #expect(CharacterScript.parse("\u{FEFF}Version 1.0\n").success)
        // a lone surrogate cannot occur in a Swift String; as UTF-8 bytes (ED A0 80) it is invalid
        #expect(CharacterScript.parse(utf8: Array("Version 1.0\n'".utf8) + [0xED, 0xA0, 0x80, 0x0A]).diagnostics.map(\.code) == ["invalid-encoding"])
    }

    @Test func positionsAreUtf16LineAndColumn() {
        #expect(ST.found(inMain("Dim S As String\nS = \"😀\" ~")) == ["invalid-character 4:10"])
        let text = "Version 1.0\r\n" + inMain("Sleep 1 ~")
        let d = CharacterScript.parse(text).diagnostics
        #expect(d.map { "\($0.span.startLine):\($0.span.startColumn)" } == ["3:9"])
        #expect(d.first?.span.start == Array(text.utf16).firstIndex(of: UInt16(UInt8(ascii: "~"))))
    }

    @Test func recoveryContinuesWithTheNextLine() {
        let result = ST.parse(inMain("Dim X As Long\nX = 1 +\nX = ~\nGoSub A\nX = 2"))
        #expect(result.diagnostics.map(\.code) == ["unexpected-token", "invalid-character", "not-supported"])
        let main = result.tree!.root.members[0] as! ProcedureDeclaration
        #expect(main.body.last is AssignmentStatement)
        #expect(main.body.filter { $0 is InvalidStatement }.count == 3)
    }

    @Test(arguments: [
        ("Public Sub Main()\n    RaiseEvent Out(2 × 3)\nEnd Sub", "invalid-character 3:22"),
        ("Public Sub Main()\n    RaiseEvent Say(\"abc)\n    Sleep 1\nEnd Sub", "unterminated-string 3:20"),
        ("Public Sub Main()\n    Sleep 1 +\nEnd Sub", "unexpected-token 3:14"),
        ("Public Sub Main()\n    Sleep 1 _\n        ~ 2 ~\nEnd Sub", "invalid-character 4:9"),
    ])
    func oneParseDiagnosticPerLogicalLine(_ body: String, _ expected: String) { #expect(ST.found(body) == [expected]) }

    @Test func aWrongBlockEndClosesTheInnermostBlock() {
        #expect(ST.found("Public Sub Main()\n    Dim i As Long\n    For i = 1 To 2\n        Sleep i\n    Loop\nEnd Sub") == ["block-mismatch 6:5"])
        #expect(ST.found("Public Sub Main()\nDim i As Long\nFor i = 1 To 2\nEnd If\nEnd Sub") == ["block-mismatch 5:1"])
        #expect(ST.found("Public Sub Main()\nDo\nIf True Then\nSleep 1\nWend\nLoop\nEnd Sub") == ["block-mismatch 6:1"])
        #expect(ST.found("Public Sub Main()\nDo\nSleep 1\nEnd Sub") == ["block-mismatch 5:1"])
        #expect(ST.found("Public Sub Main()\nLoop\nEnd Sub") == ["block-mismatch 3:1"])
    }

    @Test func publicTypeIsReportedOnceAtPublic() throws {
        let result = ST.parse("Public Type Point\n    X As Double\nEnd Type\nPublic Sub Main()\nEnd Sub\n")
        #expect(result.diagnostics.map { "\($0.code) \($0.span.startLine):\($0.span.startColumn)" } == ["not-supported 2:1"])
        let type = try #require(result.tree?.root.members[0] as? TypeDeclaration)
        #expect(!type.isPrivate)
        #expect(type.fields.count == 1)
    }

    @Test func diagnosticsAreSortedAndCapped() {
        let result = ST.parse(inMain(repeated("Sleep ~\n", 150)))
        #expect(result.diagnostics.count == 100)
        #expect(result.diagnostics.map(\.span.start) == result.diagnostics.map(\.span.start).sorted())
    }
}

/// The canonical form (CharacterScript.md §16.1): node kinds and members of statement forms, precedence, literals, keyword spelling,
/// statement ids and the serialization.
@Suite("Syntax: canonical form") struct CanonicalFormTests {
    static func shape(_ statement: String) -> String { ST.stripPositions(ST.firstStatement(statement)).json }
    static func expr(_ expression: String) -> String { ST.stripPositions(ST.firstStatement("X = " + expression)["value"]!).json }

    @Test func assignment() {
        #expect(ST.firstStatement("X = 1").json == #"{"column":1,"id":0,"kind":"AssignmentStatement","let":false,"line":3,"target":{"column":1,"kind":"NameExpression","line":3,"name":"X"},"value":{"column":5,"kind":"LiteralExpression","line":3,"type":"Integer","value":1}}"#)
        #expect(ST.firstStatement("Let X = 1").json.contains("\"let\":true"))
    }

    static let statements: [(String, String)] = [
        ("Set C = Nothing", #"{"kind":"SetStatement","target":{"kind":"NameExpression","name":"C"},"value":{"kind":"LiteralExpression","type":"Nothing","value":null}}"#),
        ("C.Play \"Wave\", Interrupt:=True", #"{"arguments":[{"kind":"Argument","name":null,"value":{"kind":"LiteralExpression","type":"String","value":"Wave"}},{"kind":"Argument","name":"Interrupt","value":{"kind":"LiteralExpression","type":"Boolean","value":true}}],"call":false,"callee":{"kind":"MemberAccess","member":"Play","target":{"kind":"NameExpression","name":"C"}},"kind":"CallStatement"}"#),
        ("Call F(1)", #"{"arguments":[{"kind":"Argument","name":null,"value":{"kind":"LiteralExpression","type":"Integer","value":1}}],"call":true,"callee":{"kind":"NameExpression","name":"F"},"kind":"CallStatement"}"#),
        ("F (X)", #"{"arguments":[{"kind":"Argument","name":null,"value":{"expression":{"kind":"NameExpression","name":"X"},"kind":"ParenthesizedExpression"}}],"call":false,"callee":{"kind":"NameExpression","name":"F"},"kind":"CallStatement"}"#),
        ("Dim A(1 To 3) As Long, B", #"{"kind":"DimStatement","variables":[{"bounds":[{"kind":"ArrayBound","lower":{"kind":"LiteralExpression","type":"Integer","value":1},"upper":{"kind":"LiteralExpression","type":"Integer","value":3}}],"kind":"Variable","name":"A","type":"Long"},{"bounds":null,"kind":"Variable","name":"B","type":null}],"withEvents":false}"#),
        ("Const K As Long = 2, L = \"a\"", #"{"constants":[{"kind":"Constant","name":"K","type":"Long","value":{"kind":"LiteralExpression","type":"Integer","value":2}},{"kind":"Constant","name":"L","type":null,"value":{"kind":"LiteralExpression","type":"String","value":"a"}}],"kind":"ConstStatement"}"#),
        ("exit sub", #"{"kind":"ExitStatement","target":"Sub"}"#),
        ("On Error GoTo 0", #"{"kind":"OnErrorStatement","label":null,"mode":"Disable"}"#),
        ("On Error Resume Next", #"{"kind":"OnErrorStatement","label":null,"mode":"ResumeNext"}"#),
        ("Wait For Editor.RunFinished(Ok)", #"{"captures":["Ok"],"event":"RunFinished","kind":"WaitForStatement","object":"Editor"}"#),
        ("If A Then B = 1 Else C", #"{"condition":{"kind":"NameExpression","name":"A"},"else":[{"arguments":[],"call":false,"callee":{"kind":"NameExpression","name":"C"},"kind":"CallStatement"}],"kind":"SingleLineIf","then":[{"kind":"AssignmentStatement","let":false,"target":{"kind":"NameExpression","name":"B"},"value":{"kind":"LiteralExpression","type":"Integer","value":1}}]}"#),
        ("Select Case X\nCase 1, 2 To 3, Is >= 4\nCase Else\nEnd Select", #"{"cases":[{"body":[],"items":[{"kind":"CaseValue","value":{"kind":"LiteralExpression","type":"Integer","value":1}},{"kind":"CaseRange","lower":{"kind":"LiteralExpression","type":"Integer","value":2},"upper":{"kind":"LiteralExpression","type":"Integer","value":3}},{"kind":"CaseIs","operator":">=","value":{"kind":"LiteralExpression","type":"Integer","value":4}}],"kind":"CaseClause"}],"else":{"body":[],"kind":"CaseElseClause"},"expression":{"kind":"NameExpression","name":"X"},"kind":"SelectBlock"}"#),
        ("For I = 1 To 10 Step 2\nNext I", #"{"body":[],"end":{"kind":"LiteralExpression","type":"Integer","value":10},"kind":"ForBlock","next":"I","start":{"kind":"LiteralExpression","type":"Integer","value":1},"step":{"kind":"LiteralExpression","type":"Integer","value":2},"variable":"I"}"#),
        ("Do\nLoop While A", #"{"body":[],"doCondition":null,"kind":"DoBlock","loopCondition":{"condition":{"kind":"NameExpression","name":"A"},"kind":"LoopCondition","until":false}}"#),
        ("With C\n.Show\nEnd With", #"{"body":[{"arguments":[],"call":false,"callee":{"kind":"MemberAccess","member":"Show","target":null},"kind":"CallStatement"}],"expression":{"kind":"NameExpression","name":"C"},"kind":"WithBlock"}"#),
        ("Parallel Any\nBranch\nBranch\nEnd Parallel", #"{"any":true,"branches":[{"body":[],"kind":"BranchClause"},{"body":[],"kind":"BranchClause"}],"kind":"ParallelBlock"}"#),
    ]

    @Test(arguments: statements)
    func statementForms(_ statement: String, _ expected: String) { #expect(Self.shape(statement) == expected) }

    static func render(_ node: ScriptCanonicalValue) -> String {
        switch node["kind"]?.string {
        case "BinaryExpression": "(\(render(node["left"]!)) \(node["operator"]!.string!) \(render(node["right"]!)))"
        case "UnaryExpression": "(\(node["operator"]!.string!) \(render(node["operand"]!)))"
        case "NameExpression": node["name"]!.string!
        case "LiteralExpression": node["value"]!.json
        case "ParenthesizedExpression": render(node["expression"]!)
        case let kind: kind ?? "?"
        }
    }

    @Test(arguments: [("1 + 2 * 3", "(1 + (2 * 3))"), ("2 ^ 3 ^ 2", "((2 ^ 3) ^ 2)"), ("-2 ^ 2", "(- (2 ^ 2))"),
                      ("A And B Or C Xor D", "(((A And B) Or C) Xor D)"), ("Not A = B", "(Not (A = B))"), ("A & B + C", "(A & (B + C))"),
                      ("A Mod B \\ C * D", "(A Mod (B \\ (C * D)))"), ("A = B < C", "((A = B) < C)"), ("A Eqv B Imp C", "((A Eqv B) Imp C)"),
                      ("a mod b", "(a Mod b)")])
    func operatorPrecedence(_ expression: String, _ expected: String) {
        #expect(Self.render(ST.firstStatement("X = " + expression)["value"]!) == expected)
    }

    @Test(arguments: [
        ("32767", #"{"kind":"LiteralExpression","type":"Integer","value":32767}"#),
        ("32768", #"{"kind":"LiteralExpression","type":"Long","value":32768}"#),
        ("2147483648", #"{"kind":"LiteralExpression","type":"Double","value":"2147483648"}"#),
        ("1.50", #"{"kind":"LiteralExpression","type":"Double","value":"1.50"}"#),
        (".5", #"{"kind":"LiteralExpression","type":"Double","value":".5"}"#),
        ("&HFFFFFFFF", #"{"kind":"LiteralExpression","type":"Long","value":-1}"#),
        ("&o17", #"{"kind":"LiteralExpression","type":"Long","value":15}"#),
        ("\"say \"\"hi\"\"\"", #"{"kind":"LiteralExpression","type":"String","value":"say \"hi\""}"#),
        ("Left$(S, 1)", #"{"arguments":[{"kind":"Argument","name":null,"value":{"kind":"NameExpression","name":"S"}},{"kind":"Argument","name":null,"value":{"kind":"LiteralExpression","type":"Integer","value":1}}],"kind":"InvocationExpression","target":{"kind":"NameExpression","name":"Left$"}}"#),
    ])
    func literalsAndPostfix(_ expression: String, _ expected: String) { #expect(Self.expr(expression) == expected) }

    @Test func keywordsAreCanonicalNamesAsWritten() {
        let a = ST.tree("public sub main()\ndim x as LONG\nx = x MOD 2\nend sub\n").toCanonicalJson()
        for s in ["\"access\":\"Public\"", "\"type\":\"Long\"", "\"operator\":\"Mod\"", "\"name\":\"main\"", "\"name\":\"x\""] { #expect(a.contains(s)) }
    }

    @Test func triviaDoesNotChangeTheCanonicalForm() {
        func noPositions(_ body: String) -> String { ST.stripPositions(ScriptCanonicalForm.of(ST.tree(body).root)).json }
        #expect(noPositions("Public Sub Main()\nDim X As Long\nX = 1 + 2\nEnd Sub\n")
                == noPositions("Public Sub Main()   ' entry\n\n  Dim X As Long\n  X = 1 _\n      + 2 ' sum\nRem done\nEnd Sub\n"))
    }

    @Test func statementIdsArePreOrderOverProceduresIncludingClauses() {
        let tree = ST.tree("""
            Dim M As Long
            Public Sub A()
                If M = 1 Then
                    M = 2
                ElseIf M = 3 Then
                    M = 4
                Else
                    Parallel
                    Branch
                        M = 5
                    Branch
                        If M Then M = 6 Else M = 7
                    End Parallel
                End If
            Start:
                M = 8
            End Sub
            Private Sub B()
                Select Case M
                Case 1
                Case Else
                    M = 9
                End Select
            End Sub
            """)
        #expect(tree.statements.map(\.kind.name) == ["IfBlock", "AssignmentStatement", "ElseIfClause", "AssignmentStatement", "ElseClause",
            "ParallelBlock", "BranchClause", "AssignmentStatement", "BranchClause", "SingleLineIf", "AssignmentStatement", "AssignmentStatement",
            "AssignmentStatement", "SelectBlock", "CaseClause", "CaseElseClause", "AssignmentStatement"])
        #expect(tree.statements.map(\.statementId) == Array(0..<17))
        #expect(tree.root.members[0].statementId == -1)
    }

    @Test func serializationEscapes() {
        let value = ScriptCanonicalValue.object(["b": .object([:]), "a": .list([.int(1), .bool(true), .null, .string("q\"\\\n\u{1}é")])])
        #expect(value.json == #"{"a":[1,true,null,"q\"\\\u000a\u0001é"],"b":{}}"#)
    }

    @Test func invalidLinesAreKeptAsInvalidStatements() {
        let result = ST.parse("Public Sub Main()\nX = (\nSleep 1\nEnd Sub\n")
        let json = result.tree!.toCanonicalJson()
        #expect(json.contains("\"kind\":\"InvalidStatement\""))
        #expect(json.contains("\"kind\":\"SleepStatement\""))
        #expect(result.tree!.toFullString() == "Version 1.0\nPublic Sub Main()\nX = (\nSleep 1\nEnd Sub\n")
    }
}
