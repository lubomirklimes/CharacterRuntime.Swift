// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeCore
import CharacterRuntimeTestSupport

/// A host with one synthetic agent on a manual clock.
struct Rig {
    let clock = ManualClock()
    let host: AgentHost
    let agent: CharacterAgent
    init(_ acs: SyntheticAcs = .runtime(), configure: (inout AgentOptions) -> Void = { _ in }) throws {
        host = AgentHost(clock: clock)
        var options = AgentOptions()
        options.initialVisibility = .visible
        options.idle = IdleOptions(enabled: false)
        configure(&options)
        agent = try host.load(bytes: acs.build(), sourceName: "synthetic", options: options)
    }
    /// Advances in 10 ms steps until `ms` passed; returns every event.
    @discardableResult func run(_ ms: Double, step: Double = 10) -> [AgentEvent] {
        var events = host.advance()
        var remaining = ms
        while remaining > 0 { let d = min(step, remaining); clock.advance(d); remaining -= d; events += host.advance() }
        return events
    }
}

func kinds(_ events: [AgentEvent]) -> [String] {
    events.map { e in
        switch e.kind {
        case .requestQueued(let r, _, _): return "queued#\(r)"
        case .requestStarted(let r, _, _, _): return "started#\(r)"
        case .requestCompleted(let r, _, _): return "completed#\(r)"
        case .requestCancelled(let r, _, _, let reason): return "cancelled#\(r):\(reason.rawValue)"
        case .requestFailed(let r, _, _, _, let code): return "failed#\(r):\(code)"
        case .frame(_, let a, let f, _, _): return "frame\(a)/\(f)"
        default: return "other"
        }
    }.filter { $0 != "other" }
}

@Suite struct RandomTests {
    struct Vectors: Decodable {
        struct Seed: Decodable { let seed: String; let state: [UInt32]; let nextUInt32: [UInt32]; let nextPercent: [Int]; let nextInt: [[Int]] }
        struct Random: Decodable { let splitmix64FromZero: [String]; let seeds: [Seed] }
        let random: Random
    }
    @Test func matchesSharedVectors() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("conformance/vectors/RandomVectors.json"))
        let v = try JSONDecoder().decode(Vectors.self, from: data).random
        var state: UInt64 = 0
        for expected in v.splitmix64FromZero { #expect(String(AgentRandom.splitMix64(&state)) == expected) }
        for s in v.seeds {
            let seed = Int64(s.seed) ?? Int64(bitPattern: UInt64(s.seed)!)
            let g = AgentRandom(seed: seed)
            #expect([g.state.0, g.state.1, g.state.2, g.state.3] == s.state)
            #expect((0..<8).map { _ in g.nextUInt32() } == s.nextUInt32)
            let p = AgentRandom(seed: seed)
            #expect((0..<16).map { _ in p.nextPercent() } == s.nextPercent)
            let n = AgentRandom(seed: seed)
            for pair in s.nextInt { #expect(n.nextInt(pair[0]) == pair[1]) }
        }
    }
    @Test func branchSelectionWalksCumulatively() {
        let branches = [WeightedBranch(target: 5, percent: 30), WeightedBranch(target: 7, percent: 0), WeightedBranch(target: 9, percent: 20)]
        #expect(BranchSelection.target(branches, 0) == 5)
        #expect(BranchSelection.target(branches, 29) == 5)
        #expect(BranchSelection.target(branches, 30) == 9) // a 0 % record is never chosen
        #expect(BranchSelection.target(branches, 50) == nil)
        #expect(BranchSelection.next(branches, 0, frame: 2, frameCount: 4) == 3) // target outside the animation: sequential
    }
}

