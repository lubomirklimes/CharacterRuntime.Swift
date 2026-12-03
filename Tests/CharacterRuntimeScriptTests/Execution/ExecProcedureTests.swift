// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic
///Procedures, functions, parameter passing and recursion (CharacterScript.md §7.3, §7.4).
@Suite struct ExecProcedureTests
{
    @Test
    func swap_ByRefDefault_AndParenthesizedArgumentIsTemporary() throws
    {
        // §7.4 example
        let r = try Exec.evalMain(#"""
            Dim X As Integer, Y As Integer
            X = 1: Y = 2
            Swap X, Y
            RaiseEvent Out(CStr(X) & CStr(Y))
            Swap (X), Y
            RaiseEvent Out(CStr(X) & CStr(Y))
            """#, #"""
            Private Sub Swap(A As Integer, B As Integer)
                Dim T As Integer
                T = A: A = B: B = T
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["21", "22"])
    }

    @Test
    func byVal_IsLocalCopy_AndAliasingSeesWritesAtOnce() throws
    {
        let r = try Exec.evalMain(#"""
            Dim A As Long
            A = 5
            Twice A
            RaiseEvent Out(CStr(A))
            Both A, A
            RaiseEvent Out(CStr(A))
            M = 1
            SeeModule M
            RaiseEvent Out(CStr(M))
            """#, #"""
            Dim M As Long
            Sub Twice(ByVal V As Long)
                V = V * 2
            End Sub
            Sub Both(P As Long, Q As Long)
                P = 10
                Q = Q + P
            End Sub
            Sub SeeModule(P As Long)
                P = 7
                RaiseEvent Out("seen " & CStr(M))
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["5", "20", "seen 7", "7"])
    }

    @Test
    func elementAndFieldByRef_PassLocations() throws
    {
        let r = try Exec.evalMain(#"""
            Dim A(2) As Long
            Dim P As Point
            Bump A(1)
            Bump A(1)
            Bump P.Y
            RaiseEvent Out(CStr(A(0)) & CStr(A(1)) & CStr(P.X) & CStr(P.Y))
            """#, #"""
            Type Point
                X As Long
                Y As Long
            End Type
            Sub Bump(V As Long)
                V = V + 1
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["0201"])
    }

    @Test
    func byRefParameterPassesItsLocationOn() throws
    {
        let r = try Exec.evalMain(#"""
            Dim V As Long
            Outer V
            RaiseEvent Out(CStr(V))
            """#, #"""
            Sub Outer(P As Long)
                Inner P
            End Sub
            Sub Inner(Q As Long)
                Q = 42
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["42"])
    }

    @Test
    func objectByRef_SetNothingClearsCaller() throws
    {
        let host = ExecTestHost()
        let (_, e) = try Exec.start(Exec.outEvent + #"""
            Dim C As Character
            Public Sub Main()
                Set C = LoadCharacter("owl")
                Keep C
                RaiseEvent Out(CStr(C Is Nothing))
                Clear C
                RaiseEvent Out(CStr(C Is Nothing))
            End Sub
            Sub Keep(ByVal X As Character)
                Set X = Nothing
            End Sub
            Sub Clear(X As Character)
                Set X = Nothing
            End Sub
            """#, host)
        #expect(e.status == .completed)
        #expect(host.out == ["Out False", "Out True"])
    }

    @Test
    func optionalDefaults_AndNamedArguments() throws
    {
        let r = try Exec.evalMain(#"""
            Show 1
            Show 1, 2
            Show C:=5, A:=3
            Dim V As Long
            V = 9
            Opt
            Opt V
            RaiseEvent Out(CStr(V))
            """#, #"""
            Sub Show(ByVal A As Long, Optional ByVal B As Long = 20, Optional ByVal C As Long = 30)
                RaiseEvent Out(CStr(A) & " " & CStr(B) & " " & CStr(C))
            End Sub
            Sub Opt(Optional P As Long = 4)
                P = P + 1
                RaiseEvent Out("P " & CStr(P))
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["1 20 30", "1 2 30", "3 20 5", "P 5", "P 10", "10"])
    }

    @Test
    func namedArguments_EvaluatedInWrittenOrder() throws
    {
        let r = try Exec.evalMain(#"""
            Two B:=Track(2), A:=Track(1)
            RaiseEvent Out(Trail)
            """#, #"""
            Dim Trail As String
            Function Track(ByVal V As Long) As Long
                Trail = Trail & CStr(V)
                Track = V
            End Function
            Sub Two(ByVal A As Long, ByVal B As Long)
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["21"])
    }

