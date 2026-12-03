// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import Testing
@testable import CharacterRuntimeScript

private final class Box<T>: @unchecked Sendable { var value: T; init(_ value: T) { self.value = value } }

/// Host input at the advance boundary (CharacterScript.md §9.3): input delivered between two advances is moved in by the next one;
/// input other threads deliver during an advance waits for the next advance; `asyncMethod` completions are always deferred; the debugger
/// and disposal during an advance end it with `reachedTarget` false; execution state is readable from any thread.
@Suite struct ScriptHostInputTests {
    static let caller = """
        Event Out(ByVal S As String)
        Dim C As Calc
        Public Sub Main()
            Set C = HostObject("calc")
            Dim N As Long
            N = C.Add(2, 3)
            RaiseEvent Out("A" & CStr(N))
        End Sub
        """
    static let other = "Event Out(ByVal S As String)\nPublic Sub Main()\n    RaiseEvent Out(\"B\")\nEnd Sub\n"

    /// An async method whose task finishes at once never completes inside the statement: the first advance always runs B alone, and A
    /// resumes at a later advance (the first that begins after the task finished).
    @Test func anAsyncCompletionIsNeverSynchronous() async throws {
        for _ in 0..<300 {
            let rig = Rig()
            defer { rig.close() }
            let calc = try ScriptHostObject(hostInterface(calcJson))
                .asyncMethod("Add") { a in .long((a[0].longValue ?? 0) &+ (a[1].longValue ?? 0)) }
                .property("Count", get: { .long(0) }, set: { _ in })
            var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
            let a = try rig.create(Self.caller, bindings), b = try rig.create(Self.other)
            try rig.run(a); try rig.run(b)
            try rig.advance(0)
            #expect(rig.raised == ["Out B @0"])
            var t = 0.0
            while rig.raised.count < 2 && t < 5_000 {
                try await Task.sleep(nanoseconds: 200_000)
                t += 1
                try rig.advance(t)
            }
            // moved in at the start of a later advance (at that advance's T, before the clock moves)
            #expect(rig.raised.count == 2 && rig.raised[1].hasPrefix("Out A5 @"), "\(rig.raised)")
        }
    }

    static let listener = """
        Event Out(ByVal S As String)
        Dim WithEvents C As Calc
        Public Sub Main()
            Set C = HostObject("calc")
            RaiseEvent Out("main")
            Sleep 1000000
        End Sub
        Private Sub C_Rang(ByVal N As Long)
            RaiseEvent Out("rang " & CStr(N))
        End Sub
        """

    /// Input another thread delivers while an advance runs is not taken by that advance (it would land at a T that depends on wall time);
    /// the next advance moves it in at its start.
    @Test func inputOfAnotherThreadDuringAnAdvanceWaitsForTheNextAdvance() throws {
        try withRig { (rig: Rig) throws in
            let calc = try ScriptHostObject(hostInterface(calcJson)).method("Add") { $0.complete(.long(0)) }
                .property("Count", get: { .long(0) }, set: { _ in })
            var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
            let instance = try rig.create(Self.listener, bindings)
            instance.onEventRaised = { [unowned rig] e in
                rig.raised.append("Out \(hostText(e.arguments[0])) @\(ms(rig.host.processedTime))")
                guard hostText(e.arguments[0]) == "main" else { return }
                let done = DispatchSemaphore(value: 0)
                Thread { try? calc.raiseEvent("Rang", [.long(1)]); done.signal() }.start()
                done.wait()                                     // delivered by another thread while the advance runs
                try calc.raiseEvent("Rang", [.long(2)])         // delivered by the advancing thread itself: taken by this advance
            }
            try rig.run(instance)
            try rig.advance(100)
            #expect(rig.raised == ["Out main @0"])              // 1 blocks the queue in delivery order; 2 waits behind it
            try rig.advance(200)
            #expect(rig.raised == ["Out main @0", "Out rang 1 @100", "Out rang 2 @100"])
        }
    }

