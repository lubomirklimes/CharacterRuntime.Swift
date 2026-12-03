// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic
///Decision N.1–N.3: statement limits count work units; the per-time limit fails one execution; the advance budget only stops
/// the advance, which the next one continues exactly.
@Suite struct ExecWorkUnitTests
{
    // Unbounded work would take hours; 30 s keeps the check robust in Debug builds under parallel test load.
    static func prompt(_ watch: ContinuousClock.Instant) { #expect(ContinuousClock.now - watch < .seconds(30)) }
    @Test
    func reDimInLoop_Fails1050Promptly_Uncatchable() throws
    {
        let watch = ContinuousClock.now
        let r = try Exec.evalMain(#"""
            On Error Resume Next
            Dim a() As Long, i As Long
            For i = 1 To 50000
                ReDim a(999000)
            Next
            RaiseEvent Out("done")
            """#)
        Self.prompt(watch)
        #expect(r.status == "failed")
        #expect(r.error!.number == 1050)
        #expect(r.raised.isEmpty)
    }

    @Test
    func reDimCount_IsBulkUnits() throws
    {
        // each ReDim of 999,001 elements scans the old storage (975 units after the first) and allocates the new one (975 units):
        // about 1,953 units per iteration, so 50 iterations fit in 100,000 and 52 do not
        #expect(try Exec.evalMain("Dim a() As Long, i As Long\nFor i = 1 To 50\n    ReDim a(999000)\nNext").status == "completed")
        #expect(try Exec.evalMain("Dim a() As Long, i As Long\nFor i = 1 To 52\n    ReDim a(999000)\nNext").error!.number == 1050)
    }

    @Test
    func arrayCopyAndErase_CountUnits() throws
    {
        let watch = ContinuousClock.now
        let r = try Exec.evalMain(#"""
            Dim a() As Long, b() As Long, i As Long
            ReDim a(499000)
            For i = 1 To 100000
                b = a
                Erase b
            Next
            """#)
        Self.prompt(watch)
        #expect(r.error!.number == 1050)
    }

    @Test
    func longStringOperations_CountUnits() throws
    {
        let watch = ContinuousClock.now
        let r = try Exec.evalMain(#"""
            Dim s As String, t As String, i As Long, n As Long
            s = String$(60000, "x")
            For i = 1 To 1000000
                t = s & "y"
                n = n + InStr(s, "y")
            Next
            """#)
        Self.prompt(watch)
        #expect(r.error!.number == 1050)
        // short strings cost nothing extra: 25,000 iterations of 4 units stay below the limit
        let r2 = try Exec.evalMain(#"""
            Dim s As String, t As String, i As Long
            s = String$(1000, "x")
            For i = 1 To 24000
                t = s & "y"
                t = Left$(t, 1000)
            Next
            """#)
        #expect(r2.isCompleted, "\(r2.summary)")
    }

    @Test
    func recordCopiesAndFrames_CountUnits() throws
    {
        let watch = ContinuousClock.now
        let r = try Exec.eval(Exec.outEvent + #"""
            Type Big
                A(1 To 200000) As Long
            End Type
            Dim G As Big
            Sub Touch(ByVal x As Long)
                Dim scratch As Big
            End Sub
            Public Sub Main()
                Dim b As Big, i As Long
                For i = 1 To 100000
                    b = G
                    Touch i
                Next
            End Sub
            """#)
        Self.prompt(watch)
        #expect(r.error!.number == 1050)
    }

    @Test
    func perTimeLimit_FailsOnlyThatExecution() throws
    {
        let host = ExecTestHost()
        let instance = try Exec.instance(Exec.outEvent + #"""
            Public Sub Spin()
                Do
                Loop
            End Sub
            Public Sub Tick()
                Dim i As Long
                For i = 1 To 3
                    Sleep 1
                    RaiseEvent Out("tick " & CStr(i))
                Next
            End Sub
            """#, host)
        let tick = instance.run("Tick").execution!
        try host.advance(instance, 0)
        let spin = instance.run("Spin").execution
        #expect(spin == nil);   // one active execution per instance (§3.3): run Spin in a second instance instead
        let other = try Exec.instance(Exec.outEvent + "Public Sub Spin()\n    Do\n    Loop\nEnd Sub\n", host)
        let spinning = other.run("Spin").execution!
        other.budget = instance.budget;   // shared, as the script host shares it
        try host.advanceFully(other, 0)
        #expect(spinning.error!.number == 1050)
        try host.advanceFully(instance, 10)
        #expect(tick.status == ScriptExecutionStatus.completed)
        #expect(host.out == ["Out tick 1", "Out tick 2", "Out tick 3"])
    }

    static let sleepLoop = Exec.outEvent + #"""
        Public Sub Main()
            Dim i As Long, k As Long
            For i = 1 To 600000
                Sleep 1
                k = k + 1
                If i Mod 100000 = 0 Then RaiseEvent Out(CStr(i) & " " & CStr(k))
            Next
        End Sub
        """#

    static func runSleepLoop(_ step: Double) throws -> (out: [String], status: ScriptExecutionStatus, calls: Int) {
        let host = ExecTestHost()
        var times = [String]()
        host.onRaise = { _, args in times.append(String(Int(host.now)) + ": " + ExecTestHost.text(args[0])) }
        let instance = try Exec.instance(sleepLoop, host)
        let e = instance.run("Main").execution!
        var calls = 0
        var t = step
        while true {
            calls += try host.advanceFully(instance, t)
            if t >= 600000 { break }
            t = min(t + step, 600000)
        }
        return (times, e.status, calls)
    }

    @Test
    func sleepLoopOver600000ms_OneAdvanceOrSplit_SameOutcome() throws {
        let big = try Self.runSleepLoop(600000)
        #expect(big.status == .completed)
        // about 4 units per iteration: 2.4 million units need three advances of 1,000,000
        #expect(big.calls == 3)
        #expect(big.out.count == 6)
        #expect(big.out.last == "600000: 600000 600000")
        let split = try Self.runSleepLoop(997)
        #expect(split.status == .completed)
        #expect(split.out == big.out)
    }

    static func trace(_ budget: Int?) throws -> [String] {
        let source = Exec.outEvent + #"""
            Sub Work(ByVal tag As String, ByVal count As Long)
                Dim i As Long
                For i = 1 To count
                    RaiseEvent Out(tag & CStr(i))
                    If i Mod 3 = 0 Then Sleep 1
                Next
            End Sub
            Public Sub Main()
                Parallel
                Branch
                    Work "a", 7
                    Parallel
                    Branch
                        Work "c", 5
                    Branch
                        Work "d", 4
                    End Parallel
                Branch
                    Work "b", 9
                End Parallel
                RaiseEvent Out("main")
            End Sub
            Public Sub Second()
                Work "s", 8
            End Sub
            """#
        let host = ExecTestHost()
        var trace = [String]()
        host.onRaise = { _, args in trace.append(String(Int(host.now)) + " " + ExecTestHost.text(args[0])) }
        let first = try Exec.instance(source, host)
        let second = try Exec.instance(source, host)
        if let b = budget { first.budget = ScriptStatementBudget(b) }
        second.budget = first.budget
        _ = first.run("Main")
        _ = second.run("Second")
        // a minimal two-instance host: settle passes over the instances until nothing progresses; when the budget stops an instance,
        // the advance returns and the next one continues the same pass at that instance (N.3)
        let order = [first, second]
        var next = 0
        var passProgressed = false
        for _ in 0..<1_000_000 {
            first.budget.reset()
            var stopped = false
            while !stopped {
                while next < order.count {
                    if try order[next].settle() { passProgressed = true }
                    if order[next].isStoppedByBudget { stopped = true; break }
                    next += 1
                }
                if stopped { break }
                next = 0
                if !passProgressed { break }
                passProgressed = false
            }
            if stopped { continue }
            let due = [first.nextSleepDeadline(after: host.now), second.nextSleepDeadline(after: host.now)].compactMap { $0 }.min()
            guard let due else { break }
            host.now = due
        }
        return trace
    }

    /// Two executions, nested Parallel branches and a handler interleave at every logical time; the trace is the same with any advance
    /// budget, however small.
    @Test(arguments: [1, 2, 7, 13])
    func tinyAdvanceBudget_SameTrace(_ budget: Int) throws {
        let reference = try Self.trace(nil)
        #expect(reference.contains { $0.hasSuffix(" main") })
        #expect(try Self.trace(budget) == reference)
    }
}
