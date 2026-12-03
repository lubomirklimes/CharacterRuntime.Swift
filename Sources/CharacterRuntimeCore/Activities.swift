// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).
//
// The non-animation parts of runtime requests, driven by AnimationScheduler at logical times. They are called under the agent's lock
// from inside scheduler operations. Rules: conformance/specifications/Runtime.md.

import CharacterRuntimeAcs

/// Show/Hide: Showing/Hiding while the state animation plays, then Visible/Hidden.
final class VisibilityActivity: RequestActivity {
    unowned let agent: CharacterAgent
    let show: Bool
    var began = false, animated = false
    var beganAt = 0.0
    var fastRest: String?
    private(set) var note: String?
    init(agent: CharacterAgent, show: Bool) { self.agent = agent; self.show = show }

    /// The state animation, or nil (already in the target visibility, fast, or the state is missing, empty or unusable).
    func choose(fast: Bool) -> String? {
        let current = agent.visibilityState
        if show ? current == .visible : current == .hidden { return nil }
        let stateName = show ? "Showing" : "Hiding", verb = show ? "shown" : "hidden"
        guard let state = agent.stateKey(stateName) else { if !fast { note = "No \(stateName) state; \(verb) without an animation." }; return nil }
        let listed = agent.character.state(named: state)?.animations ?? []
        let usable = agent.usableAnimations(state).filter { frameCount($0) > 0 }
        if usable.isEmpty {
            let why = listed.isEmpty ? "lists no animation" : listed.map { n in
                agent.scheduler.indexOf(n) >= 0 ? "\(n) has no frames" : agent.source.unavailableAnimations[n] != nil ? "\(n) is unavailable" : "\(n) not found"
            }.joined(separator: "; ")
            note = "\(stateName) state \(why); \(verb) without an animation."
            return nil
        }
        // Fast Show presents the resting image of the Showing animation without playing it (no random draw: the first usable one).
        if fast { if show { fastRest = usable[0] }; return nil }
        let chosen = usable.count == 1 ? usable[0] : usable[agent.drawIndex(usable.count)]
        if let refusal = agent.check(chosen) { note = "\(stateName) animation \(chosen) cannot play (\(refusal)); \(verb) without an animation."; return nil }
        animated = true; return chosen
    }
    func frameCount(_ name: String) -> Int { let i = agent.scheduler.indexOf(name); return i >= 0 ? agent.character.animations[i].frames.count : 0 }
    func begin(_ time: Double) {
        began = true; beganAt = time
        let current = agent.visibilityState
        if show ? current == .visible : current == .hidden { return }
        if show && !animated {
            if let rest = fastRest { agent.scheduler.presentResting(agent.scheduler.indexOf(rest), time) } else { agent.scheduler.clearPresentation(time) }
        }
        agent.setVisibility(time, animated ? (show ? .showing : .hiding) : (show ? .visible : .hidden))
    }
    func poll(_ now: Double, floor: Double) -> Double? { began ? beganAt : nil }
    func nextDue() -> Double? { began ? beganAt : nil }
    func end(_ time: Double, status: RequestStatus, reason: RequestEndReason) {
        guard began else { return }
        agent.setVisibility(time, status == .completed && !show ? .hidden : .visible)
    }
}

