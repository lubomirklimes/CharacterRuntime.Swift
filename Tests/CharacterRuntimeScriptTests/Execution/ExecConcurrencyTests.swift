// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic
///`Parallel` blocks, events, `Wait For`, `DoEvents` and the debugger (CharacterScript.md §9.4, §9.5, §16.2).
@Suite struct ExecConcurrencyTests
{
    @Test
    func parallel_BranchesInterleaveBySleep_SourceOrderAtSameTime() throws
    {
        let r = try Exec.evalMain(#"""
            Parallel
            Branch
                RaiseEvent Out("a0")
                Sleep 20
                RaiseEvent Out("a20")
            Branch
                RaiseEvent Out("b0")
                Sleep 10
                RaiseEvent Out("b10")
                Sleep 10
                RaiseEvent Out("b20")
            End Parallel
            RaiseEvent Out("end")
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["a0", "b0", "b10", "a20", "b20", "end"])
    }

    @Test
    func parallelAny_FirstFinisherWins_OthersCancelled() throws
    {
        let host = ExecTestHost()
        let (instance, e) = try Exec.start(Exec.outEvent + #"""
            Dim Owl As Character
            Public Sub Main()
                Set Owl = LoadCharacter("owl")
                Parallel Any
                Branch
                    Owl.Play "Waiting"
                    RaiseEvent Out("never")
                Branch
                    Sleep 100
                    RaiseEvent Out("timeout")
                End Parallel
                RaiseEvent Out("after")
            End Sub
            """#, host)
        let play = try single(host.pending)
        try host.advance(instance, 100)
        #expect(host.out == ["Out timeout", "Out after"])
        #expect(play.operation.state == ScriptOperationState.abandoned)
        let cancelled = try single(host.cancelledBranches)
        #expect(cancelled.index == 0)
        #expect(e.status == .completed)
        #expect(host.errors.isEmpty)
    }

    @Test
    func parallel_FailureCancelsOthers_RaisedAtParallel_Catchable() throws
    {
        let body = Exec.outEvent + #"""
            Public Sub Main()
                On Error Resume Next
                Parallel
                Branch
                    Sleep 50
                    RaiseEvent Out("never")
                Branch
                    Sleep 10
                    Err.Raise 20001
                Branch
                    Sleep 10
                    Err.Raise 20002
                End Parallel
                RaiseEvent Out(CStr(Err.number))
            End Sub
            """#
        let r = try Exec.eval(body)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["20001"])
        // the second failure of the same round is reported unhandled and discarded; the first is handled at Parallel
        #expect(r.errorPairs == [ErrorPair(20002, false), ErrorPair(20001, true)])
        let program = try Exec.program("Version 1.0\n" + body)
        #expect(r.errors[1].statement == Exec.statementId(program, "Err.Raise 20001"))
    }

    @Test
    func parallel_BranchHasOwnErr_AndHandlesItsErrors() throws
    {
        let r = try Exec.evalMain(#"""
            Parallel
            Branch
                On Error Resume Next
                Err.Raise 20005
                Sleep 10
                RaiseEvent Out("a " & CStr(Err.number))
            Branch
                Sleep 5
                RaiseEvent Out("b " & CStr(Err.number))
            End Parallel
            RaiseEvent Out("main " & CStr(Err.number))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["b 0", "a 20005", "main 0"])
    }

    @Test
    func parallel_AliasedByRefWrites_Error1032BeforeAnyBranch() throws
    {
        let r = try Exec.evalMain(#"""
            Dim V As Long, W As Long
            On Error Resume Next
            Both V, V
            RaiseEvent Out(CStr(Err.number) & " " & CStr(V))
            Err.Clear
            Both V, W
            RaiseEvent Out(CStr(Err.number) & " " & CStr(V) & CStr(W))
            """#, #"""
            Sub Both(A As Long, B As Long)
                Parallel
                Branch
                    A = 1
                Branch
                    B = 2
                End Parallel
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["1032 0", "0 12"])
    }

