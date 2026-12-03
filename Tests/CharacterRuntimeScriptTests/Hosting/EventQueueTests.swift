// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript

/// The event queue (CharacterScript.md §9.5) as host input (§9.3): events are stamped T and moved into the instance at the next settle
/// round, where the capacity of 64 is checked and `script-event-dropped` is recorded, in delivery order; nothing is processed
/// reentrantly; cancellation, disposal, listener errors and the per-advance budget between two advances keep the host consistent.
@Suite struct EventQueueTests {
    static let waiting = """
        Event Out(ByVal S As String)
        Dim WithEvents C As Calc
        Public Sub Main()
            Set C = HostObject("calc")
            Sleep 1000
        End Sub
        Private Sub C_Rang(ByVal N As Long)
            RaiseEvent Out("rang " & CStr(N))
        End Sub
        """

    struct ListenerBug: Error {}

    static func start(_ source: String = waiting, add: ((ScriptHostObject, ScriptHostCall) throws -> Void)? = nil) throws
        -> (Rig, ScriptHostInstance, ScriptHostObject, ScriptHostExecution) {
        let rig = Rig()
        let calc = try ScriptHostObject(hostInterface(calcJson)).property("Count", get: { .long(0) }, set: { _ in })
        try calc.method("Add") { [unowned calc] c in if let add { try add(calc, c) } else { c.complete(.long(0)) } }
        var bindings = ScriptBindings(); bindings.bindHostObject("calc", to: calc)
        let instance = try rig.create(source, bindings)
        let main = try rig.run(instance)
        try rig.advance(0)
        return (rig, instance, calc, main)
    }

    static func eventRecords(_ rig: Rig) -> [String] {
        rig.events.filter { $0.type.rawValue.hasPrefix("script-event-") }
            .map { "\($0.type.rawValue.dropFirst(13)) \($0.arguments![0].longValue!) @\(ms($0.timeMs))" }
    }

    @Test func overflowDropsInDeliveryOrderAtTheNextSettle() throws {
        let (rig, _, calc, _) = try Self.start()
        defer { rig.close() }
        try rig.advance(5)
        for i in 1...70 { try calc.raiseEvent("Rang", [.long(Int32(i))]) }
        #expect(Self.eventRecords(rig).isEmpty)          // host input: nothing happens before the next advance
        try rig.advance(5)                               // advance(T): the input is moved in at T
        let expected = (1...64).map { "queued \($0) @5" } + (65...70).map { "dropped \($0) @5" }
        #expect(Self.eventRecords(rig) == expected)
        for _ in 0..<3 { try rig.advance(5) }            // repeated updates at the same time are harmless
        #expect(Self.eventRecords(rig) == expected)
        try rig.advance(1000)                            // Main ends; the 64 handlers run in arrival order, one at a time
        #expect(rig.raised == (1...64).map { "Out rang \($0) @1000" })
    }

    @Test func eventsDeliveredInsideAHostCallAreQueuedAfterTheStatement() throws {
        let (rig, _, _, main) = try Self.start("""
            Event Out(ByVal S As String)
            Dim WithEvents C As Calc
            Public Sub Main()
                Dim N As Long
                Set C = HostObject("calc")
                N = C.Add(1, 2): RaiseEvent Out("after " & CStr(N))
                Wait For C.Rang(N)
                RaiseEvent Out("took " & CStr(N))
            End Sub
            """, add: { calc, c in try calc.raiseEvent("Rang", [.long(7)]); c.complete(.long(3)) })
        defer { rig.close() }
        #expect(rig.raised == ["Out after 3 @0", "Out took 7 @0"])
        #expect(Self.eventRecords(rig) == ["queued 7 @0", "taken 7 @0"])
        #expect(main.state == .completed)
    }

    @Test func cancellationBeforeTheNextAdvanceKeepsTheInput() throws {
        let (rig, _, calc, main) = try Self.start()
        defer { rig.close() }
        try calc.raiseEvent("Rang", [.long(1)])
        #expect(try main.cancel())
        #expect(main.state == .cancelled)
        try rig.advance(0)
        // the instance is idle: the event is queued at T and its handler starts at once
        #expect(Self.eventRecords(rig) == ["queued 1 @0", "taken 1 @0"])
        #expect(rig.raised == ["Out rang 1 @0"])
    }

    @Test func disposalBeforeTheNextAdvanceDiscardsTheInput() throws {
        let (rig, instance, calc, main) = try Self.start()
        defer { rig.close() }
        try calc.raiseEvent("Rang", [.long(1)])
        try instance.dispose()
        let result = try rig.advance(10)
        #expect(result.reachedTarget)
        #expect(Self.eventRecords(rig).isEmpty)
        #expect(rig.raised.isEmpty)
        #expect(main.state == .cancelled)
        #expect(calc.bindingCount == 0)
    }

