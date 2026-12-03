// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Runtime extensions R1 (timed Wait), R2 (nextDueTime) and R3 (encoded recorded speech); mirrors CharacterRuntime.NET RuntimeExtensionTests.

import Testing
import Foundation
@testable import CharacterRuntimeCore
import CharacterRuntimeAcs
import CharacterRuntimeTestSupport

/// The synthetic runtime character plus a looping animation with an exit path (Forever) and a two-frame animation with a sound (Chime).
func extensionCharacter() -> SyntheticAcs {
    var c = SyntheticAcs.runtime()
    c.animations += [
        SyntheticAnimation("Forever", frames: [SyntheticFrame(layers: [(0, 0, 0)], exit: 1, branches: [(0, 100)]), SyntheticFrame(layers: [(1, 0, 0)])]),
        SyntheticAnimation("Chime", frames: [SyntheticFrame(layers: [(0, 0, 0)], sound: 0), SyntheticFrame(layers: [(1, 0, 0)])]),
    ]
    c.states += [("IdlingLevel2", ["Idle1"]), ("Greetings", ["Greet", "Wave"])]
    return c
}

/// One agent on its own host and manual clock (visible, idle off unless configured).
struct ExtensionRig {
    let clock = ManualClock()
    let host: AgentHost
    let agent: CharacterAgent
    init(_ configure: (inout AgentOptions) -> Void = { _ in }) throws {
        host = AgentHost(clock: clock)
        var options = AgentOptions()
        options.initialVisibility = .visible
        options.idle = IdleOptions(enabled: false)
        configure(&options)
        agent = try host.load(bytes: extensionCharacter().build(), sourceName: "ext", options: options)
    }
    @discardableResult func run(_ ms: Double, step: Double = 10) -> [AgentEvent] {
        var events = host.advance()
        let end = clock.nowMs + ms
        while clock.nowMs < end { clock.set(min(end, clock.nowMs + step)); events += host.advance() }
        return events
    }
}

/// Every member of an event, with the agent replaced by its index (exact times).
func describe(_ e: AgentEvent, _ agents: [CharacterAgent]) -> String {
    "\(agents.firstIndex { $0.id == e.agentId } ?? -1) \(e.timeMs) \(e.kind)"
}

@Suite struct TimedWaitTests {
    @Test func aWaitOccupiesTheQueueForItsDurationThenCompletes() throws {
        let rig = try ExtensionRig()
        let wait = try rig.agent.wait(milliseconds: 500)
        #expect(wait.status == .running && wait.kind == .wait && wait.name == "Wait 500 ms")
        let play = try rig.agent.play("Greet")
        let events = rig.run(1000)
        #expect(wait.startedAtMs == 0 && wait.endedAtMs == 500 && wait.status == .completed)
        #expect(play.startedAtMs == 500 && play.endedAtMs == 800)
        // Lifecycle records of a request without an animation: queued, started (animation −1), completed.
        var own = [String]()
        for e in events {
            switch e.kind {
            case .requestQueued(1, .wait, _): own.append("queued")
            case .requestStarted(1, .wait, _, let a): own.append("started \(a)")
            case .requestCompleted(1, .wait, _): own.append("completed \(e.timeMs)")
            case .animationStarted(1, _, _, _, _): own.append("animation")
            default: break
            }
        }
        #expect(own == ["queued", "started -1", "completed 500.0"])
    }
    @Test func aWaitAfterARequestStartsAtItsEnd() throws {
        let rig = try ExtensionRig()
        try rig.agent.play("Greet"); let wait = try rig.agent.wait(milliseconds: 250); let next = try rig.agent.play("Greet")
        rig.run(1200, step: 70)
        #expect(wait.startedAtMs == 300 && wait.endedAtMs == 550 && next.startedAtMs == 550)
    }
    @Test func waitZeroCompletesInsideTheSubmissionWhenTheQueueIsEmpty() async throws {
        let rig = try ExtensionRig()
        rig.clock.set(40)
        let wait = try rig.agent.wait(milliseconds: 0)
        #expect(wait.isTerminal && wait.status == .completed && wait.startedAtMs == 40 && wait.endedAtMs == 40)
        let result = await wait.result()
        #expect(result.isCompleted)
        // Behind a running request it waits for its turn and completes at its start.
        try rig.agent.play("Greet"); let later = try rig.agent.wait(milliseconds: 0)
        #expect(later.status == .queued)
        rig.run(400)
        #expect(later.startedAtMs == 340 && later.endedAtMs == 340)
    }
    @Test(arguments: [-1, 600_001, Int.min, Int(Int32.max)])
    func aDurationOutsideTheRangeIsMisuseAndSubmitsNothing(_ ms: Int) throws {
        let rig = try ExtensionRig()
        #expect(throws: InvalidArgumentError.self) { try rig.agent.wait(milliseconds: ms) }
        #expect(rig.agent.activeRequest == nil)
        #expect(rig.agent.advance().isEmpty)
        #expect(try rig.agent.wait(milliseconds: CharacterAgent.maxWaitMs).status == .running)
    }
    @Test func cancelInterruptStopAllAndResetEndAWait() throws {
        let rig = try ExtensionRig()
        let a = try rig.agent.wait(milliseconds: 1000); rig.clock.set(200); rig.agent.advance()
        #expect(a.cancel()); #expect(!a.cancel())
        #expect(a.status == .cancelled && a.reason == .cancelledByCaller && a.endedAtMs == 200)

        let b = try rig.agent.wait(milliseconds: 1000), queued = try rig.agent.wait(milliseconds: 1000)
        rig.clock.set(300); rig.agent.advance()
        let greet = try rig.agent.play("Greet", interrupt: true)
        #expect(b.reason == .interrupted && queued.reason == .interrupted && greet.startedAtMs == 300)

        rig.run(400)
        let c = try rig.agent.wait(milliseconds: 1000), d = try rig.agent.wait(milliseconds: 1000)
        #expect(rig.agent.stopAll() == 2) // the default mask includes Wait
        #expect(c.reason == .stopped && d.reason == .stopped)

        let e = try rig.agent.wait(milliseconds: 1000); rig.agent.reset()
        #expect(e.reason == .cancelledByCaller)
        #expect(try rig.agent.wait(milliseconds: 10).id - e.id == 1)
    }
    @Test func aWaitSubmittedWithInterruptKeepsTheExitPathForTheNextAnimation() throws {
        let rig = try ExtensionRig()
        let forever = try rig.agent.play("Forever"), queued = try rig.agent.play("Wave")
        rig.run(150)
        let wait = try rig.agent.wait(milliseconds: 200, interrupt: true)
        #expect(forever.reason == .interrupted && queued.reason == .interrupted && wait.startedAtMs == 150)
        let greet = try rig.agent.play("Greet")
        let events = rig.run(1000)
        #expect(wait.endedAtMs == 350)
        // The interrupted frame's exit path plays inside the next request that plays an animation.
        #expect(events.contains { e in
            if case .animationStarted(let r, _, _, _, "interrupt-exit") = e.kind { return r == greet.id && e.timeMs == 350 }
            return false
        })
    }
    @Test func pauseShiftsTheEndOfARunningWait() throws {
        let rig = try ExtensionRig()
        let wait = try rig.agent.wait(milliseconds: 500)
        rig.clock.set(200); rig.agent.advance(); rig.agent.pause()
        rig.clock.set(1200); rig.agent.advance()
        #expect(!wait.isTerminal)
        rig.agent.resume()
        rig.run(1000)
        #expect(wait.endedAtMs == 1500)
        // A wait submitted while paused starts at resume.
        rig.agent.pause(); let late = try rig.agent.wait(milliseconds: 100); rig.clock.advance(300); rig.agent.advance(); rig.agent.resume()
        #expect(late.startedAtMs == rig.clock.nowMs)
    }
    @Test func theAgentDoesNotIdleWhileItWaits() throws {
        let rig = try ExtensionRig { $0.idle = IdleOptions(enabled: true, firstDelayMs: 1000, intervalMs: 500, playsBeforeNextLevel: 5) }
        let wait = try rig.agent.wait(milliseconds: 3000)
        let events = rig.run(5000, step: 100)
        #expect(wait.endedAtMs == 3000)
        // The idle delay starts at the end of the wait (a request like any other).
        let idle = events.first { if case .requestStarted(_, .idle, _, _) = $0.kind { return true }; return false }
        #expect(idle?.timeMs == 4000)
    }
    @Test func aHiddenAgentWaitsTheWholeDuration() throws {
        let rig = try ExtensionRig { $0.initialVisibility = .hidden }
        let wait = try rig.agent.wait(milliseconds: 250)
        rig.run(400)
        #expect(wait.endedAtMs == 250)
    }
    @Test func theQueueLimitAppliesToWaits() throws {
        let rig = try ExtensionRig()
        try rig.agent.play("Forever")
        let waits = try (0..<33).map { _ in try rig.agent.wait(milliseconds: 10) }
        #expect(waits.prefix(32).allSatisfy { $0.status == .queued })
        #expect(waits[32].status == .failed && waits[32].failureCode == RequestFailureCodes.queueLimit)
    }
    @Test func theResultOfACancelledWait() async throws {
        let rig = try ExtensionRig()
        let wait = try rig.agent.wait(milliseconds: 1000)
        wait.cancel()
        let result = await wait.result()
        #expect(result.kind == .wait && result.status == .cancelled && result.reason == .cancelledByCaller && result.name == "Wait 1000 ms")
    }
}

