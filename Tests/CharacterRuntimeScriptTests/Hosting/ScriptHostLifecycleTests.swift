// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript

/// Instance and host lifetime (CharacterScript.md §9.7, §10.1): disposal ends the executions, cancels their requests, unloads
/// script-owned characters and unbinds host objects; nothing of a disposed instance stays reachable (weak-reference leak checks). The
/// object graph has no retain cycles: the script host holds its instances, an instance holds its host weakly, executions, handles,
/// host-object bindings and host calls hold the instance weakly. Semantics never depend on `deinit`: an instance released without
/// `dispose` is disposed only by its host's `dispose`.
@Suite struct ScriptHostLifecycleTests {
    static let busy = """
        Dim A As Character
        Dim G As Character
        Dim WithEvents C As Calc
        Public Sub Main()
            Set C = HostObject("calc")
            Set G = LoadCharacter("guide")
            Set A = HostCharacter("a")
            A.Play "Forever"
        End Sub
        Private Sub C_Rang(ByVal N As Long)
            Sleep 10000
        End Sub
        """

    static func calc() throws -> ScriptHostObject {
        try ScriptHostObject(hostInterface(calcJson)).method("Add") { $0.complete(.long(0)) }.property("Count", get: { .long(0) }, set: { _ in })
    }

    static func bindings(_ rig: Rig, _ calc: ScriptHostObject) -> ScriptBindings {
        var bindings = ScriptBindings(resolver: ScriptResolver(characters: { _ in HostCharacter.source() }))
        bindings.bindCharacter("a", to: rig.agents.agents.first { $0.name == "a" } ?? rig.agent())
        bindings.bindHostObject("calc", to: calc)
        return bindings
    }

    /// Starts, exercises and disposes an instance; returns weak references to everything it made.
    static func startAndDispose(_ rig: Rig, _ calc: ScriptHostObject) throws -> [() -> AnyObject?] {
        let instance = try rig.create(busy, bindings(rig, calc))
        let execution = try rig.run(instance)
        try rig.advance(rig.host.processedTime + 100)
        try calc.raiseEvent("Rang", [.long(1)])
        try rig.advance(rig.host.processedTime + 100)
        #expect(rig.agents.agents.count == 2)
        #expect(!rig.host.liveRequests.isEmpty)
        let loaded = rig.agents.agents.first { $0.name != "a" }!
        #expect(rig.of(.eventQueued).filter { $0.instance === instance }.count == 1)    // the handler waits for Main (§9.5)
        let request = rig.host.liveRequests.first!.request
        try instance.dispose()
        try instance.dispose()       // idempotent
        #expect(execution.state == .cancelled)     // §9.7: cancelled as in §9.6
        #expect(execution.result?.state == .cancelled)
        #expect(misuseKind { _ = try instance.run() } == .disposed)       // never a crash
        #expect(misuseKind { try instance.suspend() } == .disposed)
        #expect(try !execution.cancel())
        return [instance, execution, loaded, request].map(weakReference)
    }

