// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic
///Objects, blocking points, cancellation, limits and End (CharacterScript.md §8, §9.2, §9.3, §9.6, §9.7, §10.2).
@Suite struct ExecHostExecutionTests
{
    static let owl = Exec.outEvent + "Dim Owl As Character\n"
    @Test
    func request_BlocksUntilTerminal_ThenContinues() throws
    {
        let host = ExecTestHost()
        let (instance, e) = try Exec.start(Self.owl + #"""
            Public Sub Main()
                Set Owl = LoadCharacter("owl")
                Owl.Play "Wave"
                RaiseEvent Out("after")
            End Sub
            """#, host)
        let call = try single(host.pending)
        #expect(call.member == "Play")
        #expect(call.arguments.compactMap { $0.value } == [ScriptValue.string("Wave"), ScriptValue.boolean(false)])
        #expect(host.raised.isEmpty)
        #expect(!(instance.isIdle))
        try host.advance(instance, 50)
        #expect(host.raised.isEmpty)
        call.operation.complete()
        try host.advance(instance, 50)
        #expect(host.out == ["Out after"])
        #expect(e.status == .completed)
        #expect(instance.isIdle)
    }

    @Test
    func requestFailure_IsCatchableError_WithCharacterSource() throws
    {
        let host = ExecTestHost()
        host.onInvoke = { c in c.member == "Play" ? ScriptOperation.error(1001, c.target.sourceName, "unknown-animation") : nil }
        let (_, e) = try Exec.start(Self.owl + #"""
            Public Sub Main()
                Set Owl = LoadCharacter("owl")
                On Error Resume Next
                Owl.Play "Wave"
                RaiseEvent Out(CStr(Err.number) & " " & Err.source)
            End Sub
            """#, host)
        #expect(e.status == .completed)
        #expect(host.out == ["Out 1001 Owl"])
    }

    @Test
    func pendingFailure_RaisedWhenStatementResumes() throws
    {
        let host = ExecTestHost()
        let (instance, e) = try Exec.start(Self.owl + #"""
            Public Sub Main()
                Set Owl = LoadCharacter("owl")
                Owl.Play "Wave"
                RaiseEvent Out("never")
            End Sub
            """#, host)
        try single(host.pending).operation.fail(1020, "Owl")
        try host.advance(instance, 0)
        #expect(e.status == .failed)
        #expect(e.error!.number == 1020)
        #expect(e.error!.source == "Owl")
        #expect(host.raised.isEmpty)
    }

    @Test
    func nothingTarget_Is91() throws
    {
        let host = ExecTestHost()
        let (_, e) = try Exec.start(Self.owl + "Public Sub Main()\n    Owl.Show\nEnd Sub\n", host)
        #expect(e.error!.number == 91)
    }

    @Test
    func hostFunction_ResultConvertedOr1060_PropertyReadWrite() throws
    {
        var results: [ScriptValue?] = [ScriptValue.integer(41), ScriptValue.string("x"), nil]
        let host = ExecTestHost()
        host.onInvoke = { c in c.member == "LineCount" ? ScriptOperation.done(results.removeFirst()) : ScriptOperation.done() }
        let (_, e) = try Exec.start(Exec.outEvent + #"""
            Dim Editor As CodeEditor
            Public Sub Main()
                Set Editor = HostObject("editor")
                RaiseEvent Out(CStr(Editor.LineCount() + 1))
                Editor.ReadOnly = True
                RaiseEvent Out(CStr(Editor.ReadOnly) & " " & CStr(Editor.CurrentLine))
                On Error Resume Next
                RaiseEvent Out(CStr(Editor.LineCount()))
                RaiseEvent Out(CStr(Err.number) & " " & Err.source)
                Err.Clear
                RaiseEvent Out(CStr(Editor.LineCount()))
                RaiseEvent Out(CStr(Err.number))
            End Sub
            """#, host)
        #expect(e.status == .completed)
        #expect(host.out == ["Out 42", "Out True 0", "Out 1060 editor", "Out 1060"])
    }

    @Test
    func hostCall_PendingCompletesLater_ArgumentsAndDefaults() throws
    {
        let host = ExecTestHost()
        let (instance, e) = try Exec.start(Exec.outEvent + #"""
            Dim Editor As CodeEditor
            Public Sub Main()
                Set Editor = HostObject("editor")
                Editor.ShowHint "hi"
                Editor.HighlightLine 3.6
                RaiseEvent Out("done")
            End Sub
            """#, host)
        let first = try single(host.pending)
        #expect(first.arguments.compactMap { $0.value } == [ScriptValue.string("hi"), ScriptValue.integer(5)])
        first.operation.complete()
        try host.advance(instance, 0)
        let second = try single(host.pending)
        #expect(second.arguments.compactMap { $0.value } == [ScriptValue.long(4)])
        second.operation.fail(20001, "editor", "busy")
        try host.advance(instance, 0)
        #expect(e.error!.number == 20001)
        #expect(e.error!.description == "busy")
    }

    @Test
    func propertyWrite_InvalidValueIsError5() throws
    {
        let host = ExecTestHost()
        let (_, e) = try Exec.start(Self.owl + "Public Sub Main()\n    Set Owl = LoadCharacter(\"owl\")\n    Owl.Scale = 0\nEnd Sub\n", host)
        #expect(e.error!.number == 5)
    }

    @Test
    func cancel_WhileWaiting_AbandonsOperation_ReleasesFrame_NotAnError() throws
    {
        let host = ExecTestHost()
        let (instance, e) = try Exec.start(Self.owl + #"""
            Public Sub Main()
                On Error GoTo H
                Set Owl = LoadCharacter("owl")
                Work
                Exit Sub
            H:
                RaiseEvent Out("handler")
            End Sub
            Sub Work()
                Dim L(1 To 10) As String
                L(1) = "abc"
                Owl.Play "Wave"
            End Sub
            """#, host)
        let call = try single(host.pending)
        var abandoned = false
        call.operation.abandoned = { abandoned = true }
        #expect(instance.account.cells == 11)
        #expect(instance.account.stringData == 3)
        #expect(try e.cancel())
        #expect(abandoned)
        #expect(call.operation.state == ScriptOperationState.abandoned)
        #expect(e.status == .cancelled)
        #expect(host.raised.isEmpty)
        #expect(host.errors.isEmpty)
        #expect(instance.account.cells == 1)
        #expect(instance.account.stringData == 0)
        #expect(instance.isIdle)
        #expect(!(try e.cancel()))
        call.operation.complete();   // a late completion is ignored
        try host.advance(instance, 0)
        #expect(host.finished.contains { $0 === e })
    }

    @Test
    func cancel_DuringSleepWithElementReference_ReleasesLock() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + #"""
            Dim A() As Long
            Public Sub Main()
                ReDim A(1 To 3)
                Hold A(2)
            End Sub
            Sub Hold(E As Long)
                Sleep 1000
                E = 1
            End Sub
            Public Sub Grow()
                ReDim A(1 To 5)
                RaiseEvent Out(CStr(UBound(A)))
            End Sub
            """#, host)
        let e = instance.run("Main").execution!
        try host.advance(instance, 10)
        _ = try e.cancel()
        _ = instance.run("Grow")
        try host.advance(instance, 10)
        #expect(host.out == ["Out 5"])
    }

    @Test
    func cancel_RunningStatementFromHostCallback_HonouredAtNextStatement() throws
    {
        let host = ExecTestHost()
        var execution: ScriptExecution?
        host.onRaise = { _, _ in _ = try? execution!.cancel() }
        let instance = try Exec.instance(Exec.outEvent + "Public Sub Main()\n    RaiseEvent Out(\"a\")\n    RaiseEvent Out(\"b\")\nEnd Sub\n", host)
        execution = instance.run("Main").execution
        try host.advance(instance, 0)
        #expect(host.out == ["Out a"])
        #expect(execution!.status == .cancelled)
    }

    @Test
    func runRefusals_BusyAndEnded() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + "Public Sub Main()\n    Sleep 10\nEnd Sub\nPublic Sub Stop1()\n    End\nEnd Sub\n", host)
        #expect(instance.run("Main").execution != nil)
        let busy = instance.run("Main")
        #expect(busy.execution == nil)
        #expect(busy.refusals == ["instance-busy"])
        try host.advance(instance, 10)
        let stop = instance.run("Stop1").execution!
        try host.advance(instance, 10)
        #expect(stop.status == .ended)
        #expect(instance.isEnded)
        #expect(host.ended == 1)
        let ended = instance.run("Main")
        #expect(ended.execution == nil)
        #expect(ended.refusals == ["instance-ended"])
    }

    @Test
    func infiniteLoop_StatementsPerTime_Is1050_Uncatchable() throws
    {
        let r = try Exec.evalMain(#"""
            On Error Resume Next
            Do
            Loop
            """#)
        #expect(r.status == "failed")
        #expect(r.error!.number == 1050)
        #expect(r.errors.map { $0.handled } == [false])
    }

    @Test
    func statementsPerTime_CounterResetsWhenTimeAdvances() throws
    {
        // 30 × (1,000 iterations ≈ 2,000 statements) between Sleeps: far below 100,000 per time, above it in total
        var r = try Exec.evalMain(#"""
            Dim I As Long, J As Long
            For J = 1 To 30
                For I = 1 To 2000
                Next
                Sleep 1
            Next
            RaiseEvent Out("done")
            """#, limits: Exec.limits { $0.maxStatementsPerTime = 5000 })
        #expect(r.isCompleted, "\(r.summary)")
        r = try Exec.evalMain(#"""
            Dim I As Long
            For I = 1 To 6000
            Next
            """#, limits: Exec.limits { $0.maxStatementsPerTime = 5000 })
        #expect(r.error!.number == 1050)
    }

    @Test
    func sleepZeroLoop_StopsAtAdvanceBudget_ThenFailsAtPerTimeLimit() throws
    {
        // the advance budget never fails anything (decision N.3): each advance stops; the per-time count of the execution fails it
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + "Public Sub Main()\n    Do\n        Sleep 0\n    Loop\nEnd Sub\n", host)
        instance.budget.limit = 1000;   // the per-advance budget is a setting of the host (CS §17), not an instance limit
        let e = instance.run("Main").execution!
        #expect(!(try host.advance(instance, 0)))
        #expect(e.status == .running)
        #expect(instance.isStoppedByBudget)
        #expect(instance.budget.used == 1000)
        let calls = try host.advanceFully(instance, 0)
        #expect(e.status == .failed)
        #expect(e.error!.number == 1050)
        #expect(calls == 100);   // 100,000 units per time in advances of 1,000
    }

    @Test
    func requestsPerExecution_Limit1050() throws
    {
        let host = ExecTestHost()
        host.onInvoke = { _ in ScriptOperation.done() }
        let (_, e) = try Exec.start(Self.owl + #"""
            Public Sub Main()
                Set Owl = LoadCharacter("owl")
                Owl.Show
                Owl.Hide
                On Error Resume Next
                Owl.Show
                RaiseEvent Out(CStr(Err.number))
            End Sub
            """#, host, limits: Exec.limits { $0.maxRequestsPerExecution = 2 })
        #expect(host.out == ["Out 1050"])
        #expect(host.calls.count == 2)
        #expect(e.status == .completed)
    }

    @Test
    func unload_ClearsEveryReference() throws
    {
        let host = ExecTestHost()
        host.onInvoke = { _ in ScriptOperation.done() }
        let (_, e) = try Exec.start(Self.owl + #"""
            Dim Copies(1) As Character
            Public Sub Main()
                Dim Mine As Character
                Set Owl = LoadCharacter("owl")
                Set Mine = Owl
                Set Copies(1) = Owl
                Unload Mine
                RaiseEvent Out(CStr(Owl Is Nothing) & CStr(Mine Is Nothing) & CStr(Copies(1) Is Nothing))
                On Error Resume Next
                Unload Owl
                RaiseEvent Out(CStr(Err.number))
            End Sub
            """#, host)
        #expect(e.status == .completed)
        #expect(host.out == ["Out TrueTrueTrue", "Out 91"])
    }

    @Test
    func raiseEvent_ReportsObservationAndCallsListener() throws
    {
        let host = ExecTestHost()
        _ = try Exec.start("Event Finished(ByVal Score As Long, ByVal Who As String)\nPublic Sub Main()\n    RaiseEvent Finished(42, \"me\")\nEnd Sub\n", host)
        let raised = try single(host.observations.compactMap { o -> (event: String, arguments: [ScriptValue])? in
            if case .raised(_, let event, let arguments) = o { return (event, arguments) }
            return nil
        })
        #expect(raised.event == "Finished")
        #expect(raised.arguments == [ScriptValue.long(42), ScriptValue.string("me")])
        #expect(host.out == ["Finished 42, me"])
    }

    @Test
    func dispose_CancelsAndReleasesEverything() throws
    {
        let host = ExecTestHost()
        let (instance, e) = try Exec.start(Self.owl + "Public Sub Main()\n    Set Owl = LoadCharacter(\"owl\")\n    Owl.Play \"Wave\"\nEnd Sub\n", host)
        try instance.dispose()
        #expect(e.status == .cancelled)
        #expect(try single(host.calls).operation.state == ScriptOperationState.abandoned)
        #expect(instance.isDisposed)
        #expect(instance.account.cells == 0)
        #expect(!(try instance.settle()))
        // run on a disposed instance is a host defect (a precondition, the .NET ObjectDisposedException)
    }
}