/// A provider whose synthesis completes only when the test says so (synchronously).
final class DeferredProvider: SpeechProvider {
    static let english = SpeechVoice(id: "test-en", name: "Test English", language: "en-US", gender: .female, provider: "Test")
    var pending: [(SpeechSynthesis, SpeechSynthesisRequest)] = []
    var name: String { "Deferred" }
    func voices() -> [SpeechVoice] { [Self.english] }
    func synthesize(_ request: SpeechSynthesisRequest) -> SpeechSynthesis { let s = SpeechSynthesis(); pending.append((s, request)); return s }
    func complete(_ durationMs: Double) {
        let (s, request) = pending.removeFirst()
        s.complete(Self.speech(request, durationMs, audio: false))
    }
    static func speech(_ request: SpeechSynthesisRequest, _ durationMs: Double, audio: Bool) -> SpeechAudio {
        let words = SpeechText.words(request.text).enumerated().map { SpeechWordMark(offsetMs: Double($0.offset * 150), textStart: $0.element.start, textLength: $0.element.length) }
        let clip = audio ? try? WaveAudio.read(SyntheticAcs.pcm16(ms: Int(durationMs))) : nil
        return SpeechAudio(audio: clip, durationMs: durationMs, words: words, visemes: LipSync.approximate(request.text, marks: words, durationMs: durationMs),
                           voice: request.voice)
    }
}

/// A provider that completes at once with audio, words and visemes.
final class ImmediateProvider: SpeechProvider {
    var name: String { "Immediate" }
    func voices() -> [SpeechVoice] { [DeferredProvider.english] }
    func synthesize(_ request: SpeechSynthesisRequest) -> SpeechSynthesis {
        .completed(DeferredProvider.speech(request, Double(SpeechText.words(request.text).count * 300 + 100), audio: true))
    }
}

