// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript

private let out = "Event Out(ByVal S As String)\n"

/// The advance loop of CharacterScript.md §9.3: T moves only through `advance`, to Sleep deadlines and — while a request is awaited — to
/// the agent host's next due time (R2), never by fixed polling; the debugger freezes T; misuse throws.
@Suite struct ScriptHostClockTests {
    @Test func sleepDeadlinesAreTheOnlyStepsWithoutRequests() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(out + """
                Public Sub Main()
                    Sleep 1000
                    RaiseEvent Out("a")
                    Sleep 500
                    RaiseEvent Out("b")
                End Sub
                """)
            let execution = try rig.run(instance)
            try rig.advance(10_000)
            #expect(rig.steps == [1000, 1500, 10_000])
            #expect(rig.raised == ["Out a @1000", "Out b @1500"])
            #expect(execution.state == .completed)
            #expect(rig.host.processedTime == 10_000)
            #expect(rig.clock.nowMs == 10_000)
        }
    }

    @Test func anAwaitedRequestStepsToTheAgentHostsDueTimesOnly() throws {
        try withRig { (rig: Rig) throws in
            var bindings = ScriptBindings(); bindings.bindCharacter("a", to: rig.agent())
            let instance = try rig.create(out + """
                Dim A As Character
                Public Sub Main()
                    Set A = HostCharacter("a")
                    A.Play "Greet"
                    RaiseEvent Out("done")
                End Sub
                """, bindings)
            try rig.run(instance)
            try rig.advance(5000)
            let ended = rig.of(.requestEnded)
            #expect(ended.count == 1)
            #expect(ended.first?.timeMs == 300)
            #expect(ended.first?.status == "completed")
            #expect(rig.raised == ["Out done @300"])
            #expect(rig.steps == rig.steps.sorted())
            #expect(Set(rig.steps).count == rig.steps.count)
            #expect(rig.steps.allSatisfy { $0.truncatingRemainder(dividingBy: 100) == 0 }, "\(rig.steps)")
            #expect(rig.steps.count <= 6, "\(rig.steps)")
            #expect(rig.steps.last == 5000)
        }
    }

    @Test func advanceToTheProcessedTimeSettlesWithoutMovingTheClock() async throws {
        let rig = Rig()
        defer { rig.close() }
        let instance = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"x\")\nEnd Sub\n")
        let execution = try rig.run(instance)
        try rig.advance(0)
        #expect(rig.steps.isEmpty)
        #expect(rig.raised == ["Out x @0"])
        #expect(execution.state == .completed)
        #expect(execution.result?.state == .completed)
        #expect(await execution.completion.state == .completed)
    }

    @Test func completionResumesWhenAnAdvanceFinishesTheExecution() async throws {
        let rig = Rig()
        defer { rig.close() }
        let instance = try rig.create(out + "Public Sub Main()\n    Sleep 100\n    Err.Raise 5\nEnd Sub\n")
        let execution = try rig.run(instance)
        async let awaited = execution.completion
        try rig.advance(50)
        #expect(execution.result == nil)
        try rig.advance(200)
        let result = await awaited
        #expect(result.state == .failed)
        #expect(result.error?.number == 5)
    }

    @Test func misuseOfAdvanceThrows() throws {
        try withRig { (rig: Rig) throws in
            try rig.advance(100)
            #expect(misuseKind { try rig.host.advance(to: 99) } == .invalidArgument)
            #expect(misuseKind { try rig.host.advance(to: .nan) } == .invalidArgument)
            #expect(misuseKind { try rig.host.advance(to: .infinity) } == .invalidArgument)
            rig.clock.advance(5)
            #expect(misuseKind { try rig.host.advance(to: 200) } == .invalidOperation)
        }
    }

    @Test func advanceIsNotReentrant() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"x\")\nEnd Sub\n")
            var inner: ScriptHostMisuseError.Kind?
            instance.onEventRaised = { [unowned rig] _ in inner = misuseKind { try rig.host.advance(to: 50) } }
            try rig.run(instance)
            try rig.advance(10)
            #expect(inner == .invalidOperation)
        }
    }

    @Test func theDebuggerFreezesTheProcessedTime() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(out + """
                Public Sub Main()
                    Sleep 100
                    RaiseEvent Out("a")
                End Sub
                """)
            try instance.suspend()
            let execution = try rig.run(instance)
            let result = try rig.advance(1000)
            #expect(!result.reachedTarget)
            #expect(instance.isSuspended)
            #expect(rig.host.isSuspended)
            #expect(rig.host.processedTime == 0)
            #expect(rig.clock.nowMs == 0)
            #expect(instance.suspendedStatement != nil)
            #expect(try !instance.frames(execution).isEmpty)
            #expect(execution.state == .running)
            // Resumed, the Sleep counts from the frozen T, not from the target of the suspended call.
            try instance.resume()
            try rig.advance(1000)
            #expect(rig.raised == ["Out a @100"])
            #expect(execution.state == .completed)
        }
    }

    @Test func executionsAreNumberedPerScriptHostAcrossInstances() throws {
        try withRig { (rig: Rig) throws in
            let one = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"1\")\nEnd Sub\n")
            let two = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"2\")\nEnd Sub\n")
            let a = try rig.run(one), b = try rig.run(two)
            #expect(a.id == 1 && b.id == 2)
            #expect(try one.run().refusals == ["instance-busy"])
            try rig.advance(0)
            #expect(try rig.run(one).id == 3)
            try rig.advance(0)
            // Instances settle in creation order.
            #expect(rig.raised == ["Out 1 @0", "Out 2 @0", "Out 1 @0"])
        }
    }

    @Test func runRefusalsAreReportedNotThrown() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create("Public Sub Main(ByVal N As Long)\nEnd Sub\n")
            #expect(try instance.run("Other").refusals == ["unknown-entry"])
            #expect(try instance.run("Main").refusals == ["argument-missing"])
            #expect(try instance.run("Main", arguments: [.long(1)]).succeeded)
            #expect(throws: ScriptStartError.self) { try instance.run("Main").get() }
        }
    }
}