    @Test func aFailingDroppedEventListenerPropagatesAfterTheSettleAndTheHostStaysConsistent() throws {
        let (rig, instance, calc, _) = try Self.start()
        defer { rig.close() }
        var dropped = 0
        instance.onScriptEvent = { e in
            if e.type == .eventDropped { dropped += 1; if dropped == 1 { throw ListenerBug() } }
        }
        for i in 1...66 { try calc.raiseEvent("Rang", [.long(Int32(i))]) }
        #expect(throws: ListenerBug.self) { try rig.host.advance(to: 0) }
        #expect(dropped == 2)                            // the settle finished: both drops were recorded before the error propagated
        let next = try rig.advance(1000)                 // the next advance returns the events not yet returned and runs on
        #expect(next.reachedTarget)
        #expect(next.scriptEvents.filter { $0.type == .eventDropped }.count == 2)
        #expect(rig.raised.count == 64)
    }

    @Test(arguments: [false, true])
    func cancelOrDisposeWhileStoppedByTheBudget(dispose: Bool) throws {
        try withRig { (rig: Rig) throws in
            try rig.host.setAdvanceBudget(50)
            let instance = try rig.create("Event Out(ByVal S As String)\nPublic Sub Main()\n Dim i As Long\n Do\n i = i + 1\n Loop\nEnd Sub\n")
            let other = try rig.create("Event Out(ByVal S As String)\nPublic Sub Main()\n Sleep 5\n RaiseEvent Out(\"other\")\nEnd Sub\n")
            let spinning = try rig.run(instance)
            let sleeping = try rig.run(other)
            #expect(try !rig.host.advance(to: 10).reachedTarget)
            #expect(rig.host.processedTime == 0)
            if dispose { try instance.dispose() } else { #expect(try spinning.cancel()) }
            #expect(spinning.state == .cancelled)
            var advances = 0
            while try !rig.advance(10).reachedTarget { advances += 1; #expect(advances < 10); if advances >= 10 { break } }
            #expect(sleeping.state == .completed)
            #expect(rig.raised == ["Out other @5"])
        }
    }

    @Test func zeroDurationWaitsAndRecursionCannotEvadeThePerTimeLimit() throws {
        try withRig { (rig: Rig) throws in
            var bindings = ScriptBindings(); bindings.bindCharacter("a", to: rig.agent())
            let yielding = try rig.run(try rig.create("Public Sub Main()\n Do\n Sleep 0\n Loop\nEnd Sub\n"))
            let waiting = try rig.run(try rig.create("Dim A As Character\nPublic Sub Main()\n Set A = HostCharacter(\"a\")\n Do\n A.Wait 0\n Loop\nEnd Sub\n", bindings))
            let recursing = try rig.run(try rig.create("Public Sub Main()\n R\nEnd Sub\nPrivate Sub R()\n On Error Resume Next\n R\n R\nEnd Sub\n"))
            let branches = try rig.run(try rig.create("Public Sub Main()\n Parallel\n Branch\n Do\n Sleep 0\n Loop\n Branch\n Do\n Sleep 0\n Loop\n End Parallel\nEnd Sub\n"))
            var advances = 0
            while try !rig.advance(0).reachedTarget { advances += 1; if advances >= 10 { break } }
            #expect(advances < 10)
            for x in [yielding, waiting, recursing, branches] {
                #expect(x.state == .failed)
                #expect(x.error?.number == 1050)
            }
        }
    }
}

/// Names and text at the host boundary (CharacterScript.md §4.2 *Names and case*, §6.1, §10): identifiers and interface names are ASCII
/// and compare ignoring ASCII case only — no Unicode case folding (dotless ı, long ſ, the Kelvin sign) ever matches an ASCII name; binding
/// names and ids are data matched exactly, any Unicode allowed; strings from the host are scalar sequences.
@Suite struct NamesAndTextTests {
    @Test(arguments: [
        #"{"interface": "Edıtor", "members": []}"#,
        #"{"interface": "Editor", "members": [{"name": "Lıne", "kind": "sub", "parameters": []}]}"#,
        #"{"interface": "Editor", "events": [{"name": "Ran\#u{212A}", "parameters": []}]}"#,
        #"{"interface": "Editor", "members": [{"name": "Go", "kind": "sub", "parameters": [{"name": "ſpeed", "type": "Long"}]}]}"#,
        #"{"interface": "Editor", "members": [{"name": "Go", "kind": "sub", "parameters": []}, {"name": "GO", "kind": "sub", "parameters": []}]}"#,
    ])
    func interfaceNamesAreIdentifiers(json: String) {
        let (description, diagnostics) = ScriptInterfaceDescription.fromJson(json)
        #expect(description == nil)
        #expect(diagnostics.contains { $0.code == "interface-invalid" })
    }

    @Test func hostMembersMatchIgnoringAsciiCaseOnly() throws {
        let calc = ScriptHostObject(hostInterface(calcJson))
        try calc.method("ADD") { $0.complete(.long(1)) }.property("count", get: { .long(0) }, set: { _ in })
        #expect(misuseKind { _ = try calc.method("Ａdd") { $0.complete() } } == .invalidArgument)     // fullwidth A
        #expect(misuseKind { _ = try calc.method("Hınt") { $0.complete() } } == .invalidArgument)     // dotless i
        #expect(misuseKind { try calc.raiseEvent("RAN\u{212A}", [.long(1)]) } == .invalidArgument)          // Kelvin sign
        try calc.raiseEvent("rAnG", [.long(1)])
    }

    @Test func entryAndArgumentNamesMatchIgnoringAsciiCaseOnly() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create("""
                Event Out(ByVal S As String)
                Public Sub Main(ByVal Size As String)
                    RaiseEvent Out(Size)
                End Sub
                """)
            #expect(try instance.run("MAİN", arguments: [.string("x")]).refusals == ["unknown-entry"])      // İ
            #expect(try instance.run("maın", arguments: [.string("x")]).refusals == ["unknown-entry"])      // ı
            #expect(try instance.run("main", named: [("ſize", .string("x"))]).refusals == ["argument-missing", "argument-unknown"])  // ſ
            #expect(try instance.run("mAiN", named: [("sIZE", .string("Žluťoučký 😀"))]).succeeded)
            try rig.advance(0)
            #expect(rig.raised == ["Out Žluťoučký 😀 @0"])
        }
    }

