// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic

private let proc = "Sub P(X As Long)\nEnd Sub\n"
private let owl = "Dim Owl As Character\n"
private let editor = "Dim WithEvents Editor As CodeEditor\n"

/// Every static diagnostic code of CharacterScript.md §16.3, each with a script that produces it.
@Suite("Binding: static diagnostics") struct StaticDiagnosticTests {
    static let cases: [(String, String)] = [
        ("missing-type", "Dim A, B As Long\nPublic Sub Main()\nA = 1: B = 1\nEnd Sub"),
        ("missing-type", "Sub P(X)\nEnd Sub"),
        ("missing-type", "Function F() \nEnd Function"),
        ("missing-type", "Const C = 1"),
        ("duplicate-declaration", "Dim A As Long\nDim A As Long"),
        ("duplicate-declaration", "Sub A()\nEnd Sub\nDim A As Long"),
        ("duplicate-declaration", "Public Sub Main()\nDim X As Long\nDim X As Long\nX = 1\nEnd Sub"),
        ("duplicate-declaration", "Sub P(A As Long, A As Long)\nEnd Sub"),
        ("duplicate-declaration", "Type T\nX As Long\nX As Long\nEnd Type"),
        ("duplicate-declaration", "Public Sub Main()\nOn Error GoTo L\nL:\nL:\nEnd Sub"),
        ("shadowed-name", "Dim A As Long\nPublic Sub Main()\nDim A As Long\nA = 1\nEnd Sub"),
        ("shadowed-name", "Dim A As Long\nSub P(A As Long)\nEnd Sub"),
        ("duplicate-declaration", "Dim Len As Long"),
        ("duplicate-declaration", "Public Sub Main()\nDim Pi As Double\nEnd Sub"),
        ("duplicate-declaration", "Const Pi As Double = 3.14"),
        ("duplicate-declaration", "Type Character\nX As Long\nEnd Type"),
        ("unknown-name", "Public Sub Main()\nX = 1\nEnd Sub"),
        ("unknown-name", "Public Sub Main()\nNowhere 1\nEnd Sub"),
        ("unknown-name", "Public Sub Main()\nRaiseEvent Done()\nEnd Sub"),
        ("unknown-name", "Public Sub Main()\nDim Y As Long\nY = Z + 1\nEnd Sub"),
        ("unknown-member", owl + "Public Sub Main()\nOwl.Fly\nEnd Sub"),
        ("unknown-member", "Type T\nX As Long\nEnd Type\nPublic Sub Main()\nDim V As T\nV.Y = 1\nEnd Sub"),
        ("unknown-member", "Public Sub Main()\nErr.Reset\nEnd Sub"),
        ("unknown-member", "Dim WithEvents Owl As Character\nPrivate Sub Owl_Clack()\nEnd Sub"),
        ("unknown-member", "Dim WithEvents Owl As Character\nPublic Sub Main()\nWait For Owl.Clack\nEnd Sub"),
        ("unknown-type", "Dim A As Long\nDim B As A"),
        ("unknown-type", "Sub P()\nEnd Sub\nDim B As P"),
        ("type-mismatch", "Public Sub Main()\nDim S As String\nS = 1\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim S As Long\nS = \"1\"\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim B As Boolean\nB = 1\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nIf 1 Then Sleep 1\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim S As String\nS = \"a\" + 1\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim B As Boolean\nB = True < False\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim B As Boolean\nB = True And 1\nEnd Sub"),
        ("type-mismatch", owl + "Public Sub Main()\nDim B As Boolean\nB = Owl = Owl\nEnd Sub"),
        ("type-mismatch", "Type T\nX As Long\nEnd Type\nPublic Sub Main()\nDim A As T, B As T, C As Boolean\nC = A = B\nEnd Sub"),
        ("type-mismatch", owl + "Dim R As Resource\nPublic Sub Main()\nDim B As Boolean\nB = Owl Is R\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nX = Len(5)\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nFor X = 1 To \"3\"\nNext\nEnd Sub"),
        ("type-mismatch", "Dim X As Long\nPublic Sub Main()\nFor X = 1 To 3\nNext\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim S As String\nFor S = 1 To 3\nNext\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nSelect Case True\nCase Is < False\nEnd Select\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nSelect Case 1\nCase \"a\"\nEnd Select\nEnd Sub"),
        ("type-mismatch", owl + "Public Sub Main()\nSet Owl = HostObject(\"editor\")\nEnd Sub"),
        ("type-mismatch", "Sub P()\nEnd Sub\nPublic Sub Main()\nDim X As Long\nX = P\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nX(1) = 2\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nWith X\nEnd With\nEnd Sub"),
        ("type-mismatch", "Type T\nX As Long\nEnd Type\nFunction F() As T\nEnd Function\nPublic Sub Main()\nWith F()\nEnd With\nEnd Sub"),
        ("type-mismatch", "Dim Owl As Character\nPublic Sub Main()\nWait For Owl.Click\nEnd Sub"),
        ("type-mismatch", "Dim WithEvents X As Long"),
        ("type-mismatch", "Dim WithEvents R As Resource"),
        ("type-mismatch", "Event E(ByVal O As Character)"),
        ("type-mismatch", "Const C As Character = 1"),
        ("type-mismatch", "Sub P(Optional O As Character = 1)\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nUnload X\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nReDim X(3)\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nErase X\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim A() As Long\nReDim A(3) As Integer\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim A() As Long, B() As Integer\nA = B\nEnd Sub"),
        ("too-many-arguments", "Dim WithEvents Bee As Character\nPublic Sub Main()\nDim N As Long\nWait For Bee.Click(N)\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nX = Err\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Double\nX = -\"a\"\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim X As Long\nX = Not \"a\"\nEnd Sub"),
        ("type-mismatch", "Public Sub Main()\nDim A(2) As Long, X As Long\nX = A\nEnd Sub"),
        ("byref-type-mismatch", proc + "Public Sub Main()\nDim I As Integer\nP I\nEnd Sub"),
        ("byref-type-mismatch", "Sub P(A() As Long)\nEnd Sub\nPublic Sub Main()\nDim B() As Integer\nP B\nEnd Sub"),
        ("byref-type-mismatch", "Sub P(A() As Long)\nEnd Sub\nPublic Sub Main()\nDim B As Long\nP B\nEnd Sub"),
        ("array-byval", "Sub P(ByVal A() As Long)\nEnd Sub"),
        ("record-byval", "Type T\nX As Long\nEnd Type\nSub P(ByVal V As T)\nEnd Sub"),
        ("array-fixed", "Dim A(3) As Long\nDim B() As Long\nPublic Sub Main()\nA = B\nEnd Sub"),
        ("redim-fixed", "Dim A(3) As Long\nPublic Sub Main()\nReDim A(5)\nEnd Sub"),
        ("index-count", "Dim A(3) As Long\nPublic Sub Main()\nA(1, 2) = 0\nEnd Sub"),
        ("index-count", "Type T\nC(1 To 4) As Long\nEnd Type\nPublic Sub Main()\nDim V As T\nV.C(1, 1) = 0\nEnd Sub"),
        ("recursive-type", "Type A\nX As B\nEnd Type\nType B\nY As A\nEnd Type"),
        ("recursive-type", "Type A\nX(1) As A\nEnd Type"),
        ("set-required", owl + "Public Sub Main()\nOwl = Nothing\nEnd Sub"),
        ("set-not-allowed", "Public Sub Main()\nDim X As Long\nSet X = 1\nEnd Sub"),
        ("set-not-allowed", owl + "Public Sub Main()\nSet Owl.Left = 1\nEnd Sub"),
        ("read-only", "Const C As Long = 1\nPublic Sub Main()\nC = 2\nEnd Sub"),
        ("read-only", owl + "Public Sub Main()\nOwl.Name = \"x\"\nEnd Sub"),
        ("read-only", "Public Sub Main()\nErr.Number = 5\nEnd Sub"),
        ("read-only", "Public Sub Main()\nPi = 3\nEnd Sub"),
        ("loop-variable-assigned", "Public Sub Main()\nDim I As Long\nFor I = 1 To 3\nI = 2\nNext\nEnd Sub"),
        ("loop-variable-assigned", "Sub Bump(N As Long)\nN = N + 1\nEnd Sub\nPublic Sub Main()\nDim I As Long\nFor I = 1 To 3\nBump I\nNext\nEnd Sub"),
        ("loop-variable-assigned", "Sub Bump(N As Long)\nTwice N\nEnd Sub\nSub Twice(M As Long)\nM = M * 2\nEnd Sub\nPublic Sub Main()\nDim I As Long\nFor I = 1 To 3\nBump I\nNext\nEnd Sub"),
        ("loop-variable-assigned", "Public Sub Main()\nDim I As Long\nFor I = 1 To 3\nFor I = 1 To 2\nNext\nNext\nEnd Sub"),
        ("invalid-exit", "Public Sub Main()\nExit Do\nEnd Sub"),
        ("invalid-exit", "Public Sub Main()\nExit Function\nEnd Sub"),
        ("invalid-exit", "Function F() As Long\nExit Sub\nEnd Function"),
        ("invalid-exit", "Public Sub Main()\nWhile True\nExit Do\nWend\nEnd Sub"),
        ("invalid-exit", "Public Sub Main()\nDo\nParallel\nBranch\nExit Do\nBranch\nSleep 1\nEnd Parallel\nLoop\nEnd Sub"),
        ("invalid-exit", "Public Sub Main()\nParallel\nBranch\nExit Sub\nBranch\nSleep 1\nEnd Parallel\nEnd Sub"),
        ("invalid-entry", "Public Function F() As Long\nEnd Function"),
        ("invalid-entry", "Public Sub Main(C As Character)\nEnd Sub"),
        ("invalid-entry", "Public Sub Main(A() As Long)\nEnd Sub"),
        ("unknown-label", "Public Sub Main()\nOn Error GoTo Nowhere\nEnd Sub"),
        ("unknown-label", "Public Sub Main()\nOn Error GoTo L\nIf True Then\nL:\nEnd If\nEnd Sub"),
        ("unknown-label", "Public Sub Main()\nOn Error GoTo L\nParallel\nBranch\nL:\nSleep 1\nBranch\nSleep 1\nEnd Parallel\nEnd Sub"),
        ("missing-argument", proc + "Public Sub Main()\nP\nEnd Sub"),
        ("missing-argument", owl + "Public Sub Main()\nOwl.Play\nEnd Sub"),
        ("missing-argument", "Public Sub Main()\nDim S As String\nS = Left$(S)\nEnd Sub"),
        ("missing-argument", "Public Sub Main()\nErr.Raise\nEnd Sub"),
        ("unknown-argument", proc + "Public Sub Main()\nP Y:=1\nEnd Sub"),
        ("unknown-argument", "Public Sub Main()\nDim S As String\nS = Left$(S, Length:=1)\nEnd Sub"),
        ("unknown-argument", "Public Sub Main()\nRandomize Seed:=1\nEnd Sub"),
        ("unknown-argument", "Public Sub Main()\nErr.Raise Number:=5\nEnd Sub"),
        ("duplicate-argument", proc + "Public Sub Main()\nP 1, X:=2\nEnd Sub"),
        ("duplicate-argument", owl + "Public Sub Main()\nOwl.Play Animation:=\"a\", Animation:=\"b\"\nEnd Sub"),
        ("too-many-arguments", proc + "Public Sub Main()\nP 1, 2\nEnd Sub"),
        ("too-many-arguments", owl + "Public Sub Main()\nOwl.Stop 1\nEnd Sub"),
        ("too-many-arguments", "Public Sub Main()\nDim X As Double\nX = Sqr(1, 2)\nEnd Sub"),
        ("too-many-arguments", "Public Sub Main()\nDim X As Double\nX = Pi(1)\nEnd Sub"),
        ("dynamic-name", owl + "Public Sub Main()\nDim N As String\nN = \"owl\"\nSet Owl = LoadCharacter(N)\nEnd Sub"),
        ("dynamic-name", "Public Sub Main()\nDim S As String, N As String\nS = LoadResString(N)\nEnd Sub"),
        ("with-required", owl + "Public Sub Main()\n.Show\nEnd Sub"),
        ("with-required", "Public Sub Main()\nDim X As Long\nX = .Left\nEnd Sub"),
        ("handler-signature", "Dim WithEvents Owl As Character\nPrivate Sub Owl_Click(X As Long)\nEnd Sub"),
        ("handler-signature", "Dim WithEvents Owl As Character\nPublic Sub Owl_Click()\nEnd Sub"),
        ("handler-signature", "Dim WithEvents Owl As Character\nPrivate Function Owl_Click() As Long\nEnd Function"),
        ("event-observed-twice", "Dim WithEvents Owl As Character\nPrivate Sub Owl_Click()\nEnd Sub\nPublic Sub Main()\nWait For Owl.Click\nEnd Sub"),
        ("event-observed-twice", "Dim WithEvents Owl As Character\nPublic Sub Main()\nParallel\nBranch\nWait For Owl.Click\nBranch\nWait For Owl.Click\nEnd Parallel\nEnd Sub"),
        ("character-conflict", owl + "Public Sub Main()\nParallel\nBranch\nOwl.Show\nBranch\nOwl.Hide\nEnd Parallel\nEnd Sub"),
        ("character-conflict", owl + "Sub Greet()\nOwl.Speak \"Hi\"\nEnd Sub\nPublic Sub Main()\nParallel\nBranch\nGreet\nBranch\nOwl.Left = 3\nEnd Parallel\nEnd Sub"),
        ("character-conflict", owl + "Sub Greet(C As Character)\nC.Speak \"Hi\"\nEnd Sub\nPublic Sub Main()\nParallel\nBranch\nGreet Owl\nBranch\nOwl.DismissBalloon\nEnd Parallel\nEnd Sub"),
        ("branch-assignment", "Dim N As Long\nPublic Sub Main()\nParallel\nBranch\nN = 1\nBranch\nN = 2\nEnd Parallel\nEnd Sub"),
        ("branch-assignment", "Public Sub Main()\nDim A(3) As Long\nParallel\nBranch\nA(1) = 1\nBranch\nErase A\nEnd Parallel\nEnd Sub"),
        ("branch-assignment", "Sub Count()\nStatic N As Long\nN = N + 1\nEnd Sub\nPublic Sub Main()\nParallel\nBranch\nCount\nBranch\nCount\nEnd Parallel\nEnd Sub"),
        ("branch-assignment", "Sub Bump(X As Long)\nX = X + 1\nEnd Sub\nPublic Sub Main()\nDim N As Long\nParallel\nBranch\nBump N\nBranch\nN = 5\nEnd Parallel\nEnd Sub"),
        ("invalid-in-branch", "Public Sub Main()\nParallel\nBranch\nDoEvents\nBranch\nSleep 1\nEnd Parallel\nEnd Sub"),
        ("invalid-in-branch", "Sub Quit()\nEnd\nEnd Sub\nPublic Sub Main()\nParallel\nBranch\nQuit\nBranch\nSleep 1\nEnd Parallel\nEnd Sub"),
        ("invalid-doevents", "Dim WithEvents Owl As Character\nPrivate Sub Owl_Click()\nDoEvents\nEnd Sub"),
        ("invalid-doevents", "Dim WithEvents Owl As Character\nSub Pump()\nDoEvents\nEnd Sub\nPrivate Sub Owl_Click()\nPump\nEnd Sub"),
        ("constant-required", "Dim N As Long\nConst C As Long = N"),
        ("constant-required", "Public Sub Main()\nDim N As Long\nDim A(N) As Long\nA(0) = 1\nEnd Sub"),
        ("constant-required", "Sub P(Optional X As Long = Rnd)\nEnd Sub"),
        ("constant-required", "Const C As String = UCase$(\"a\")"),
        ("constant-error", "Const C As Integer = 200 * 200"),
        ("constant-error", "Const C As Byte = 256"),
        ("constant-error", "Const A As Long = B\nConst B As Long = A"),
        ("constant-error", "Dim A(5 To 1) As Long"),
        ("constant-error", "Sub P(Optional ByVal X As Byte = 300)\nEnd Sub"),
        ("constant-error", "Const S As String = Chr$(-1)"),
        ("limit-exceeded", "Dim A(1, 1, 1, 1, 1, 1, 1, 1, 1) As Long"),
        ("limit-exceeded", "Dim A(1000000) As Long"),
        ("limit-exceeded", "Dim A(999999) As Long\nDim B(1) As Long"),
        ("limit-exceeded", "Type T\nA(999999) As Long\nB(1) As Long\nEnd Type"),
        ("limit-exceeded", "Sub P(A As Long, B As Long, C As Long, D As Long, E As Long, F As Long, G As Long, H As Long, I As Long, J As Long, K As Long, L As Long, M As Long, N As Long, O As Long, Q As Long, R As Long)\nEnd Sub"),
        ("limit-exceeded", "Public Sub Main()\nParallel\nBranch\nBranch\nBranch\nBranch\nBranch\nBranch\nBranch\nBranch\nBranch\nEnd Parallel\nEnd Sub"),
        ("limit-exceeded", "Dim E As CodeEditor\nPublic Sub Main()\nE.Run 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17\nEnd Sub"),
    ]