/// Extension R2: `AgentHost.nextDueTime()` (Runtime.md §4.7). Every scenario runs twice — stepping the manual clock by 1 ms (the oracle) and
/// stepping it only to the next due time (and to the scenario's call times) — and must produce exactly the same events and request
/// outcomes; no request may become terminal at a time the due-time stepping skipped.
@Suite struct NextDueTimeTests {
    final class Context { var requests: [String: AgentRequest] = [:]; let provider = DeferredProvider() }
    typealias Call = (at: Double, run: ([CharacterAgent], Context) throws -> Void)
    struct Scenario {
        let name: String
        var agents: [(AgentOptions) -> AgentOptions] = [NextDueTimeTests.options()]
        var calls: [Call] = []
        let end: Double
        var balloon = true
    }
    static func options(seed: Int64 = 0, idle: Bool = false, x: Double = 0, hidden: Bool = false, speech: SpeechProvider? = nil,
                        speechAudio: (() -> AudioSink)? = nil) -> (AgentOptions) -> AgentOptions {
        { base in
            var o = base
            o.seed = seed; o.initialVisibility = hidden ? .hidden : .visible; o.initialPosition = AgentPoint(x: x, y: 0)
            o.idle = IdleOptions(enabled: idle, firstDelayMs: 1000, intervalMs: 500, playsBeforeNextLevel: 2)
            o.speech = speech; o.speechOptions = SpeechOptions(enabled: speech != nil ? true : nil); o.speechAudio = speechAudio
            return o
        }
    }
    static func at(_ t: Double, _ body: @escaping (CharacterAgent) throws -> Void) -> Call { (t, { a, _ in try body(a[0]) }) }
    static func named(_ t: Double, _ name: String, _ body: @escaping ([CharacterAgent]) throws -> AgentRequest) -> Call {
        (t, { a, c in c.requests[name] = try body(a) })
    }
    static func cancel(_ t: Double, _ name: String) -> Call { (t, { _, c in c.requests[name]!.cancel() }) }

    static let scenarios: [Scenario] = {
        let two = [options(seed: 3), options(seed: 5, x: 100)]
        let audio: (() -> AudioSink) = { EncodedTestSink(.plays) }
        return [
            Scenario(name: "empty host", agents: [], end: 500),
            Scenario(name: "no work", end: 500),
            Scenario(name: "animations, sound effect, FIFO", calls: [at(0) { try $0.play("Greet"); try $0.play("Chime"); try $0.play("Beep"); try $0.play("Wave") }], end: 1500),
            Scenario(name: "timed wait alone", calls: [at(0) { try $0.wait(milliseconds: 500) }], end: 1000),
            Scenario(name: "timed wait after a request", calls: [at(0) { try $0.play("Greet"); try $0.wait(milliseconds: 250); try $0.play("Wave") }], end: 1200),
            Scenario(name: "timed wait zero", calls: [at(10) { try $0.wait(milliseconds: 0); try $0.play("Wave"); try $0.wait(milliseconds: 0); try $0.wait(milliseconds: 0) }], end: 500),
            Scenario(name: "timed wait cancelled", calls: [named(0, "w") { try $0[0].wait(milliseconds: 800) }, at(0) { try $0.play("Wave") }, cancel(333, "w")], end: 1500),
            Scenario(name: "timed wait interrupted", calls: [at(0) { try $0.wait(milliseconds: 800); try $0.wait(milliseconds: 300) }, at(250) { try $0.play("Greet", interrupt: true) }], end: 1500),
            Scenario(name: "timed wait stopped", calls: [at(0) { try $0.play("Greet"); try $0.wait(milliseconds: 800); try $0.hide() }, at(450) { $0.stopAll() }], end: 1500),
            Scenario(name: "timed wait paused", calls: [at(0) { try $0.wait(milliseconds: 500) }, at(200) { $0.pause() }, at(900) { $0.resume() }, at(950) { try $0.play("Wave") }], end: 2000),
            Scenario(name: "timed wait suppresses idle", agents: [options(idle: true)], calls: [at(0) { try $0.wait(milliseconds: 2500) }], end: 6000),
            Scenario(name: "idle levels", agents: [options(seed: 4, idle: true)], end: 7000),
            Scenario(name: "idle after show; hidden agent never idles", agents: [options(idle: true, hidden: true)], calls: [at(1500) { try $0.show() }], end: 6000),
            Scenario(name: "request exactly when idle is due", agents: [options(seed: 2, idle: true)],
                     calls: [at(1000) { try $0.play("Greet") }, at(2300) { try $0.wait(milliseconds: 0) }], end: 5000),
            Scenario(name: "interrupt, exit path", calls: [at(0) { try $0.play("Forever"); try $0.play("Wave") }, at(150) { try $0.play("Forever", interrupt: true) },
                                                         at(470) { try $0.think("Hm") }, at(480) { try $0.play("Greet") }], end: 4000),
            Scenario(name: "cancel running and queued", calls: [named(0, "f") { try $0[0].play("Forever") }, named(0, "w") { try $0[0].play("Wave") }, cancel(120, "w"),
                                                                cancel(250, "f"), at(400) { try $0.play("Greet") }], end: 1500),
            Scenario(name: "reset", calls: [at(0) { try $0.play("Forever"); try $0.think("one two three") }, at(370) { $0.reset() }, at(400) { try $0.play("Wave") }], end: 1200),
            Scenario(name: "show and hide", agents: [options(hidden: true)],
                     calls: [at(0) { try $0.show(); try $0.hide(); try $0.show(fast: true); try $0.hide(fast: true); try $0.show() }], end: 1500),
            Scenario(name: "move, held animation, set position", calls: [at(0) { try $0.moveTo(x: 200, y: 0, speed: 300); try $0.moveTo(x: 200, y: 150, speed: 500) },
                                                                       at(300) { try $0.setPosition(x: 10, y: 10) }], end: 2500),
            Scenario(name: "move instant and hidden", agents: [options(), options(hidden: true)],
                     calls: [(0, { a, _ in try a[0].moveTo(x: 100, y: 0, speed: 250); try a[0].moveTo(x: 0, y: 0, speed: 0); try a[1].moveTo(x: 50, y: 50) })], end: 1000),
            Scenario(name: "move cancelled while paused", calls: [named(0, "m") { try $0[0].moveTo(x: 300, y: 0, speed: 200) }, at(400) { $0.pause() }, cancel(600, "m"),
                                                                  at(700) { $0.resume() }], end: 1500),
            Scenario(name: "gestures", calls: [at(0) { try $0.gestureAt(x: -100, y: 10); try $0.gestureAt(x: 12, y: 10); try $0.gestureAt(x: 12, y: 200) }], end: 1000),
            Scenario(name: "think pacing and balloon hide", calls: [at(0) { try $0.think("One two three four five"); try $0.think("Six") }], end: 6000),
            Scenario(name: "speak paced, approximate lip-sync, held Speaking animation", calls: [at(0) { try $0.play("Greet"); try $0.speak("Žluťoučký kůň úpěl") }], end: 5000),
            Scenario(name: "speak on a mouth frame with provider visemes and audio", agents: [options(speech: ImmediateProvider(), speechAudio: audio)],
                     calls: [at(0) { try $0.play("Talk"); try $0.speak("Hello there world") }], end: 4000),
            Scenario(name: "speech paused and cancelled", agents: [options(speech: ImmediateProvider(), speechAudio: audio)],
                     calls: [at(0) { try $0.play("Talk"); try $0.speak("Hello there world"); try $0.speak("Second sentence here") }, at(400) { $0.pause() },
                             at(777) { $0.resume() }, at(1500) { $0.stopAll() }], end: 5000),
            Scenario(name: "two agents, several due items", agents: two,
                     calls: [(0, { a, _ in try a[0].speak("Mama papa"); try a[1].speak("Hello world again"); try a[1].play("Greet"); try a[0].wait(milliseconds: 100)
                                       try a[0].playState("Greetings") })], end: 6000),
            Scenario(name: "cross-agent wait, target advanced first", agents: two,
                     calls: [(0, { a, c in c.requests["g"] = try a[0].play("Greet"); try a[1].wait(for: c.requests["g"]!); try a[1].play("Wave") })], end: 1500),
            Scenario(name: "cross-agent wait, target advanced later", agents: two,
                     calls: [(0, { a, c in c.requests["g"] = try a[1].play("Greet"); try a[0].wait(for: c.requests["g"]!); try a[0].play("Wave")
                                       try a[0].wait(milliseconds: 0); try a[0].think("x") })], end: 3000),
            Scenario(name: "cross-agent wait released by cancellation", agents: two,
                     calls: [(0, { a, c in c.requests["f"] = try a[1].play("Forever"); try a[0].wait(for: c.requests["f"]!); try a[0].play("Wave") }),
                             (640, { _, c in c.requests["f"]!.cancel() })], end: 1500),
            Scenario(name: "paused agent beside a running one", agents: two,
                     calls: [(0, { a, _ in try a[0].play("Greet"); try a[0].play("Wave"); try a[1].play("Forever") }), (150, { a, _ in a[0].pause() }),
                             (900, { a, _ in a[0].resume() }), (1000, { a, _ in a[1].stopAll() })], end: 2000),
            Scenario(name: "interrupt while paused", calls: [at(0) { try $0.play("Forever") }, at(100) { $0.pause() }, at(300) { try $0.wait(milliseconds: 200, interrupt: true) },
                                                           at(800) { $0.resume() }], end: 1500),
            Scenario(name: "balloon off, hidden speech", agents: [options(hidden: true)], calls: [at(0) { try $0.speak("Hidden speech here"); try $0.think("thought") }],
                     end: 4000, balloon: false),
            Scenario(name: "encoded speech", agents: [options(speechAudio: { EncodedTestSink(.longer) })],
                     calls: [at(0) { try $0.play("Greet"); try $0.speak("Mama papa", audio: EncodedTestSink.mp3(1200)); try $0.wait(milliseconds: 100) },
                             at(700) { $0.pause() }, at(950) { $0.resume() }], end: 4000),
            Scenario(name: "deferred synthesis ready while queued and late", agents: [],
                     calls: [(0, { a, _ in try a[0].play("Greet"); try a[0].speak("Hello there world"); try a[0].speak("Again") }),
                             (100, { _, c in c.provider.complete(700) }), (1700, { _, c in c.provider.complete(400) })], end: 3500),
        ]
    }()

