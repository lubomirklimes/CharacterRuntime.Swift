// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript

/// One MPEG-1 Layer III stream: 32 kHz, 32 kbit/s, 144-byte frames of 36 ms.
func mp3Frames(_ count: Int) -> [UInt8] { (0..<count).flatMap { _ in [0xFF, 0xFB, 0x18, 0xC0] + [UInt8](repeating: 0, count: 140) } }

/// Resources (CharacterScript.md §10.3): `LoadResource` and `LoadResString` through the resolver, read once at first use, errors 1040,
/// 1041 and 1042; recorded speech from WAV (RT §16.1) and MP3 with its declared duration (R3, RT §16.5).
@Suite struct ScriptHostResourceTests {
    static let text = """
        Event Out(ByVal S As String)
        Public Sub Main()
            On Error Resume Next
            Dim S As String
            S = LoadResString("hello")
            RaiseEvent Out(S & "|" & CStr(Err.Number))
        End Sub
        """

    struct DiskError: Error {}

    static func runText(_ resource: ScriptResource?) throws -> String {
        try withRig { (rig: Rig) throws in
            let bindings = ScriptBindings(resolver: ScriptResolver(resources: { $0 == "hello" ? resource : nil }))
            let instance = try rig.create(Self.text, bindings)
            try rig.run(instance)
            try rig.advance(0)
            try rig.run(instance)
            try rig.advance(1)
            return rig.raisedTexts.joined(separator: " ")
        }
    }

    @Test func textIsDecodedWithoutItsByteOrderMarkAndReadOnce() throws {
        var reads = 0
        let resource = try ScriptResource(id: "hello", mediaType: "text/plain") { reads += 1; return [0xEF, 0xBB, 0xBF] + Array("Ahoj 😀".utf8) }
        #expect(try Self.runText(resource) == "Out Ahoj 😀|0 Out Ahoj 😀|0")
        #expect(reads == 1)
    }

    @Test func resourceErrors() throws {
        #expect(try Self.runText(nil) == "Out |1040 Out |1040")
        #expect(try Self.runText(ScriptResource(id: "hello", mediaType: "audio/wav") { HostCharacter.pcm8(ms: 10) }) == "Out |1041 Out |1041")
        #expect(try Self.runText(ScriptResource(id: "hello", mediaType: "text/plain") { [0x48, 0xC3, 0x28] }) == "Out |1042 Out |1042")
        var reads = 0
        let failing = try ScriptResource(id: "hello", mediaType: "text/markdown") { reads += 1; throw ScriptResourceError("integrity") }
        #expect(try Self.runText(failing) == "Out |1042 Out |1042")
        #expect(reads == 1)     // a failed read is kept too
    }

    @Test func mpegResourcesDeclareTheirDuration() {
        #expect(misuseKind { _ = try ScriptResource(id: "x", mediaType: "audio/mpeg") { [] } } == .invalidArgument)
        #expect(misuseKind { _ = try ScriptResource(id: "x", mediaType: "audio/mpeg", durationMs: 600_001) { [] } } == .invalidArgument)
        #expect(misuseKind { _ = try ScriptResource(id: "x", mediaType: "audio/wav", durationMs: 10) { [] } } == .invalidArgument)
        #expect(misuseKind { _ = try ScriptResource(id: "x", mediaType: "Audio/MPEG", durationMs: 10) { [] } } == nil)
    }

    static func speak(_ resource: ScriptResource) throws -> (lines: [String], events: [ScriptEvent]) {
        try withRig { (rig: Rig) throws in
            var bindings = ScriptBindings(resolver: ScriptResolver(resources: { $0 == "hi" ? resource : nil }))
            bindings.bindCharacter("a", to: rig.agent())
            let instance = try rig.create("""
                Event Out(ByVal S As String)
                Dim A As Character
                Public Sub Main()
                    Set A = HostCharacter("a")
                    A.Speak "Hi", Audio:=LoadResource("hi")
                    RaiseEvent Out("spoken")
                End Sub
                """, bindings)
            try rig.run(instance)
            let runtime = try rig.advance(5000).runtimeEvents
            let events = rig.events
            rig.events.removeAll()
            return (rig.raised + runtime.filter(\.speechEnded).map { "Ended @" + ms($0.timeMs) }, events)
        }
    }