    @Test(arguments: cases)
    func reports(_ code: String, _ script: String) { #expect(BT.codes(script).contains(code), "\(BT.codes(script))") }

    static let warnings: [(String, String)] = [
        ("unreachable-code", "Public Sub Main()\nExit Sub\nSleep 1\nEnd Sub"),
        ("unreachable-code", "Public Sub Main()\nEnd\nSleep 1\nEnd Sub"),
        ("unused-variable", "Public Sub Main()\nDim X As Long\nEnd Sub"),
        ("unused-variable", "Dim X As Long"),
        ("unchecked-member", "Dim E As CodeEditor\nPublic Sub Main()\nE.HighlightLine 3\nEnd Sub"),
        ("unchecked-member", "Dim WithEvents E As CodeEditor\nPrivate Sub E_Changed()\nEnd Sub"),
        ("state-preempted", owl + "Public Sub Main()\nOwl.PlayState \"Idling\"\nOwl.Play \"Wave\"\nEnd Sub"),
        ("state-preempted", owl + "Public Sub Main()\nDim N As Long\nOwl.PlayState \"Idling\"\nN = 1\nOwl.DismissBalloon\nOwl.Speak \"x\"\nEnd Sub"),
    ]

    @Test(arguments: warnings)
    func warns(_ code: String, _ script: String) {
        let diagnostics = BT.diagnostics(script)
        let matching = diagnostics.filter { $0.code == code }
        #expect(matching.count == 1 && matching[0].severity == .warning, "\(diagnostics)")
        #expect(!diagnostics.contains { $0.isError })
    }

    @Test(arguments: ["Owl.PlayState \"Idling\"\nSleep 10\nOwl.Play \"Wave\"", "Owl.PlayState \"Idling\"\nOwl.Stop\nOwl.Play \"Wave\"",
                      "Owl.PlayState \"Idling\"\nFox.Play \"Wave\"\nOwl.Play \"Wave\"", "Owl.PlayState \"Idling\"\nIf True Then Owl.Play \"Wave\""])
    func statePreemptedNeedsNoBlockingStatementBetween(_ statements: String) {
        #expect(!BT.codes(owl + "Dim Fox As Character\nPublic Sub Main()\n" + statements + "\nEnd Sub").contains("state-preempted"))
    }

    @Test func diagnosticsCarryCategorySeverityAndStatementId() throws {
        let diagnostics = BT.diagnostics("Public Sub Main()\nSleep 1\nX = 1\nEnd Sub")
        try #require(diagnostics.count == 1)
        let d = diagnostics[0]
        #expect(d.code == "unknown-name" && d.category == .static && d.severity == .error && d.statementId == 1)
        #expect(d.span.startLine == 4 && d.span.startColumn == 1)
    }

    @Test func parallelConflictsAreReportedAtTheParallelStatementWithRelatedSpans() throws {
        let diagnostics = BT.diagnostics(owl + "Public Sub Main()\n  Parallel\n  Branch\n    Owl.Show\n  Branch\n    Owl.Hide\n  End Parallel\nEnd Sub")
        try #require(diagnostics.count == 1)
        #expect(diagnostics[0].code == "character-conflict")
        #expect(diagnostics[0].span.startLine == 4 && diagnostics[0].span.startColumn == 3)
        #expect(diagnostics[0].relatedSpans.map(\.startLine) == [6, 8])
    }

    @Test func validateReturnsOnlyParseDiagnosticsForTreesWithParseErrors() {
        let tree = CharacterScript.parse("Version 1.0\nPublic Sub Main()\nX = (\nY = 1\nEnd Sub\n").tree!
        #expect(CharacterScript.validate(tree).map(\.code) == tree.diagnostics.map(\.code))
    }

    @Test(arguments: [
        "Dim N As Long\nPublic Sub Main()\nParallel\nBranch\nN = 1\nBranch\nDim M As Long\nM = N\nEnd Parallel\nEnd Sub",
        "Public Sub Main()\nParallel\nBranch\nDim A As Long\nA = 1\nBranch\nDim B As Long\nB = 2\nEnd Parallel\nEnd Sub",
        "Dim Owl As Character\nPublic Sub Main()\nParallel\nBranch\nOwl.Play \"Wave\"\nBranch\nOwl.Stop\nDim X As Double\nX = Owl.Left\nEnd Parallel\nEnd Sub",
        "Sub Show(ByVal X As Long)\nEnd Sub\nPublic Sub Main()\nDim N As Long\nParallel\nBranch\nShow N\nBranch\nN = 1\nEnd Parallel\nEnd Sub",
        "Sub Look(X As Long)\nDim Y As Long\nY = X\nEnd Sub\nPublic Sub Main()\nDim N As Long\nParallel\nBranch\nLook N\nBranch\nN = 1\nEnd Parallel\nEnd Sub",
    ])
    func parallelAllowsReadsControlOperationsAndBranchLocals(_ script: String) { #expect(BT.codes(script).isEmpty) }
}

/// Resolution against an environment (CharacterScript.md §16.3 resolve codes) and interface descriptions (host codes).
@Suite("Binding: resolve diagnostics") struct ResolveDiagnosticTests {
    static let cases: [(String, String)] = [
        ("character-unresolved", owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"nobody\")\nEnd Sub"),
        ("unknown-animation", owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"owl\")\nOwl.Play \"Dacne\"\nEnd Sub"),
        ("unknown-animation", owl + "Const A As String = \"Da\"\nPublic Sub Main()\nSet Owl = LoadCharacter(\"owl\")\nOwl.Play A & \"cne\"\nEnd Sub"),
        ("unknown-animation", "Public Sub Main()\nDim C(2) As Character\nSet C(1) = LoadCharacter(\"owl\")\nWith C(1)\n.Play \"Nope\"\nEnd With\nEnd Sub"),
        ("unknown-state", owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"owl\")\nOwl.PlayState \"Flying\"\nEnd Sub"),
        ("resource-unresolved", "Public Sub Main()\nDim R As Resource\nSet R = LoadResource(\"missing\")\nEnd Sub"),
        ("resource-unresolved", "Public Sub Main()\nDim S As String\nS = LoadResString(\"missing\")\nEnd Sub"),
        ("resource-type", "Public Sub Main()\nDim S As String\nS = LoadResString(\"intro-audio\")\nEnd Sub"),
        ("resource-type", owl + "Public Sub Main()\nDim R As Resource\nSet R = LoadResource(\"welcome-text\")\nOwl.Speak \"Hi\", Audio:=R\nEnd Sub"),
        ("host-object-missing", editor + "Public Sub Main()\nSet Editor = HostObject(\"terminal\")\nEnd Sub"),
        ("host-object-missing", owl + "Public Sub Main()\nSet Owl = HostCharacter(\"narrator\")\nEnd Sub"),
        ("type-mismatch", editor + "Public Sub Main()\nDim N As Long\nWait For Editor.RunFinished(N)\nEnd Sub"),
        ("unknown-member", editor + "Public Sub Main()\nEditor.Compile\nEnd Sub"),
        ("unknown-member", editor + "Private Sub Editor_Saved()\nEnd Sub"),
        ("read-only", editor + "Public Sub Main()\nEditor.CurrentLine = 3\nEnd Sub"),
        ("handler-signature", editor + "Private Sub Editor_LineChanged(ByVal Line As Integer)\nEnd Sub"),
        ("handler-signature", editor + "Private Sub Editor_LineChanged(Line As Long)\nEnd Sub"),
        ("type-mismatch", editor + "Public Sub Main()\nEditor.HighlightLine \"one\"\nEnd Sub"),
        ("missing-argument", editor + "Public Sub Main()\nEditor.ShowHint\nEnd Sub"),
    ]

    @Test(arguments: cases)
    func reports(_ code: String, _ script: String) { #expect(BT.codes(script, BT.exampleEnvironment).contains(code)) }

    @Test func resolveCodesHaveTheResolveCategory() {
        let d = BT.diagnostics(owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"nobody\")\nEnd Sub", BT.exampleEnvironment)
        #expect(d.count == 1 && d[0].category == .resolve && d[0].span.startLine == 4 && d[0].span.startColumn == 25)
    }

    @Test func invalidAndUnplayableNames() {
        var env = BT.exampleEnvironment
        env.characters = [ScriptCharacterDescription(id: "owl", animations: ["Wave", "Fly"], states: ["Idling", "Hiding"], unavailableAnimations: ["Fly"], unusableStates: ["Hiding"]),
                          ScriptCharacterDescription(id: "broken", animations: [], states: [], isInvalid: true)]
        #expect(BT.codes(owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"broken\")\nEnd Sub", env).contains("character-invalid"))
        #expect(BT.codes(owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"owl\")\nOwl.Play \"fly\"\nEnd Sub", env).contains("unavailable-animation"))
        #expect(BT.codes(owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"owl\")\nOwl.PlayState \"Hiding\"\nEnd Sub", env).contains("state-unusable"))
        #expect(BT.codes(owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"owl\")\nOwl.Play \"WAVE\"\nEnd Sub", env).isEmpty)
    }

    @Test func interfaceMismatch() {
        let other = ScriptInterfaceDescription.fromJson(#"{ "interface": "Terminal", "members": [], "events": [] }"#).description!
        let env = ScriptEnvironment(interfaces: [BT.codeEditor, other], hostObjects: [ScriptHostObjectDescription(name: "editor", interface: "Terminal")])
        #expect(BT.codes(editor + "Public Sub Main()\nSet Editor = HostObject(\"editor\")\nEnd Sub", env).contains("interface-mismatch"))
    }

    @Test func computedNamesAreUncheckedWarnings() {
        let d = BT.diagnostics(owl + "Public Sub Main()\nDim N As String\nN = \"Wave\"\nSet Owl = LoadCharacter(\"owl\")\nOwl.Play N\nEnd Sub", BT.exampleEnvironment)
        #expect(d.map { "\($0.code) \($0.isError)" } == ["unchecked-name false"])
    }

    @Test(arguments: [
        "Sub Pick(C As Character)\nC.Play \"Nope\"\nEnd Sub\nPublic Sub Main()\nSet Owl = LoadCharacter(\"owl\")\nPick Owl\nEnd Sub",
        "Public Sub Main()\nSet Owl = HostCharacter(\"guide\")\nOwl.Play \"Nope\"\nEnd Sub",
        "Public Sub Main()\nIf Rnd < 0.5 Then Set Owl = LoadCharacter(\"owl\") Else Set Owl = HostCharacter(\"guide\")\nOwl.Play \"Nope\"\nEnd Sub",
    ])
    func namesAreCheckedOnlyWhenTheCharacterIsKnown(_ body: String) { #expect(BT.codes(owl + body, BT.exampleEnvironment).isEmpty) }

    @Test func animationMissingInOneOfSeveralCandidatesIsNotAnError() {
        let env = ScriptEnvironment(characters: [ScriptCharacterDescription(id: "owl", animations: ["Wave"], states: []),
                                                 ScriptCharacterDescription(id: "fox", animations: ["Jump"], states: [])])
        let pick = owl + "Public Sub Main()\nIf Rnd < 0.5 Then Set Owl = LoadCharacter(\"owl\") Else Set Owl = LoadCharacter(\"fox\")\nOwl.Play "
        #expect(BT.codes(pick + "\"Wave\"\nEnd Sub", env).isEmpty)
        #expect(BT.codes(pick + "\"Sit\"\nEnd Sub", env).contains("unknown-animation"))
    }

    @Test func nothingIsResolvedWithoutTheEnvironmentMember() {
        #expect(BT.codes(owl + "Public Sub Main()\nSet Owl = LoadCharacter(\"nobody\")\nOwl.Play \"Nope\"\nDim S As String\nS = LoadResString(\"x\")\nSet Owl = HostCharacter(\"x\")\nEnd Sub", ScriptEnvironment()).isEmpty)
    }

    @Test func uncheckedHostMembersAreNeverValid() {
        let tree = CharacterScript.parse("Version 1.0\n" + editor + "Public Sub Main()\nSet Editor = HostObject(\"editor\")\nEditor.HighlightLine 1\nEnd Sub\n").tree!
        #expect(CharacterScript.validate(tree).map(\.code) == ["unchecked-member"])
        #expect(!CharacterScript.bind(tree).program.isExecutable)
        #expect(CharacterScript.bind(tree, environment: BT.exampleEnvironment).program.isExecutable)
    }

    @Test(arguments: [
        #"{ "interface": "X", "members": [ { "name": "M", "kind": "sub", "parameters": [ { "name": "A", "type": "Long", "byRef": true } ] } ], "events": [] }"#,
        #"{ "interface": "X", "members": [ { "name": "M", "kind": "sub", "parameters": [ { "name": "A", "type": "Character" } ] } ], "events": [] }"#,
        #"{ "interface": "X", "members": [ { "name": "M", "kind": "sub", "parameters": [] }, { "name": "m", "kind": "sub", "parameters": [] } ], "events": [] }"#,
        #"{ "interface": "X", "members": [], "events": [], "extra": 1 }"#,
        #"{ "interface": "X", "members": [ { "name": "P", "kind": "property", "type": "Long", "access": "write" } ], "events": [] }"#,
        "not json",
        #"{ "interface": "X", "interface": "Y", "members": [], "events": [] }"#,
        #"{ "interface": "X", "members": [ { "name": "M", "kind": "sub", "kind": "function", "returns": "Long", "parameters": [] } ], "events": [] }"#,
    ])
    func invalidInterfaceDescriptions(_ json: String) {
        let (description, diagnostics) = ScriptInterfaceDescription.fromJson(json)
        #expect(description == nil)
        #expect(!diagnostics.isEmpty && diagnostics.allSatisfy { $0.code == "interface-invalid" && $0.category == .host })
    }

    @Test func interfaceWithSeventeenParametersIsInvalid() {
        let parameters = (1...17).map { #"{ "name": "P\#($0)", "type": "Long" }"# }.joined(separator: ", ")
        let (description, diagnostics) = ScriptInterfaceDescription.fromJson(#"{ "interface": "X", "members": [ { "name": "M", "kind": "sub", "parameters": [ \#(parameters) ] } ], "events": [] }"#)
        #expect(description == nil && diagnostics.contains { $0.code == "interface-invalid" })
    }
}

/// Positions and follow-on rules settled by the first conformance triage (decisions H.1, I.3, I.5, I.6, I.7; CS §16.3).
@Suite("Binding: triage") struct TriageTests {
    @Test func builtinNamesAreDuplicateDeclarations() {
        #expect(BT.found("Const Pi As Double = 3.14\nPublic Sub Main()\nEnd Sub") == ["duplicate-declaration 2:7"])
    }

    @Test func nineDimensionsAtTheDeclaredNameWithoutFollowOns() {
        #expect(BT.found("Public Sub Main()\nDim a(1, 1, 1, 1, 1, 1, 1, 1, 1) As Byte\na(0, 0, 0, 0, 0, 0, 0, 0, 0) = 1\nEnd Sub") == ["limit-exceeded 3:5"])
    }

    @Test func reDimWithNineDimensionsIsNotAStaticError() {
        #expect(BT.found("Public Sub Main()\nDim a() As Byte\nReDim a(1, 1, 1, 1, 1, 1, 1, 1, 1)\nEnd Sub").isEmpty)
    }

    @Test func seventeenParametersAtTheProcedureHeader() {
        let parameters = (1...17).map { "ByVal P\($0) As Long" }.joined(separator: ", ")
        #expect(BT.found("Private Sub Many(\(parameters))\nEnd Sub") == ["limit-exceeded 2:1"])
    }

    @Test func loopVariableAssignedThroughByRefAtTheArgument() {
        #expect(BT.found("Public Sub Main()\nDim i As Long\nFor i = 1 To 3\n    Show i\n    Inc    i\nNext\nEnd Sub\nPrivate Sub Inc(N As Long)\nN = N + 1\nEnd Sub\nPrivate Sub Show(N As Long)\nDim M As Long\nM = N\nEnd Sub")
                == ["loop-variable-assigned 6:12"])
    }

    @Test func missingTypeGivesNoUnusedVariable() {
        #expect(BT.found("Public Sub Main()\nDim b As Long\nDim a, c As Long\nb = c\nEnd Sub") == ["missing-type 4:5"])
    }

    @Test func recursiveTypeAtEveryFieldOfTheCycle() {
        #expect(BT.found("Private Type Node\n    Value As Long\n    Child As Node\nEnd Type\nPublic Sub Main()\nEnd Sub") == ["recursive-type 4:5"])
        #expect(BT.found("Private Type Outer\n    Inner As Middle\nEnd Type\nPrivate Type Middle\n    Back As Outer\nEnd Type\nPublic Sub Main()\nEnd Sub")
                == ["recursive-type 3:5", "recursive-type 6:5"])
        #expect(BT.found("Private Type User\n    N As Node\nEnd Type\nPrivate Type Node\n    Value As Long\n    Child As Node\nEnd Type\nPublic Sub Main()\nEnd Sub")
                == ["recursive-type 7:5"])
        #expect(BT.found("Private Type A\n    X(1 To 2) As A\nEnd Type\nPublic Sub Main()\nEnd Sub") == ["recursive-type 3:5"])
    }

    @Test func recordOverTheCellLimitAtTheTypeNameAndOversizeField() {
        #expect(BT.found("Private Type Big\n    A(1 To 600000) As Byte\n    B(1 To 600000) As Byte\nEnd Type\nPrivate Type Wide\n    C(1000000) As Byte\nEnd Type\nPublic Sub Main()\nEnd Sub")
                == ["limit-exceeded 2:14", "limit-exceeded 6:14", "limit-exceeded 7:5"])
    }

    @Test func unknownTypeNamesAreHostInterfaceTypes() {
        let script = "Dim T As Terminal\nPublic Sub Main()\nT.Run\nEnd Sub\nPrivate Function Make() As Pointt\nEnd Function\nSub P(X As Gadget)\nEnd Sub"
        let plain = BT.found(script)
        #expect(!plain.contains { $0.hasPrefix("unknown-type") || $0.hasPrefix("unknown-interface") })
        #expect(plain.contains { $0.hasPrefix("unchecked-member") })
        #expect(BT.found(script, ScriptEnvironment(interfaces: [])).filter { $0.hasPrefix("unknown-type") } == ["unknown-type 2:10", "unknown-type 6:28", "unknown-type 8:12"])
        #expect(BT.found(script, BT.exampleEnvironment).filter { $0.hasPrefix("unknown-type 6:") } == ["unknown-type 6:28"])
    }

    @Test func unknownInterfaceIsForAHostObjectBindingWithAnUndescribedInterface() {
        let env = ScriptEnvironment(interfaces: [BT.codeEditor], hostObjects: [ScriptHostObjectDescription(name: "editor", interface: "CodeEditor"),
                                                                              ScriptHostObjectDescription(name: "term", interface: "Terminal")])
        #expect(BT.found("Dim E As CodeEditor\nPublic Sub Main()\nSet E = HostObject(\"editor\")\nEnd Sub", env).isEmpty)
        #expect(BT.found("Dim E As CodeEditor\nPublic Sub Main()\nSet E = HostObject(\"term\")\nEnd Sub", env) == ["unknown-interface 4:20"])
    }

    @Test(arguments: ["Dim D As Double\nD = CDbl(\"1,5\")", "Dim D As Double\nD = 1 / 0", "Dim I As Integer\nI = 200 * 200", "Dim B As Byte\nB = 256",
                      "Dim S As String\nS = Chr$(-1)", "Dim L As Long\nL = -(-2147483647 - 1)"])
    func failingConstantExpressionsOutsideConstantsRunAndFailAtRunTime(_ statements: String) {
        #expect(BT.mainCodes(statements).isEmpty)
        let value = (BT.mainStatements(statements)[0] as! BoundAssignment).value
        #expect(value.constant == nil)
        #expect(!(value is BoundError))
    }

    @Test(arguments: ["Const C As Double = CDbl(\"1,5\")", "Dim A(1 To CInt(40000)) As Long", "Sub P(Optional ByVal X As Integer = 200 * 200)\nEnd Sub"])
    func failingConstantsBoundsAndDefaultsAreConstantErrors(_ declarations: String) { #expect(BT.codes(declarations).contains("constant-error")) }
}
