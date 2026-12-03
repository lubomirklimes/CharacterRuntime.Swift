// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript

private let out = "Event Out(ByVal S As String)\n"

private func bind(_ rig: Rig, calc: ScriptHostObject? = nil, agent: CharacterAgent? = nil, resolving: (() throws -> Void)? = nil) -> ScriptBindings {
    var bindings = ScriptBindings(resolver: ScriptResolver(characters: { _ in try resolving?(); return HostCharacter.source() }))
    if let agent { bindings.bindCharacter("a", to: agent) }
    if let calc { bindings.bindHostObject("calc", to: calc) }
    return bindings
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return opened }
    func open() { lock.lock(); opened = true; lock.unlock() }
}

private func calc(_ add: @escaping (ScriptHostCall) throws -> Void) throws -> ScriptHostObject {
    try ScriptHostObject(hostInterface(calcJson)).method("Add", add).property("Count", get: { .long(0) }, set: { _ in })
}

/// Disposal of the script host or of an instance while an `advance` runs (CharacterScript.md §9.6, §9.7, §10.1; RT §2 request
/// cancellation): it takes effect at once at T, the advance stops — the clock and the agent host do not move further, the remaining
/// settle rounds do not run, `reachedTarget` is false — and nothing of the disposed instances runs, stays subscribed or keeps a runtime
/// request; every later operation is misuse.
@Suite struct ScriptHostDisposalTests {
    private func stopped(_ rig: Rig, _ result: ScriptAdvanceResult, _ t: Double, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!result.reachedTarget, sourceLocation: sourceLocation)
        #expect(rig.host.processedTime == t && rig.clock.nowMs == t, sourceLocation: sourceLocation)   // the clock did not move on
        #expect(rig.steps.allSatisfy { $0 <= t }, "\(rig.steps)", sourceLocation: sourceLocation)       // nor the agent host
        #expect(rig.host.instances.isEmpty && rig.host.liveRequests.isEmpty && !rig.host.isSuspended, sourceLocation: sourceLocation)
        #expect(misuseKind { try rig.host.advance(to: t) } == .disposed, sourceLocation: sourceLocation)
        #expect(misuseKind { try rig.host.advance(to: t + 1000) } == .disposed, sourceLocation: sourceLocation)
    }

    @Test func disposingTheHostFromAnEventListenerStopsTheAdvance() throws {
        try withRig { (rig: Rig) throws in
            let one = try rig.create(out + "Public Sub Main()\n    Sleep 5\n    RaiseEvent Out(\"x\")\n    RaiseEvent Out(\"never\")\nEnd Sub\n")
            let two = try rig.create(out + "Public Sub Main()\n    Sleep 7\n    RaiseEvent Out(\"two\")\nEnd Sub\n")
            one.onEventRaised = { [unowned rig] e in
                rig.raised.append("Out \(hostText(e.arguments[0])) @\(ms(rig.host.processedTime))")
                try rig.host.dispose(); try rig.host.dispose()      // repeated disposal is harmless
            }
            let a = try rig.run(one), b = try rig.run(two)
            stopped(rig, try rig.host.advance(to: 100), 5)
            #expect(rig.raised == ["Out x @5"])                    // the running statement finishes; nothing runs after it
            #expect(one.isDisposed && two.isDisposed)
            #expect(a.state == .cancelled && b.state == .cancelled)
            #expect(misuseKind { _ = try one.run() } == .disposed)
            try one.dispose()
            try rig.host.dispose()
        }
    }

    @Test func disposingTheHostFromAHostMethodStopsTheAdvance() throws {
        try withRig { (rig: Rig) throws in
            let calc = try calc { [unowned rig] call in try rig.host.dispose(); call.complete(.long(5)) }
            let one = try rig.create(out + "Dim C As Calc\nPublic Sub Main()\n    Set C = HostObject(\"calc\")\n    Sleep 3\n    Dim N As Long\n    N = C.Add(2, 3)\n    RaiseEvent Out(CStr(N))\nEnd Sub\n", bind(rig, calc: calc))
            let two = try rig.create(out + "Public Sub Main()\n    Sleep 4\n    RaiseEvent Out(\"two\")\nEnd Sub\n")
            let a = try rig.run(one), b = try rig.run(two)
            stopped(rig, try rig.host.advance(to: 100), 3)
            #expect(rig.raised.isEmpty)
            #expect(a.state == .cancelled && b.state == .cancelled)
            #expect(calc.bindingCount == 0)
            try calc.raiseEvent("Rang", [.long(1)])                // no instance is subscribed any more
        }
    }

    @Test func aDeferredHostCallIsAbandonedByDisposalAndALaterCompletionIsIgnored() throws {
        try withRig { (rig: Rig) throws in
            var pending: ScriptHostCall?
            let calc = try calc { call in pending = call }
            let one = try rig.create(out + "Dim C As Calc\nPublic Sub Main()\n    Set C = HostObject(\"calc\")\n    RaiseEvent Out(CStr(C.Add(2, 3)))\nEnd Sub\n", bind(rig, calc: calc))
            let two = try rig.create(out + "Public Sub Main()\n    Sleep 5\n    RaiseEvent Out(\"two\")\nEnd Sub\n")
            two.onEventRaised = { [unowned rig] e in
                rig.raised.append("Out \(hostText(e.arguments[0])) @\(ms(rig.host.processedTime))")
                try rig.host.dispose()
            }
            let a = try rig.run(one); try rig.run(two)
            stopped(rig, try rig.host.advance(to: 100), 5)
            #expect(pending?.isCancelled == true)                  // §9.6: host calls receive a cancellation signal
            #expect(a.state == .cancelled)
            let call = pending!
            let thread = Thread { call.complete(.long(5)) }       // an async completion after disposal
            thread.start()
            while !call.isCompleted { usleep(100) }
            call.complete(.long(5))
            #expect(rig.raised == ["Out two @5"])
        }
    }

    @Test func aDeferredHostCallCompletedAfterTheHostWasDisposedFromItsHandler() throws {
        try withRig { (rig: Rig) throws in
            var pending: ScriptHostCall?
            let calc = try calc { [unowned rig] call in pending = call; try rig.host.dispose() }
            let one = try rig.create(out + "Dim C As Calc\nPublic Sub Main()\n    Set C = HostObject(\"calc\")\n    RaiseEvent Out(CStr(C.Add(2, 3)))\nEnd Sub\n", bind(rig, calc: calc))
            let a = try rig.run(one)
            stopped(rig, try rig.host.advance(to: 100), 0)
            #expect(pending?.isCancelled == true)
            pending?.complete(.long(5))
            #expect(rig.raised.isEmpty)
            #expect(a.state == .cancelled)
        }
    }

    @Test func anAsyncMethodCompletingAfterDisposalIsIgnored() async throws {
        let rig = Rig()
        defer { rig.close() }
        let gate = Gate()
        let calc = try ScriptHostObject(hostInterface(calcJson))
            .asyncMethod("Add") { a in
                while !gate.isOpen { try await Task.sleep(nanoseconds: 100_000) }
                return .long((a[0].longValue ?? 0) &+ (a[1].longValue ?? 0))
            }
            .property("Count", get: { .long(0) }, set: { _ in })
        let one = try rig.create(out + "Dim C As Calc\nPublic Sub Main()\n    Set C = HostObject(\"calc\")\n    RaiseEvent Out(CStr(C.Add(2, 3)))\nEnd Sub\n", bind(rig, calc: calc))
        let a = try rig.run(one)
        try rig.advance(10)
        try rig.host.dispose()
        gate.open()                                               // the task completes after the disposal
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(a.state == .cancelled)
        #expect(rig.raised.isEmpty)
        #expect(!rig.host.input.hasItems)
    }

    @Test func disposalDuringAnAdvanceCancelsTheScriptsRequestsOnly() throws {
        try withRig { (rig: Rig) throws in
            let agent = rig.agent()
            let one = try rig.create(out + """
                Dim A As Character
                Dim G As Character
                Public Sub Main()
                    Set A = HostCharacter("a")
                    Set G = LoadCharacter("guide")
                    Parallel
                    Branch
                        A.Play "Forever"
                    Branch
                        G.Play "Forever"
                    Branch
                        Sleep 5
                        RaiseEvent Out("dispose")
                        RaiseEvent Out("never")
                    End Parallel
                End Sub
                """, bind(rig, agent: agent))
            var unloaded = [String]()
            rig.host.onCharacterUnloaded = { unloaded.append($0.id) }
            one.onEventRaised = { [unowned rig] e in
                rig.raised.append("Out \(hostText(e.arguments[0])) @\(ms(rig.host.processedTime))")
                try rig.host.dispose()
            }
            let execution = try rig.run(one)
            try rig.advance(2)
            let requests = rig.host.liveRequests.map(\.request)
            #expect(requests.count == 2)
            let own = try agent.play("Wave")                       // the host's own request, queued behind the script's
            let result = try rig.host.advance(to: 100)
            stopped(rig, result, 5)
            #expect(rig.raised == ["Out dispose @5"])
            #expect(execution.state == .cancelled)
            #expect(requests.allSatisfy { $0.status == .cancelled && $0.endedAtMs == 5 })
            #expect(unloaded == ["guide"])
            #expect(rig.agents.agents.count == 1 && rig.agents.agents[0] === agent)   // the script-owned character is gone
            #expect(!own.isTerminal)                               // the host's own request is untouched (§9.6)
            #expect(result.scriptEvents.filter { $0.type == .requestEnded }.count == 2)
            rig.clock.set(1000); rig.agents.advance()              // the application drives its agent host again
            #expect(own.status == .completed)
        }
    }

    @Test func disposingTheHostWhileAnotherInstanceIsSuspended() throws {
        try withRig { (rig: Rig) throws in
            let one = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"one\")\nEnd Sub\n")
            let two = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"two\")\nEnd Sub\n")
            try one.suspend()
            two.onEventRaised = { [unowned rig] e in
                rig.raised.append("Out \(hostText(e.arguments[0])) @\(ms(rig.host.processedTime))")
                try rig.host.dispose()
            }
            let a = try rig.run(one); try rig.run(two)
            stopped(rig, try rig.host.advance(to: 100), 0)
            #expect(!one.isSuspended)
            #expect(a.state == .cancelled)
            #expect(rig.raised == ["Out two @0"])
            #expect(misuseKind { try one.resume() } == .disposed)
        }
        // between two advances, while suspended
        try withRig { (rig: Rig) throws in
            let three = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"three\")\nEnd Sub\n")
            try three.suspend()
            let c = try rig.run(three)
            #expect(try !rig.advance(10).reachedTarget)
            try rig.host.dispose()
            #expect(!three.isSuspended && !rig.host.isSuspended)
            #expect(c.state == .cancelled)
        }
    }

    @Test(arguments: ["script-request-ended", "loaded", "unloaded"])
    func disposingTheHostFromScriptHostListeners(_ trigger: String) throws {
        // from a script event listener while requests are observed (script-request-ended), from the loaded listener inside a statement and
        // from the unloaded listener inside the disposal itself: nothing is modified while enumerated, nothing is left behind
        try withRig { (rig: Rig) throws in
            let agent = rig.agent()
            let one = try rig.create(out + """
                Dim A As Character
                Dim G As Character
                Public Sub Main()
                    Set A = HostCharacter("a")
                    A.Play "Wave"
                    Set G = LoadCharacter("guide")
                    G.Play "Forever"
                End Sub
                """, bind(rig, agent: agent))
            let two = try rig.create(out + "Dim G As Character\nPublic Sub Main()\n    Set G = LoadCharacter(\"guide\")\n    Sleep 1000\nEnd Sub\n", bind(rig))
            var listened = 0
            if trigger == "script-request-ended" {
                one.onScriptEvent = { [unowned rig] e in if e.type == .requestEnded { listened += 1; try rig.host.dispose() } }
            }
            if trigger == "loaded" { rig.host.onCharacterLoaded = { [unowned rig] _ in listened += 1; try rig.host.dispose() } }
            if trigger == "unloaded" {
                rig.host.onCharacterUnloaded = { [unowned rig] _ in listened += 1; try rig.host.dispose() }
                // the disposal itself unloads the script-owned characters: the listener disposes again, reentrantly
                one.onScriptEvent = { [unowned rig] e in if e.type == .requestEnded { try rig.host.dispose() } }
            }
            let a = try rig.run(one), b = try rig.run(two)
            let result = try rig.host.advance(to: 10_000)
            #expect(listened > 0)
            #expect(!result.reachedTarget)
            #expect(rig.host.instances.isEmpty && rig.host.liveRequests.isEmpty)
            #expect(rig.agents.agents.count == 1 && rig.agents.agents[0] === agent)
            #expect(a.state != .running && b.state == .cancelled)
            #expect(misuseKind { try rig.host.advance(to: rig.host.processedTime) } == .disposed)
        }
    }

    @Test(arguments: ["listener", "method"])
    func disposingAnInstanceFromItsOwnCallbacksDuringAnAdvance(_ from: String) throws {
        // instance disposal (not the host's): the advance continues for the other instances; the disposed one runs nothing more
        try withRig { (rig: Rig) throws in
            var one: ScriptHostInstance?
            let calc = try calc { call in try one?.dispose(); call.complete(.long(1)) }
            one = try rig.create(out + """
                Dim C As Calc
                Public Sub Main()
                    Set C = HostObject("calc")
                    Parallel
                    Branch
                        Sleep 5
                        RaiseEvent Out("x")
                        Dim N As Long
                        N = C.Add(1, 2)
                        RaiseEvent Out("never")
                    Branch
                        Sleep 50
                        RaiseEvent Out("never")
                    End Parallel
                End Sub
                """, bind(rig, calc: calc))
            let two = try rig.create(out + "Public Sub Main()\n    Sleep 7\n    RaiseEvent Out(\"two\")\nEnd Sub\n")
            if from == "listener" {
                one!.onEventRaised = { [unowned rig] e in
                    rig.raised.append("Out \(hostText(e.arguments[0])) @\(ms(rig.host.processedTime))")
                    try one?.dispose()
                }
            }
            let a = try rig.run(one!), b = try rig.run(two)
            #expect(try rig.advance(100).reachedTarget)
            #expect(rig.raised == ["Out x @5", "Out two @7"])
            #expect(one!.isDisposed)
            #expect(a.state == .cancelled && b.state == .completed)
            #expect(rig.host.instances.count == 1 && rig.host.instances[0] === two)
            #expect(calc.bindingCount == 0)
            one = nil
        }
    }

    @Test(arguments: ["A.MoveTo C.Add(100, 0), 0", "A.Play \"Forever\" & Left$(\"x\", C.Add(0, 0))", "Set G = LoadCharacter(\"guide\")",
                      "A.Left = C.Add(1, 0)"])
    func nothingOfTheStatementThatDisposedReachesTheRuntime(_ statement: String) throws {
        // the host method (or, for LoadCharacter, the character resolver) disposes while the statement runs: the request the statement
        // then makes, or the character it loads, must not outlive the instance (no orphaned request, no orphaned script-owned agent)
        try withRig { (rig: Rig) throws in
            let agent = rig.agent()
            let calc = try calc { [unowned rig] call in try rig.host.dispose(); call.complete(call.arguments[0]) }
            let bindings = bind(rig, calc: calc, agent: agent, resolving: { [unowned rig] in try rig.host.dispose() })
            let one = try rig.create(out + "Dim C As Calc\nDim A As Character\nDim G As Character\nPublic Sub Main()\n    Set C = HostObject(\"calc\")\n    Set A = HostCharacter(\"a\")\n    Sleep 3\n    \(statement)\n    RaiseEvent Out(\"never\")\nEnd Sub\n", bindings)
            let a = try rig.run(one)
            let result = try rig.host.advance(to: 100)
            #expect(!result.reachedTarget)
            #expect(rig.host.processedTime == 3)
            #expect(rig.raised.isEmpty)
            #expect(a.state == .cancelled)
            #expect(rig.host.liveRequests.isEmpty)
            #expect(rig.agents.agents.count == 1 && rig.agents.agents[0] === agent)
            #expect(agent.queuedRequests.isEmpty)
        }
    }

    @Test func disposingFromTheCharacterOptionsCallbackLoadsNoCharacter() throws {
        // the options callback runs after the resolver; disposing there must not leave a script-owned agent behind either
        try withRig { (rig: Rig) throws in
            let agent = rig.agent()
            let calc = try calc { $0.complete(.long(0)) }
            rig.host.characterOptions = { [unowned rig] _ in try? rig.host.dispose(); return AgentOptions() }
            let one = try rig.create(out + "Dim G As Character\nPublic Sub Main()\n    Sleep 3\n    Set G = LoadCharacter(\"guide\")\n    RaiseEvent Out(\"never\")\nEnd Sub\n", bind(rig, calc: calc, agent: agent))
            let a = try rig.run(one)
            #expect(try !rig.host.advance(to: 100).reachedTarget)
            #expect(rig.raised.isEmpty)
            #expect(a.state == .cancelled)
            #expect(rig.agents.agents.count == 1 && rig.agents.agents[0] === agent)
        }
    }

    @Test func inputForADisposedHostIsIgnored() throws {
        try withRig { (rig: Rig) throws in
            let agent = rig.agent()
            let calc = try calc { $0.complete(.long(0)) }
            let one = try rig.create(out + "Dim WithEvents C As Calc\nDim WithEvents A As Character\nPublic Sub Main()\n    Set C = HostObject(\"calc\")\n    Set A = HostCharacter(\"a\")\n    Sleep 100\nEnd Sub\nSub C_Rang(ByVal N As Long)\nEnd Sub\nSub A_Click()\nEnd Sub\n", bind(rig, calc: calc, agent: agent))
            try rig.run(one)
            try rig.advance(10)
            try calc.raiseEvent("Rang", [.long(1)])                // pending input dropped by the disposal
            try one.reportClick(agent)
            try rig.host.dispose()
            #expect(calc.bindingCount == 0)
            try calc.raiseEvent("Rang", [.long(2)])
            #expect(misuseKind { try one.reportClick(agent) } == .disposed)
            #expect(!rig.host.input.hasItems)
        }
    }
}
