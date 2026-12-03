// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic

/// The approved examples bind without diagnostics in a suitable environment, and without errors when nothing is resolved.
@Suite("Binding: examples") struct ExampleBindingTests {
    @Test(arguments: ST.exampleNames)
    func validatesWithoutDiagnosticsInItsEnvironment(_ name: String) {
        let tree = CharacterScript.parse(ST.example(name)).tree!
        let diagnostics = CharacterScript.validate(tree, environment: BT.exampleEnvironment)
        #expect(diagnostics.isEmpty, "\(diagnostics)")
        let program = CharacterScript.bind(tree, environment: BT.exampleEnvironment).program
        #expect(program.isExecutable)
        #expect(!program.procedures.filter(\.isEntry).isEmpty)
    }

    @Test(arguments: ST.exampleNames)
    func validatesWithoutErrorsWithoutEnvironment(_ name: String) {
        let diagnostics = CharacterScript.validate(CharacterScript.parse(ST.example(name)).tree!)
        #expect(diagnostics.allSatisfy { $0.code == "unchecked-member" && !$0.isError }, "\(diagnostics)")
    }

    @Test(arguments: ST.exampleNames)
    func everyExampleStatementIsBoundOnce(_ name: String) {
        let tree = CharacterScript.parse(ST.example(name)).tree!
        let program = CharacterScript.bind(tree, environment: BT.exampleEnvironment).program
        let executable = tree.statements.filter { !($0 is DimStatement || $0 is StaticStatement || $0 is ConstStatement) }.map(\.statementId)
        #expect(executable.sorted() == program.statementsById.keys.sorted())
    }
}

/// The typing tables of CharacterScript.md §6.2–§6.6 and constant evaluation (§5.1).
@Suite("Binding: typing") struct TypingTests {
    static let vars = "Dim Y As Byte, I As Integer, L As Long, S As Single, D As Double, T As String, F As Boolean\n"
    static let names = ["Y", "I", "L", "S", "D"]
    static let types: [ScriptScalarType] = [.byte, .integer, .long, .single, .double]

    /// Binds `expression` in Main with the variables above and returns it without the numeric conversion of the assignment.
    static func bind(_ expression: String, _ target: String = "Double") -> BoundExpression {
        let program = BT.program(vars + "\nPublic Sub Main()\nDim R As \(target)\nY = 1: I = 1: L = 1: S = 1: D = 1: T = \"\": F = False\nR = \(expression)\nEnd Sub\n")
        let value = (program.entry("Main")!.body!.statements.last as! BoundAssignment).value
        if let c = value as? BoundConversion, c.kind == .numeric, c.syntax.parent is AssignmentStatement { return c.operand }
        return value
    }

    static func typeOf(_ expression: String, _ target: String = "Double") -> ScriptScalarType? { bind(expression, target).type.scalarOf }

    @Test func addSubtractMultiply() {
        for a in 0..<5 {
            for b in 0..<5 {
                let single = (Self.types[a], Self.types[b]) == (.single, .long) || (Self.types[a], Self.types[b]) == (.long, .single)
                let expected: ScriptScalarType = single ? .double : max(Self.types[a], Self.types[b])
                for op in ["+", "-", "*"] {
                    let e = Self.bind("\(Self.names[a]) \(op) \(Self.names[b])") as! BoundBinary
                    #expect(e.type.scalarOf == expected && e.left.type.scalarOf == expected && e.right.type.scalarOf == expected)
                }
            }
        }
    }

    @Test func division() {
        for a in 0..<5 {
            for b in 0..<5 {
                let single = Self.types[a] == .single && [0, 1, 3].contains(b) || Self.types[b] == .single && [0, 1, 3].contains(a)
                #expect(Self.typeOf("\(Self.names[a]) / \(Self.names[b])") == (single ? .single : .double))
            }
        }
    }

