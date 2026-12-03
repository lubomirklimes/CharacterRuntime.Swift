// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic
///`On Error`, `Resume`, `Err`, propagation and the `script-error` reports (CharacterScript.md §12).
@Suite struct ExecErrorHandlingTests
{
    @Test
    func unhandled_FailsExecution_WithStatementAndReport() throws
    {
        let body = Exec.outEvent + "Public Sub Main()\n    RaiseEvent Out(\"a\")\n    Dim X As Long\n    X = 1 \\ X\n    RaiseEvent Out(\"b\")\nEnd Sub\n"
        var r = try Exec.eval(body)
        let id = try Exec.id(body, "X = 1 \\ X")
        #expect(r.status == "failed")
        #expect(r.error?.number == 11 && r.error?.statement == id)
        #expect(r.errors == [ScriptEvalErrorEvent(number: 11, statement: id, handled: false)])
        #expect(r.out == ["a"])
    }

    @Test
    func resumeNext_SetsErrAndContinues_HandledReported() throws
    {
        let body = Exec.outEvent + #"""
            Public Sub Main()
                Dim X As Long
                On Error Resume Next
                X = 1 \ 0
                RaiseEvent Out(CStr(Err.number) & " " & CStr(X))
                On Error GoTo 0
                RaiseEvent Out(CStr(Err.number))
            End Sub
            """#
        var r = try Exec.eval(body)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["11 0", "0"])
        #expect(r.errors == [ev(11, try Exec.id(body, "X = 1 \\ 0"), true)])
    }

    @Test
    func goToHandler_ResumeNextAfterCallInExpression() throws
    {
        // §12.4 example: the resumption statement is the call statement in the catching procedure; the target is not written
        var r = try Exec.evalMain(#"""
            Dim Ratio As Double
            Ratio = 7
            On Error GoTo Failed
            Ratio = Average(0)
            RaiseEvent Out("Average is " & CStr(Ratio))
            Exit Sub
            Failed:
            RaiseEvent Out("handler " & CStr(Err.number))
            Resume Next
            """#, #"""
            Function Average(ByVal N As Long) As Double
                Average = 10 \ N
            End Function
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["handler 11", "Average is 7"])
        #expect(r.errors.count == 1)
        #expect(r.errors[0].handled)
    }

    @Test
    func resumeLabel_ContinuesAtLabel_AndClearsErr() throws
    {
        var r = try Exec.evalMain(#"""
            Dim Tries As Long
            On Error GoTo Retry
            Again:
            Tries = Tries + 1
            If Tries < 3 Then Err.Raise 20001, "me", "custom"
            RaiseEvent Out("done " & CStr(Tries) & " " & CStr(Err.number))
            Exit Sub
            Retry:
            RaiseEvent Out(CStr(Err.number) & " " & Err.source & " " & Err.description)
            Resume Again
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["20001 me custom", "20001 me custom", "done 3 0"])
    }

    @Test
    func blockHeaderError_ResumesAfterWholeBlock() throws
    {
        // §12.2: an error in a block header makes the whole block the resumption statement
        var r = try Exec.evalMain(#"""
            Dim Z As Long
            On Error Resume Next
            If 1 \ Z = 0 Then
                RaiseEvent Out("then")
            Else
                RaiseEvent Out("else")
            End If
            RaiseEvent Out("after if")
            Dim I As Long
            For I = 1 To 3
                RaiseEvent Out("body " & CStr(I))
                If I = 2 Then Z = 1 \ Z
            Next
            RaiseEvent Out("after for " & CStr(I))
            Do While 1 \ Z = 0
                RaiseEvent Out("never")
            Loop
            Select Case 1 \ Z
                Case Else
                    RaiseEvent Out("never")
            End Select
            RaiseEvent Out("end")
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        // the error inside the For body resumes inside the loop (the statement in the body is the resumption statement)
        #expect(r.out == ["after if", "body 1", "body 2", "body 3", "after for 4", "end"])
    }

    @Test
    func errorInsideHandler_PropagatesToCaller() throws
    {
        var r = try Exec.evalMain(#"""
            On Error GoTo Outer
            Inner
            RaiseEvent Out("after inner")
            Exit Sub
            Outer:
            RaiseEvent Out("outer " & CStr(Err.number))
            Resume Next
            """#, #"""
            Sub Inner()
                On Error GoTo H
                Err.Raise 20001
                Exit Sub
            H:
                RaiseEvent Out("inner " & CStr(Err.number))
                Err.Raise 20002
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["inner 20001", "outer 20002", "after inner"])
        #expect(r.errors.map { $0.handled } == [true, true])
        #expect(r.errors.map { $0.number } == [20001, 20002])
    }

    @Test
    func propagation_InnermostEnabledHandlerCatches() throws
    {
        var r = try Exec.evalMain(#"""
            On Error GoTo H
            A
            RaiseEvent Out("main continues " & CStr(Err.number))
            Exit Sub
            H:
            RaiseEvent Out("main handler")
            Resume Next
            """#, #"""
            Sub A()
                On Error GoTo HA
                B
                RaiseEvent Out("a continues")
                Exit Sub
            HA:
                RaiseEvent Out("a handler " & CStr(Err.number))
                Resume Next
            End Sub
            Sub B()
                Err.Raise 1000 + 5
                RaiseEvent Out("never")
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        // Exit Sub of A after Resume Next: no handler active, Err already cleared by Resume
        #expect(r.out == ["a handler 1005", "a continues", "main continues 0"])
    }

    @Test
    func exitSub_ClearsErrOnlyWhenHandlerActive() throws
    {
        // decision F.9
        var r = try Exec.evalMain(#"""
            ResumeNextLeavesErr
            RaiseEvent Out(CStr(Err.number))
            HandlerExit
            RaiseEvent Out(CStr(Err.number))
            HandlerFallsThrough
            RaiseEvent Out(CStr(Err.number))
            """#, #"""
            Sub ResumeNextLeavesErr()
                On Error Resume Next
                Err.Raise 20005
                Exit Sub
            End Sub
            Sub HandlerExit()
                On Error GoTo H
                Err.Raise 20006
                Exit Sub
            H:
                Exit Sub
            End Sub
            Sub HandlerFallsThrough()
                On Error GoTo H
                Err.Raise 20007
                Exit Sub
            H:
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["20005", "0", "0"])
    }

    @Test
    func onErrorStatements_ClearErr() throws
    {
        var r = try Exec.evalMain(#"""
            On Error Resume Next
            Err.Raise 20001
            RaiseEvent Out(CStr(Err.number))
            On Error Resume Next
            RaiseEvent Out(CStr(Err.number))
            Err.Raise 20002
            Err.Clear
            RaiseEvent Out(CStr(Err.number) & "|" & Err.source & "|")
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["20001", "0", "0||"])
    }

    @Test
    func resumeOutsideHandler_IsError20_ErrRaiseRange() throws
    {
        var r = try Exec.evalMain("Resume Next\nH:")
        #expect(r.error!.number == 20)
        r = try Exec.evalMain("Err.Raise 0")
        #expect(r.error!.number == 5)
        r = try Exec.evalMain("Err.Raise 65536")
        #expect(r.error!.number == 5)
        r = try Exec.evalMain("Err.Raise 65535")
        #expect(r.error!.number == 65535)
    }

    @Test
    func byRefWritesBeforeErrorRemain() throws
    {
        var r = try Exec.evalMain(#"""
            Dim V As Long
            On Error Resume Next
            WriteThenFail V
            RaiseEvent Out(CStr(V) & " " & CStr(Err.number))
            """#, #"""
            Sub WriteThenFail(P As Long)
                P = 3
                Err.Raise 20009
                P = 4
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["3 20009"])
    }

    @Test
    func recursiveActivations_HaveOwnHandlerState() throws
    {
        var r = try Exec.evalMain(#"""
            RaiseEvent Out(CStr(Level(3)))
            """#, #"""
            Function Level(ByVal N As Long) As Long
                If N = 0 Then Err.Raise 20000 + N
                On Error GoTo H
                Level = Level(N - 1) + 1
                Exit Function
            H:
                Level = 100 * N
            End Function
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        // Level(1) catches the error of Level(0): 100; Level(2) = 101, Level(3) = 102
        #expect(r.out == ["102"])
    }

    @Test
    func errorStatementIsInnermostStatement_CallStackInReport() throws
    {
        var host = ExecTestHost()
        var (_, e) = try Exec.start(#"""
            Public Sub Main()
                Helper
            End Sub
            Sub Helper()
                Err.Raise 20123
            End Sub
            """#, host)
        #expect(e.status == .failed)
        let reports = host.observations.compactMap { o -> (error: ScriptErrorInfo, handled: Bool)? in
            if case .error(_, let error, let handled) = o { return (error, handled) }
            return nil
        }
        try #require(reports.count == 1)
        let error = reports[0]
        #expect(!error.handled)
        #expect(error.error.callStack.map { $0.procedure } == ["Helper", "Main"])
        #expect(error.error.callStack[0].statement == e.error!.statement)
        #expect(e.error!.number == 20123)
    }
}