    @Test func bindingNamesAreUnicodeAndMatchedExactly() throws {
        try withRig { (rig: Rig) throws in
            var bindings = ScriptBindings()
            bindings.bindCharacter("Sová 🦉", to: rig.agent())
            let instance = try rig.create("""
                Event Out(ByVal S As String)
                Public Sub Main()
                    Dim A As Character
                    Set A = HostCharacter("Sová 🦉")
                    RaiseEvent Out(A.Name & " " & CStr(Len(A.Name)))
                End Sub
                """, bindings)
            try rig.run(instance)
            try rig.advance(0)
            #expect(rig.raised == ["Out Sová 🦉 6 @0"])
            // another case of a non-ASCII letter, or of an ASCII one, is another name; so is another normalization form
            for name in ["SOVÁ 🦉", "sová 🦉", "Sova\u{301} 🦉"] {
                let parsed = CharacterScript.parse("Version 1.0\nPublic Sub Main()\n    Dim A As Character\n    Set A = HostCharacter(\"\(name)\")\nEnd Sub\n")
                let created = try rig.host.createInstance(parsed.tree!, bindings: bindings)
                #expect(!created.succeeded)
                #expect(created.refusals == ["host-object-missing"], "\(name)")
            }
            // a binding of the same name in another normalization form is another binding (exact scalar comparison)
            var two = bindings
            two.bindCharacter("Sova\u{301} 🦉", to: rig.agent("b"))
            #expect(two.characters.count == 2)
            #expect(two.character(named: "Sová 🦉")?.name == "a")
            #expect(two.character(named: "Sova\u{301} 🦉")?.name == "b")
        }
    }

    @Test func resourcePropertiesLongerThanTheStringLimitAre1060() throws {
        try withRig { (rig: Rig) throws in
            let longId = String(repeating: "x", count: 70_000)
            let bindings = ScriptBindings(resolver: ScriptResolver(resources: { id in
                try ScriptResource(id: id == "r" ? longId : "pozdrav-😀", mediaType: "text/plain") { Array("hi".utf8) }
            }))
            let instance = try rig.create("""
                Event Out(ByVal S As String)
                Public Sub Main()
                    On Error Resume Next
                    Dim R As Resource
                    Set R = LoadResource("r")
                    Dim N As Long
                    N = Len(R.Name)
                    RaiseEvent Out(CStr(N) & " " & CStr(Err.Number))
                    Err.Clear
                    Set R = LoadResource("s")
                    RaiseEvent Out(R.Name & " " & CStr(Len(R.Name)) & " " & R.MediaType & " " & CStr(Err.Number))
                End Sub
                """, bindings)
            try rig.run(instance)
            try rig.advance(0)
            #expect(rig.raised == ["Out 0 1060 @0", "Out pozdrav-😀 9 text/plain 0 @0"])
        }
    }
}