    @Test func integerDivisionModuloAndBitwise() {
        for a in 0..<5 {
            for b in 0..<5 {
                let expected: ScriptScalarType = a == 0 && b == 0 ? .byte : a <= 1 && b <= 1 ? .integer : .long
                for op in ["\\", "Mod", "And", "Xor"] { #expect(Self.typeOf("\(Self.names[a]) \(op) \(Self.names[b])") == expected) }
            }
        }
        #expect(Self.typeOf("F Or F", "Boolean") == .boolean)
        #expect(Self.typeOf("F Imp F Eqv F", "Boolean") == .boolean)
    }

    @Test func unaryOperators() {
        #expect(Self.typeOf("-Y") == .integer)
        #expect(Self.typeOf("-S") == .single)
        #expect(Self.typeOf("Not Y") == .byte)
        #expect(Self.typeOf("Not D") == .long)
        #expect(Self.typeOf("Not F", "Boolean") == .boolean)
        let negate = Self.bind("-Y") as! BoundUnary
        #expect(negate.op == .negate && negate.operand is BoundConversion)
    }

    @Test func powerComparisonConcatenation() throws {
        let power = try #require(Self.bind("I ^ Y") as? BoundBinary)
        #expect(power.op == .power && power.left.type.scalarOf == .double && power.right.type.scalarOf == .double)
        let compare = try #require(Self.bind("S = D", "Boolean") as? BoundBinary)
        #expect(compare.op == .equal && compare.left.type.scalarOf == .double && compare.type.scalarOf == .boolean)
        #expect((Self.bind("T < T", "Boolean") as? BoundBinary)?.left.type.scalarOf == .string)
        let join = try #require(Self.bind("T & L & F", "String") as? BoundBinary)
        #expect(join.op == .concatenate && (join.right as? BoundConversion)?.kind == .explicit)
        #expect((Self.bind("T + T", "String") as? BoundBinary)?.op == .concatenate)
        #expect(Self.bind("Nothing Is Nothing", "Boolean") is BoundIs)
    }

    @Test func assignmentConvertsNumbersImplicitly() throws {
        let statements = BT.mainStatements("Dim N As Integer, X As Double\nX = 2.5\nN = X")
        let value = try #require((statements[1] as! BoundAssignment).value as? BoundConversion)
        #expect(value.kind == .numeric && value.target.scalar == .integer)
    }

    static let constants: [(String, String, ScriptValue)] = [
        ("Long", "7 \\ 2", .long(3)), ("Long", "-7 Mod 3", .long(-1)), ("Double", "2 ^ 10", .double(1024)!), ("Double", "7 / 2", .double(3.5)!),
        ("Integer", "CInt(2.5)", .integer(2)), ("Integer", "CInt(3.5)", .integer(4)), ("Long", "&HFFFF", .long(65535)), ("Long", "&HFFFFFFFF", .long(-1)),
        ("Long", "Not 10", .long(-11)), ("Long", "Len(\"abc\") + Abs(-2)", .long(5)), ("String", "\"a\" & 1 & True", .string("a1True")),
        ("String", "Chr$(65) & vbTab", .string("A\t")), ("Boolean", "1 < 2 And Not False", .boolean(true)), ("Double", "Pi", .double(Double.pi)!),
        ("Single", "CSng(0.1)", .single(0.1)!), ("Byte", "CByte(255)", .byte(255)),
    ]

    @Test(arguments: constants)
    func constantExpressionsAreEvaluated(_ type: String, _ expression: String, _ expected: ScriptValue) throws {
        let program = BT.program("Const C As \(type) = \(expression)\nPublic Sub Main()\nDim X As \(type)\nX = C\nEnd Sub\n")
        let literal = try #require((program.entry("Main")!.body!.statements[0] as! BoundAssignment).value as? BoundLiteral)
        #expect(literal.value == expected)
        #expect(literal.constant == expected)
    }

    @Test func literalTypes() {
        #expect(Self.typeOf("32767 + Y") == .integer)
        #expect(Self.typeOf("32768 + Y") == .long)
        #expect(Self.typeOf("2147483648 + Y") == .double)
        #expect(Self.typeOf("1.5 + Y") == .double)
        #expect(Self.typeOf("&H1 + Y") == .long)
    }

    @Test func nonConstantBuiltinsAreBoundWithFilledDefaults() throws {
        let instr = try #require(Self.bind("InStr(T, \"a\")", "Long") as? BoundBuiltinCall)
        #expect(instr.function == .inStr && instr.arguments.count == 3 && (instr.arguments[0] as? BoundLiteral)?.value == .long(1))
        #expect((Self.bind("InStrRev(T, \"a\")", "Long") as? BoundBuiltinCall)?.arguments[2].constant == .long(-1))
        #expect((Self.bind("Replace(T, \"a\", \"b\")", "String") as? BoundBuiltinCall)?.arguments.count == 5)
        let round = try #require(Self.bind("Round(S)", "Single") as? BoundBuiltinCall)
        #expect(round.type.scalarOf == .single && round.arguments.count == 2)
        #expect((Self.bind("Mid$(T, 2)", "String") as? BoundBuiltinCall)?.arguments.count == 2)
        #expect((Self.bind("String$(3, 65)", "String") as? BoundBuiltinCall)?.function == .stringOfCode)
        #expect((Self.bind("String(3, T)", "String") as? BoundBuiltinCall)?.function == .stringOfString)
        #expect(Self.typeOf("Sgn(D)", "Integer") == .integer)
        #expect(Self.typeOf("Int(S)", "Single") == .single)
        #expect((Self.bind("Rnd", "Single") as? BoundIntrinsicCall)?.intrinsic == .rnd)
        #expect((Self.bind("CLng(T)", "Long") as? BoundConversion)?.kind == .explicit)
        #expect((Self.bind("CStr(D)", "String") as? BoundConversion)?.kind == .explicit)
    }
}

/// The bound tree: statement forms, storage layout, arguments, labels, analyses and facts.
@Suite("Binding: bound program") struct BoundProgramTests {
    static let decls = """
        Type Point
            X As Double
            Y As Double
        End Type
        Dim Owl As Character
        Dim WithEvents Editor As CodeEditor
        Dim Values() As Long
        Dim Path(1 To 3) As Point
        Event Done(ByVal Score As Long)
        Sub Bump(N As Long)
            N = N + 1
        End Sub
        """