    struct Outcome {
        var sorted: [String]; var perAgent: [String]; var requests: [String]; var stops: [Double]; var ends: [Double]
        /// What a host presents (frame, mouth overlay, visibility, balloon) after the first advance at each stop time, and after the last
        /// advance and calls at that time.
        var first: [Double: String]
        var last: [Double: String]
    }

    static func run(_ scenario: Scenario, dueStepping: Bool) throws -> Outcome {
        let clock = ManualClock()
        let host = AgentHost(clock: clock)
        defer { host.dispose() }
        let context = Context()
        var agents = [CharacterAgent]()
        let bytes = extensionCharacter().build()
        if scenario.name.hasPrefix("deferred") {
            agents.append(try host.load(bytes: bytes, sourceName: "a0", options: options(speech: context.provider)(AgentOptions())))
        } else {
            for (i, make) in scenario.agents.enumerated() { agents.append(try host.load(bytes: bytes, sourceName: "a\(i)", options: make(AgentOptions()))) }
        }
        for agent in agents { agent.balloonEnabled = scenario.balloon }
        var events = [AgentEvent](), stops = [Double](), handles = [AgentRequest]()
        func track() {
            for agent in agents { for r in agent.queuedRequests + [agent.activeRequest].compactMap({ $0 }) where !handles.contains(where: { $0 === r }) { handles.append(r) } }
            for r in context.requests.values where !handles.contains(where: { $0 === r }) { handles.append(r) }
        }
        var first = [Double: String](), last = [Double: String]()
        // Position is left out: it is interpolated continuously during a movement (a host reads it whenever it renders).
        func sample() {
            let s = agents.map { a in
                let f = a.currentFrame, b = a.balloon
                return "\(f.animation)/\(f.frame) \(String(describing: f.mouth)) \(f.blank) \(f.visible) \(b.visible) \(b.revealedLength) \(b.complete) \(b.visibleLines)"
            }.joined(separator: " | ")
            if first[clock.nowMs] == nil { first[clock.nowMs] = s }
            last[clock.nowMs] = s
        }
        func step(_ t: Double) { clock.set(t); stops.append(t); events += host.advance(); track(); sample() }
        let calls = scenario.calls.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map { $0.element }
        var next = 0, guardCount = 0
        func runCalls(_ t: Double) throws {
            while next < calls.count && calls[next].at == t { try calls[next].run(agents, context); next += 1; track(); sample() }
        }
        step(0); try runCalls(0)
        while clock.nowMs < scenario.end || (dueStepping && host.nextDueTime() == clock.nowMs) {
            guardCount += 1
            if guardCount > 200_000 { Issue.record("stepping does not progress"); break }
            let now = clock.nowMs
            let target: Double
            if dueStepping {
                let due = host.nextDueTime()
                if let due, due < now { Issue.record("nextDueTime \(due) before the processed time \(now)") }
                let nextCall = next < calls.count ? calls[next].at : .infinity
                if due == now {
                    // Work that became due without time passing (asynchronous completion): advancing at the same time processes it.
                    step(now)
                    if let again = host.nextDueTime(), again <= now { Issue.record("the same due time \(again) after advancing to it") }
                    continue
                }
                target = min(due ?? .infinity, nextCall, scenario.end)
            } else { target = min((now).rounded(.down) + 1, scenario.end) }
            step(target); try runCalls(target)
        }
        let described = events.map { describe($0, agents) }
        let sorted = described.enumerated().sorted { (events[$0.offset].timeMs, $0.offset) < (events[$1.offset].timeMs, $1.offset) }.map { $0.element }
        func agentIndex(_ i: Int) -> Int { agents.firstIndex { $0.id == events[i].agentId } ?? -1 }
        let perAgent = described.enumerated().sorted { (agentIndex($0.offset), $0.offset) < (agentIndex($1.offset), $1.offset) }.map { $0.element }
        let requests = handles.map { r in
            "\(agents.firstIndex { $0 === r.agent } ?? -1)#\(r.id) \(r.kind) \(r.status) \(r.reason) \(r.failureCode) \(String(describing: r.startedAtMs)) \(String(describing: r.endedAtMs))"
        }.sorted()
        return Outcome(sorted: sorted, perAgent: perAgent, requests: requests, stops: stops, ends: handles.compactMap { $0.endedAtMs }, first: first, last: last)
    }