    @Test
    func parallel_SameCharacterThroughTwoVariables_Error1030() throws
    {
        let host = ExecTestHost()
        let (instance, e) = try Exec.start(Exec.outEvent + #"""
            Dim A As Character, B As Character
            Public Sub Main()
                Set A = LoadCharacter("owl")
                Set B = LoadCharacter("owl")
                A.Show
                Parallel
                Branch
                    A.Play "Wave"
                Branch
                    B.Play "Wave"
                End Parallel
            End Sub
            """#, host)
        // A.Show (pending) first
        try single(host.pending).operation.complete()
        try host.advance(instance, 0)
        #expect(e.status == .failed)
        #expect(e.error!.number == 1030)
        #expect(e.error!.branch.count == 1)
        // the first branch's request was cancelled with its branch
        #expect(host.calls[1].operation.state == ScriptOperationState.abandoned)
    }

    @Test
    func parallel_NestedAndRndSharedInInterleavingOrder() throws
    {
        let generator = ScriptRandom(seed: 3)
        let draws = (0..<3).map { _ in ExecTestHost.text(generator.nextSingle()) }
        let r = try Exec.evalMain(#"""
            Parallel
            Branch
                Sleep 10
                RaiseEvent Out("a " & CStr(Rnd))
            Branch
                Parallel
                Branch
                    RaiseEvent Out("b1 " & CStr(Rnd))
                Branch
                    Sleep 20
                    RaiseEvent Out("b2 " & CStr(Rnd))
                End Parallel
            End Parallel
            """#, seed: 3)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["b1 " + draws[0], "a " + draws[1], "b2 " + draws[2]])
    }

    @Test
    func parallel_CancellationCancelsEveryBranch() throws
    {
        let host = ExecTestHost()
        let (instance, e) = try Exec.start(Exec.outEvent + #"""
            Public Sub Main()
                Parallel
                Branch
                    Sleep 100
                Branch
                    Parallel
                    Branch
                        Sleep 100
                    Branch
                        Sleep 200
                    End Parallel
                End Parallel
            End Sub
            """#, host)
        #expect(try e.cancel())
        #expect(e.status == .cancelled)
        #expect(instance.branches().isEmpty)
        try host.advance(instance, 300)
        #expect(instance.isIdle)
    }

    // ───────────── events ─────────────

    static let clicks = Exec.outEvent + #"""
        Dim WithEvents Owl As Character
        Public Sub Main()
            Set Owl = LoadCharacter("owl")
        End Sub
        Public Sub Busy()
            Sleep 100
            RaiseEvent Out("busy done")
        End Sub
        Private Sub Owl_Click()
            RaiseEvent Out("click")
        End Sub
        """#
    @Test
    func handler_RunsWhenIdle_EventsQueuedWhileBusy() throws
    {
        let host = ExecTestHost()
        let (instance, _) = try Exec.start(Self.clicks, host)
        let owl = host.character("owl")
        try instance.deliverEvent(owl, "Click", [])
        try host.advance(instance, 0)
        #expect(host.out == ["Out click"])
        _ = instance.run("Busy")
        try host.advance(instance, 10)
        try instance.deliverEvent(owl, "Click", [])
        try instance.deliverEvent(owl, "DoubleClick", []);   // not observed: ignored
        try host.advance(instance, 50)
        #expect(instance.queue.count == 1)
        try host.advance(instance, 100)
        #expect(host.out == ["Out click", "Out busy done", "Out click"])
        #expect(host.takenByHandler == 2)
    }

    @Test
    func queueCapacity_DropsAndReports() throws
    {
        let host = ExecTestHost()
        let (instance, _) = try Exec.start(Self.clicks, host)
        _ = instance.run("Busy")
        try host.advance(instance, 0)
        for _ in 0..<66 { try instance.deliverEvent(host.character("owl"), "Click", []) }
        #expect(instance.queue.count == 64)
        #expect(host.droppedEvents == 2)
    }

    @Test
    func waitFor_TakesOldestAndCaptures_EarlyEventsPreserved_RebindingRemoves() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + #"""
            Dim WithEvents Editor As CodeEditor
            Public Sub Main()
                Dim L As Long
                Set Editor = HostObject("editor")
                Sleep 10
                Wait For Editor.LineChanged(L)
                RaiseEvent Out(CStr(L))
                Wait For Editor.LineChanged(L)
                RaiseEvent Out(CStr(L))
                Set Editor = HostObject("editor")
                Wait For Editor.LineChanged(L)
                RaiseEvent Out(CStr(L))
            End Sub
            """#, host)
        let e = instance.run("Main").execution!
        try host.advance(instance, 0)
        let editor = host.hostObjects["editor"]!
        try instance.deliverEvent(editor, "LineChanged", [ScriptValue.long(1)])
        try instance.deliverEvent(editor, "LineChanged", [ScriptValue.long(2)])
        try instance.deliverEvent(editor, "LineChanged", [ScriptValue.long(3)])
        try host.advance(instance, 10)
        #expect(host.out == ["Out 1", "Out 2"])
        #expect(host.removedEvents == 1)
        try instance.deliverEvent(editor, "LineChanged", [ScriptValue.long(4)])
        try host.advance(instance, 10)
        #expect(host.out == ["Out 1", "Out 2", "Out 4"])
        #expect(e.status == .completed)
    }

    @Test
    func doEvents_RunsQueuedHandlers_FailureDoesNotFailCaller() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + #"""
            Dim WithEvents Owl As Character
            Dim N As Long
            Public Sub Main()
                Set Owl = LoadCharacter("owl")
                Sleep 10
                DoEvents
                RaiseEvent Out("after " & CStr(N))
            End Sub
            Private Sub Owl_Click()
                N = N + 1
                If N = 1 Then Err.Raise 20001
                RaiseEvent Out("click " & CStr(N))
            End Sub
            """#, host)
        let e = instance.run("Main").execution!
        try host.advance(instance, 0)
        try instance.deliverEvent(host.character("owl"), "Click", [])
        try instance.deliverEvent(host.character("owl"), "Click", [])
        try host.advance(instance, 10)
        #expect(host.out == ["Out click 2", "Out after 2"])
        #expect(e.status == .completed)
        #expect(host.errorPairs == [ErrorPair(20001, false)])
        #expect(host.finished.count == 3)
    }

    @Test
    func end_ClearsQueue_RemovedByEnd() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + #"""
            Dim WithEvents Owl As Character
            Public Sub Main()
                Set Owl = LoadCharacter("owl")
                Sleep 10
                End
            End Sub
            Private Sub Owl_Click()
            End Sub
            """#, host)
        let e = instance.run("Main").execution!
        try host.advance(instance, 0)
        try instance.deliverEvent(host.character("owl"), "Click", [])
        try host.advance(instance, 10)
        #expect(e.status == .ended)
        #expect(instance.queue.isEmpty)
        #expect(host.removedEvents == 1)
    }

    // ───────────── debugger ─────────────

    static let debuggee = Exec.outEvent + #"""
        Public Sub Main()
            Dim X As Long
            X = 1
            Helper X
            RaiseEvent Out(CStr(X))
            Sleep 10
            RaiseEvent Out("late")
        End Sub
        Sub Helper(V As Long)
            Dim Twice As Long
            Twice = V * 2
            V = Twice
        End Sub
        """#
    @Test
    func breakpoint_PausesAndInspects_StepIntoOverOut() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Self.debuggee, host)
        let program = instance.program
        let helperCall = Exec.statementId(program, "Helper X")
        let twiceAssign = Exec.statementId(program, "Twice = V * 2")
        instance.setBreakpoints([helperCall])
        let e = instance.run("Main").execution!
        try host.advance(instance, 0)
        #expect(instance.isSuspended)
        #expect(instance.pausedStatement == helperCall)
        let paused = try single(host.pausedReports)
        #expect(paused.reason == .breakpoint)
        #expect(paused.branch.isEmpty)
        let frame = try single(instance.frames(instance.pausedFiber!))
        #expect(frame.procedure == "Main")
        #expect(try single(frame.variables.filter { $0.name == "X" }).scalar == ScriptValue.long(1))
        // while suspended nothing runs
        try host.advance(instance, 5)
        #expect(host.raised.isEmpty)
        instance.stepInto()
        try host.advance(instance, 0)
        // Dim has no run-time effect and no bound statement: the first statement of Helper is the assignment
        #expect(instance.pausedStatement == twiceAssign)
        #expect(instance.frames(instance.pausedFiber!).map { $0.procedure } == ["Helper", "Main"])
        instance.stepOver()
        try host.advance(instance, 0)
        #expect(instance.pausedStatement == Exec.statementId(program, "V = Twice"))
        instance.stepOut()
        try host.advance(instance, 0)
        #expect(instance.pausedStatement == Exec.statementId(program, "RaiseEvent Out(CStr(X))"))
        #expect(host.pausedReports.last!.reason == .step)
        instance.stepOver()
        try host.advance(instance, 0)
        #expect(host.out == ["Out 2"])
        #expect(instance.pausedStatement == Exec.statementId(program, "Sleep 10"))
        // stepping over a blocking point pauses after it, at its logical time
        instance.stepOver()
        try host.advance(instance, 20)
        #expect(instance.pausedStatement == Exec.statementId(program, "RaiseEvent Out(\"late\")"))
        instance.continueExecution()
        try host.advance(instance, 20)
        #expect(e.status == .completed)
        #expect(!(instance.isSuspended))
    }

    @Test
    func debugger_ModuleVariablesAndCancelWhilePaused() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + #"""
            Type P
                X As Long
                Name As String
            End Type
            Dim Points(1 To 2) As P
            Dim Count As Long
            Public Sub Main()
                Count = 3
                Points(2).Name = "b"
                RaiseEvent Out("x")
            End Sub
            """#, host)
        instance.setBreakpoints([Exec.statementId(instance.program, "RaiseEvent Out(\"x\")")])
        let e = instance.run("Main").execution!
        try host.advance(instance, 0)
        let vars = instance.moduleVariableViews()
        #expect(try single(vars.filter { $0.name == "Count" }).scalar == ScriptValue.long(3))
        let points = try single(vars.filter { $0.name == "Points" })
        #expect(points.children!.map { $0.name } == ["(1)", "(2)"])
        #expect(try single(points.children![1].children!.filter { $0.name == "Name" }).scalar == ScriptValue.string("b"))
        _ = try e.cancel()
        #expect(!(instance.isSuspended))
        #expect(e.status == .cancelled)
        #expect(host.raised.isEmpty)
    }

    @Test
    func debugger_BreakpointInBranch_ShowsBranchPathAndCallStack() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + #"""
            Public Sub Main()
                Parallel
                Branch
                    Sleep 10
                Branch
                    Inner
                End Parallel
            End Sub
            Sub Inner()
                RaiseEvent Out("in")
            End Sub
            """#, host)
        instance.setBreakpoints([Exec.statementId(instance.program, "RaiseEvent Out(\"in\")")])
        _ = instance.run("Main")
        try host.advance(instance, 0)
        let paused = try single(host.pausedReports)
        #expect(paused.callStack.map { $0.procedure } == ["Inner", "Main"])
        #expect(instance.pausedFiber!.branchPath.count == 1)
        #expect(paused.branch == instance.pausedFiber!.branchPath)
        #expect(instance.branches().count == 3)
        instance.continueExecution()
        try host.advance(instance, 10)
        #expect(instance.isIdle)
    }
}