/// MoveTo: linear movement over a duration from distance and speed, independent of host frame rate.
final class MoveActivity: RequestActivity {
    unowned let agent: CharacterAgent
    let target: AgentPoint, speed: Double, maxDurationMs: Double
    var from = AgentPoint.zero
    var start = 0.0, duration = 0.0
    var began = false, ended = false
    init(agent: CharacterAgent, target: AgentPoint, speed: Double, maxDurationMs: Double) {
        self.agent = agent; self.target = target; self.speed = speed; self.maxDurationMs = maxDurationMs
    }
    var request: Int64 { agent.scheduler.activeRequestId }
    /// The directional Moving state (character-relative: moving toward the screen's right is the character's left).
    func choose(_ time: Double) -> String? {
        let p = agent.positionAt(time); let dx = target.x - p.x, dy = target.y - p.y
        if agent.visibilityState == .hidden || speed <= 0 || (dx == 0 && dy == 0) { return nil }
        let direction = abs(dx) >= abs(dy) ? (dx > 0 ? "Left" : "Right") : (dy > 0 ? "Down" : "Up")
        return agent.stateKey("Moving" + direction).flatMap { agent.chooseState($0) }
    }
    func begin(_ time: Double) {
        began = true; start = time; from = agent.positionAt(time)
        let distance = ((target.x - from.x) * (target.x - from.x) + (target.y - from.y) * (target.y - from.y)).squareRoot()
        duration = agent.visibilityState == .hidden || speed <= 0 ? 0 : min(maxDurationMs, distance / speed * 1000)
        agent.move = self
        agent.raise(.moveStarted(request: request, from: from, to: target, durationMs: duration), time)
    }
    /// A host moved the character during the movement: continue from there for the remaining time.
    func restart(_ time: Double, _ at: AgentPoint) {
        guard began && !ended else { return }
        let remaining = max(0, start + duration - time); from = at; start = time; duration = remaining
    }
    func positionAt(_ time: Double) -> AgentPoint {
        if !began || duration <= 0 { return began ? target : from }
        let k = min(max((time - start) / duration, 0), 1)
        return AgentPoint(x: from.x + (target.x - from.x) * k, y: from.y + (target.y - from.y) * k)
    }
    func poll(_ now: Double, floor: Double) -> Double? { began && start + duration <= now ? start + duration : nil }
    /// The end of the movement (the only time it emits an event).
    func nextDue() -> Double? { began && !ended ? start + duration : nil }
    func shift(_ delta: Double) { start += delta }
    func end(_ time: Double, status: RequestStatus, reason: RequestEndReason) {
        guard began && !ended else { return }
        ended = true
        let at = status == .completed ? target : positionAt(agent.frozen(time))
        let id = request
        agent.endMove(self, at)
        agent.raise(.moveEnded(request: id, position: at, completed: status == .completed), time)
    }
}

/// Wait: holds the queue until another request (of any agent) is terminal.
final class WaitActivity: RequestActivity {
    let target: AgentRequest
    var beginTime = 0.0
    init(target: AgentRequest) { self.target = target }
    func begin(_ time: Double) { beginTime = time }
    /// Completes at the later of its own start and the target's end, never earlier than time already processed.
    func poll(_ now: Double, floor: Double) -> Double? {
        guard let end = target.endedAtMs else { return nil }
        let at = max(max(beginTime, end), min(floor, now))
        return at <= now ? at : nil
    }
    /// Known once the target is terminal (then at the latest of its end and this wait's start; the agent raises it to the time it
    /// already processed); unknown while the target runs: its own agent's schedule covers that.
    func nextDue() -> Double? { target.endedAtMs.map { max(beginTime, $0) } }
    func end(_ time: Double, status: RequestStatus, reason: RequestEndReason) {}
    func shift(_ delta: Double) { beginTime += delta }
}

/// Timed Wait (extension R1, Runtime.md §4.6): holds the queue for a whole number of milliseconds from the request's start, then completes.
/// It has no animation (the shown frame and a pending exit path or return stay), it is cancellable, interruptible and stoppable like every
/// request, and a pause moves its end by the paused duration.
final class TimedWaitActivity: RequestActivity {
    let milliseconds: Int
    var endTime: Double?
    init(milliseconds: Int) { self.milliseconds = milliseconds }
    func begin(_ time: Double) { endTime = time + Double(milliseconds) }
    func poll(_ now: Double, floor: Double) -> Double? { if let e = endTime, e <= now { return e }; return nil }
    func nextDue() -> Double? { endTime }
    func shift(_ delta: Double) { if let e = endTime { endTime = e + delta } }
    func end(_ time: Double, status: RequestStatus, reason: RequestEndReason) {}
}

/// Speak and Think: speech audio, word timing, lip-sync and the balloon, under the runtime clock.
final class SpeakActivity: RequestActivity {
    unowned let agent: CharacterAgent
    let handle: AgentRequest
    let text: String
    let kind: BalloonKind
    let showBalloon: Bool
    let pacing: BalloonOptions
    var synthesis: SpeechSynthesis?
    var ready: SpeechAudio?
    var lipSource = LipSyncSource.none
    let mouth = VisemeTimeline()
    var began = false, started = false, ended = false, recorded = false, speechDone = false
    var beginTime = 0.0, start = 0.0, duration = 0.0, ticked = -1.0
    var wordIndex = 0, nextCue = 0
    var cueTimes: [Double] = []
    var cueShapes: [MouthShape?] = []
    var lastMouth: MouthShape?
    let encoded: EncodedAudio?
    /// A `speech-audio` error was raised for this speech's encoded audio (at most one per speech).
    var audioProblemReported = false