    @Test(arguments: scenarios.map(\.name))
    func steppingToTheNextDueTimeProducesTheEventsOfOneMillisecondSteps(_ name: String) throws {
        let scenario = Self.scenarios.first { $0.name == name }!
        let oracle = try Self.run(scenario, dueStepping: false)
        let due = try Self.run(scenario, dueStepping: true)
        #expect(oracle.sorted == due.sorted)
        #expect(oracle.perAgent == due.perAgent)
        #expect(oracle.requests == due.requests)
        // Never skip a time at which a request becomes terminal (inside a call, or at a time the clock stopped at).
        let stops = Set(due.stops + scenario.calls.map(\.at))
        for end in due.ends { #expect(stops.contains(end), "request ended at \(end), a time the due stepping skipped") }
        #expect(due.stops.count < oracle.stops.count || scenario.end < 5, "\(due.stops.count) due stops, \(oracle.stops.count) oracle stops")
        // Nothing a host presents changes between two due times: what the oracle presents after advancing to each millisecond equals
        // what the due run presents after its first advance at that time, or, between its stops, after everything it did at its latest
        // earlier stop.
        let dueStops = due.last.keys.sorted()
        var mismatches = 0
        for (t, expected) in oracle.first.sorted(by: { $0.key < $1.key }) {
            let presented: String?, stop: Double
            if let atT = due.first[t] { presented = atT; stop = t }
            else if let earlier = dueStops.last(where: { $0 < t }) { presented = due.last[earlier]; stop = earlier }
            else { continue }
            if presented != expected {
                mismatches += 1
                if mismatches <= 3 { Issue.record("at \(t) (due stop \(stop)): expected \(expected), presented \(presented ?? "nothing")") }
            }
        }
    }

    @Test func theNextDueTimeNamesEachKindOfScheduledWork() throws {
        let clock = ManualClock()
        let host = AgentHost(clock: clock)
        defer { host.dispose() }
        #expect(host.nextDueTime() == nil) // no agents
        let agent = try host.load(bytes: extensionCharacter().build(), sourceName: "a", options: Self.options()(AgentOptions()))
        agent.balloonEnabled = true
        #expect(host.nextDueTime() == nil) // nothing scheduled
        try agent.play("Chime") // 2 frames of 100 ms, a 200 ms clip on frame 0
        #expect(host.nextDueTime() == 0) // the call's events and sound cue: delivered by an advance
        host.advance(); #expect(host.nextDueTime() == 100)
        clock.set(100); host.advance(); #expect(host.nextDueTime() == 200)
        clock.set(200); host.advance(); #expect(host.nextDueTime() == nil)
        try agent.play("Beep") // 50 ms frame, 200 ms clip
        #expect(host.nextDueTime() == 200)
        host.advance(); #expect(host.nextDueTime() == 250)
        clock.set(250); host.advance(); #expect(host.nextDueTime() == 400) // the animation ended; completion waits for the clip
        clock.set(400); host.advance(); #expect(host.nextDueTime() == nil)
        try agent.wait(milliseconds: 400); host.advance(); #expect(host.nextDueTime() == 800) // a timed wait's end
        clock.set(800); host.advance()
        try agent.think("One two") // reading-time pacing: word 2 at 120 + 3 × 45 = 255 ms
        host.advance(); #expect(host.nextDueTime() == 1055.0)
        clock.set(1055); host.advance(); #expect(host.nextDueTime() == 2000.0) // the 1,200 ms minimum
        clock.set(2000); host.advance(); #expect(host.nextDueTime() == 3500.0) // the balloon's hide timer
        agent.idleEnabled = true // idle due 1,000 ms after enabling (these options)
        #expect(host.nextDueTime() == 3000)
        try agent.moveTo(x: 100, y: 0, speed: 0) // instant move: completes inside the call
        host.advance(); #expect(host.nextDueTime() == 3000)
        let move = try agent.moveTo(x: 200, y: 0, speed: 1000) // 100 ms with the held Moving animation (frames of 100 ms)
        host.advance(); #expect(host.nextDueTime() == 2100)
        var guardCount = 0
        while !move.isTerminal, let due = host.nextDueTime() {
            #expect(due > clock.nowMs); clock.set(due); host.advance(); guardCount += 1
            if guardCount > 20 { Issue.record("no progress"); break }
        }
        let end = try #require(move.endedAtMs)
        #expect(move.status == .completed && end == clock.nowMs)
        #expect(host.nextDueTime() == end + 1000) // idle: the first delay from the end of the last request
        let t = clock.nowMs
        agent.pause(); #expect(agent.nextDueTime() == t) // the paused event is undelivered
        host.advance(); #expect(host.nextDueTime() == nil); #expect(agent.nextDueTime() == nil)
        agent.resume(); host.advance(); #expect(agent.nextDueTime() == end + 1000)
        agent.dispose(); #expect(agent.nextDueTime() == nil)
    }

    @Test func asynchronousCompletionIsDueAtTheProcessedTime() throws {
        let clock = ManualClock()
        let host = AgentHost(clock: clock)
        defer { host.dispose() }
        let provider = DeferredProvider()
        var c = extensionCharacter(); c.states.removeAll { $0.0 == "Speaking" } // no Speaking animation
        let agent = try host.load(bytes: c.build(), sourceName: "a", options: Self.options(speech: provider)(AgentOptions()))
        let speak = try agent.speak("Hello there")
        #expect(speak.status == .running)
        host.advance(); #expect(host.nextDueTime() == nil) // waiting for the provider: outside logical time
        clock.set(300); host.advance(); #expect(host.nextDueTime() == nil)
        provider.complete(500)
        #expect(host.nextDueTime() == 300) // due now: advancing at the same time processes it
        host.advance()
        #expect(agent.speechState?.startedAtMs == 300)
        let due = try #require(host.nextDueTime())
        #expect(due > 300 && due <= 450) // a mouth change or the second word (at 450)
    }

    @Test func theQueryChangesNothing() throws {
        let rig = try ExtensionRig { $0.idle = IdleOptions(enabled: true, firstDelayMs: 1000, intervalMs: 500, playsBeforeNextLevel: 2); $0.seed = 7 }
        try rig.agent.play("Wave"); try rig.agent.speak("One two three")
        var a = [String](), b = [String]()
        let other = try ExtensionRig { $0.idle = IdleOptions(enabled: true, firstDelayMs: 1000, intervalMs: 500, playsBeforeNextLevel: 2); $0.seed = 7 }
        try other.agent.play("Wave"); try other.agent.speak("One two three")
        for t in stride(from: 0.0, through: 6000, by: 7) {
            for _ in 0..<3 { _ = rig.host.nextDueTime(); _ = rig.agent.nextDueTime() }
            rig.clock.set(t); other.clock.set(t)
            a += rig.host.advance().map { describe($0, [rig.agent]) }; b += other.host.advance().map { describe($0, [other.agent]) }
        }
        #expect(a == b && !a.isEmpty)
    }
}

/// Mouth cues at logical times (Runtime.md §15.3, §4.7); mirrors the .NET tests of the same names.
@Suite struct MouthCueTimingTests {
    /// Runs one speech to its end, stepping a manual clock either only to `nextDueTime()` or every whole millisecond; returns the mouth
    /// events and the sequence of presented mouths (consecutive repeats removed).
    func runMouth(start: Double, due: Bool, _ speak: (CharacterAgent) throws -> AgentRequest) throws -> (events: [(Double, MouthShape?)], shown: [MouthShape?]) {
        let clock = ManualClock(start: start)
        let host = AgentHost(clock: clock)
        var options = AgentOptions(); options.initialVisibility = .visible; options.idle = IdleOptions(enabled: false)
        let agent = try host.load(bytes: extensionCharacter().build(), sourceName: "ext", options: options)
        let request = try speak(agent)
        var events: [(Double, MouthShape?)] = [], shown: [MouthShape?] = []
        func step() {
            for e in agent.advance() { if case .mouth(_, let shape) = e.kind { events.append((e.timeMs, shape)) } }
            let mouth = agent.currentFrame.mouth
            if shown.isEmpty || shown.last! != mouth { shown.append(mouth) }
        }
        step()
        var i = 0
        while !request.isTerminal && i < 100_000 {
            if due { let next = try #require(agent.nextDueTime()); if next > clock.nowMs { clock.set(next) } } else { clock.set(clock.nowMs.rounded(.down) + 1) }
            step(); i += 1
        }
        #expect(request.isTerminal)
        return (events, shown)
    }
    // The synthetic character's Talk frame draws only one mouth shape, so the presented sequence is compared between the two steppings only.
    func same(_ a: [(Double, MouthShape?)], _ b: [(Double, MouthShape?)]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 } }