    static let forms: [(String, String)] = [
        ("Dim N As Long\nN = 1", "BoundAssignment"), ("Dim N As Long\nLet N = 1", "BoundAssignment"), ("Path(1).X = 2", "BoundAssignment"),
        ("Dim P As Point\nP = Path(2)", "BoundAssignment"), ("Dim A() As Long\nA = Values", "BoundAssignment"),
        ("Set Owl = LoadCharacter(\"owl\")", "BoundSet"), ("Set Editor = HostObject(\"editor\")", "BoundSet"),
        ("Owl.Left = 10", "BoundPropertyAssignment"), ("Editor.ReadOnly = True", "BoundPropertyAssignment"),
        ("Owl.Play \"Wave\", Interrupt:=True", "BoundCallStatement"), ("Call Owl.Play(\"Wave\")", "BoundCallStatement"),
        ("Dim N As Long\nBump N", "BoundCallStatement"), ("Randomize 7", "BoundCallStatement"), ("Err.Raise 5", "BoundCallStatement"),
        ("Err.Clear", "BoundCallStatement"), ("Editor.HighlightLine 3", "BoundCallStatement"),
        ("If True Then Sleep 1 Else Sleep 2", "BoundIf"), ("If True Then\nSleep 1\nElseIf False Then\nSleep 2\nElse\nSleep 3\nEnd If", "BoundIf"),
        ("Select Case 3\nCase 1, 2 To 4, Is > 5\nSleep 1\nCase Else\nSleep 2\nEnd Select", "BoundSelect"),
        ("Dim I As Integer\nFor I = 1 To 3 Step 2\nNext I", "BoundFor"), ("Do While False\nLoop", "BoundDo"), ("Do\nLoop Until True", "BoundDo"),
        ("While False\nWend", "BoundDo"), ("With Owl\n.Show\nEnd With", "BoundWith"),
        ("Parallel Any\nBranch\nSleep 1\nBranch\nWait For Editor.RunFinished\nEnd Parallel", "BoundParallel"),
        ("ReDim Preserve Values(1 To 5)", "BoundReDim"), ("Erase Values, Path", "BoundErase"), ("Exit Sub", "BoundExit"),
        ("On Error Resume Next", "BoundOnError"), ("On Error GoTo 0", "BoundOnError"), ("RaiseEvent Done(42)", "BoundRaiseEvent"),
        ("Sleep 100", "BoundSleep"), ("Dim B As Boolean\nWait For Editor.RunFinished(B)", "BoundWaitFor"), ("Unload Owl", "BoundUnload"),
        ("DoEvents", "BoundDoEvents"), ("End", "BoundEnd"),
    ]