@Suite struct RequestLifecycleTests {
    @Test func playCompletesAfterItsFrames() async throws {
        let rig = try Rig()
        let r = try rig.agent.play("greet")
        let events = rig.run(400)
        #expect(kinds(events) == ["queued#1", "started#1", "frame0/0", "frame0/1", "frame0/2", "completed#1"])
        #expect(r.status == .completed && r.endedAtMs == 300)
        let result = await r.result()
        #expect(result.isCompleted && result.startedAtMs == 0)
        #expect(rig.agent.currentFrame.animation == 0 && rig.agent.currentFrame.frame == 2) // the last frame stays presented
    }
    @Test func requestsRunInFifoOrder() throws {
        let rig = try Rig()
        let a = try rig.agent.play("Greet"), b = try rig.agent.play("Greet")
        rig.run(700)
        #expect(a.endedAtMs == 300 && b.startedAtMs == 300 && b.endedAtMs == 600)
    }
    @Test func unknownAnimationFailsAtSubmission() throws {
        let rig = try Rig()
        let r = try rig.agent.play("Nope")
        #expect(r.status == .failed && r.failureCode == "unknown-animation" && r.startedAtMs == nil)
        #expect(kinds(rig.run(0)) == ["failed#1:unknown-animation"])
    }
    @Test func cancelQueuedAndRunning() throws {
        let rig = try Rig()
        let a = try rig.agent.play("Greet"), b = try rig.agent.play("Greet")
        rig.run(50)
        #expect(b.cancel())
        #expect(b.status == .cancelled && b.reason == .cancelledByCaller)
        #expect(!b.cancel()) // repeated cancellation is a no-op
        #expect(a.cancel())
        #expect(a.status == .cancelled && a.endedAtMs == 50)
        #expect(rig.agent.currentFrame.frame == 0) // the frame it showed stays
    }
    @Test func interruptCancelsTheQueue() throws {
        let rig = try Rig()
        let a = try rig.agent.play("Greet"), b = try rig.agent.play("Greet")
        rig.run(150)
        let c = try rig.agent.play("Wave", interrupt: true)
        rig.run(1000)
        #expect(a.reason == .interrupted && b.reason == .interrupted && b.startedAtMs == nil)
        #expect(c.status == .completed)
    }
    @Test func stopAllKeepsVisibilityTransitionsByDefault() throws {
        let rig = try Rig { $0.initialVisibility = .hidden }
        let show = try rig.agent.show()
        let play = try rig.agent.play("Greet")
        #expect(rig.agent.stopAll() == 1)
        rig.run(500)
        #expect(show.status == .completed && play.status == .cancelled && play.reason == .stopped)
        #expect(rig.agent.visibility == .visible)
    }
    @Test func waitAcrossAgents() throws {
        let rig = try Rig()
        let other = try rig.host.load(bytes: SyntheticAcs.runtime().build(), sourceName: "b",
                                      options: { var o = AgentOptions(); o.initialVisibility = .visible; o.idle = IdleOptions(enabled: false); return o }())
        let a = try rig.agent.play("Greet")
        let w = try other.wait(for: a)
        let after = try other.play("Greet")
        rig.run(800)
        #expect(a.endedAtMs == 300)
        #expect(w.status == .completed && w.endedAtMs == 300)
        #expect(after.startedAtMs == 300 && after.endedAtMs == 600)
    }
    @Test func pauseAndResumeShiftTiming() throws {
        let rig = try Rig()
        let r = try rig.agent.play("Greet")
        rig.run(100)
        rig.agent.pause()
        rig.run(1000)
        #expect(r.status == .running)
        rig.agent.resume()
        rig.run(500)
        #expect(r.endedAtMs == 1300)
    }
    @Test func resetCancelsImmediately() throws {
        let rig = try Rig()
        let r = try rig.agent.play("Greet")
        rig.run(100)
        rig.agent.reset()
        #expect(r.status == .cancelled && r.reason == .cancelledByCaller)
        #expect(rig.agent.currentFrame.animation == -1)
    }
    @Test func disposedAgentRefusesRequests() throws {
        let rig = try Rig()
        let r = try rig.agent.play("Greet")
        rig.host.unload(rig.agent)
        #expect(r.status == .cancelled && r.reason == .disposed)
        #expect(throws: AgentDisposedError.self) { try rig.agent.play("Greet") }
    }
    @Test func textLengthIsChecked() throws {
        let rig = try Rig()
        #expect(throws: InvalidArgumentError.self) { try rig.agent.think(String(repeating: "x", count: 5000)) }
    }
}

