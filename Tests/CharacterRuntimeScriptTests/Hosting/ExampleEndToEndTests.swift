// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript
import CharacterRuntimeTestSupport

/// A synthetic character with every animation the examples play (two 100 ms frames; `Dance` loops until stopped) and the states the
/// runtime uses for Show, Hide, Speak, MoveTo, GestureAt and idle.
enum ExampleCharacter {
    static let bytes: [UInt8] = {
        var c = HostCharacter.base()
        let plays = ["Applause", "Blink", "Bow", "Congratulate", "Explain", "Greet", "Land", "Laugh", "Listen", "RestPose", "Sad", "Surprised",
                     "Think", "Wave", "Appear", "Vanish", "PointLeft", "PointRight", "PointUp", "PointDown", "Idle1", "Idle2", "Idle3"]
        c.animations = plays.map { HostCharacter.simple($0) } + [HostCharacter.loop("Dance"), HostCharacter.loop("Talk", mouths: HostCharacter.mouths()),
            HostCharacter.loop("WalkLeft"), HostCharacter.loop("WalkRight"), HostCharacter.loop("WalkUp"), HostCharacter.loop("WalkDown")]
        c.states = [
            ("SHOWING", ["Appear"]), ("HIDING", ["Vanish"]), ("SPEAKING", ["Talk"]),
            ("MOVINGLEFT", ["WalkLeft"]), ("MOVINGRIGHT", ["WalkRight"]), ("MOVINGUP", ["WalkUp"]), ("MOVINGDOWN", ["WalkDown"]),
            ("GESTURINGLEFT", ["PointLeft"]), ("GESTURINGRIGHT", ["PointRight"]), ("GESTURINGUP", ["PointUp"]), ("GESTURINGDOWN", ["PointDown"]),
            ("IDLINGLEVEL1", ["Idle1"]), ("IDLINGLEVEL2", ["Idle2"]), ("IDLINGLEVEL3", ["Idle3"]),
        ]
        return c.build()
    }()

    static func source() -> CharacterSource { HostCharacter.source(bytes, name: "Example.acs") }

    static let ids: Set<String> = ["owl", "fox", "robot", "ada", "bit", "tutor", "bear", "bee"]
}

/// One example run (the approved examples, unchanged): a script host on a manual clock, host-bound `guide`, the `CodeEditor` host object
/// bound as `editor` (CharacterScript.md §10.2), resources from a resolver. The transcript is what a viewer of the characters would see:
/// every speech text in order with its agent and logical start time.
final class ExampleRun {
    let clock = ManualClock()
    let agents: AgentHost
    let host: ScriptHost
    private(set) var instance: ScriptHostInstance!
    private(set) var editor: ScriptHostObject!
    var byId: [String: CharacterAgent] = [:]
    var transcript: [String] = []
    var raised: [String] = []
    var scriptEvents: [ScriptEvent] = []
    var editorCalls: [String] = []
    /// Start and end time of every speech, in order.
    var speech: [(start: Double, end: Double?)] = []
    var readOnly = true