    init(agent: CharacterAgent, handle: AgentRequest, text: String, kind: BalloonKind, content: SpeechContent?, showBalloon: Bool, pacing: BalloonOptions,
         encoded: EncodedAudio? = nil) {
        self.agent = agent; self.handle = handle; self.text = text; self.kind = kind; self.showBalloon = showBalloon; self.pacing = pacing
        self.encoded = encoded
        if let encoded {
            // Recorded speech from encoded audio (extension R3): timed by the declared duration only, like recorded speech with audio and a
            // duration but without cues (no word marks, approximate lip-sync). The audio itself is a platform service.
            recorded = true
            ready = SpeechAudio(audio: nil, durationMs: Double(encoded.durationMs), words: [], visemes: [], phonemes: [], voice: nil,
                                note: "Recorded speech from encoded \(encoded.mediaType) audio (declared duration).")
        } else if let content {
            recorded = true
            let d = content.durationMs ?? content.audio?.durationMs ?? SpeechText.paced(text, pacing).duration
            ready = SpeechAudio(audio: content.audio, durationMs: d, words: content.words ?? (content.audio == nil ? SpeechText.paced(text, pacing).words : []),
                                visemes: content.mouth ?? [], phonemes: [], voice: nil, note: "Recorded speech.")
        } else if kind == .thought { ready = silent("Thought balloon (no speech).") }
        if ready != nil { progress(.ready) }
    }
    var note: String? { nil }
    func progress(_ p: SpeechProgress) { handle.setSpeech(p, audio: ready != nil ? hasAudio : nil, durationMs: ready?.durationMs, note: ready?.note) }
    var hasAudio: Bool { ready?.audio != nil || encoded != nil }
    /// The speech is being presented (started and neither stopped nor finished).
    var isPresenting: Bool { started && !ended && !speechDone }

    /// Starts synthesis at submission (it overlaps the wait in the queue). Without a provider the speech is paced from the text.
    func startSynthesis(_ provider: SpeechProvider?, voice: SpeechVoice?, rate: Int) {
        guard let provider else { ready = silent(agent.speechAudioProblemCore() ?? "Speech disabled; paced without audio."); progress(.ready); return }
        synthesis = provider.synthesize(SpeechSynthesisRequest(text: text, voice: voice, ratePercent: rate))
        progress(.synthesizing)
    }
    func silent(_ reason: String) -> SpeechAudio { let p = SpeechText.paced(text, pacing); return SpeechAudio(audio: nil, durationMs: p.duration, words: p.words, note: reason) }