@Suite struct BranchingAndExitTests {
    @Test func scriptedBranchSamplesChooseThePath() throws {
        final class Fixed: RandomSource {
            var samples: [Int]; init(_ s: [Int]) { samples = s }
            func nextPercent() -> Int { samples.removeFirst() }
            func nextInt(_ bound: Int) -> Int { percentRejection(bound) }
        }
        let taken = try Rig { $0.random = Fixed([10]) }   // 10 < 50: jump to frame 2
        let r1 = try taken.agent.play("Wave"); let e1 = taken.run(500)
        #expect(kinds(e1).filter { $0.hasPrefix("frame") } == ["frame1/0", "frame1/2"] && r1.endedAtMs == 200)
        let skipped = try Rig { $0.random = Fixed([90]) } // 90 ≥ 50: sequential
        let r2 = try skipped.agent.play("Wave"); let e2 = skipped.run(500)
        #expect(kinds(e2).filter { $0.hasPrefix("frame") } == ["frame1/0", "frame1/1", "frame1/2"] && r2.endedAtMs == 300)
    }
    @Test func seededRunsAreDeterministic() throws {
        func trace(_ seed: Int64) throws -> [String] {
            let rig = try Rig { $0.seed = seed }
            for _ in 0..<10 { try rig.agent.play("Wave") }
            return kinds(rig.run(4000))
        }
        #expect(try trace(42) == trace(42))
    }
    @Test func interruptLeavesThroughTheExitBranch() throws {
        let rig = try Rig()
        let move = try rig.agent.play("Move") // frame 0 exits to frame 1
        rig.run(5)
        _ = try rig.agent.play("Greet", interrupt: true)
        let events = rig.run(500)
        #expect(move.reason == .interrupted)
        let causes = events.compactMap { e -> String? in if case .animationStarted(_, _, _, _, let cause) = e.kind { return cause }; return nil }
        #expect(causes == ["interrupt-exit", "animation"])
    }

    /// A scripted percent source that repeats its samples.
    final class Repeating: RandomSource {
        let samples: [Int]; var next = 0
        init(_ s: [Int]) { samples = s }
        func nextPercent() -> Int { defer { next += 1 }; return samples[next % samples.count] }
        func nextInt(_ bound: Int) -> Int { percentRejection(bound) }
    }
    static func frame(_ ms: Int, _ exit: Int, _ branches: [WeightedBranch] = []) -> BranchFrame { BranchFrame(durationMs: ms, exitFrame: exit, branches: branches) }
    /// Updates from `from` to `to` in steps of `step` ms, or (step 0) only at the next due times.
    static func drive(_ s: AnimationScheduler, from: Double, to: Double, step: Double) -> [AnimationEvent] {
        var events = s.drainEvents(); var t = from; var i = 0
        while t < to && i < 100_000 {
            t = min(to, step > 0 ? t + step : max(t, s.nextDue() ?? to)); i += 1
            s.update(t); events += s.drainEvents()
        }
        return events
    }

    // CR (Runtime.md §2, §6): the exit-cycle error is the refused transition, at the end of the frame being left, however the host ticks fall.
    @Test func theExitCycleErrorIsAtTheEndOfTheFrameBeingLeftForEveryHostTick() throws {
        let cases: [(Bool, Double)] = [(false, 0), (false, 1), (false, 5), (false, 10), (false, 20), (false, 3000),
                              (true, 0), (true, 1), (true, 10), (true, 2560), (true, 2570), (true, 3000)]
        for (limit, step) in cases {
            // limit: a branch loop on frame 1 (a draw every time) ends after 256 exit transitions; otherwise the cycle 1 → 2 → 1 ends at once.
            let frames = limit ? [Self.frame(1000, 1), Self.frame(10, -2, [WeightedBranch(target: 1, percent: 100)]), Self.frame(10, -1)]
                : [Self.frame(1000, 1), Self.frame(10, 2), Self.frame(10, 1)]
            let s = try AnimationScheduler([PlaybackAnimation(name: "A", returnType: 2, returnName: "", frames: frames),
                                            PlaybackAnimation(name: "B", returnType: 2, returnName: "", frames: [Self.frame(100, -1)])], random: Repeating([0]))
            let a = s.request("A", 0); s.update(50); #expect(s.cancel(a, 50))
            let b = s.request("B", 50)
            let events = Self.drive(s, from: 50, to: 3000, step: step)
            let end: Double = limit ? 50 + 257 * 10 : 70
            #expect(events.filter { $0.kind == "exit-cycle" }.map(\.timeMs) == [end], "limit \(limit), step \(step)")
            #expect(events.filter { $0.kind == "frame" && $0.animationIndex == 1 }.map(\.timeMs) == [end], "limit \(limit), step \(step)")
            #expect(s.find(b)?.status == .completed && s.find(b)?.endedAtMs == end + 100, "limit \(limit), step \(step)")
        }
    }