    @Test(arguments: forms)
    func statementForms(_ statements: String, _ expected: String) {
        let parsed = ST.parse(Self.decls + "\nPublic Sub Main()\n" + statements + "\nEnd Sub\n")
        let (program, diagnostics) = CharacterScript.bind(parsed.tree!, environment: BT.exampleEnvironment)
        #expect(!diagnostics.contains { $0.isError }, "\(diagnostics)")
        #expect(String(describing: type(of: program.entry("Main")!.body!.statements.last!)) == expected)
    }

    @Test func statementsById() throws {
        let program = BT.program("Public Sub Main()\nDim N As Long\nIf N = 1 Then\nN = 2\nElse\nN = 3\nEnd If\nEnd Sub\n")
        let main = program.entry("Main")!
        let ifStatement = try #require(main.body!.statements[0] as? BoundIf)
        #expect(program.statementsById[main.declaration.body[0].statementId] == nil)
        #expect(program.statementsById[ifStatement.id] === ifStatement)
        #expect(program.statementsById[ifStatement.id + 2] === ifStatement)
        #expect(program.statementsById[ifStatement.id + 1] === ifStatement.clauses[0].body.statements[0])
    }

    @Test func frameLayoutAndStorage() throws {
        let program = BT.program("""
            Dim A As Long
            Dim B(1 To 10) As Double
            Type P
                X As Long
                C(1 To 4) As Long
            End Type
            Function F(ByVal X As Long, Y As Long, Z() As Long, Optional ByVal W As Integer = 3) As Long
                Dim L As Long
                Dim Q As P
                Static S As String
                Dim D() As Long
                F = X + Y + W + L + Q.X + Len(S) + UBound(Z) + UBound(D)
            End Function
            Public Sub Main()
                Dim Z() As Long
                ReDim Z(1)
                A = F(1, A, Z) + B(1)
            End Sub
            """)
        let f = program.procedures.first { $0.name == "F" }!
        #expect(f.frameSlots.map(\.name) == ["X", "Y", "Z", "W", "F", "L", "Q", "D"])
        #expect(f.frameSlots.map(\.slot) == Array(0..<8))
        #expect(f.parameters.map(\.passing) == [.byVal, .byRef, .array, .byVal])
        #expect(f.parameters[3].defaultValue == .integer(3))
        #expect(f.frameCells == 1 + 1 + 1 + 1 + 5)
        #expect(f.statics.map(\.name) == ["S"] && f.statics[0].slot == 0)
        #expect(program.moduleVariables.map(\.slot) == [0, 1])
        #expect(program.moduleCells == 1 + 10 + 1)
        #expect(program.records[0].cellCount == 5)
        let sum = try #require(((program.entry("Main")!.body!.statements[1] as! BoundAssignment).value as? BoundConversion)?.operand as? BoundBinary)
        let call = try #require((sum.left as? BoundConversion)?.operand as? BoundProcedureCall)
        #expect(call.arguments.map(\.kind) == [.value, .reference, .array, .default])
        #expect(call.arguments[3].defaultValue == .integer(3))
        #expect(call.evaluationOrder == [0, 1, 2])
    }