    @Test func estimatedMouthCuesTakeEffectAtStartPlusOffsetInDueAndMillisecondSteps() throws {
        // "Mama papa world" with a declared 1,300 ms (approximate lip-sync, Runtime.md §15.2) started at 100: (100 + c) − 100 rounds below c for
        // several fractional offsets c, which must not lose or delay a change.
        let cues = LipSync.approximate("Mama papa world", marks: [], durationMs: 1300)
        let speak: (CharacterAgent) throws -> AgentRequest = { try $0.speak("Mama papa world", audio: EncodedTestSink.mp3(1300)) }
        let byDue = try runMouth(start: 100, due: true, speak), byMs = try runMouth(start: 100, due: false, speak)
        #expect(same(byDue.events, cues.map { (100 + $0.timeMs, $0.shape) }))
        #expect(same(byMs.events, byDue.events))
        #expect(byMs.shown == byDue.shown)
    }
    @Test func recordedWholeMillisecondCuesAfterAFractionalStartAreNotLost() throws {
        // Started at 1,000.7 ms: (1000.7 + 1999) − 1000.7 < 1999 in binary64.
        let mouth = [VisemeCue(timeMs: 0, shape: .wide2), VisemeCue(timeMs: 1999, shape: .medium), VisemeCue(timeMs: 2500, shape: nil)]
        let start: Double = 1000.7, cue: Double = 1999
        let elapsed = (start + cue) - start
        #expect(elapsed < cue)
        let speak: (CharacterAgent) throws -> AgentRequest = { try $0.speak(SpeechContent(text: "Hello world", audio: nil, durationMs: 3000, mouth: mouth)) }
        let byDue = try runMouth(start: 1000.7, due: true, speak), byMs = try runMouth(start: 1000.7, due: false, speak)
        #expect(same(byDue.events, [(1000.7, .wide2), (1000.7 + 1999, .medium), (1000.7 + 2500, nil)]))
        #expect(same(byMs.events, byDue.events))
        #expect(byMs.shown == byDue.shown)
    }
}

/// A speech output for encoded audio with scripted platform behavior (R3 tests): it records what the runtime sends.
final class EncodedTestSink: EncodedAudioSink, @unchecked Sendable {
    enum Behavior { case plays, cannotDecode, decoderError, playbackError, shorter, longer, failsLater }
    let behavior: Behavior
    var log: [String] = []
    var later: (@Sendable (String) -> Void)?
    init(_ behavior: Behavior) { self.behavior = behavior }
    static func mp3(_ durationMs: Int) -> EncodedAudio { try! EncodedAudio(data: fakeMp3, mediaType: EncodedAudio.mpeg, durationMs: durationMs) }
    /// Two MPEG-2 Layer III frames (16 kHz, 8 kbit/s, mono) of silence.
    static let fakeMp3: [UInt8] = { let f = [0xFF, 0xF3, 0x18, 0xC4] + [UInt8](repeating: 0, count: 32); return f + f }()
    func play(_ clip: WaveAudio, offsetMs: Double) { log.append("play wave \(offsetMs)") }
    func playEncoded(_ audio: EncodedAudio, offsetMs: Double, problem: @escaping @Sendable (String) -> Void) {
        log.append("play \(audio.mediaType) \(audio.durationMs) \(offsetMs)")
        switch behavior {
        case .cannotDecode: problem("no decoder for " + audio.mediaType)
        case .decoderError: problem("decoder error")
        case .playbackError: problem("output device lost"); problem("a second report of the same failure")
        case .failsLater: later = problem
        case .plays, .shorter, .longer: break
        }
    }
    func stop() { log.append("stop") }
    func close() {}
}

/// A plain speech output (no encoded audio).
final class PlainSink: AudioSink {
    func play(_ clip: WaveAudio, offsetMs: Double) {}
    func stop() {}
    func close() {}
}

/// Extension R3: recorded speech from encoded audio with a declared duration (Runtime.md §16.5; CharacterPack.md §8.1).
@Suite struct EncodedSpeechTests {
    enum Output { case none, plain, encoded(EncodedTestSink.Behavior) }
    struct Run { var logical: [String]; var all: [AgentEvent]; var sink: EncodedTestSink?; var speak: AgentRequest }