    // CR (Runtime.md §2, §4.2): an invalid random sample fails the request at the end of the frame whose branch draw it is.
    @Test func anInvalidRandomSampleFailsTheRequestAtTheEndOfTheFrameBeingLeft() throws {
        for step: Double in [0, 1, 5, 10, 20, 100] {
            let s = try AnimationScheduler([PlaybackAnimation(name: "A", returnType: 2, returnName: "",
                frames: [Self.frame(10, -1), Self.frame(10, -1, [WeightedBranch(target: 0, percent: 50)])])], random: Repeating([100]))
            let a = s.request("A", 0)
            _ = Self.drive(s, from: 0, to: 100, step: step)
            let r = s.find(a)
            #expect(r?.status == .failed && r?.failureCode == RequestFailureCodes.randomSample && r?.endedAtMs == 20, "step \(step)")
        }
    }
}

@Suite struct ServiceTests {
    @Test func showAndHidePlayTheirStates() throws {
        let rig = try Rig { $0.initialVisibility = .hidden }
        let show = try rig.agent.show()
        #expect(rig.agent.visibility == .showing)
        rig.run(300)
        #expect(show.endedAtMs == 200 && rig.agent.visibility == .visible)
        let hide = try rig.agent.hide(fast: true)
        rig.run(10)
        #expect(hide.status == .completed && rig.agent.visibility == .hidden && !rig.agent.currentFrame.hasImage)
    }
    @Test func idleStartsAfterTheFirstDelay() throws {
        let rig = try Rig { $0.idle = IdleOptions(enabled: true, firstDelayMs: 100, intervalMs: 100, playsBeforeNextLevel: 10) }
        let events = rig.run(450)
        let idle = events.filter { if case .requestQueued(_, let k, _) = $0.kind { return k == .idle }; return false }
        #expect(idle.first?.timeMs == 100)
        #expect(rig.agent.idleLevel == 1)
    }
    @Test func idleCountsFromTheAgentsCreationNotFromTimeZero() throws {
        // An agent created visible at 10,000 ms that never had a request: the first idle is due 4,000 ms after its creation (the processed
        // time before the first advance, Runtime.md §4.7), never at a time before it existed (Runtime.md §2, §12).
        func idleStarts(_ events: [AgentEvent]) -> [Double] {
            events.compactMap { if case .requestStarted(_, .idle, _, _) = $0.kind { return $0.timeMs }; return nil }
        }
        let clock = ManualClock(start: 10_000)
        let host = AgentHost(clock: clock)
        var options = AgentOptions(); options.initialVisibility = .visible
        let late = try host.load(bytes: SyntheticAcs.runtime().build(), sourceName: "synthetic", options: options)
        #expect(late.nextDueTime() == 14_000)
        var events = host.advance()
        while clock.nowMs < 15_000 { clock.advance(10); events += host.advance() }
        #expect(idleStarts(events) == [14_000])
        #expect(events.allSatisfy { $0.timeMs >= 10_000 })
        // Created at 1,000 ms and paused for 2,000 ms before its first request: 1,000 + 4,000 + 2,000.
        let early = ManualClock(start: 1000)
        let other = AgentHost(clock: early)
        let paused = try other.load(bytes: SyntheticAcs.runtime().build(), sourceName: "synthetic", options: options)
        func run(_ ms: Double) -> [AgentEvent] {
            var all = other.advance(); let end = early.nowMs + ms
            while early.nowMs < end { early.advance(10); all += other.advance() }
            return all
        }
        _ = run(500)
        paused.pause()
        _ = run(2000)
        paused.resume()
        #expect(idleStarts(run(4000)).first == 7000)
    }
    @Test func movementInterpolatesAndEndsAtTheTarget() throws {
        let rig = try Rig()
        let move = try rig.agent.moveTo(x: 100, y: 0, speed: 1000)
        rig.run(50)
        #expect(abs(rig.agent.position.x - 50) < 1e-9)
        rig.run(200)
        #expect(move.status == .completed && rig.agent.position == AgentPoint(x: 100, y: 0))
        let instant = try rig.agent.moveTo(x: 5, y: 5, speed: 0)
        rig.run(10)
        #expect(instant.endedAtMs == instant.startedAtMs && rig.agent.position == AgentPoint(x: 5, y: 5))
    }
    @Test func gestureChoosesTheCharacterRelativeState() throws {
        let rig = try Rig()
        let g = try rig.agent.gestureAt(x: 500, y: 2) // to the screen's right of the centre: "Left"
        rig.run(500)
        #expect(g.status == .completed)
        let wave = rig.agent.character.animations.firstIndex { $0.name == "Wave" }!
        #expect(rig.agent.currentFrame.animation == wave)
    }
    @Test func thinkIsPacedByReadingTime() throws {
        let rig = try Rig()
        rig.agent.balloonEnabled = true
        let t = try rig.agent.think("Hello world")
        var events = rig.run(2000)
        #expect(rig.agent.balloon.visible && rig.agent.balloon.complete) // shown until 1.5 s after completion
        events += rig.run(1000)
        #expect(t.endedAtMs == 1200) // 2 × (120 + 5 × 45) = 690 → minimum 1200
        let words = events.compactMap { e -> Double? in if case .speechWord = e.kind { return e.timeMs }; return nil }
        #expect(words == [0, 345])
        #expect(rig.agent.balloon.visible == false) // auto-hide after 1.5 s
    }
    @Test func speakWithoutProviderUsesApproximateLipSync() throws {
        let rig = try Rig()
        let s = try rig.agent.speak("Mama papa")
        let events = rig.run(2000)
        #expect(s.status == .completed && !s.speechHasAudio)
        let lip = events.compactMap { e -> LipSyncSource? in if case .speechStarted(_, _, _, let l, _, _) = e.kind { return l }; return nil }
        #expect(lip == [.approximate])
        #expect(events.contains { if case .runtimeError(let source, _) = $0.kind { return source == "speech-audio" }; return false })
    }
    @Test func deferredSynthesisHoldsTheRequest() throws {
        final class Slow: SpeechProvider {
            let pending = SpeechSynthesis()
            var name: String { "slow" }
            func voices() -> [SpeechVoice] { [SpeechVoice(id: "v", name: "V", language: "en-US", gender: .female, provider: "slow")] }
            func synthesize(_ request: SpeechSynthesisRequest) -> SpeechSynthesis { pending }
        }
        let provider = Slow()
        let rig = try Rig { $0.speech = provider; $0.speechOptions = SpeechOptions(enabled: true); $0.speechAudio = { NullAudioSink() } }
        let s = try rig.agent.speak("Hi there")
        rig.run(500)
        #expect(s.status == .running && s.speechProgress == .synthesizing)
        provider.pending.complete(SpeechAudio(audio: nil, durationMs: 300, words: [SpeechWordMark(offsetMs: 0, textStart: 0, textLength: 2)]))
        rig.run(500)
        #expect(s.status == .completed && s.endedAtMs == 800)
    }
    @Test func balloonWrapsByTextElements() {
        #expect(BalloonLayout.wrap("one two three", charsPerLine: 7).map(\.text) == ["one two", "three"])
        #expect(BalloonLayout.wrap("Žluťoučký kůň", charsPerLine: 9).map(\.text) == ["Žluťoučký", "kůň"])
        #expect(BalloonLayout.wrap("abcdefghij", charsPerLine: 4).map(\.text) == ["abcd", "efgh", "ij"])
        #expect(BalloonLayout.wrap("a\r\nb", charsPerLine: 4).map(\.start) == [0, 2])
    }
    @Test func lipSyncMapsPhonemesAndLetters() {
        #expect(LipSync.visemeOfPhoneme("p") == 21 && LipSync.visemeOfPhoneme("aɪ") == 11 && LipSync.visemeOfPhoneme("ˈɑː") == 2)
        #expect(LipSync.letterClass(UInt16(("Á" as Unicode.Scalar).value)) == 2)
        #expect(LipSync.letterClass(0x2C) == 0)
        let cues = LipSync.bound([VisemeCue(timeMs: 10, shape: .wide1), VisemeCue(timeMs: 0, shape: .closed), VisemeCue(timeMs: 20, shape: .wide1)], 100)
        #expect(cues.map(\.timeMs) == [0, 10, 100] && cues.last?.shape == nil)
    }
    @Test func voiceSelectionPrefersLanguageAndGender() {
        let voices = [SpeechVoice(id: "a", name: "A", language: "en-US", gender: .female, provider: "p"),
                      SpeechVoice(id: "b", name: "B", language: "cs-CZ", gender: .male, provider: "p")]
        let legacy = TtsMetadata(engine: .empty, mode: .empty, speed: -1, pitch: -1, voice: TtsVoice(language: 0x0405, languageText: "", gender: 2, age: 0, style: ""))
        #expect(SpeechVoiceSelector.select(voices, legacy: legacy, explicitVoiceId: nil).voice?.id == "b")
        #expect(SpeechVoiceSelector.select(voices, legacy: legacy, explicitVoiceId: "A").voice?.id == "a")
        #expect(SpeechVoiceSelector.select([], legacy: nil, explicitVoiceId: nil).voice == nil)
    }
    @Test func soundEffectsExtendCompletion() throws {
        let rig = try Rig()
        let beep = try rig.agent.play("Beep") // a 50 ms frame with a 200 ms sound
        rig.run(400)
        #expect(beep.endedAtMs == 200)
        rig.agent.soundEffects = false
        let silent = try rig.agent.play("Beep")
        rig.run(400)
        #expect(silent.endedAtMs! - silent.startedAtMs! == 50)
    }
}

