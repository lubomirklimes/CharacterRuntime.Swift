// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic
///Statements, control flow and expressions (CharacterScript.md §6, §7.1, §7.2), observed through `RaiseEvent`.
@Suite struct ExecStatementTests
{
    @Test
    func conformanceExample_RoundingAndMod() throws
    {
        // CF §13.4 example
        let r = try Exec.evalMain(#"""
            Dim N As Long
            N = 2.5
            RaiseEvent Out(CStr(N) & " " & CStr(3.5 \ 1) & " " & CStr(-7 Mod 3) & " " & Str$(5) & " " & CStr(-2 ^ 2))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["2 4 -1  5 -4"])
        #expect(r.errors.isEmpty)
        #expect(r.error == nil)
    }

    @Test
    func ifElseIfElse_TakesFirstTrueClause() throws
    {
        let r = try Exec.evalMain(#"""
            Dim I As Integer
            For I = 1 To 4
                If I = 1 Then
                    RaiseEvent Out("one")
                ElseIf I < 3 Then
                    RaiseEvent Out("two")
                ElseIf I < 4 Then
                    RaiseEvent Out("three")
                Else
                    RaiseEvent Out("other")
                End If
            Next
            If I = 5 Then RaiseEvent Out("five") Else RaiseEvent Out("no")
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["one", "two", "three", "other", "five"])
    }

    @Test
    func selectCase_ValuesRangesIsAndElse() throws
    {
        let r = try Exec.evalMain(#"""
            Dim I As Long
            For I = 0 To 7
                Select Case I
                    Case 0
                        RaiseEvent Out("zero")
                    Case 1, 2
                        RaiseEvent Out("small")
                    Case 3 To 4
                        RaiseEvent Out("range")
                    Case Is >= 6
                        RaiseEvent Out("big")
                    Case Else
                        RaiseEvent Out("else")
                End Select
            Next
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["zero", "small", "small", "range", "range", "else", "big", "big"])
    }

    @Test
    func selectCase_SelectorEvaluatedOnceAndItemsUntilMatch() throws
    {
        // §7.2: e evaluated once, items in order until one matches
        let r = try Exec.evalMain(#"""
            Select Case Count()
                Case Count(), Count()
                    RaiseEvent Out("matched")
                Case Count()
                    RaiseEvent Out("late")
            End Select
            RaiseEvent Out(CStr(N))
            """#, "Dim N As Long\nFunction Count() As Long\n    N = N + 1\n    Count = N\nEnd Function\n")
        #expect(r.isCompleted, "\(r.summary)")
        // selector 1; first case items 2, 3 do not match; second case 4 does not match
        #expect(r.out == ["4"])
    }

    @Test
    func for_FinalValueIsFirstFailingValue_AndNegativeStep() throws
    {
        let r = try Exec.evalMain(#"""
            Dim I As Integer
            Dim S As String
            For I = 10 To 1 Step -3
                S = S & CStr(I) & ","
            Next I
            RaiseEvent Out(S & CStr(I))
            For I = 5 To 1
                RaiseEvent Out("never")
            Next
            RaiseEvent Out(CStr(I))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["10,7,4,1,-2", "5"])
    }

    @Test
    func for_BoundsEvaluatedOnceInOrder() throws
    {
        let r = try Exec.evalMain(#"""
            Dim I As Long
            Dim Count As Long
            For I = Track(1) To Track(3) Step Track(1)
                Count = Count + 1
            Next
            RaiseEvent Out(Trail & " " & CStr(Count))
            """#, "Dim Trail As String\nFunction Track(ByVal V As Long) As Long\n    Trail = Trail & CStr(V)\n    Track = V\nEnd Function\n")
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["131 3"])
    }

    @Test
    func for_ZeroStepIsError5_AndIntegerOverflowIsError6() throws
    {
        var r = try Exec.evalMain(#"""
            Dim I As Integer
            For I = 1 To 2 Step 0
            Next
            """#)
        #expect(r.status == "failed")
        #expect(r.error!.number == 5)
        r = try Exec.evalMain(#"""
            Dim I As Integer
            For I = 32766 To 32767
            Next
            """#)
        #expect(r.status == "failed")
        #expect(r.error!.number == 6)
    }

    @Test
    func doLoops_AllForms() throws
    {
        let r = try Exec.evalMain(#"""
            Dim I As Long
            Do While I < 3
                I = I + 1
            Loop
            RaiseEvent Out(CStr(I))
            Do
                I = I + 1
            Loop Until I >= 10
            RaiseEvent Out(CStr(I))
            Do Until I = 0
                I = I - 2
            Loop
            RaiseEvent Out(CStr(I))
            Do
                I = I + 1
            Loop While I < 0
            RaiseEvent Out(CStr(I))
            While I < 5
                I = I + 2
            Wend
            RaiseEvent Out(CStr(I))
            Do
                I = I + 1
                If I = 9 Then Exit Do
            Loop
            RaiseEvent Out(CStr(I))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["3", "10", "0", "1", "5", "9"])
    }