    init(_ example: String, withShowHint: Bool = false, lineCount: Int32 = 12) throws {
        agents = AgentHost(clock: clock)
        host = try ScriptHost(agentHost: agents, clock: clock)
        host.onCharacterLoaded = { [unowned self] e in byId[e.id] = e.agent }
        let resolver = ScriptResolver(
            characters: { ExampleCharacter.ids.contains($0) ? ExampleCharacter.source() : nil },
            resources: { id in
                switch id {
                case "intro-audio", "step1-audio", "step2-audio", "step3-audio":
                    return try ScriptResource(id: id, mediaType: "audio/wav") { HostCharacter.pcm8(ms: 700) }
                case "welcome-audio": return try ScriptResource(id: id, mediaType: "audio/mpeg", language: "en", durationMs: 2400) { [0xFF, 0xFB, 0x18, 0xC0] }
                case "welcome-text": return try ScriptResource(id: id, mediaType: "text/plain", language: "en") { Array("Welcome to the forest!".utf8) }
                default: return nil
                }
            })
        var bindings = ScriptBindings(resolver: resolver)
        var options = AgentOptions(); options.name = "guide"; options.idle = IdleOptions(enabled: false)
        let guide = try agents.load(bytes: ExampleCharacter.bytes, sourceName: "guide", options: options)
        byId["guide"] = guide
        bindings.bindCharacter("guide", to: guide)
        let description = hostInterface(BT.codeEditorJson)
        bindings.interfaces.append(description)
        editor = try ScriptHostObject(description)
            .method("HighlightLine") { [unowned self] c in editorCalls.append("HighlightLine \(c.arguments[0].longValue!) @\(now)"); c.complete() }
            .method("LineCount") { $0.complete(.long(lineCount)) }
            .property("CurrentLine", get: { .long(1) })
            .property("ReadOnly", get: { [unowned self] in .boolean(readOnly) },
                      set: { [unowned self] v in readOnly = v.booleanValue!; editorCalls.append("ReadOnly=\(readOnly ? "True" : "False") @\(now)") })
        if withShowHint {
            try editor.method("ShowHint") { [unowned self] c in
                editorCalls.append("ShowHint \(c.arguments[0].stringValue!) \(c.arguments[1].integerValue!) @\(now)"); c.complete()
            }
        }
        bindings.bindHostObject("editor", to: editor)
        let parsed = CharacterScript.parse(ST.example(example))
        #expect(parsed.success, "\(parsed.diagnostics)")
        let created = try host.createInstance(parsed.tree!, bindings: bindings)
        #expect(created.succeeded, "\(created.refusals) \(created.diagnostics)")
        instance = try created.get()
        instance.onEventRaised = { [unowned self] e in raised.append(e.name + "(" + e.arguments.map(hostText).joined(separator: ", ") + ") @" + now) }
    }

    var now: String { ms(host.processedTime) }

    func nameOf(_ agentId: Int) -> String { byId.first { $0.value.id == agentId }?.key ?? "?" }

    @discardableResult
    func start(_ entry: String = "Main") throws -> ScriptHostExecution {
        let started = try instance.run(entry)
        #expect(started.succeeded, "\(started.refusals)")
        return try started.get()
    }

    @discardableResult
    func advance(_ target: Double) throws -> ScriptAdvanceResult {
        let result = try host.advance(to: target)
        scriptEvents += result.scriptEvents
        for e in result.runtimeEvents {
            switch e.kind {
            case .speechStarted(_, let text, _, _, _, _):
                transcript.append("\(nameOf(e.agentId)): \(text) @\(ms(e.timeMs))")
                speech.append((e.timeMs, nil))
            case .speechEnded:
                if let open = speech.lastIndex(where: { $0.end == nil }) { speech[open].end = e.timeMs }
            default: break
            }
        }
        return result
    }

    func close() {
        try? host.dispose()
        for agent in agents.agents { agents.unload(agent) }
    }

    /// The transcript without times.
    var texts: [String] { transcript.map { String($0[..<$0.range(of: " @", options: .backwards)!.lowerBound]) } }

    func of(_ type: ScriptEventType) -> [ScriptEvent] { scriptEvents.filter { $0.type == type } }
}

private func completed(_ execution: ScriptHostExecution, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(execution.state == .completed, "\(execution) \(String(describing: execution.error))", sourceLocation: sourceLocation)
}