    @Test func byRefArguments() {
        let program = BT.program("""
            Type P
                X As Long
            End Type
            Sub Swap(A As Long, B As Long)
                Dim T As Long
                T = A: A = B: B = T
            End Sub
            Sub Show(ByVal A As Long, B As Long)
                Dim C As Long
                C = A + B
            End Sub
            Public Sub Main()
                Dim X As Long, Y As Long, I As Integer, V(3) As Long, Q As P
                Swap X, (Y)
                Call Swap(V(1), Q.X)
                Swap (I), Y
                Swap X + 1, 3
                Show B:=X, A:=I
            End Sub
            """)
        let main = program.entry("Main")!.body!.statements
        func call(_ s: BoundStatement) -> BoundProcedureCall { (s as! BoundCallStatement).call as! BoundProcedureCall }
        #expect(call(main[0]).arguments.map(\.kind) == [.reference, .temporary])
        #expect(call(main[1]).arguments[0].value is BoundElementReference && call(main[1]).arguments[1].value is BoundFieldReference)
        #expect(call(main[2]).arguments[0].value?.type.scalarOf == .long)
        #expect(call(main[3]).arguments.map(\.kind) == [.temporary, .temporary])
        #expect(call(main[4]).evaluationOrder == [1, 0])
        #expect(call(main[4]).arguments.map(\.kind) == [.value, .reference])
        #expect(program.procedures.first { $0.name == "Swap" }!.mayWriteParameter == [true, true])
        #expect(program.procedures.first { $0.name == "Show" }!.mayWriteParameter == [false, false])
    }

    @Test func mayWriteThroughCallsAndGlobals() {
        let program = BT.program("""
            Dim Total As Long
            Sub Inner(A As Long, B As Long)
                Total = A
                B = 1
            End Sub
            Sub Outer(X As Long, Y As Long)
                Inner X, Y
            End Sub
            Sub Rec(N As Long)
                If N > 0 Then Rec N
            End Sub
            Public Sub Main()
                Dim P As Long, Q As Long
                Outer P, Q
                Rec P
            End Sub
            """)
        let outer = program.procedures.first { $0.name == "Outer" }!
        #expect(outer.mayWriteParameter == [false, true])
        #expect(outer.mayWriteGlobals.map(\.name) == ["Total"])
        #expect(program.procedures.first { $0.name == "Rec" }!.mayWriteParameter == [false])
    }

    @Test func parallelWriteSetsForTheRuntimeAliasCheck() throws {
        let program = BT.program("""
            Dim Total As Long
            Sub Fill(A() As Long)
                A(0) = 1
            End Sub
            Sub Work(R As Long, A() As Long)
                Parallel
                Branch
                    R = 1
                Branch
                    Fill A
                    Total = 2
                End Parallel
            End Sub
            Public Sub Main()
                Dim X As Long, B(2) As Long
                Work X, B
            End Sub
            """)
        let parallel = try #require(program.procedures.first { $0.name == "Work" }!.body!.statements[0] as? BoundParallel)
        #expect(!parallel.isAny)
        #expect(parallel.branches[0].writeSet.map(\.name) == ["R"])
        #expect(parallel.branches[1].writeSet.map(\.name).sorted() == ["A", "Total"])
        #expect(parallel.branches[0].writeSet[0].isReference)
    }

    @Test(arguments: ["\n", "\r\n"])
    func exitSubInsideABranchIsRefusedWithEitherLineEnd(_ lineEnd: String) {
        let lines = ["Public Sub Main()", "On Error GoTo Failed", "Parallel", "Branch", "On Error GoTo Inner", "Sleep 2", "Exit Sub",
                     "Inner:", "Resume Next", "Branch", "Sleep 3", "End Parallel", "Exit Sub", "Failed:", "Resume Done", "Done:", "End Sub"]
        let diagnostics = BT.diagnostics(lines.joined(separator: lineEnd) + lineEnd)
        #expect(diagnostics.map { "\($0.code) \($0.span.startLine)" } == ["invalid-exit 8"])
    }

