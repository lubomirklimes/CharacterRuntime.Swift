// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript

private final class Box<T>: @unchecked Sendable { var value: T; init(_ value: T) { self.value = value } }

/// Host objects (CharacterScript.md §10.2): synchronous, deferred and async completion, failures (20,000–29,999 and 1060), missing
/// optional members (438), cancellation of an abandoned call, properties, events to several instances (§9.5) and unbinding.
@Suite struct ScriptHostObjectTests {
    static let script = """
        Event Out(ByVal S As String)
        Dim C As Calc
        Public Sub Main()
            Set C = HostObject("calc")
            Dim N As Long
            On Error Resume Next
            N = C.Add(2, 3)
            RaiseEvent Out(CStr(N) & " " & CStr(Err.Number))
        End Sub
        """

    static func start(_ add: @escaping (ScriptHostCall) throws -> Void, _ script: String = script, count: Int32 = 0) throws
        -> (Rig, ScriptHostObject, ScriptHostInstance) {
        let rig = Rig()
        let stored = Box(count)
        let calc = try ScriptHostObject(hostInterface(calcJson)).method("Add", add)
            .property("Count", get: { .long(stored.value) }, set: { stored.value = $0.longValue ?? 0 })
        var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
        return (rig, calc, try rig.create(script, bindings))
    }

    static func sum(_ c: ScriptHostCall) -> Int32 { (c.arguments[0].longValue ?? 0) &+ (c.arguments[1].longValue ?? 0) }

    @Test func aSynchronousCompletionContinuesTheStatement() throws {
        var calls = [ScriptHostCall]()
        let (rig, _, instance) = try Self.start { calls.append($0); $0.complete(.long(Self.sum($0))) }
        defer { rig.close() }
        try rig.run(instance)
        try rig.advance(0)
        #expect(rig.raised == ["Out 5 0 @0"])
        #expect(calls.count == 1)
        #expect(calls[0].number == 1 && calls[0].binding == "calc" && calls[0].member == "Add")
        #expect(calls[0].isCompleted)
        #expect(rig.of(.hostCall).count == 1)
        #expect(rig.of(.hostResult).map(\.result) == [.long(5)])
    }

    @Test func aDeferredCompletionResumesAtTheNextSettle() throws {
        var pending: ScriptHostCall?
        let (rig, _, instance) = try Self.start { pending = $0 }
        defer { rig.close() }
        let execution = try rig.run(instance)
        try rig.advance(100)
        #expect(rig.raised.isEmpty)
        #expect(execution.state == .running)
        #expect(rig.steps == [100])  // a pending host call is not a request: no runtime step before the target
        pending!.complete(.long(9))
        pending!.complete(.long(10))     // every completion after the first is ignored
        try rig.advance(250)
        #expect(rig.raised == ["Out 9 0 @100"])
        #expect(rig.of(.hostResult).map(\.timeMs) == [100])
    }

    @Test func aCompletionFromAnotherThreadIsTakenAtSettle() throws {
        let pending = Box<ScriptHostCall?>(nil)
        let (rig, _, instance) = try Self.start { pending.value = $0 }
        defer { rig.close() }
        try rig.run(instance)
        try rig.advance(0)
        let done = DispatchSemaphore(value: 0)
        Thread { pending.value!.complete(.long(4)); done.signal() }.start()
        done.wait()
        try rig.advance(1)
        #expect(rig.raised == ["Out 4 0 @0"])     // input is taken by the settle at T, before the clock moves
    }

    @Test func anAsyncMethodCompletesThroughSwiftConcurrency() async throws {
        let rig = Rig()
        defer { rig.close() }
        let calc = try ScriptHostObject(hostInterface(calcJson))
            .asyncMethod("Add") { a in
                try await Task.sleep(nanoseconds: 2_000_000)
                if a[0].longValue == 13 { throw ScriptHostCallError(20_013) }
                return .long((a[0].longValue ?? 0) &* (a[1].longValue ?? 0))
            }
            .property("Count", get: { .long(0) }, set: { _ in })
        var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
        let instance = try rig.create("""
            Event Out(ByVal S As String)
            Dim C As Calc
            Public Sub Main()
                Set C = HostObject("calc")
                On Error Resume Next
                RaiseEvent Out(CStr(C.Add(6, 7)))
                Dim N As Long
                N = C.Add(13, 1)
                RaiseEvent Out(CStr(N) & " " & Err.Number)
            End Sub
            """, bindings)
        let execution = try rig.run(instance)
        var t = 0.0
        while execution.state == .running && t < 10_000 {
            try await Task.sleep(nanoseconds: 1_000_000)
            t += 10
            try rig.advance(t)
        }
        #expect(execution.state == .completed)
        #expect(rig.raisedTexts == ["Out 42", "Out 0 20013"])
    }