/// End to end: all 18 approved examples run unchanged through a script host on a manual clock with synthetic characters, host-bound
/// characters, the `CodeEditor` host object and resources from a resolver; host input arrives between advances.
@Suite struct ExampleEndToEndTests {
    static let selfContained: [(String, [String])] = [
        ("01-introduction.charscript", ["robot: Hello! I am Robot."]),
        // Single and Double formatting (§11.3), ByVal defaults, Round, Str$, Banker's rounding on assignment, non-BMP scalars.
        ("02-variables-and-strings.charscript", [
            "owl: Well done, ADA!", "owl: You solved 7 of 10 tasks (70 %).", "owl: Score with Str$: [ 7]", "owl: You earned 2 stars.",
            "owl: Ahoj, \u{1F600} (7 characters)", "owl: Your name starts with A and has 3 letters."]),
        ("03-conditional-animation.charscript", ["fox: Exactly right!", "fox: A small even last digit."]),
        ("05-procedures.charscript", [
            "ada: Hello, my name is Ada.", "ada: I like algorithms.", "bit: Hello, my name is Bit.", "bit: I am the smallest piece of data."]),
        ("06-functions.charscript", [
            "owl: First, welcome Ada!", "owl: And welcome Grace, number 2.", "owl: And welcome Alan, number 3.", "owl: 5! = 120",
            "owl: The middle of the screen is at 320."]),
        ("07-dialogue.charscript", [
            "ada: Bit, how would you sort five cards?", "bit: I would take the smallest card and put it first.", "ada: And then?",
            "bit: Then I repeat it with the cards that are left.", "ada: That is called selection sort."]),
        ("15-numeric-types.charscript", [
            "owl: As a Single: 333.3333. As a Double: 333.333333333333.", "owl: The total is 100000.",
            "owl: That number does not fit in an Integer.", "owl: Lives left: 2. CInt rounds halves to even: 2 and 4."]),
        ("16-byref-procedures.charscript", ["owl: After Swap: 2 and 1.", "owl: With parentheses: 2 and 2.", "owl: Doubled: 4. The original is still 2."]),
        ("17-arrays.charscript", [
            "owl: The board has 9 squares.", "owl: The middle square holds X.", "owl: I visited 3 places. The last was the library.",
            "owl: Now I remember 0 places."]),
    ]

    @Test(arguments: selfContained.indices)
    func aSelfContainedExampleRunsToCompletion(index: Int) throws {
        let (example, expected) = Self.selfContained[index]
        let run = try ExampleRun(example)
        defer { run.close() }
        let execution = try run.start()
        try run.advance(600_000)
        completed(execution)
        #expect(run.texts == expected, "\(example)")
        #expect(!run.of(.error).contains { $0.handled != true })
    }

    @Test func loopsMoveAndCountDownOnExactLogicalTime() throws {
        let run = try ExampleRun("04-repeats.charscript")
        defer { run.close() }
        let execution = try run.start()
        try run.advance(600_000)
        completed(execution)
        // Randomize 2024 makes the dice deterministic (RT §3); the text is checked against itself rather than a guessed number.
        #expect(Array(run.texts.prefix(3)) == ["owl: 3", "owl: 2", "owl: 1"])
        #expect(run.texts.count == 4 && run.texts[3].range(of: #"^owl: I rolled \d after \d+ attempts\.$"#, options: .regularExpression) != nil, "\(run.texts)")
        // The While loop walked back to the left edge in 40-unit steps from the end of the last MoveTo (420).
        #expect(run.byId["owl"]?.position.x == 100)
        let again = try ExampleRun("04-repeats.charscript")
        defer { again.close() }
        try again.start(); try again.advance(600_000)
        #expect(again.transcript == run.transcript)
    }

    @Test func parallelBlocksJoinAndParallelAnyStopsTheLoopingBranch() throws {
        let run = try ExampleRun("08-parallel.charscript")
        defer { run.close() }
        let execution = try run.start()
        try run.advance(600_000)
        completed(execution)
        #expect(run.texts == ["owl: Fox, let us meet in the middle.", "owl: Here we are. Fox is so happy that it cannot stop dancing.", "fox: Phew."])
        #expect(run.byId["owl"]?.position.x == 220)
        #expect(run.byId["fox"]?.position.x == 340)
        // Dance loops forever: Parallel Any ended it when Owl's branch finished, so Fox could speak afterwards.
        let dance = run.of(.requestEnded).filter { $0.status == "cancelled" }
        #expect(dance.count == 1)
        let phew = run.transcript[2]
        #expect(Double(phew[phew.index(after: phew.lastIndex(of: "@")!)...])! >= dance[0].timeMs)
    }