/// The per-advance budget of CharacterScript.md §9.3 *Partial advance* and §17 (decision N.3): running out fails nothing, the advance
/// returns with T ≤ target and `reachedTarget` false, and the next advance continues exactly, so the trace never depends on how the host
/// splits time into advances.
@Suite struct ScriptHostBudgetTests {
    static let busy = """
        Event Out(ByVal S As String)
        Dim A As Character
        Public Sub Main()
            Set A = HostCharacter("a")
            Dim i As Long, j As Long, s As String
            For i = 1 To 40
                s = s & CStr(i)
            Next
            Parallel
            Branch
                A.Play "Greet"
                RaiseEvent Out("played " & Len(s))
            Branch
                For j = 1 To 30
                    Sleep 7
                Next
                RaiseEvent Out("slept")
            End Parallel
            A.Wait 0
            A.Wait 0
            RaiseEvent Out("end")
        End Sub
        """

    static let spinner = """
        Event Out(ByVal S As String)
        Public Sub Main()
            Dim n As Long
            Do While n < 300
                n = n + 1
                If n Mod 20 = 0 Then RaiseEvent Out("tick " & n)
                If n Mod 50 = 0 Then Sleep 3
                If n Mod 70 = 0 Then DoEvents
            Loop
        End Sub
        """