    @Test
    func functions_ResultStartsAtDefault_RecursionAndRecords() throws
    {
        let r = try Exec.evalMain(#"""
            RaiseEvent Out(CStr(Fact(10)) & " " & CStr(Zero()) & "|" & Blank() & "|")
            Dim P As Point
            P = MakePoint(3, 4)
            RaiseEvent Out(CStr(P.X + P.Y) & " " & CStr(MakePoint(1, 2).Y))
            """#, #"""
            Type Point
                X As Long
                Y As Long
            End Type
            Function Fact(ByVal N As Long) As Long
                If N <= 1 Then
                    Fact = 1
                Else
                    Fact = N * Fact(N - 1)
                End If
            End Function
            Function Zero() As Double
            End Function
            Function Blank() As String
            End Function
            Function MakePoint(ByVal X As Long, ByVal Y As Long) As Point
                MakePoint.X = X
                MakePoint.Y = Y
            End Function
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["3628800 0||", "7 2"])
    }

    @Test
    func static_KeepsValueBetweenCalls_ExitSubAndExitFunction() throws
    {
        let r = try Exec.evalMain(#"""
            Counter
            Counter
            Counter
            RaiseEvent Out(CStr(Early(True)) & CStr(Early(False)))
            """#, #"""
            Sub Counter()
                Static N As Long
                N = N + 1
                RaiseEvent Out(CStr(N))
                Exit Sub
                RaiseEvent Out("never")
            End Sub
            Function Early(ByVal B As Boolean) As Long
                Early = 1
                If B Then Exit Function
                Early = 2
            End Function
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["1", "2", "3", "12"])
    }

    @Test
    func callDepth_EntryIsFrameOne_64Frames() throws
    {
        // §17: 64 frames; the entry is frame 1, so 63 nested calls fit below it (decision F.5)
        let declarations = #"""
            Dim Deepest As Long
            Sub Down(ByVal N As Long, ByVal Max As Long)
                Deepest = N
                If N < Max Then Down N + 1, Max
            End Sub
            """#
        var r = try Exec.evalMain("Down 2, 64\nRaiseEvent Out(CStr(Deepest))", declarations)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["64"])
        r = try Exec.evalMain("Down 2, 65", declarations)
        #expect(r.status == "failed")
        #expect(r.error!.number == 28)
        r = try Exec.evalMain("Down 2, 10", declarations, limits: Exec.limits { $0.maxCallDepth = 9 })
        #expect(r.error!.number == 28)
        r = try Exec.evalMain("Down 2, 10", declarations, limits: Exec.limits { $0.maxCallDepth = 10 })
        #expect(r.isCompleted, "\(r.summary)")
    }

    @Test
    func infiniteRecursion_IsError28_AndCatchable() throws
    {
        let r = try Exec.evalMain(#"""
            On Error Resume Next
            Forever 1
            RaiseEvent Out(CStr(Err.number) & " " & CStr(Deepest))
            """#, #"""
            Dim Deepest As Long
            Sub Forever(ByVal N As Long)
                Deepest = N
                Forever N + 1
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["28 63"])
    }

    @Test
    func entryArguments_PositionalNamedAndConverted() throws
    {
        let body = Exec.outEvent + #"""
            Public Sub Greet(ByVal Name As String, Optional ByVal Times As Integer = 2, Optional Flag As Boolean = False)
                RaiseEvent Out(Name & CStr(Times) & CStr(Flag))
            End Sub
            """#
        var r = try Exec.eval(body, entry: "Greet", arguments: [ScriptValue.string("A")])
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["A2False"])
        r = try Exec.eval(body, entry: "greet", named: [("NAME", ScriptValue.string("B")), ("times", ScriptValue.long(5))])
        #expect(r.out == ["B5False"])
        r = try Exec.eval(body, entry: "Greet", arguments: [ScriptValue.string("C"), ScriptValue.double(2.5)!])
        #expect(r.out == ["C2False"])
        #expect(try Exec.eval(body, entry: "Greet").refused == ["argument-missing"])
        #expect(try Exec.eval(body).refused == ["unknown-entry"])
        #expect(try Exec.eval(body, entry: "Greet", arguments: [ScriptValue.long(1)]).refused == ["argument-type"])
        #expect(try Exec.eval(body, entry: "Greet", arguments: [ScriptValue.string("x"), ScriptValue.long(40000)]).refused == ["argument-type"])
        #expect(try Exec.eval(body, entry: "Greet", arguments: [ScriptValue.string("x"), ScriptValue.long(1), ScriptValue.boolean(true), ScriptValue.long(1)]).refused == ["argument-unknown"])
        #expect(try Exec.eval(body, entry: "Greet", arguments: [ScriptValue.string("x")], named: [("Name", ScriptValue.string("y"))]).refused == ["argument-unknown"])
        #expect(try Exec.eval(body, entry: "Greet", named: [("Other", ScriptValue.string("y"))]).refused == ["argument-missing", "argument-unknown"])
    }

    @Test
    func entryByRefParameter_RefersToCopy() throws
    {
        let body = Exec.outEvent + #"""
            Public Sub Main(N As Long)
                N = N + 1
                RaiseEvent Out(CStr(N))
            End Sub
            """#
        let r = try Exec.eval(body, arguments: [ScriptValue.long(1)])
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["2"])
    }
}
