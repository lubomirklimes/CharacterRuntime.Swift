// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
@testable import CharacterRuntimeBasic

/// Swift-specific checks of the heap interpreter: ByRef references managed by the interpreter (aliasing, element locks), copies of
/// arrays and records, unwinding of nested calls, and stepping through calls that block.
@Suite struct ExecInterpreterTests {
    @Test
    func byRef_SameVariableTwice_AliasesSeeEachOther() throws {
        let r = try Exec.evalMain("""
            Dim V As Long
            Twice V, V
            RaiseEvent Out(CStr(V))
            """, """
            Sub Twice(A As Long, B As Long)
                A = 5
                B = B * 3
                RaiseEvent Out(CStr(A) & " " & CStr(B))
            End Sub
            """)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["15 15", "15"])
    }

    @Test
    func byRef_ElementLocksArray_UntilTheCallReturns() throws {
        let r = try Exec.evalMain("""
            ReDim A(1 To 3)
            A(2) = 7
            Touch A(2)
            RaiseEvent Out(CStr(UBound(A)) & " " & CStr(A(2)))
            """, """
            Dim A() As Long
            Sub Touch(E As Long)
                On Error Resume Next
                ReDim A(1 To 5)
                RaiseEvent Out("redim " & CStr(Err.Number))
                Err.Clear
                Erase A
                RaiseEvent Out("erase " & CStr(Err.Number))
                E = E + 1
            End Sub
            """)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["redim 10", "erase 10", "3 8"])
    }

    @Test
    func copies_AreIndependent_ArraysRecordsAndTemporaries() throws {
        let r = try Exec.evalMain("""
            Dim P As Pt, Q As Pt, A(1 To 2) As Pt, B() As Pt
            P.X = 1: P.Tags(1) = "a"
            Q = P
            Q.X = 2: Q.Tags(1) = "b"
            A(1) = P
            B = A
            B(1).Tags(1) = "c"
            Bump (P)
            RaiseEvent Out(CStr(P.X) & P.Tags(1) & CStr(Q.X) & Q.Tags(1) & A(1).Tags(1) & B(1).Tags(1))
            """, """
            Type Pt
                X As Long
                Tags(1 To 2) As String
            End Type
            Sub Bump(R As Pt)
                R.X = 99
                R.Tags(1) = "z"
            End Sub
            """)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["1a2bac"])
    }

    @Test
    func errorInDeepCall_UnwindsEveryFrame_AccountReturnsToBase() throws {
        let host = ExecTestHost()
        let (instance, execution) = try Exec.start(Exec.outEvent + """
            Function F(ByVal n As Long, S As String) As Long
                Dim Pad(1 To 3) As String
                Pad(1) = S
                If n = 0 Then Err.Raise 20001
                F = F(n - 1, S & "x")
            End Function
            Public Sub Main()
                On Error Resume Next
                Dim r As Long
                r = F(40, "abc")
                RaiseEvent Out(CStr(Err.Number))
            End Sub
            """, host)
        #expect(execution.status == .completed)
        #expect(host.out == ["Out 20001"])
        #expect(instance.account.stringData == 0)
        #expect(instance.account.cells == 0)
    }

    @Test
    func stepOver_CallThatBlocks_PausesAfterItReturns() throws {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + """
            Public Sub Main()
                Wait2
                RaiseEvent Out("after")
            End Sub
            Sub Wait2()
                Sleep 5
                RaiseEvent Out("woke")
            End Sub
            """, host)
        let program = instance.program
        instance.setBreakpoints([Exec.statementId(program, "Wait2")])
        let e = instance.run("Main").execution!
        try host.advance(instance, 0)
        #expect(instance.pausedStatement == Exec.statementId(program, "Wait2"))
        instance.stepOver()
        try host.advance(instance, 10)
        #expect(host.out == ["Out woke"])
        #expect(instance.pausedStatement == Exec.statementId(program, "RaiseEvent Out(\"after\")"))
        instance.continueExecution()
        try host.advance(instance, 10)
        #expect(e.status == .completed)
        #expect(host.out == ["Out woke", "Out after"])
    }
}