@Suite struct ResourceTests {
    @Test func cachesAreBoundedAndReleased() throws {
        var budget = ResourceBudget(); budget.frameCacheBytes = 64 * 2 // two 4×4 RGBA frames
        let source = try CharacterFile.open(SyntheticAcs.runtime().build(), sourceName: "t")
        let resources = CharacterResources(source: source, budget: budget)
        for a in 0..<source.character.animations.count { for f in 0..<source.character.animations[a].frames.count { _ = try resources.composeFrame(a, f) } }
        let s = resources.statistics
        #expect(s.frames.bytes <= 128 && s.frames.evictions > 0)
        let again = try resources.composeFrame(0, 0)
        #expect(again.width == 4)
        resources.close()
        #expect(resources.statistics.frames.entries == 0 && resources.statistics.images.entries == 0)
    }
    @Test func identicalLayerSetsShareOneFrame() throws {
        let source = try CharacterFile.open(SyntheticAcs.runtime().build(), sourceName: "t")
        let resources = CharacterResources(source: source)
        let a = try resources.composeFrame(0, 0), b = try resources.composeFrame(1, 0) // both: image 0 at (0, 0)
        #expect(a === b)
        #expect(resources.statistics.compositions == 1)
    }
    @Test func mouthFramesAreComposed() throws {
        let rig = try Rig()
        let talk = rig.agent.character.animations.firstIndex { $0.name == "Talk" }!
        let bitmap = try rig.agent.resources.composeMouthFrame(talk, 0, .wide1)
        #expect(bitmap.pixels[((2 * 4 + 1) * 4)..<((2 * 4 + 1) * 4 + 4)].elementsEqual([0, 0, 0xFF, 255])) // overlay image 2 (blue) at (1, 2)
        #expect(throws: UnsupportedError.self) { try rig.agent.resources.composeMouthFrame(talk, 0, .narrow) }
    }
}