    @Test func recordedSpeechLastsItsAudioOrItsDeclaredDuration() throws {
        // 8 kHz 8-bit: 400 ms of audio. The request ends one 100 ms frame after the speech, when the held Speaking animation has left
        // through its release exit (RT §4.1).
        let wav = try Self.speak(ScriptResource(id: "hi", mediaType: "audio/wav") { HostCharacter.pcm8(ms: 400) }).lines
        #expect(wav.contains("Ended @400"), "\(wav)")
        #expect(wav.contains("Out spoken @500"), "\(wav)")
        // MPEG-1 Layer III, 10 frames, declared 360 ms.
        let (mpeg, events) = try Self.speak(ScriptResource(id: "hi", mediaType: "audio/mpeg", durationMs: 360) { mp3Frames(10) })
        #expect(mpeg.contains("Ended @360"), "\(mpeg)")
        #expect(mpeg.contains("Out spoken @460"), "\(mpeg)")
        #expect(events.filter { $0.type == .requestEnded }.map(\.status) == ["completed"])
    }

    @Test func speechFromAResourceOfAnotherTypeIs1041() throws {
        try withRig { (rig: Rig) throws in
            var bindings = ScriptBindings(resolver: ScriptResolver(resources: { _ in try ScriptResource(id: "hi", mediaType: "text/plain") { Array("x".utf8) } }))
            bindings.bindCharacter("a", to: rig.agent())
            let instance = try rig.create("""
                Dim A As Character
                Public Sub Main()
                    Set A = HostCharacter("a")
                    A.Speak "Hi", Audio:=LoadResource("hi")
                End Sub
                """, bindings)
            let execution = try rig.run(instance)
            try rig.advance(100)
            #expect(execution.error?.number == 1041)
            #expect(rig.of(.submitted).isEmpty)
        }
    }

    @Test(arguments: ["text/plain", "audio/wav", "audio/mpeg"])
    func anyErrorOfAResourceReadIs1042(mediaType: String) throws {
        var reads = 0
        let resource = try ScriptResource(id: "r", mediaType: mediaType, durationMs: mediaType == "audio/mpeg" ? 500 : nil) { reads += 1; throw DiskError() }
        let use = mediaType == "text/plain" ? "    s = LoadResString(\"r\")\n" : "    A.Speak \"hi\", LoadResource(\"r\")\n"
        try withRig { (rig: Rig) throws in
            var bindings = ScriptBindings(resolver: ScriptResolver(resources: { $0 == "r" ? resource : nil }))
            bindings.bindCharacter("a", to: rig.agent())
            let instance = try rig.create("Event Out(ByVal S As String)\nDim A As Character\nPublic Sub Main()\n    Set A = HostCharacter(\"a\")\n    On Error Resume Next\n    Dim s As String\n"
                + use + "    RaiseEvent Out(Err.Number & \" \" & Err.Source)\n    Err.Clear\n" + use + "    RaiseEvent Out(CStr(Err.Number))\nEnd Sub\n", bindings)
            try rig.run(instance)
            try rig.advance(0)
            #expect(rig.raised == ["Out 1042 r @0", "Out 1042 @0"])
            #expect(reads == 1)
        }
    }
}

/// Host robustness at the edges of CharacterScript.md §9.3/§9.6/§10: the runtime's bounded event buffer, non-finite property values,
/// failing listeners, overlong host strings, object identity of leases and handles and host misuse.
@Suite struct ScriptHostReviewTests {
    struct ListenerBug: Error, Equatable { var message = "listener" }

    static func withCharacter(_ source: String, resolver: ScriptResolver? = nil) throws -> (Rig, ScriptHostInstance, CharacterAgent) {
        let rig = Rig()
        let agent = rig.agent()
        var bindings = ScriptBindings(resolver: resolver); bindings.bindCharacter("a", to: agent)
        return (rig, try rig.create("Event Out(ByVal S As String)\nDim A As Character\n" + source, bindings), agent)
    }