    /// A producer that keeps delivering cannot keep an advance running, and a large backlog is moved in linearly.
    @Test func aBusyProducerDoesNotStretchAnAdvance() throws {
        try withRig { (rig: Rig) throws in
            let calc = try ScriptHostObject(hostInterface(calcJson)).method("Add") { $0.complete(.long(0)) }
                .property("Count", get: { .long(0) }, set: { _ in })
            var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
            let instance = try rig.create("Dim WithEvents C As Calc\nPublic Sub Main()\n Set C = HostObject(\"calc\")\n Sleep 1000000\nEnd Sub\nSub C_Rang(ByVal N As Long)\nEnd Sub\n", bindings)
            try rig.run(instance)
            try rig.advance(0)
            for i in 0..<50_000 { try calc.raiseEvent("Rang", [.long(Int32(i))]) }
            let stop = Box(false)
            let lock = NSLock()
            let producer = Thread {
                while true { lock.lock(); let s = stop.value; lock.unlock(); if s { break }; try? calc.raiseEvent("Rang", [.long(0)]) }
            }
            producer.start()
            let result = try rig.advance(10)
            lock.lock(); stop.value = true; lock.unlock()
            #expect(result.reachedTarget)
            // the backlog only: 64 queued, the rest dropped (§9.5); nothing the producer delivered during the advance
            #expect(result.scriptEvents.filter { $0.type == .eventQueued || $0.type == .eventDropped }.count == 50_000)
        }
    }

    @Test func reachedTargetIsFalseWhileTheDebuggerHasAnInstanceSuspended() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(Self.other)
            try instance.setBreakpoints([0])
            try rig.run(instance)
            let result = try rig.advance(0)
            #expect(instance.isSuspended)
            #expect(rig.host.processedTime == 0)
            #expect(!result.reachedTarget)                       // §9.3 Paused execution, even at the target time
            try instance.setBreakpoints([])
            try instance.resume()
            #expect(try rig.advance(0).reachedTarget)
            #expect(rig.raised == ["Out B @0"])
        }
    }

    @Test func disposingTheHostDuringAnAdvanceStopsIt() throws {
        let rig = Rig()
        defer { rig.close() }
        let one = try rig.create("Event Out(ByVal S As String)\nPublic Sub Main()\n Sleep 5\n RaiseEvent Out(\"x\")\nEnd Sub\n")
        let two = try rig.create(Self.other.replacingOccurrences(of: "RaiseEvent", with: "Sleep 7\n    RaiseEvent"))
        one.onEventRaised = { [unowned rig] _ in try rig.host.dispose() }
        let a = try rig.run(one), b = try rig.run(two)
        let result = try rig.host.advance(to: 100)
        #expect(!result.reachedTarget)
        #expect(rig.host.processedTime == 5)                     // the clock and the agent host did not move on
        #expect(rig.clock.nowMs == 5)
        #expect(rig.host.isDisposed && one.isDisposed && two.isDisposed)
        #expect(a.state != .running && b.state == .cancelled, "\(a.state)")
        #expect(misuseKind { try rig.host.advance(to: 200) } == .disposed)
    }

    /// Execution state, error and identity are safe to read from another thread while the host advances (run under the thread sanitizer).
    @Test func executionStateIsReadableFromAnotherThread() async throws {
        let rig = Rig()
        defer { rig.close() }
        let instance = try rig.create("Public Sub Main()\n Dim I As Long\n For I = 1 To 50\n  Sleep 1\n Next\n Err.Raise 5\nEnd Sub\n")
        let execution = try rig.run(instance)
        let reader = Task.detached { () -> Int in
            var n = 0
            while execution.state == .running { n += 1; _ = execution.error; _ = execution.id; _ = execution.entry; _ = execution.isHandler }
            return n
        }
        for t in 1...60 { try rig.advance(Double(t)); try await Task.sleep(nanoseconds: 200_000) }
        _ = await reader.value
        #expect(execution.state == .failed && execution.error?.number == 5)
    }
}