    @Test func aDisposedInstanceLeavesNothingBehind() throws {
        try withRig { (rig: Rig) throws in
            let calc = try Self.calc()
            let weak = try Self.startAndDispose(rig, calc)
            #expect(rig.host.instances.isEmpty)
            #expect(rig.host.liveRequests.isEmpty)
            #expect(calc.bindingCount == 0)
            #expect(rig.agents.agents.map(\.name) == ["a"])      // the host-bound character stays, the loaded one is gone
            #expect(rig.agents.agents[0].queuedRequests.isEmpty)  // its request was cancelled
            try rig.advance(rig.host.processedTime + 10)
            rig.events.removeAll()                                // the test's own record of script events refers to the instance
            for (i, reference) in weak.enumerated() { #expect(reference() == nil, "object \(i) leaked") }
        }
    }

    @Test func manyInstancesDoNotAccumulateState() throws {
        try withRig { (rig: Rig) throws in
            let calc = try Self.calc()
            var weak = [() -> AnyObject?]()
            for _ in 0..<25 { weak += try Self.startAndDispose(rig, calc) }
            #expect(rig.host.instances.isEmpty)
            #expect(rig.host.liveRequests.isEmpty)
            #expect(calc.bindingCount == 0)
            #expect(rig.agents.agents.count == 1)
            try rig.advance(rig.host.processedTime + 10)      // the events of the last disposal are returned (they refer to the instance)
            rig.events.removeAll()
            #expect(weak.allSatisfy { $0() == nil })
        }
    }

    /// Repeated create/run/dispose of whole script hosts: the host, its agent host, instances, executions, host objects, async host calls
    /// and resources are all released.
    @Test func repeatedHostsAreReleased() async throws {
        var weak = [() -> AnyObject?]()
        for round in 0..<10 {
            var references: [() -> AnyObject?] = []
            do {
                let rig = Rig()
                let calc = try ScriptHostObject(hostInterface(calcJson))
                    .asyncMethod("Add") { arguments in .long((arguments[0].longValue ?? 0) &+ (arguments[1].longValue ?? 0)) }
                    .property("Count", get: { .long(0) }, set: { _ in })
                let resource = try ScriptResource(id: "t", mediaType: "text/plain") { Array("hi".utf8) }
                var bindings = Self.bindings(rig, calc)
                bindings.resolver?.resources = { [weak resource] _ in resource }
                let instance = try rig.create("""
                    Event Out(ByVal S As String)
                    Dim WithEvents C As Calc
                    Dim G As Character
                    Public Sub Main()
                        Set C = HostObject("calc")
                        Set G = LoadCharacter("guide")
                        RaiseEvent Out(CStr(C.Add(2, 3)) & LoadResString("t"))
                        Sleep 100000
                    End Sub
                    """, bindings)
                let execution = try rig.run(instance)
                try rig.advance(0)
                // the async completion arrives as host input
                for _ in 0..<200 where rig.raised.isEmpty {
                    try await Task.sleep(nanoseconds: 1_000_000)
                    try rig.advance(rig.host.processedTime + 1)
                }
                #expect(rig.raised.count == 1 && rig.raised[0].hasPrefix("Out 5hi @"), "round \(round): \(rig.raised)")
                if round % 2 == 0 { try instance.dispose() }      // odd rounds: the host's dispose ends the instance
                rig.close()
                #expect(instance.isDisposed)
                #expect(execution.state == .cancelled)
                #expect(calc.bindingCount == 0)
                #expect(rig.agents.agents.isEmpty)
                rig.events.removeAll()
                references = ([rig, rig.host, rig.agents, instance, execution, calc, resource] as [AnyObject]).map(weakReference)
            }
            weak += references
        }
        // The async method's task may still hold its call briefly after completing.
        for _ in 0..<100 where !weak.allSatisfy({ $0() == nil }) { try await Task.sleep(nanoseconds: 1_000_000) }
        for (i, reference) in weak.enumerated() { #expect(reference() == nil, "object \(i % 7) of round \(i / 7) leaked") }
    }

    /// An instance the host application stops referencing stays owned by its script host until disposed (no `deinit` semantics), and a
    /// script host released without `dispose` releases its instances; the agent host is the application's.
    @Test func releasingWithoutDisposeIsSafe() throws {
        weak var weakHost: ScriptHost?
        weak var weakInstance: ScriptHostInstance?
        var execution: ScriptHostExecution?
        let clock = ManualClock()
        let agents = AgentHost(clock: clock)
        do {
            let host = try ScriptHost(agentHost: agents, clock: clock)
            let parsed = CharacterScript.parse("Version 1.0\nPublic Sub Main()\n Sleep 1000\nEnd Sub\n")
            let instance = try host.createInstance(parsed.tree!).get()
            execution = try instance.run().get()
            _ = try host.advance(to: 10)
            weakInstance = instance
            weakHost = host
        }
        #expect(weakHost == nil)
        #expect(weakInstance == nil)
        // The execution outlives its instance: reading it is safe, cancelling it is misuse, never a crash.
        #expect(execution?.state == .running)
        #expect(misuseKind { _ = try execution?.cancel() } == .disposed)
    }

    @Test func disposingTheScriptHostEndsEveryInstance() throws {
        let rig = Rig()
        let calc = try Self.calc()
        let one = try rig.create(Self.busy, Self.bindings(rig, calc))
        let two = try rig.create(Self.busy, Self.bindings(rig, calc))
        let first = try rig.run(one), second = try rig.run(two)
        try rig.advance(50)
        try rig.host.dispose()
        #expect(one.isDisposed && two.isDisposed)
        #expect(first.state == .cancelled && second.state == .cancelled)
        #expect(calc.bindingCount == 0)
        #expect(rig.agents.agents.count == 1)       // the agent host is not owned: only the script-owned characters left
        #expect(misuseKind { try rig.host.advance(to: 100) } == .disposed)
        #expect(misuseKind { _ = try one.run() } == .disposed)
        try rig.host.dispose()
        rig.close()
    }

    @Test func bindingsAreCheckedAtCreation() throws {
        let rig = Rig(), other = Rig()
        defer { rig.close(); other.close() }
        var bindings = ScriptBindings(); bindings.bindCharacter("a", to: other.agent())
        let tree = CharacterScript.parse("Version 1.0\nPublic Sub Main()\nEnd Sub\n").tree!
        #expect(misuseKind { _ = try rig.host.createInstance(tree, bindings: bindings) } == .invalidArgument)
        // A script that names an unbound host character is refused with its diagnostics.
        let refused = try rig.host.createInstance(CharacterScript.parse("Version 1.0\nDim A As Character\nPublic Sub Main()\n    Set A = HostCharacter(\"x\")\nEnd Sub\n").tree!)
        #expect(!refused.succeeded)
        #expect(!refused.refusals.isEmpty)
        #expect(throws: ScriptCreateError.self) { _ = try refused.get() }
        #expect(misuseKind { _ = try ScriptHost(agentHost: rig.agents, clock: ManualClock()) } == .invalidArgument)
        var invalid = ScriptLimits.default; invalid.maxStringLength = 65_537
        #expect(misuseKind { _ = try rig.host.createInstance(tree, options: ScriptInstanceOptions(limits: invalid)) } == .invalidArgument)
    }

    @Test func descriptionsInTheBindingsResolveNamesAtCreation() throws {
        try withRig { (rig: Rig) throws in
            let tree = CharacterScript.parse("Version 1.0\nDim G As Character\nPublic Sub Main()\n    Set G = LoadCharacter(\"robot\")\nEnd Sub\n").tree!
            // Without descriptions the id is resolved at run time (1031); with them, it refuses the instance (CS §14).
            #expect(try rig.host.createInstance(tree).succeeded)
            let described = ScriptBindings(characterDescriptions: [ScriptCharacterDescription(id: "guide", animations: ["Wave"], states: [])],
                                           resourceDescriptions: [])
            #expect(try rig.host.createInstance(tree, bindings: described).refusals == ["character-unresolved"])
        }
    }
}

/// Character requests of scripts (CharacterScript.md §8.3, §9.1, §9.6): cancellation of the requests an execution owns only, Stop by the
/// host (1020), PlayState preemption (D-17, V-10), script-owned characters (§8.1, §8.2).
@Suite struct ScriptHostRequestTests {
    static func start(_ body: String) throws -> (Rig, CharacterAgent, ScriptHostInstance) {
        let rig = Rig()
        let agent = rig.agent()
        var bindings = ScriptBindings(); bindings.bindCharacter("a", to: agent)
        return (rig, agent, try rig.create("Event Out(ByVal S As String)\nDim A As Character\n" + body, bindings))
    }

    @Test func cancellingAnExecutionCancelsOnlyTheRequestsItOwns() async throws {
        let (rig, agent, instance) = try Self.start("""
            Public Sub Main()
                Set A = HostCharacter("a")
                A.Play "Forever"
            End Sub
            """)
        defer { rig.close() }
        let execution = try rig.run(instance)
        try rig.advance(250)
        let hostRequest = try agent.play("Wave")        // the host's own request, queued behind the script's
        #expect(try execution.cancel())
        #expect(try !execution.cancel())
        try rig.advance(1000)
        #expect(execution.state == .cancelled)
        #expect(await execution.completion.state == .cancelled)
        let ended = rig.of(.requestEnded)
        #expect(ended.count == 1 && ended[0].status == "cancelled" && ended[0].timeMs == 250)
        #expect(hostRequest.status == .completed)
        #expect(rig.host.liveRequests.isEmpty)
    }

    @Test func aStopByTheHostIsError1020InTheScript() throws {
        let (rig, agent, instance) = try Self.start("""
            Public Sub Main()
                Set A = HostCharacter("a")
                On Error Resume Next
                A.Play "Forever"
                RaiseEvent Out(CStr(Err.Number) & " " & Err.Source)
            End Sub
            """)
        defer { rig.close() }
        let execution = try rig.run(instance)
        try rig.advance(100)
        agent.stopAll()
        try rig.advance(200)
        #expect(rig.raised == ["Out 1020 a @100"])
        #expect(execution.state == .completed)
    }

    @Test func playStateIsPreemptedByTheNextRequest() throws {
        // D-17 / V-10: PlayState completes when its request starts; the next request of the same character preempts it.
        let (rig, _, instance) = try Self.start("""
            Public Sub Main()
                Set A = HostCharacter("a")
                A.PlayState "GREETINGS"
                RaiseEvent Out("state")
                A.Play "Wave"
                RaiseEvent Out("wave")
            End Sub
            """)
        defer { rig.close() }
        try rig.run(instance)
        let runtime = try rig.advance(1000).runtimeEvents
        #expect(rig.raised == ["Out state @0", "Out wave @200"])
        let cancelled = runtime.filter(\.isRequestCancelled)
        #expect(cancelled.count == 1 && cancelled[0].timeMs == 0)
        if case .requestCancelled(_, _, _, let reason) = cancelled.first?.kind { #expect(reason == .interrupted) }
        #expect(rig.of(.requestEnded).map { "\($0.status ?? "") \(ms($0.timeMs))" } == ["cancelled 0", "completed 200"])
    }

    @Test func scriptOwnedCharactersAreLoadedHiddenAndUnloaded() throws {
        try withRig { (rig: Rig) throws in
            var loaded = [String](), unloaded = [String]()
            rig.host.onCharacterLoaded = { loaded.append($0.id) }
            rig.host.onCharacterUnloaded = { unloaded.append($0.id) }
            let bindings = ScriptBindings(resolver: ScriptResolver(characters: { $0 == "guide" ? HostCharacter.source() : nil }))
            let instance = try rig.create("Event Out(ByVal S As String)\n" + """
                Dim G As Character
                Dim H As Character
                Public Sub Main()
                    Set G = LoadCharacter("guide")
                    Set H = LoadCharacter("guide")
                    RaiseEvent Out(CStr(G Is H) & " " & CStr(G.Visible) & " " & G.Name)
                    G.Show
                    Unload G
                    On Error Resume Next
                    G.Play "Wave"
                    RaiseEvent Out(CStr(Err.Number))
                    Err.Clear
                    Set G = LoadCharacter("robot")
                    RaiseEvent Out(CStr(Err.Number))
                    Set G = LoadCharacter("guide")
                End Sub
                """, bindings)
            let execution = try rig.run(instance)
            try rig.advance(2000)
            #expect(execution.state == .completed)
            // §8.2: Unload sets the variables that refer to the character to Nothing (91); an unknown id is 1031.
            #expect(rig.raisedTexts == ["Out True False guide", "Out 91", "Out 1031"])
            #expect(loaded == ["guide", "guide"])
            #expect(unloaded == ["guide"])
            #expect(rig.agents.agents.count == 1)
            try instance.dispose()
            #expect(unloaded == ["guide", "guide"])
            #expect(rig.agents.agents.isEmpty)
        }
    }

    @Test func hostBoundCharactersCannotBeUnloadedAndStayAfterDisposal() throws {
        let (rig, agent, instance) = try Self.start("""
            Public Sub Main()
                Set A = HostCharacter("a")
                Unload A
            End Sub
            """)
        defer { rig.close() }
        let execution = try rig.run(instance)
        try rig.advance(0)
        #expect(execution.error?.number == 5)
        try instance.dispose()
        #expect(rig.agents.agents.count == 1 && rig.agents.agents[0] === agent)
    }
}