    @Test func labelsResolveToTheirScope() throws {
        let program = BT.program("""
            Public Sub Main()
                On Error GoTo Failed
                Sleep 1
                Parallel
                Branch
                    On Error GoTo Inner
                    Sleep 2
                    Sleep 4
            Inner:
                    Resume Next
                Branch
                    Sleep 3
                End Parallel
                Exit Sub
            Failed:
                Resume Done
            Done:
            End Sub
            """)
        let body = program.entry("Main")!.body!
        let onError = try #require(body.statements[0] as? BoundOnError)
        #expect(onError.label!.block === body && onError.label!.index == 4)
        let branch = (body.statements[2] as! BoundParallel).branches[0]
        let inner = try #require(branch.body.statements[0] as? BoundOnError)
        #expect(inner.label!.block === branch.body && inner.label!.index == 3)
        #expect((body.statements[4] as? BoundResume)?.label?.index == 5)
        #expect(body.statements.count == 5)
    }

    @Test func withHoldsObjectsByValueAndRecordsByReference() throws {
        let program = BT.program("""
            Type P
                X As Double
            End Type
            Dim Owl As Character
            Public Sub Main()
                Dim Q(2) As P
                With Owl
                    .Show
                    With Q(1)
                        .X = .X + 1
                    End With
                End With
            End Sub
            """)
        let outer = try #require(program.entry("Main")!.body!.statements[0] as? BoundWith)
        let inner = try #require(outer.body.statements[1] as? BoundWith)
        #expect(!outer.isReference && inner.isReference)
        #expect(outer.slot == 0 && inner.slot == 1 && program.entry("Main")!.withSlots == 2)
        let field = try #require((inner.body.statements[0] as? BoundAssignment)?.target as? BoundFieldReference)
        #expect((field.record as? BoundWithReference)?.with === inner)
        let call = try #require((outer.body.statements[0] as? BoundCallStatement)?.call as? BoundMemberCall)
        #expect(call.member.isRequest && call.arguments.count == 1 && call.arguments[0]?.constant == .boolean(false))
    }

    @Test func forLoopStepAndFunctionResult() throws {
        let program = BT.program("""
            Function Twice(ByVal N As Single) As Single
                Twice = N
                Twice = Twice * 2
            End Function
            Public Sub Main()
                Dim I As Byte, X As Single
                For I = 1 To 3
                    X = Twice(I)
                Next
            End Sub
            """)
        let forStatement = try #require(program.entry("Main")!.body!.statements[0] as? BoundFor)
        #expect(forStatement.type.scalar == .byte && forStatement.step.constant == .byte(1))
        let twice = program.procedures.first { $0.name == "Twice" }!
        let second = try #require(twice.body!.statements[1] as? BoundAssignment)
        #expect((second.target as? BoundVariableReference)?.variable === twice.result)
        #expect(((second.value as? BoundBinary)?.left as? BoundVariableReference)?.variable === twice.result)
    }

    @Test func eventsHandlersAndEntries() throws {
        let program = BT.program("""
            Dim WithEvents Owl As Character
            Dim WithEvents Editor As CodeEditor
            Dim Editor_Count As Long
            Event Finished(ByVal Score As Long, ByVal Name As String)
            Private Sub Owl_Click()
            End Sub
            Private Sub Editor_LineChanged(ByVal Line As Long)
                Editor_Count = Line
            End Sub
            Public Sub Main(Optional ByVal Topic As String = "x")
                Set Owl = LoadCharacter("owl")
                Set Editor = HostObject("editor")
                Wait For Editor.RunFinished
                RaiseEvent Finished(Name:="a", Score:=1)
            End Sub
            Public Sub Second()
            End Sub
            """)
        #expect(program.procedures.filter(\.isEntry).map(\.name) == ["Main", "Second"])
        #expect(program.observedEvents.map(\.description) == ["Owl.Click", "Editor.LineChanged", "Editor.RunFinished"])
        #expect(program.handlers.count == 2 && program.handlers.allSatisfy { $0.value.handledEvent === $0.key })
        let body = program.entry("Main")!.body!.statements
        #expect((body[3] as? BoundRaiseEvent)?.arguments.map { $0.type.scalarOf } == [.long, .string])
        let wait = try #require(body[2] as? BoundWaitFor)
        #expect(program.observedEvents.contains { $0 === wait.kind })
        let set = try #require(body[1] as? BoundSet)
        #expect(set.withEventsVariable != nil)
        let hostObject = try #require(set.value as? BoundIntrinsicCall)
        #expect(hostObject.name == "editor" && hostObject.interface == "CodeEditor")
    }