    @Test func thousandsOfInstantRequestsAtOneTimeDoNotOverflowTheRuntimeEventBuffer() throws {
        let (rig, instance, agent) = try Self.withCharacter("""
            Public Sub Main()
                Set A = HostCharacter("a")
                Dim i As Long
                For i = 1 To 3000
                    A.Wait 0
                Next
                RaiseEvent Out("done")
            End Sub
            """)
        defer { rig.close() }
        let execution = try rig.run(instance)
        let result = try rig.advance(0)
        #expect(execution.state == .completed)
        #expect(rig.raised == ["Out done @0"])
        #expect(result.runtimeEvents.filter(\.isRequestCompleted).count == 3000)
        #expect(rig.of(.requestEnded).count == 3000)
        try agent.play("Greet")
        try rig.advance(1000)
        #expect(agent.activeRequest == nil)
    }

    @Test func theTraceKeepsExecutionOrderOfRuntimeAndScriptEvents() throws {
        let (rig, instance, _) = try Self.withCharacter("""
            Public Sub Main()
                Set A = HostCharacter("a")
                A.Wait 0
                A.Wait 0
            End Sub
            """)
        defer { rig.close() }
        try rig.run(instance)
        let order = try rig.advance(0).trace.compactMap { item -> String? in
            switch item {
            case .script(let e): return e.type == .submitted || e.type == .requestEnded ? e.type.rawValue : nil
            case .runtime(let r): return r.isRequestCompleted ? "completed" : nil
            }
        }
        #expect(order == ["script-submitted", "completed", "script-request-ended", "script-submitted", "completed", "script-request-ended"])
    }

    @Test func aNonFiniteCharacterPropertyReadIsAnOverflow() throws {
        let (rig, instance, _) = try Self.withCharacter("""
            Public Sub Main()
                Set A = HostCharacter("a")
                On Error Resume Next
                A.Scale = 1E+307
                RaiseEvent Out("set " & Err.Number)
                Err.Clear
                Dim w As Double
                w = A.Width
                RaiseEvent Out("width " & Err.Number & " " & Err.Source)
                Err.Clear
                w = A.Height
                RaiseEvent Out("height " & Err.Number)
                Err.Clear
                w = A.Scale
                RaiseEvent Out("scale " & Err.Number & " " & (w = 1E+307))
                Err.Clear
                A.Scale = 0
                RaiseEvent Out("zero " & Err.Number)
            End Sub
            """)
        defer { rig.close() }
        let execution = try rig.run(instance)
        try rig.advance(10)
        #expect(rig.raised == ["Out set 0 @0", "Out width 6 a @0", "Out height 6 @0", "Out scale 0 True @0", "Out zero 5 @0"])
        #expect(execution.state == .completed)
    }

    @Test func aFailingRequestEndedListenerNeitherHangsTheExecutionNorLeaksTheRequest() throws {
        let (rig, instance, _) = try Self.withCharacter("""
            Public Sub Main()
                Set A = HostCharacter("a")
                A.Play "Greet"
                RaiseEvent Out("after")
            End Sub
            """)
        defer { rig.close() }
        var armed = true
        instance.onScriptEvent = { e in if armed && e.type == .requestEnded { armed = false; throw ListenerBug(message: "listener bug") } }
        let execution = try rig.run(instance)
        #expect(throws: ListenerBug(message: "listener bug")) { try rig.host.advance(to: 1000) }
        #expect(rig.host.processedTime == 1000)
        #expect(execution.state == .completed)
        #expect(rig.raised == ["Out after @300"])
        #expect(rig.host.liveRequests.isEmpty)
        // The events of the interrupted advance are returned by the next one.
        #expect(try rig.advance(2000).scriptEvents.contains { $0.type == .ended })
        #expect(instance.isIdle)
    }