    func tryReady() -> Bool {
        if ready != nil { return true }
        guard let outcome = synthesis?.result else { return false }
        switch outcome {
        case .completed(let audio) where audio.durationMs.isFinite && audio.durationMs >= 0: ready = audio
        default:
            let why: String
            switch outcome { case .failed(let m): why = m; case .cancelled: why = "cancelled"; default: why = "invalid result" }
            ready = silent("Speech synthesis failed (\(why)); paced without audio.")
            agent.raise(.runtimeError(source: "speech", message: ready!.note), max(beginTime, agent.hostNow))
        }
        progress(.ready)
        return true
    }
    func begin(_ time: Double) { began = true; beginTime = time; agent.speech = self; if tryReady() { startSpeech(time) } }
    func startSpeech(_ time: Double) {
        started = true; start = time; let speech = ready!
        duration = min(max(0, speech.durationMs), 600_000)
        let (cues, source) = kind == .thought ? ([], LipSyncSource.none) : LipSync.build(speech, text: text, recorded: recorded)
        mouth.load(cues)
        var times = [Double](); var seenTimes = Set<Double>(); for c in cues where seenTimes.insert(c.timeMs).inserted { times.append(c.timeMs) }
        cueTimes = times; lipSource = source
        cueShapes = times.map { mouth.at($0) }
        agent.raise(.speechStarted(request: handle.id, text: text, voice: speech.voice?.name, lipSync: source, durationMs: duration, note: speech.note), time)
        if showBalloon && agent.visibilityState != .hidden {
            let style = agent.balloonStyle
            agent.balloonController.show(time, request: handle.id, kind: kind, text: text, style: style, anchor: agent.anchor, revealAll: !style.autoPace)
        }
        progress(.speaking)
        if let encoded { agent.playEncodedSpeech(self, encoded, start: time, time: time) }
        else if let audio = speech.audio { agent.playSpeech(audio, start: time) }
        else if kind == .speech { agent.reportNoSpeechAudio(time, requestId: handle.id, note: speech.note) }
        ticked = time
    }
    func poll(_ now: Double, floor: Double) -> Double? {
        if !began { return nil }
        if !started { if !tryReady() { return nil }; startSpeech(min(now, max(beginTime, floor))) }
        tick(now)
        return start + duration <= now ? start + duration : nil
    }
    /// Emits word, mouth and balloon progression up to `now`.
    func tick(_ now: Double) {
        if !started || ended || speechDone { return }
        let until = min(now, start + duration)
        let words = ready!.words
        while wordIndex < words.count && start + words[wordIndex].offsetMs <= until {
            let w = words[wordIndex]; let at = start + max(0, w.offsetMs)
            agent.raise(.speechWord(request: handle.id, word: wordIndex, textStart: w.textStart, textLength: w.textLength), at)
            agent.balloonController.reveal(at, request: handle.id, length: w.textStart + w.textLength)
            wordIndex += 1
        }
        if kind == .speech {
            while nextCue < cueTimes.count && start + cueTimes[nextCue] <= until {
                let at = start + cueTimes[nextCue]; nextCue += 1
                let shape = shapeAt(at)
                if shape != lastMouth { lastMouth = shape; agent.raise(.mouth(request: handle.id, shape: shape), at) }
            }
        }
        ticked = until
        if now >= start + duration { finishSpeech(start + duration, completed: true) }
    }
    /// The speech itself is over (audio, words, mouth, balloon); a held Speaking animation may still be leaving.
    func finishSpeech(_ time: Double, completed: Bool) {
        if speechDone { return }
        speechDone = true
        progress(.ended)
        // Encoded audio is also stopped at a completed end: its decoded length may exceed the declared duration (R3).
        if encoded != nil { agent.stopSpeechAudio() }
        else if ready?.audio != nil && !completed { agent.stopSpeechAudio() }
        if kind == .speech && lastMouth != nil { lastMouth = nil; agent.raise(.mouth(request: handle.id, shape: nil), time) }
        agent.raise(.speechEnded(request: handle.id, completed: completed), time)
        agent.balloonController.finish(time, request: handle.id, completed: completed, hideDelay: pacing.hideDelayMs)
    }
    func mouthAt(_ now: Double) -> MouthShape? {
        started && !ended && !speechDone && kind == .speech && now >= start && now < start + duration ? shapeAt(now) : nil
    }
    /// The shape of the last cue whose logical time (start + offset) is not after `time`. Cue times are compared as logical times, exactly
    /// as `tick` and `nextDue` reach them: subtracting the start again could round below the offset and present the previous shape
    /// (Runtime.md §15.3).
    func shapeAt(_ time: Double) -> MouthShape? {
        var lo = 0, hi = cueTimes.count
        while lo < hi { let mid = lo + (hi - lo) / 2; if start + cueTimes[mid] <= time { lo = mid + 1 } else { hi = mid } }
        return lo == 0 ? nil : cueShapes[lo - 1]
    }
    func state(_ now: Double) -> SpeechState {
        let b = agent.balloonController.state
        return SpeechState(requestId: handle.id, text: text, startedAtMs: start, durationMs: duration, voice: ready?.voice?.name, lipSync: lipSource,
                           mouth: mouthAt(now), revealedLength: b.requestId == handle.id ? b.revealedLength : 0, hasAudio: hasAudio)
    }
    func pause() { if started && !ended && !speechDone { agent.stopSpeechAudio() } }
    func resume(_ time: Double) {
        if !started || ended || speechDone || time - start >= duration { return }
        if let encoded { agent.playEncodedSpeech(self, encoded, start: start, time: time) }
        else if let audio = ready?.audio { agent.playSpeech(audio, start: start) }
    }
    /// The next word, mouth change or end of the speech; for a speech waiting for its synthesis, its start once the provider has finished
    /// (unknown before: the provider is outside logical time).
    func nextDue() -> Double? {
        if !began || ended { return nil }
        if !started { return ready != nil || synthesis?.result != nil ? beginTime : nil }
        if speechDone { return nil }
        var due = start + duration
        let words = ready!.words
        if wordIndex < words.count { due = min(due, start + words[wordIndex].offsetMs) }
        if kind == .speech {
            var j = nextCue
            while j < cueTimes.count && start + cueTimes[j] < due {
                if shapeAt(start + cueTimes[j]) != lastMouth { due = start + cueTimes[j]; break } // as tick evaluates it
                j += 1
            }
        }
        return due
    }
    func shift(_ delta: Double) { beginTime += delta; if started { start += delta; ticked += delta } }
    func end(_ time: Double, status: RequestStatus, reason: RequestEndReason) {
        if ended { return }
        synthesis?.cancel()
        let completed = status == .completed
        if started && completed { tick(time) }
        if started { finishSpeech(time, completed: completed) }
        ended = true
        if agent.speech === self { agent.speech = nil }
    }
}