    @Test(arguments: [true, false])
    func hostCharactersAndHostObjectsWithAndWithoutTheOptionalMember(hint: Bool) throws {
        let run = try ExampleRun("09-host-capabilities.charscript", withShowHint: hint)
        defer { run.close() }
        let execution = try run.start()
        try run.advance(600_000)
        completed(execution)
        let expected = hint ? ["guide: Your program has 12 lines.", "guide: Everything starts at line 1."]
            : ["guide: Your program has 12 lines.", "guide: Everything starts at line 1.", "guide: Press F5 to run the program."]
        #expect(run.texts == expected)
        #expect(run.editorCalls.count == (hint ? 3 : 2), "\(run.editorCalls)")
        #expect(run.editorCalls.first?.hasPrefix("HighlightLine 1") == true)
        if hint { #expect(run.editorCalls[1].hasPrefix("ShowHint Press F5 to run the program. 8")) }
        #expect(!run.readOnly)
        // The absent optional member is error 438, handled under On Error Resume Next, with the binding name as source (§12.2).
        let errors = run.of(.error)
        #expect(errors.count == (hint ? 0 : 1))
        if !hint { #expect(errors[0].error?.number == 438 && errors[0].error?.source == "editor" && errors[0].handled == true) }
    }

    @Test func characterEventsRunHandlersBetweenStatements() throws {
        let run = try ExampleRun("10-character-events.charscript")
        defer { run.close() }
        let main = try run.start()
        try run.advance(5_000)
        completed(main)
        let owl = run.byId["owl"]!
        for i in 0..<5 { try run.instance.reportClick(owl); try run.advance(Double(5_000 * (i + 2))) }
        try run.instance.reportDoubleClick(owl)
        try run.advance(60_000)
        #expect(run.texts == ["owl: Click me!", "owl: Oh, hello!", "owl: That is enough clicking for today.", "owl: You found my secret: double click!"])
        #expect(run.of(.started).count == 7)
        #expect(run.of(.ended).allSatisfy { $0.status == "completed" })
        #expect(owl.visibility == .hidden)    // hidden by the fifth click; Play and Speak do not show a hidden agent (RT §14.1)
        // a click on a character the instance does not refer to is ignored (host input, CS §8.3)
        let stranger = try run.agents.load(bytes: ExampleCharacter.bytes, sourceName: "x")
        try run.instance.reportClick(stranger)
        try run.advance(61_000)
        #expect(run.of(.started).count == 7)
    }

    @Test func waitForTakesHostEventsUntilARunSucceeds() throws {
        let run = try ExampleRun("11-waiting-for-host-event.charscript")
        defer { run.close() }
        let execution = try run.start()
        try run.advance(10_000)
        #expect(execution.state == .running)
        try run.editor.raiseEvent("RunFinished", [.boolean(false)])
        try run.advance(20_000)
        try run.editor.raiseEvent("RunFinished", [.boolean(true)])
        try run.advance(40_000)
        completed(execution)
        #expect(run.texts == ["guide: Run your program when you are ready.", "guide: Not yet. Read the error message and try again.", "guide: It works!"])
        #expect(run.raised.count == 1 && run.raised[0].hasPrefix("Finished(2) @"), "\(run.raised)")
    }

    @Test func typingCancelsTheExplanationAndTheTimeoutBranchWins() throws {
        let run = try ExampleRun("12-cancellation-and-errors.charscript")
        defer { run.close() }
        let execution = try run.start()
        try run.advance(1_000)
        try run.editor.raiseEvent("TextChanged")
        try run.advance(600_000)
        completed(execution)
        // The first sentence was cut by the typing; nobody ran the program within 30 s; Applause exists on this character.
        #expect(run.texts == ["owl: A loop repeats statements.", "owl: Take your time. Run it whenever you like.", "owl: See you next time."])
        #expect(run.raised.isEmpty)
        #expect(run.of(.requestEnded).contains { $0.status == "cancelled" })
    }

    @Test func cancellingTheExecutionEndsItWithoutRunningItsHandler() throws {
        let run = try ExampleRun("12-cancellation-and-errors.charscript")
        defer { run.close() }
        let execution = try run.start()
        try run.advance(1_000)
        #expect(try execution.cancel())
        try run.advance(60_000)
        #expect(execution.state == .cancelled)
        #expect(run.raised.isEmpty)                                    // "cancellation does not" reach the Failed label
        #expect(run.texts == ["owl: A loop repeats statements."])
        #expect(run.byId["owl"]?.activeRequest == nil)
    }

    /// The host input of example 13's lesson: three steps, each a LineChanged and then a successful run.
    static func lessonSteps(_ run: ExampleRun, from base: Double = 10_000) throws {
        for step in 1...3 {
            try run.editor.raiseEvent("LineChanged", [.long(Int32(step))])
            try run.advance(base + Double(step * 10_000 - 5_000))
            try run.editor.raiseEvent("RunFinished", [.boolean(true)])
            try run.advance(base + Double(step * 10_000))
        }
    }

    @Test func theTutorFollowsTheLessonThroughHandlersAndRecordedSpeech() throws {
        let run = try ExampleRun("13-educational-assistant.charscript")
        defer { run.close() }
        let lesson = try run.start("Lesson")
        try run.advance(10_000)
        completed(lesson)
        try Self.lessonSteps(run)
        #expect(run.texts == ["tutor: Today we write our first loop.", "tutor: Type: For i = 1 To 3", "tutor: Inside the loop, write what should repeat.",
                              "tutor: Close the loop with Next i, then run the program.", "tutor: You wrote your first loop. Well done!"])
        #expect(run.raised.map { String($0[..<$0.firstIndex(of: " ")!]) } == ["StepCompleted(1)", "StepCompleted(2)", "StepCompleted(3)"])
        #expect(run.editorCalls.map { String($0[..<$0.range(of: " @")!.lowerBound]) } == ["HighlightLine 1", "HighlightLine 2", "HighlightLine 3"])
        // WAV speech lasts the length of its audio (700 ms, CS §8.3); the closing line, without audio, is paced by its text.
        #expect(run.speech.prefix(4).allSatisfy { s in s.end.map { $0 - s.start } == 700 }, "\(run.speech)")
        #expect(run.of(.ended).allSatisfy { $0.status == "completed" })
        #expect(run.of(.started).count == 1 + 6)   // Lesson, then 3 LineChanged and 3 RunFinished handlers
    }