    @Test func anAbandonedAsyncCallCancelsItsTask() async throws {
        let rig = Rig()
        defer { rig.close() }
        let cancelled = Box(false)
        let calc = try ScriptHostObject(hostInterface(calcJson))
            .asyncMethod("Add") { _ in
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { cancelled.value = true; throw error }
                return .long(0)
            }
            .property("Count", get: { .long(0) }, set: { _ in })
        var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
        let execution = try rig.run(try rig.create(Self.script, bindings))
        try rig.advance(10)
        #expect(try execution.cancel())
        for _ in 0..<500 where !cancelled.value { try await Task.sleep(nanoseconds: 1_000_000) }
        #expect(cancelled.value)
        try rig.advance(20)
        #expect(rig.raised.isEmpty)
        #expect(rig.of(.hostResult).isEmpty)
    }

    @Test(arguments: [(20_000, 20_000), (29_999, 29_999), (nil, 1060)] as [(Int?, Int)])
    func failuresAreHostErrorsOr1060(number: Int?, expected: Int) throws {
        let (rig, _, instance) = try Self.start { try $0.fail(number) }
        defer { rig.close() }
        try rig.run(instance)
        try rig.advance(0)
        #expect(rig.raised == ["Out 0 \(expected) @0"])
        #expect(rig.of(.hostResult).map(\.errorNumber) == [expected])
    }

    struct HostBug: Error {}

    @Test func brokenHandlersAre1060AndMisuseInsideAHandlerPropagates() throws {
        var misuse: ScriptHostMisuseError.Kind?
        do {
            let (rig, _, instance) = try Self.start { c in misuse = misuseKind { try c.fail(19_999) }; throw HostBug() }
            defer { rig.close() }
            try rig.run(instance)
            try rig.advance(0)
            #expect(misuse == .invalidArgument)
            #expect(rig.raised == ["Out 0 1060 @0"])     // the handler threw (its own bug, after a misuse it caught): 1060
        }
        do {
            let (rig, _, instance) = try Self.start { try $0.fail(5) }
            defer { rig.close() }
            try rig.run(instance)
            // a misuse escaping the handler propagates as misuse (decision N.11)
            #expect(misuseKind { try rig.host.advance(to: 0) } == .invalidArgument)
        }
        do {
            let (rig, _, instance) = try Self.start { $0.complete(.string("five")) }
            defer { rig.close() }
            try rig.run(instance)
            try rig.advance(0)
            #expect(rig.raised == ["Out 0 1060 @0"])    // a function result that does not convert
        }
        do {
            let (rig, _, instance) = try Self.start { _ in throw HostBug() }
            defer { rig.close() }
            try rig.run(instance)
            try rig.advance(0)
            #expect(rig.raised == ["Out 0 1060 @0"])
        }
        do {
            let (rig, _, instance) = try Self.start { _ in throw ScriptHostCallError(21_000) }
            defer { rig.close() }
            try rig.run(instance)
            try rig.advance(0)
            #expect(rig.raised == ["Out 0 21000 @0"])
        }
    }

    @Test func anOptionalMemberTheHostDoesNotImplementIs438() throws {
        let (rig, _, instance) = try Self.start({ $0.complete(.long(0)) }, """
            Event Out(ByVal S As String)
            Dim C As Calc
            Public Sub Main()
                Set C = HostObject("calc")
                On Error Resume Next
                C.Hint
                RaiseEvent Out(CStr(Err.Number))
            End Sub
            """)
        defer { rig.close() }
        try rig.run(instance)
        try rig.advance(0)
        #expect(rig.raised == ["Out 438 @0"])
    }