    @Test func aFailingScriptEndedListenerSeesTheCompletionAndTheRequestsAlreadyCancelled() throws {
        let (rig, instance, agent) = try Self.withCharacter("""
            Public Sub Main()
                Set A = HostCharacter("a")
                A.PlayState "SPEAKING"
                Sleep 100
                Err.Raise 5
            End Sub
            """)
        defer { rig.close() }
        var execution: ScriptHostExecution?
        var completedFirst = false
        instance.onScriptEvent = { e in
            guard e.type == .ended else { return }
            completedFirst = execution?.result != nil
            throw ListenerBug()
        }
        execution = try rig.run(instance)
        #expect(throws: ListenerBug.self) { try rig.host.advance(to: 1000) }
        #expect(completedFirst)
        #expect(execution?.state == .failed)
        #expect(execution?.error?.number == 5)
        #expect(instance.isIdle)
        #expect(rig.host.liveRequests.isEmpty)
        try rig.advance(5000)
        #expect(agent.activeRequest == nil)
    }

    @Test func aFailingRaiseEventListenerDoesNotInterruptTheStatement() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create("Event Out(ByVal S As String)\n" + """
                Public Sub Main()
                    Parallel
                    Branch
                        RaiseEvent Out("a")
                    Branch
                        Sleep 5
                    End Parallel
                    RaiseEvent Out("z")
                End Sub
                """)
            instance.onEventRaised = { [unowned rig] e in
                rig.raised.append("Out \(hostText(e.arguments[0])) @\(ms(rig.host.processedTime))")
                if e.arguments[0].stringValue == "a" { throw ListenerBug() }
            }
            let execution = try rig.run(instance)
            #expect(throws: ListenerBug.self) { try rig.host.advance(to: 10) }
            #expect(rig.raised == ["Out a @0", "Out z @5"])
            #expect(execution.state == .completed)
            try rig.advance(20)
        }
    }

    @Test func aFailingListenerDuringDisposeIsRethrownAfterTheDisposal() throws {
        let (rig, instance, _) = try Self.withCharacter("""
            Public Sub Main()
                Set A = HostCharacter("a")
                A.Play "Greet"
            End Sub
            """)
        defer { rig.close() }
        instance.onScriptEvent = { e in if e.type == .ended { throw ListenerBug() } }
        let execution = try rig.run(instance)
        try rig.advance(0)
        #expect(throws: ListenerBug.self) { try instance.dispose() }
        #expect(instance.isDisposed)
        #expect(execution.result?.state == .cancelled)
        #expect(rig.host.liveRequests.isEmpty)
        #expect(rig.host.instances.isEmpty)
    }

    static let edJson = """
        {"interface": "Ed", "events": [{"name": "A", "parameters": [{"name": "S", "type": "String"}]}], "members": [
            {"name": "Get", "kind": "function", "returns": "String", "parameters": []},
            {"name": "Go", "kind": "sub", "parameters": []},
            {"name": "Text", "kind": "property", "type": "String", "access": "read"}]}
        """

    static func ed(_ text: @escaping () -> String, go: ((ScriptHostCall) throws -> Void)? = nil) throws -> ScriptHostObject {
        try ScriptHostObject(hostInterface(edJson))
            .method("Get") { $0.complete(.string(text())) }
            .method("Go", go ?? { $0.complete() })
            .property("Text", get: { .string(text()) })
    }

    static let reads = "Event Out(ByVal S As String)\n" + """
        Dim E As Ed
        Public Sub Main()
            Set E = HostObject("ed")
            Dim s As String
            On Error Resume Next
            s = E.Get()
            RaiseEvent Out("fn " & Len(s) & " " & Err.Number)
            Err.Clear
            s = E.Text
            RaiseEvent Out("prop " & Len(s) & " " & Err.Number)
        End Sub
        """

    static func readHostStrings(_ length: Int, _ limits: ScriptLimits? = nil) throws -> [String] {
        try withRig { (rig: Rig) throws in
            var bindings = ScriptBindings(); bindings.bindHostObject("ed", to: try Self.ed { String(repeating: "x", count: length) })
            let execution = try rig.run(try rig.create(Self.reads, bindings, options: ScriptInstanceOptions(seed: 0, limits: limits)))
            try rig.advance(0)
            return rig.raised + ["\(execution.state.rawValue) \(execution.error.map { String($0.number) } ?? "")"]
        }
    }

    @Test func hostStringsLongerThanTheInstanceLimitAre1060() throws {
        #expect(try Self.readHostStrings(65_536) == ["Out fn 65536 0 @0", "Out prop 65536 0 @0", "completed "])
        #expect(try Self.readHostStrings(200_000) == ["Out fn 0 1060 @0", "Out prop 0 1060 @0", "completed "])
        var lowered = ScriptLimits.default; lowered.maxStringLength = 12
        #expect(try Self.readHostStrings(12, lowered) == ["Out fn 12 0 @0", "Out prop 12 0 @0", "completed "])
        #expect(try Self.readHostStrings(13, lowered) == ["Out fn 0 1060 @0", "Out prop 0 1060 @0", "completed "])
    }

    @Test func overlongEntryArgumentsAreRefused() throws {
        try withRig { (rig: Rig) throws in
            let entry = "Event Out(ByVal S As String)\nPublic Sub Main(ByVal S As String)\n RaiseEvent Out(CStr(Len(S)))\nEnd Sub\n"
            let instance = try rig.create(entry)
            #expect(try instance.run("Main", arguments: [.string(String(repeating: "x", count: 65_537))]).refusals == ["argument-type"])
            #expect(try instance.run("Main", named: [("S", .string(String(repeating: "x", count: 70_000)))]).refusals == ["argument-type"])
            var limits = ScriptLimits.default; limits.maxStringLength = 4
            let lowered = try rig.create(entry, options: ScriptInstanceOptions(seed: 0, limits: limits))
            #expect(try lowered.run("Main", arguments: [.string("12345")]).refusals == ["argument-type"])
            #expect(try lowered.run("Main", arguments: [.string("1234")]).succeeded)
            try rig.advance(0)
            #expect(rig.raised == ["Out 4 @0"])
        }
    }

    @Test func raisingAnOverlongStringEventIsMisuse() throws {
        try withRig { (rig: Rig) throws in
            let ed = try Self.ed { "" }
            var bindings = ScriptBindings(); bindings.bindHostObject("ed", to: ed)
            var limits = ScriptLimits.default; limits.maxStringLength = 100
            let instance = try rig.create("Event Out(ByVal S As String)\nDim WithEvents E As Ed\nPublic Sub Main()\n Set E = HostObject(\"ed\")\nEnd Sub\nPrivate Sub E_A(ByVal S As String)\n RaiseEvent Out(CStr(Len(S)))\nEnd Sub\n",
                                          bindings, options: ScriptInstanceOptions(seed: 0, limits: limits))
            try rig.run(instance)
            try rig.advance(0)
            #expect(misuseKind { try ed.raiseEvent("A", [.string(String(repeating: "x", count: 101))]) } == .invalidArgument)
            try ed.raiseEvent("A", [.string(String(repeating: "x", count: 100))])
            try rig.advance(1)
            #expect(rig.raised == ["Out 100 @0"])
            #expect(misuseKind { try Self.ed { "" }.raiseEvent("A", [.string(String(repeating: "x", count: 65_537))]) } == .invalidArgument)
        }
    }

    @Test func oneHostObjectUnderTwoNamesIsOneObjectWithOneLease() throws {
        try withRig { (rig: Rig) throws in
            var inFlight = 0, most = 0
            var pending = [ScriptHostCall]()
            let ed = try Self.ed({ "" }, go: { c in inFlight += 1; most = max(most, inFlight); pending.append(c) })
            var bindings = ScriptBindings(); bindings.bindHostObject("e1", to: ed); bindings.bindHostObject("e2", to: ed)
            let instance = try rig.create("Event Out(ByVal S As String)\n" + """
                Dim X As Ed, Y As Ed
                Public Sub Main()
                    Set X = HostObject("e1")
                    Set Y = HostObject("e2")
                    RaiseEvent Out("same " & (X Is Y))
                    Parallel
                    Branch
                        X.Go
                    Branch
                        On Error Resume Next
                        Y.Go
                        RaiseEvent Out("y " & Err.Number & " " & Err.Source)
                    End Parallel
                End Sub
                """, bindings)
            try rig.run(instance)
            try rig.advance(0)
            #expect(most == 1)
            #expect(ed.bindingCount == 1)
            #expect(rig.raised == ["Out same True @0", "Out y 1030 e1 @0"])
            pending[0].complete()
            try rig.advance(1)
            #expect(instance.isIdle)
            try instance.dispose()
            #expect(ed.bindingCount == 0)
        }
    }

    @Test func oneAgentUnderTwoCharacterNamesIsOneCharacter() throws {
        try withRig { (rig: Rig) throws in
            let agent = rig.agent()
            var bindings = ScriptBindings(); bindings.bindCharacter("a", to: agent); bindings.bindCharacter("b", to: agent)
            let instance = try rig.create("Event Out(ByVal S As String)\n" + """
                Dim C As Character, D As Character
                Public Sub Main()
                    Set C = HostCharacter("a")
                    Set D = HostCharacter("b")
                    RaiseEvent Out("same " & (C Is D) & " " & D.Name)
                    Parallel
                    Branch
                        C.Left = 5
                        Sleep 10
                    Branch
                        On Error Resume Next
                        D.Top = 5
                        RaiseEvent Out("d " & Err.Number)
                    End Parallel
                End Sub
                """, bindings)
            try rig.run(instance)
            try rig.advance(100)
            #expect(rig.raised == ["Out same True a @0", "Out d 1030 @0"])
        }
    }

    @Test func aReentrantAdvanceInsideAHostCallPropagatesAsMisuse() throws {
        try withRig { (rig: Rig) throws in
            let ed = try Self.ed({ "" }, go: { [unowned rig] c in _ = try rig.host.advance(to: 5); c.complete() })
            var bindings = ScriptBindings(); bindings.bindHostObject("ed", to: ed)
            try rig.run(try rig.create("Event Out(ByVal S As String)\nDim E As Ed\nPublic Sub Main()\n Set E = HostObject(\"ed\")\n On Error Resume Next\n E.Go\n RaiseEvent Out(CStr(Err.Number))\nEnd Sub\n", bindings))
            do { try rig.host.advance(to: 10); Issue.record("no misuse") } catch let e as ScriptHostMisuseError {
                #expect(e.kind == .invalidOperation)
                #expect(e.message.contains("not reentrant"))
            }
            #expect(rig.raised.isEmpty)
        }
    }

    @Test func misuseInsideAPropertyAccessorPropagates() throws {
        try withRig { (rig: Rig) throws in
            let ed = try ScriptHostObject(hostInterface(Self.edJson)).method("Get") { $0.complete(.string("")) }.method("Go") { $0.complete() }
                .property("Text", get: { [unowned rig] in _ = try rig.host.advance(to: 1); return .string("") })
            var bindings = ScriptBindings(); bindings.bindHostObject("ed", to: ed)
            try rig.run(try rig.create("Event Out(ByVal S As String)\nDim E As Ed\nPublic Sub Main()\n Set E = HostObject(\"ed\")\n On Error Resume Next\n Dim s As String\n s = E.Text\n RaiseEvent Out(CStr(Err.Number))\nEnd Sub\n", bindings))
            #expect(misuseKind { try rig.host.advance(to: 10) } == .invalidOperation)
        }
    }

    @Test func aPlayStateTheHostCancelsBeforeItStartsIs1020() throws {
        let (rig, instance, agent) = try Self.withCharacter("""
            Public Sub Main()
                Set A = HostCharacter("a")
                On Error Resume Next
                A.PlayState "SPEAKING"
                RaiseEvent Out("after " & Err.Number)
            End Sub
            """)
        defer { rig.close() }
        try agent.play("Greet")
        try rig.run(instance)
        try rig.advance(10)
        #expect(rig.raised.isEmpty)
        #expect(agent.queuedRequests.count == 1)
        agent.queuedRequests[0].cancel()
        try rig.advance(20)
        #expect(rig.raised == ["Out after 1020 @10"])   // host input between advances is observed at T
    }
}