    @Test
    func exitFor_LeavesInnermostLoop() throws
    {
        let r = try Exec.evalMain(#"""
            Dim I As Long, J As Long, S As String
            For I = 1 To 3
                For J = 1 To 3
                    If J = 2 Then Exit For
                    S = S & CStr(I) & CStr(J) & " "
                Next
            Next
            RaiseEvent Out(S)
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["11 21 31 "])
    }

    @Test
    func with_RecordIsReferenceAndEvaluatedOnce() throws
    {
        let r = try Exec.evalMain(#"""
            Dim Path(1 To 2) As Waypoint
            With Path(Pick())
                .X = 5
                .Y = .X * 2
            End With
            RaiseEvent Out(CStr(Path(2).X) & " " & CStr(Path(2).Y) & " " & CStr(Picks))
            """#, #"""
            Type Waypoint
                X As Long
                Y As Long
            End Type
            Dim Picks As Long
            Function Pick() As Long
                Picks = Picks + 1
                Pick = 2
            End Function
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["5 10 1"])
    }

    @Test
    func evaluationOrder_IndexThenValueThenBoundsCheck() throws
    {
        // §6.8: an out-of-range target index raises 9 after the right-hand side was evaluated; nothing is written
        let r = try Exec.evalMain(#"""
            Dim A(1 To 1) As Long
            On Error Resume Next
            A(Next1()) = Next1()
            RaiseEvent Out(CStr(Err.number) & " " & CStr(N) & " " & CStr(A(1)))
            """#, "Dim N As Long\nFunction Next1() As Long\n    N = N + 2\n    Next1 = N\nEnd Function\n")
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["9 4 0"])
    }

    @Test
    func strings_ConcatenationAndBuiltins() throws
    {
        let r = try Exec.evalMain(#"""
            Dim S As String
            S = "Ahoj"
            S = S & ", " & UCase$("svete") & vbTab
            RaiseEvent Out(S & CStr(Len(S)))
            RaiseEvent Out(Mid$("abcdef", 2, 3) & Left$("xyz", 2) & Right$("xyz", 1))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["Ahoj, SVETE\t12", "bcdxyz"])
    }

    @Test
    func unfoldedConstantExpression_FailsAtRunTime() throws
    {
        // decision I.5: a foldable expression outside Const and declaration bounds that fails is a run-time error
        var r = try Exec.evalMain(#"""
            Dim X As Integer
            RaiseEvent Out("before")
            X = 32767 + 1
            RaiseEvent Out("after")
            """#)
        #expect(r.status == "failed")
        #expect(r.error!.number == 6)
        #expect(r.out == ["before"])
        r = try Exec.evalMain(#"""
            On Error Resume Next
            RaiseEvent Out(CStr(1 \ 0))
            RaiseEvent Out(CStr(Err.number))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["11"])
    }

    @Test
    func rnd_IsDeterministicPerSeed_AndRandomizeRestarts() throws
    {
        let body = #"""
            Dim A As Single, B As Single
            A = Rnd
            Randomize 7
            B = Rnd
            Randomize 7
            RaiseEvent Out(CStr(B = Rnd))
            Randomize
            RaiseEvent Out(CStr(A = Rnd))
            """#
        let r1 = try Exec.evalMain(body, seed: 42)
        #expect(r1.isCompleted, "\(r1.summary)")
        #expect(r1.out == ["True", "True"])
    }

    @Test
    func rnd_MatchesGeneratorSequence() throws
    {
        // §11.5: (u >> 8) / 2^24 of the instance generator seeded with the instance seed
        let generator = ScriptRandom(seed: 5)
        let expected = (0..<3).map { _ in ExecTestHost.text(generator.nextSingle()) }
        let r = try Exec.evalMain("RaiseEvent Out(CStr(Rnd))\nRaiseEvent Out(CStr(Rnd()))\nRaiseEvent Out(CStr(Rnd))", seed: 5)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == expected)
    }

    @Test
    func end_EndsTheInstance() throws
    {
        let r = try Exec.evalMain("RaiseEvent Out(\"a\")\nEnd\nRaiseEvent Out(\"b\")")
        #expect(r.status == "ended")
        #expect(r.out == ["a"])
        #expect(r.error == nil)
    }

    @Test
    func sleep_AdvancesLogicalClock() throws
    {
        var r = try Exec.evalMain("Sleep 100\nRaiseEvent Out(\"a\")\nSleep 0\nSleep 600000\nRaiseEvent Out(\"b\")")
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["a", "b"])
        r = try Exec.evalMain("Sleep 600001")
        #expect(r.error!.number == 5)
        r = try Exec.evalMain("Sleep -1")
        #expect(r.error!.number == 5)
    }
}