    @Test func inspectReportsFacts() {
        let facts = CharacterScript.inspect(CharacterScript.parse(ST.example("14-pack-resources.charscript")).tree!)
        #expect(facts.versionMajor == 1 && facts.versionMinor == 0 && !facts.entries.isEmpty)
        #expect(!(facts.characterIds + facts.hostCharacters).isEmpty)
        let all = CharacterScript.inspect(CharacterScript.parse("""
            Version 1.0
            Dim WithEvents Editor As CodeEditor
            Dim Guide As Character
            Event Scored(ByVal Points As Long)
            Public Sub Main(ByVal Name As String, Optional Count As Integer = 2)
                Dim R As Resource, S As String
                Set Editor = HostObject("editor")
                Set Guide = HostCharacter("guide")
                Set Guide = LoadCharacter("owl")
                Set R = LoadResource("intro-audio")
                S = LoadResString("welcome-text")
                Wait For Editor.RunFinished
            End Sub
            Private Sub Helper()
            End Sub
            """).tree!)
        #expect(all.entries.count == 1 && all.entries[0].name == "Main")
        #expect(all.entries[0].parameters == [ScriptParameterFact(name: "Name", type: .string),
                                              ScriptParameterFact(name: "Count", type: .integer, isByRef: true, isOptional: true, defaultValue: .integer(2))])
        #expect(all.characterIds == ["owl"] && all.hostCharacters == ["guide"] && all.resourceIds == ["intro-audio"] && all.resStringIds == ["welcome-text"])
        #expect(all.hostObjects == [ScriptHostObjectDescription(name: "editor", interface: "CodeEditor")])
        #expect(all.events.map(\.name) == ["Scored"])
        #expect(all.observedEvents == [ScriptObservedEventFact(variable: "Editor", event: "RunFinished", hasHandler: false)])
    }

    @Test func inspectToleratesScriptsWithErrors() {
        let parsed = CharacterScript.parse("Version 1.0\nPublic Sub Main(\nSet X = LoadCharacter(\"owl\")\nEnd Sub\nPublic Sub Other()\nDim C As Character\nSet C = LoadCharacter(\"fox\")\nY = (\nEnd Sub\n")
        #expect(CharacterScript.inspect(parsed.tree!).characterIds.contains("fox"))
    }

    /// Hostile but legal nesting (the block and expression limits at twice their defaults) binds without exhausting the stack.
    @Test func deepNestingBinds() throws {
        var limits = ScriptLimits.default
        limits.maxBlockNesting = 64; limits.maxExpressionDepth = 64; limits.maxExpressionNodes = 512
        let ifs = String(repeating: "If N = 1 Then\n", count: 63) + "N = " + String(repeating: "(", count: 60) + "1" + String(repeating: ")", count: 60) + "\n" + String(repeating: "End If\n", count: 63)
        let parsed = try CharacterScript.parse("Version 1.0\nPublic Sub Main()\nDim N As Long\n" + ifs + "End Sub\n", limits: limits)
        #expect(parsed.diagnostics.isEmpty, "\(parsed.diagnostics)")
        #expect(CharacterScript.validate(parsed.tree!).isEmpty)
    }
}