    /// Talk (a mouth frame, 500 ms), then the encoded speech (declared 1,300 ms) and a timed wait, stepped by `step`.
    static func scenario(_ output: Output, pause: Bool = false, cancel: Bool = false, step: Double = 10) throws -> Run {
        var sink: EncodedTestSink?
        let rig = try ExtensionRig { o in
            switch output {
            case .none: break
            case .plain: o.speechAudio = { PlainSink() }
            case .encoded(let b): let s = EncodedTestSink(b); sink = s; o.speechAudio = { s }
            }
        }
        rig.agent.balloonEnabled = true
        try rig.agent.play("Talk")
        let speak = try rig.agent.speak("Mama papa world", audio: EncodedTestSink.mp3(1300))
        try rig.agent.wait(milliseconds: 200)
        var events = rig.host.advance()
        while rig.clock.nowMs < 3500 {
            rig.clock.advance(step); events += rig.host.advance()
            let now = rig.clock.nowMs
            if pause && now == 700 { rig.agent.pause() }
            if pause && now == 1100 { rig.agent.resume() }
            if now == 600 { sink?.later?("decoding failed later") }
            if cancel && now == 1000 { speak.cancel() }
        }
        rig.host.dispose()
        let logical = events.filter { if case .runtimeError("speech-audio", _) = $0.kind { return false }; return true }.map { describe($0, [rig.agent]) }
        return Run(logical: logical, all: events, sink: sink, speak: speak)
    }
    static func errors(_ events: [AgentEvent]) -> [(Double, String)] {
        events.compactMap { if case .runtimeError(let source, let message) = $0.kind { return source == "speech-audio" ? ($0.timeMs, message) : nil }; return nil }
    }

    @Test func theDeclaredDurationTimesTheSpeech() throws {
        let run = try Self.scenario(.encoded(.plays))
        var started: (Double, Double, LipSyncSource)?, words = 0, mouths = 0, balloonDone = false, waitDone: Double?
        for e in run.all {
            switch e.kind {
            case .speechStarted(_, _, _, let lip, let d, _): started = (e.timeMs, d, lip)
            case .speechWord: words += 1
            case .mouth(_, let shape?): _ = shape; mouths += 1
            case .balloon(let b): if b.complete && b.revealedLength == 15 && e.timeMs == 1800 { balloonDone = true }
            case .requestCompleted(_, .wait, _): waitDone = e.timeMs
            default: break
            }
        }
        #expect(started?.0 == 500 && started?.1 == 1300 && started?.2 == .approximate)
        #expect(run.speak.endedAtMs == 1800 && run.speak.speechHasAudio && run.speak.speechDurationMs == 1300)
        #expect(words == 0) // recorded speech without word marks
        #expect(balloonDone && mouths > 0)
        #expect(Self.errors(run.all).isEmpty)
        // Sent at the start (offset 0), stopped at the end so that longer decoded audio is cut there (the last stop: disposal).
        #expect(run.sink?.log == ["stop", "play audio/mpeg 1300 0.0", "stop", "stop"])
        #expect(waitDone == 2000)
    }