    @Test func aRequiredMemberTheHostDoesNotImplementIsMisuse() throws {
        try withRig { (rig: Rig) throws in
            let calc = try ScriptHostObject(hostInterface(calcJson)).method("Add") { $0.complete() }
            var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
            let tree = CharacterScript.parse("Version 1.0\n" + Self.script).tree!
            #expect(misuseKind { _ = try rig.host.createInstance(tree, bindings: bindings) } == .invalidArgument)
            #expect(rig.host.instances.isEmpty)
            #expect(misuseKind { _ = try calc.method("Count") { _ in } } == .invalidArgument)          // a property, not a method
            #expect(misuseKind { _ = try calc.property("Count", get: { .long(0) }) } == .invalidArgument)   // readwrite without a setter
            #expect(misuseKind { _ = try calc.method("Missing") { _ in } } == .invalidArgument)
        }
    }

    @Test func anAbandonedCallIsCancelledAndItsLateCompletionIgnored() throws {
        var pending: ScriptHostCall?
        let (rig, _, instance) = try Self.start { pending = $0 }
        defer { rig.close() }
        let execution = try rig.run(instance)
        try rig.advance(10)
        let cancelled = Box(0)
        pending!.onCancel { cancelled.value += 1 }
        #expect(!pending!.isCancelled)
        #expect(try execution.cancel())
        #expect(pending!.isCancelled)
        #expect(cancelled.value == 1)
        pending!.onCancel { cancelled.value += 10 }       // registered after the cancellation: runs at once
        #expect(cancelled.value == 11)
        pending!.complete(.long(1))
        try rig.advance(20)
        #expect(rig.raised.isEmpty)
        #expect(execution.state == .cancelled)
        #expect(rig.of(.hostResult).isEmpty)
    }

    @Test func propertiesAreSynchronous() throws {
        let (rig, _, instance) = try Self.start({ $0.complete(.long(0)) }, """
            Event Out(ByVal S As String)
            Dim C As Calc
            Public Sub Main()
                Set C = HostObject("calc")
                C.Count = C.Count + 40
                RaiseEvent Out(CStr(C.Count))
            End Sub
            """, count: 2)
        defer { rig.close() }
        try rig.run(instance)
        try rig.advance(0)
        #expect(rig.raised == ["Out 42 @0"])
    }

    @Test func eventsReachEveryBoundInstanceAndStopAfterDisposal() throws {
        let listener = """
            Event Out(ByVal S As String)
            Dim WithEvents C As Calc
            Public Sub Main()
                Set C = HostObject("calc")
            End Sub
            Private Sub C_Rang(ByVal N As Long)
                RaiseEvent Out(CStr(N))
            End Sub
            """
        try withRig { (rig: Rig) throws in
            let calc = try ScriptHostObject(hostInterface(calcJson)).method("Add") { $0.complete(.long(0)) }
                .property("Count", get: { .long(0) }, set: { _ in })
            var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
            let one = try rig.create(listener, bindings)
            let two = try rig.create(listener, bindings)
            #expect(calc.bindingCount == 2)
            try rig.run(one); try rig.run(two)
            try rig.advance(0)
            try calc.raiseEvent("Rang", [.integer(7)])      // converted to the parameter type (Long)
            try rig.advance(10)
            #expect(rig.raised == ["Out 7 @0", "Out 7 @0"])     // queued at the settle at T (0), before the clock moves
            #expect(misuseKind { try calc.raiseEvent("Rang") } == .invalidArgument)
            #expect(misuseKind { try calc.raiseEvent("Missing") } == .invalidArgument)
            #expect(misuseKind { try calc.raiseEvent("Rang", [.string("x")]) } == .invalidArgument)

            try one.dispose()
            #expect(calc.bindingCount == 1)
            try calc.raiseEvent("Rang", [.long(8)])
            try rig.advance(20)
            #expect(rig.raised == ["Out 7 @0", "Out 7 @0", "Out 8 @10"])
            try two.dispose()
            #expect(calc.bindingCount == 0)
            #expect(rig.host.instances.isEmpty)
        }
    }
}