    @Test func repeatExplainsTheCurrentStepAgainAndDoesNothingAfterTheLesson() throws {
        let run = try ExampleRun("13-educational-assistant.charscript")
        defer { run.close() }
        let early = try run.start("Repeat")                       // before Lesson: CurrentStep is 0, so nothing happens
        try run.advance(1_000)
        completed(early)
        let lesson = try run.start("Lesson")
        try run.advance(10_000)
        completed(lesson)
        let repeated = try run.start("Repeat")                    // the host's second entry point repeats step 1
        try run.advance(20_000)
        completed(repeated)
        try Self.lessonSteps(run, from: 30_000)                   // the lesson goes on to its end …
        let late = try run.start("Repeat")                        // … after which Repeat does nothing (CurrentStep is 0 again)
        try run.advance(120_000)
        completed(late)
        #expect(run.texts == ["tutor: Today we write our first loop.", "tutor: Type: For i = 1 To 3", "tutor: Type: For i = 1 To 3",
                              "tutor: Inside the loop, write what should repeat.", "tutor: Close the loop with Next i, then run the program.",
                              "tutor: You wrote your first loop. Well done!"])
        #expect(run.editorCalls.map { String($0[..<$0.range(of: " @")!.lowerBound]) }
                == ["HighlightLine 1", "HighlightLine 1", "HighlightLine 2", "HighlightLine 3"])
    }

    @Test func recordedMp3SpeechLastsItsDeclaredDuration() throws {
        let run = try ExampleRun("14-pack-resources.charscript")
        defer { run.close() }
        let execution = try run.start()
        try run.advance(600_000)
        completed(execution)
        #expect(run.transcript.count == 1)
        #expect(run.speech.first.flatMap { s in s.end.map { $0 - s.start } } == 2_400)
        #expect(run.transcript[0].hasPrefix("owl: Welcome to the forest! @"))
        let at = run.speech[0].start
        // R3: an audio/mpeg resource is timed by its declared 2,400 ms; the Fox and Bear waves start together after the speech ends.
        let waves = Array(run.of(.submitted).suffix(2))
        #expect(waves[0].timeMs == waves[1].timeMs)
        #expect(waves[0].timeMs >= at + 2_400, "waves at \(waves[0].timeMs), speech at \(at)")
    }

    @Test func theBeeFliesAMathPathUntilAClickLandsIt() throws {
        let run = try ExampleRun("18-movement-path.charscript")
        defer { run.close() }
        let execution = try run.start()
        try run.advance(5_000)
        let bee = run.byId["bee"]!
        #expect(execution.state == .running)
        try run.instance.reportClick(bee)
        try run.advance(60_000)
        completed(execution)
        // The path points come from Sin, Cos and Pi (fdlibm, §11.4); the flight is cut by the click wherever the bee was.
        #expect((3...38).contains(run.of(.submitted).count))
        #expect(run.of(.eventTaken).contains { $0.by == "wait-for" })
    }

    @Test func theDebuggerStopsAtABreakpointStepsAndFreezesLogicalTime() throws {
        let run = try ExampleRun("16-byref-procedures.charscript")
        defer { run.close() }
        // Statement ids (§16.1) of Main: 0 Dim a … 3 Dim y, 4 Set Owl, 5 Owl.Left, 6 Owl.Top, 7 Owl.Show, 8 a = 1, 9 b = 2, 10 Swap a, b.
        try run.instance.setBreakpoints([10])
        let execution = try run.start()
        try run.advance(10_000)
        #expect(run.instance.isSuspended)
        #expect(run.instance.suspendedStatement == 10)
        let frozen = run.host.processedTime
        try run.advance(20_000)
        #expect(run.host.processedTime == frozen)                // T does not move while suspended (§9.3)
        let frame = try run.instance.frames(execution)[0]
        #expect(frame.procedure == "Main")
        #expect(frame.variables.contains { $0.name == "a" && $0.value?.exactInteger == 1 })
        try run.instance.stepInto()
        try run.advance(20_000)
        #expect(try run.instance.frames(execution)[0].procedure == "Swap")
        try run.instance.stepOut()
        try run.advance(20_000)
        #expect(try run.instance.frames(execution)[0].procedure == "Main")
        try run.instance.setBreakpoints([])
        try run.instance.resume()
        try run.advance(600_000)
        completed(execution)
        #expect(run.texts == ["owl: After Swap: 2 and 1.", "owl: With parentheses: 2 and 2.", "owl: Doubled: 4. The original is still 2."])
        #expect(run.of(.paused).map(\.reason) == ["breakpoint", "step", "step"])
    }
}