/// Idle scheduling (Runtime.md §12): IdlingLevel1 → 2 → 3; level 3 persists.
final class IdleBehavior: IdleSource {
    static let states = ["IdlingLevel1", "IdlingLevel2", "IdlingLevel3"]
    unowned let agent: CharacterAgent
    var levelIndex = -1, plays = 0
    var lastWasIdle = false
    var lastActivity = 0.0
    var options: IdleOptions
    private(set) var enabled: Bool
    init(agent: CharacterAgent, options: IdleOptions) { self.agent = agent; self.options = options; enabled = options.enabled }
    /// 1–3, or 0 when the character has no usable idle state.
    var level: Int { let i = first(); return levelIndex >= 0 ? levelIndex + 1 : i >= 0 ? i + 1 : 0 }
    func first() -> Int { for i in 0..<IdleBehavior.states.count where usable(i) { return i }; return -1 }
    func usable(_ i: Int) -> Bool { agent.stateKey(IdleBehavior.states[i]).map { !agent.usableAnimations($0).isEmpty } ?? false }
    func setEnabled(_ value: Bool, _ time: Double) { if enabled == value { return }; enabled = value; activity(time) }
    func next(idleSince: Double, now: Double) -> (due: Double, plan: RequestPlan)? {
        if !enabled || agent.visibilityState != .visible { return nil }
        if levelIndex < 0 { levelIndex = first() }
        if levelIndex < 0 { return nil }
        let due = dueAfter(idleSince)
        if due > now { return nil }
        let key = agent.stateKey(IdleBehavior.states[levelIndex])!
        let handle = AgentRequest(agent: agent, kind: .idle, name: key)
        let plan = RequestPlan(kind: .idle, name: key)
        plan.stateName = key; plan.tag = handle; plan.interruptible = true
        plan.chooseAnimation = { [unowned agent] _ in agent.chooseState(key) }
        plan.activity = Counter(idle: self)
        return (due, plan)
    }
    /// The due time `next` uses, without its side effects (Runtime.md §4.7).
    func due(idleSince: Double) -> Double? {
        enabled && agent.visibilityState == .visible && (levelIndex >= 0 || first() >= 0) ? dueAfter(idleSince) : nil
    }
    func dueAfter(_ idleSince: Double) -> Double { max(idleSince, lastActivity) + (lastWasIdle ? options.intervalMs : options.firstDelayMs) }
    func activity(_ time: Double) {
        lastActivity = max(lastActivity, time); lastWasIdle = false; plays = 0
        let f = first()
        if levelIndex != f && f >= 0 && levelIndex >= 0 { levelIndex = f; agent.raise(.idleLevel(f + 1), time) } else { levelIndex = f }
    }
    func played(_ time: Double) {
        lastWasIdle = true
        plays += 1
        if plays < options.playsBeforeNextLevel { return }
        var next = levelIndex + 1
        while next < IdleBehavior.states.count {
            if usable(next) { levelIndex = next; plays = 0; agent.raise(.idleLevel(next + 1), time); return }
            next += 1
        }
        plays = 0 // the last available level persists
    }
    final class Counter: RequestActivity {
        unowned let idle: IdleBehavior
        var began: Double?
        init(idle: IdleBehavior) { self.idle = idle }
        func begin(_ time: Double) { began = time }
        func poll(_ now: Double, floor: Double) -> Double? { began }
        func nextDue() -> Double? { began }
        func end(_ time: Double, status: RequestStatus, reason: RequestEndReason) { if status == .completed { idle.played(time) } }
    }
}