    @Test(arguments: [Output.encoded(.cannotDecode), .encoded(.decoderError), .encoded(.playbackError), .encoded(.shorter), .encoded(.longer),
                      .encoded(.failsLater), .plain, .none])
    func aPlatformProblemNeverChangesLogicalBehavior(_ output: Output) throws {
        for (pause, cancel) in [(false, false), (true, false), (false, true), (true, true)] {
            let reference = try Self.scenario(.encoded(.plays), pause: pause, cancel: cancel)
            let actual = try Self.scenario(output, pause: pause, cancel: cancel)
            #expect(reference.logical == actual.logical)
            var fails = true
            if case .encoded(let b) = output, b == .shorter || b == .longer { fails = false }
            #expect(Self.errors(actual.all).count == (fails ? 1 : 0)) // at most one per speech, also across pause and resume
        }
    }

    @Test func problemsDuringThePlayCallAreAtTheSpeechStartLaterOnesAtTheProcessedTime() throws {
        #expect(Self.errors(try Self.scenario(.encoded(.decoderError)).all).map(\.0) == [500])
        #expect(Self.errors(try Self.scenario(.encoded(.failsLater)).all).map(\.0) == [600])
        let none = Self.errors(try Self.scenario(.none).all)
        #expect(none.count == 1 && none[0].1.contains("no speech audio output"))
        let plain = Self.errors(try Self.scenario(.plain).all)
        #expect(plain.count == 1 && plain[0].1.contains("cannot play encoded audio/mpeg"))
    }

    @Test func aProblemReportedAfterTheSpeechEndedIsIgnored() throws {
        var sink: EncodedTestSink?
        let rig = try ExtensionRig { o in let s = EncodedTestSink(.failsLater); sink = s; o.speechAudio = { s } }
        try rig.agent.speak("Mama", audio: EncodedTestSink.mp3(300))
        let events = rig.run(2000)
        sink?.later?("too late")
        #expect(Self.errors(events + rig.run(10)).isEmpty)
        #expect(rig.agent.nextDueTime() == nil)
    }

    @Test func pauseStopsTheAudioAndResumeRestartsItAtTheLogicalOffset() throws {
        let paused = try Self.scenario(.encoded(.plays), pause: true)
        #expect(paused.sink?.log == ["stop", "play audio/mpeg 1300 0.0", "stop", "stop", "play audio/mpeg 1300 200.0", "stop", "stop"])
        #expect(paused.speak.endedAtMs == 2200)
        let cancelled = try Self.scenario(.encoded(.plays), cancel: true)
        #expect(cancelled.sink?.log == ["stop", "play audio/mpeg 1300 0.0", "stop", "stop"])
        #expect(cancelled.speak.reason == .cancelledByCaller && cancelled.speak.endedAtMs == 1000)
    }

    @Test func aLateStartSkipsTheAudioWithOneErrorAndKeepsTheLogicalTimes() throws {
        let fine = try Self.scenario(.encoded(.plays), step: 10)
        let coarse = try Self.scenario(.encoded(.plays), step: 3500)
        #expect(fine.logical.filter { !$0.contains("balloon(") } == coarse.logical.filter { !$0.contains("balloon(") })
        let errors = Self.errors(coarse.all)
        #expect(errors.count == 1 && errors.first?.0 == 500)
        #expect(coarse.sink?.log.contains { $0.hasPrefix("play") } == false)
        let late = try Self.scenario(.encoded(.plays), step: 700) // advanced at 700: 200 ms into the speech
        #expect(late.sink?.log.contains("play audio/mpeg 1300 200.0") == true)
        #expect(Self.errors(late.all).isEmpty)
    }

    @Test func encodedAudioValidatesItsArgumentsAndCopiesTheBytes() throws {
        var bytes: [UInt8] = [1, 2, 3]
        let audio = try EncodedAudio(data: bytes, mediaType: "AUDIO/MPEG", durationMs: 0)
        bytes[0] = 9
        #expect(audio.data[0] == 1 && audio.mediaType == "audio/mpeg" && audio.length == 3)
        #expect(throws: InvalidArgumentError.self) { try EncodedAudio(data: bytes, mediaType: "audio/wav", durationMs: 100) }
        #expect(throws: InvalidArgumentError.self) { try EncodedAudio(data: bytes, mediaType: "audio/mpeg ", durationMs: 100) }
        #expect(throws: InvalidArgumentError.self) { try EncodedAudio(data: bytes, mediaType: EncodedAudio.mpeg, durationMs: -1) }
        #expect(throws: InvalidArgumentError.self) { try EncodedAudio(data: bytes, mediaType: EncodedAudio.mpeg, durationMs: 600_001) }
        let rig = try ExtensionRig { o in o.speechAudio = { EncodedTestSink(.plays) } }
        #expect(throws: InvalidArgumentError.self) { try rig.agent.speak(String(repeating: "a", count: 4097), audio: audio) }
        let zero = try rig.agent.speak("x", audio: audio)
        let events = rig.run(1000)
        #expect(zero.status == .completed && zero.speechDurationMs == 0) // a declared duration of 0
        let starts = events.filter { if case .speechStarted = $0.kind { return true }; return false }.map(\.timeMs)
        let ends = events.filter { if case .speechEnded = $0.kind { return true }; return false }.map(\.timeMs)
        #expect(starts.count == 1 && starts == ends)
        #expect(Self.errors(events).isEmpty) // nothing sent, nothing reported
    }

    @Test func aWaveResourceIsRecordedSpeechTimedByItsPortableDecode() throws {
        let rig = try ExtensionRig { o in o.speechAudio = { PlainSink() } }
        let wave = try WaveAudio.read(SyntheticAcs.pcm16(ms: 700))
        let speak = try rig.agent.speak(SpeechContent(text: "Mama papa", audio: wave))
        rig.run(1000)
        #expect(speak.speechDurationMs == 700)
    }
}

extension EncodedSpeechTests.Output: CustomTestStringConvertible {
    var testDescription: String {
        switch self { case .none: return "no output"; case .plain: return "plain output"; case .encoded(let b): return "\(b)" }
    }
}