/// The debugger never changes what a script does (CharacterScript.md §9.3, §16.2): while an instance is suspended the logical time is
/// frozen, so a run that is suspended and stepped through — while character requests are in flight, inside the branches of `Parallel`
/// blocks and inside event handlers — produces exactly the same transcript, times, events and requests as an undisturbed run.
@Suite struct ExampleDebuggerTests {
    struct Outcome: Equatable {
        var transcript: [String]
        var raised: [String]
        var requests: [String]
        var editorCalls: [String]
        var states: [String]
    }

    struct Pauses {
        var count = 0
        var inBranch = 0
        var inHandler = 0
        var withLiveRequest = 0
        var steps = 0
    }

    /// Runs `example` in 250 ms advances to `end`, applying `input` before each target; with `suspendAt`, the instance is suspended at
    /// those times and then stepped `stepsPerPause` times (alternating into, over and out, inspecting the frames and checking that T stays
    /// frozen) before it resumes.
    static func drive(_ example: String, entries: [(at: Double, entry: String)] = [(0, "Main")], end: Double,
                      input: (ExampleRun, Double) throws -> Void = { _, _ in }, suspendAt: Set<Double> = [], stepsPerPause: Int = 6,
                      pauses: inout Pauses) throws -> Outcome {
        let run = try ExampleRun(example)
        defer { run.close() }
        var executions = [ScriptHostExecution]()
        var target = 0.0
        var stepsLeft = 0
        while target <= end {
            for e in entries where e.at == target { executions.append(try run.start(e.entry)) }
            try input(run, target)
            if suspendAt.contains(target) {
                if !run.host.liveRequests.isEmpty { pauses.withLiveRequest += 1 }
                try run.instance.suspend()
                stepsLeft = stepsPerPause
            }
            var guardCount = 0
            while true {
                let result = try run.advance(target)
                guardCount += 1
                #expect(guardCount < 10_000)
                if guardCount >= 10_000 { break }
                if run.instance.isSuspended {
                    pauses.count += 1
                    let frozen = run.host.processedTime
                    #expect(frozen <= target)
                    try run.advance(target)                      // still suspended: nothing moves
                    #expect(run.instance.isSuspended)
                    #expect(run.host.processedTime == frozen && run.clock.nowMs == frozen)
                    #expect(run.instance.suspendedStatement != nil)
                    let running = run.instance.executions.filter { $0.state == .running }
                    #expect(!running.isEmpty)
                    for x in running { #expect(try !run.instance.frames(x).isEmpty) }
                    _ = try run.instance.moduleVariables()
                    if let fiber = run.instance.engine.pausedFiber {
                        if fiber !== fiber.execution.root { pauses.inBranch += 1 }      // a branch of a Parallel block
                        if fiber.execution.isHandler { pauses.inHandler += 1 }
                    }
                    #expect(run.of(.paused).last?.execution != nil)
                    if stepsLeft > 0 {
                        stepsLeft -= 1
                        pauses.steps += 1
                        switch stepsLeft % 3 { case 0: try run.instance.stepOut(); case 1: try run.instance.stepOver(); default: try run.instance.stepInto() }
                    } else {
                        try run.instance.resume()
                    }
                    continue
                }
                if result.reachedTarget { break }
            }
            target += 250
        }
        return Outcome(transcript: run.transcript, raised: run.raised,
                       requests: run.of(.requestEnded).map { "\($0.status ?? "") @\(ms($0.timeMs))" },
                       editorCalls: run.editorCalls, states: executions.map(\.state.rawValue))
    }

    static func check(_ example: String, entries: [(at: Double, entry: String)] = [(0, "Main")], end: Double,
                      input: (ExampleRun, Double) throws -> Void = { _, _ in }, suspendAt: Set<Double>) throws -> Pauses {
        var none = Pauses()
        let expected = try drive(example, entries: entries, end: end, input: input, pauses: &none)
        #expect(none.count == 0)
        var pauses = Pauses()
        let debugged = try drive(example, entries: entries, end: end, input: input, suspendAt: suspendAt, pauses: &pauses)
        #expect(debugged == expected)
        #expect(expected.states.allSatisfy { $0 == "completed" }, "\(expected.states)")
        #expect(pauses.count >= suspendAt.count)
        return pauses
    }

    @Test func steppingThroughParallelBranchesDoesNotChangeTheOutcome() throws {
        let pauses = try Self.check("08-parallel.charscript", end: 30_000, suspendAt: [0, 250, 1_500, 2_500, 4_000, 6_000, 9_000])
        #expect(pauses.inBranch > 0)
        #expect(pauses.withLiveRequest > 0)
        #expect(pauses.steps > 10)
    }

    @Test func steppingThroughHandlersDoesNotChangeTheOutcome() throws {
        let pauses = try Self.check("10-character-events.charscript", end: 40_000, input: { run, t in
            let owl = run.byId["owl"]
            if let owl, [5_000, 10_000, 15_000, 20_000, 25_000].contains(t) { try run.instance.reportClick(owl) }
            if let owl, t == 30_000 { try run.instance.reportDoubleClick(owl) }
        }, suspendAt: [5_000, 10_000, 25_000, 30_000])
        #expect(pauses.inHandler > 0)
    }

    @Test func steppingThroughTheLessonDuringRecordedSpeechAndHandlersDoesNotChangeTheOutcome() throws {
        // Example 13: Lesson and Repeat entries, LineChanged and RunFinished handlers, WAV recorded speech in flight while suspended.
        let pauses = try Self.check("13-educational-assistant.charscript", entries: [(0, "Lesson"), (12_000, "Repeat")], end: 50_000, input: { run, t in
            for step in 1...3 {
                if t == Double(10_000 + step * 10_000) { try run.editor.raiseEvent("LineChanged", [.long(Int32(step))]) }
                if t == Double(15_000 + step * 10_000) { try run.editor.raiseEvent("RunFinished", [.boolean(true)]) }
            }
        }, suspendAt: [250, 500, 12_250, 20_000, 25_000, 35_000, 45_000])
        #expect(pauses.inHandler > 0)
        #expect(pauses.withLiveRequest > 0)
    }

    @Test func steppingThroughAParallelAnyFlightDoesNotChangeTheOutcome() throws {
        let pauses = try Self.check("18-movement-path.charscript", end: 30_000, input: { run, t in
            if let bee = run.byId["bee"], t == 6_000 { try run.instance.reportClick(bee) }
        }, suspendAt: [1_000, 3_000, 5_000, 6_000])
        #expect(pauses.inBranch > 0)
    }
}

/// Every approved example, repeatedly created, run and disposed: nothing of a run stays alive (weak references; no retain cycles).
@Suite struct ExampleMemoryTests {
    @Test func repeatedExampleRunsAreReleased() throws {
        var references = [() -> AnyObject?]()
        for round in 0..<2 {
            for (name, _) in ScriptExamples.all {
                do {
                    let run = try ExampleRun(name, withShowHint: round == 0)
                    let entry = name.hasPrefix("13-") ? "Lesson" : "Main"
                    let execution = try run.start(entry)
                    try run.advance(5_000)
                    if let owl = run.byId["owl"] ?? run.byId["bee"] { try run.instance.reportClick(owl) }
                    try run.editor.raiseEvent("RunFinished", [.boolean(true)])
                    try run.advance(60_000)
                    if round == 0 { try run.instance.dispose() }      // round 1: the host's dispose ends the instance
                    let instance = run.instance!, editor = run.editor!, host = run.host, agents = run.agents
                    let loaded = Array(run.byId.values)
                    run.close()
                    #expect(instance.isDisposed)
                    #expect(execution.state != .running)
                    run.scriptEvents.removeAll()
                    run.byId.removeAll()
                    references += ([run, instance, execution, editor, host, agents] as [AnyObject]).map(weakReference)
                    references += loaded.map(weakReference)
                }
            }
        }
        let alive = references.indices.filter { references[$0]() != nil }
        #expect(alive.isEmpty, "\(alive.count) objects leaked")
    }
}