    /// A runtime event without the process-wide agent and request numbers (they differ between rigs).
    static func describe(_ e: AgentEvent) -> String {
        "\(ms(e.timeMs)) " + "\(e.kind)".replacingOccurrences(of: #"request: -?[0-9]+"#, with: "request", options: .regularExpression)
    }

    /// Runs both scripts with `budget`, advancing to every target (repeated until reached), and returns the trace of every advance.
    static func trace(_ budget: Int?, _ targets: [Double], requestEventsOnly: Bool = false, partial: inout [(Double, Double)]) throws -> [String] {
        let rig = Rig()
        defer { rig.close() }
        if let budget { try rig.host.setAdvanceBudget(budget) }
        var bindings = ScriptBindings(); bindings.bindCharacter("a", to: rig.agent())
        let busy = try rig.create(Self.busy, bindings)
        let spinner = try rig.create(Self.spinner)
        busy.tracing = true; spinner.tracing = true
        try rig.run(busy); try rig.run(spinner)
        var lines = [String]()
        for target in targets {
            while true {
                let result = try rig.host.advance(to: target)
                for item in result.trace {
                    switch item {
                    case .script(let e):
                        lines.append("\(e.type.rawValue) @\(ms(e.timeMs)) i\(e.instance === busy ? 1 : 2) x\(e.execution.map { String($0.id) } ?? "") s\(e.statement.map(String.init) ?? "") b\((e.branch ?? []).map(String.init).joined(separator: ".")) \(e.status ?? "") \(e.event ?? "")")
                    case .runtime(let r):
                        var keep = !requestEventsOnly
                        switch r.kind { case .requestStarted, .requestCompleted, .requestCancelled: keep = true; default: break }
                        if keep { lines.append(describe(r)) }
                    }
                }
                if result.reachedTarget { break }
                #expect(rig.host.processedTime <= target)
                partial.append((rig.host.processedTime, target))
            }
            #expect(rig.host.processedTime == target)
        }
        return lines + rig.raised
    }

    static let targets: [Double] = [0, 100, 250, 1000, 3000]

    @Test func tinyBudgetsGiveTheSameTraceAsTheDefault() throws {
        var none = [(Double, Double)]()
        let expected = try Self.trace(nil, Self.targets, partial: &none)
        #expect(expected.contains("Out end @300"))
        #expect(expected.contains("Out tick 300 @15"))
        for budget in [1, 2, 3, 5, 17, 250] {
            var partial = [(Double, Double)]()
            let actual = try Self.trace(budget, Self.targets, partial: &partial)
            #expect(actual == expected, "budget \(budget): \(actual.difference(from: expected).prefix(4))")
            #expect(!partial.isEmpty)
        }
    }

    @Test func arbitrarySplitsOfTimeAndBudgetGiveTheSameScriptTrace() throws {
        var none = [(Double, Double)]()
        let expected = try Self.trace(nil, Self.targets, requestEventsOnly: true, partial: &none)
        for (budget, step) in [(1, 1.0), (3, 7.0), (11, 33.0), (1_000_000, 10.0), (2, 70.0)] {
            var targets: [Double] = [0]
            var t = step
            while t < 3000 { targets.append(t); t += step }
            targets.append(3000)
            let actual = try Self.trace(budget, targets, requestEventsOnly: true, partial: &none)
            #expect(actual == expected, "budget \(budget) step \(step): \(actual.difference(from: expected).prefix(4))")
        }
    }

    @Test func anExhaustedBudgetStopsAtAStatementBoundaryWithoutMovingTime() throws {
        try withRig { (rig: Rig) throws in
            try rig.host.setAdvanceBudget(10)
            let instance = try rig.create("Event Out(ByVal S As String)\nPublic Sub Main()\n Dim i As Long\n For i = 1 To 100\n Next\n RaiseEvent Out(\"done\")\n Sleep 50\n RaiseEvent Out(\"later\")\nEnd Sub\n")
            let execution = try rig.run(instance)
            let first = try rig.host.advance(to: 1000)
            #expect(!first.reachedTarget)
            #expect(rig.host.processedTime == 0)
            #expect(rig.clock.nowMs == 0)
            #expect(execution.state == .running)
            #expect(rig.raised.isEmpty)
            var advances = 1
            while try !rig.host.advance(to: 1000).reachedTarget { advances += 1 }
            #expect((10...12).contains(advances))
            #expect(rig.raised == ["Out done @0", "Out later @50"])
            #expect(execution.state == .completed)
            #expect(try rig.host.advance(to: 1000).reachedTarget)
        }
    }

    @Test func theBudgetIsAHostSettingNotAnInstanceLimit() throws {
        try withRig { (rig: Rig) throws in
            #expect(rig.host.advanceBudget == 1_000_000)
            #expect(rig.host.advanceBudget == ScriptHost.defaultAdvanceBudget)
            #expect(misuseKind { try rig.host.setAdvanceBudget(0) } == .invalidArgument)
            var limits = ScriptLimits.default; limits.maxStatementsPerTime = 10
            _ = try rig.create("Public Sub Main()\nEnd Sub\n", options: ScriptInstanceOptions(seed: 0, limits: limits))
            #expect(rig.host.advanceBudget == 1_000_000)
            // the per-time limit stays per execution: a runaway execution fails with 1050, its neighbour runs on
            let bad = try rig.run(try rig.create("Public Sub Main()\n Do\n Loop\nEnd Sub\n"))
            let good = try rig.run(try rig.create("Event Out(ByVal S As String)\nPublic Sub Main()\n Sleep 5\n RaiseEvent Out(\"ok\")\nEnd Sub\n"))
            try rig.advance(10)
            #expect(bad.error?.number == 1050)
            #expect(good.state == .completed)
            #expect(rig.raised == ["Out ok @5"])
        }
    }
}
