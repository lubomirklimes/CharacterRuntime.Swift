// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeAcs
import CharacterRuntimeCore

/// Runs a command script against real agents on one `AgentHost` and a `ManualClock` and records the canonical trace (fixture kind
/// `script`; Conformance.md §6).
final class ScriptSession {
    let input: [String: CValue]
    let character: (String) throws -> [UInt8]
    let clock = ManualClock()
    var slots: [Slot] = []
    /// Agents with a later creation time (`at`, Conformance.md §6.1), in creation order.
    var pending: [(at: Int64, input: CValue)] = []
    var events: [CValue] = [], frames: [CValue] = [], audio: [CValue] = [], calls: [CValue] = []
    var runnerError: ConformanceError?

    final class Slot {
        let id: String
        var agent: CharacterAgent!
        var speech: ScriptedSpeechProvider?
        var random: ScriptedRandom?
        var requests: [Int64: AgentRequest] = [:]
        var images: [String: CValue] = [:]
        var shown: String?
        var unloaded = false
        init(id: String) { self.id = id }
    }

    init(input: [String: CValue], character: @escaping (String) throws -> [UInt8]) { self.input = input; self.character = character }
    var nowMs: Double { clock.nowMs }

    /// Records a runner error raised inside a runtime callback (it cannot be thrown through the runtime).
    func record(_ error: ConformanceError) { if runnerError == nil { runnerError = error } }
    func check() throws {
        if let runnerError { throw runnerError }
        for s in slots { if let r = s.random, r.exhausted { throw ConformanceError("random-exhausted", "The script drew more random samples than the fixture supplies.") } }
    }

    func run() throws -> CValue {
        let host = AgentHost(clock: clock)
        defer { host.dispose() }
        var previous: Int64 = 0, first = true
        for a in try In.list(.object(input), "agents") {
            let at = In.int(a, "at", 0)
            if at < previous || (first && at != 0) { throw ConformanceError("fixture", "Agent creation times start at 0 and do not decrease.") }
            if at == 0 { slots.append(try load(host, a)) } else { pending.append((at, a)) }
            previous = at; first = false
        }
        let steps = try In.list(.object(input), "steps")
        for (i, step) in steps.enumerated() { try self.step(host, i, step); try check() }
        if !pending.isEmpty { throw ConformanceError("fixture", "The script never reaches an agent's creation time.") }
        var images = [String: CValue]()
        for slot in slots where !slot.images.isEmpty { images[slot.id] = .object(slot.images) }
        var requests = [CValue]()
        for s in slots { for r in s.requests.values.sorted(by: { $0.id < $1.id }) { requests.append(try request(s, r)) } }
        var final = [String: CValue]()
        for s in slots { final[s.id] = try finalState(s) }
        return .object(["events": .list(events), "frames": .list(frames), "images": .object(images), "audio": .list(audio), "calls": .list(calls),
                        "requests": .list(requests), "final": .object(final), "end": .int(try Canonical.milli(clock.nowMs))])
    }

    // MARK: Agents

    func load(_ host: AgentHost, _ a: CValue) throws -> Slot {
        let slot = Slot(id: try In.text(a, "id"))
        if slots.contains(where: { $0.id == slot.id }) { throw ConformanceError("fixture", "Duplicate agent id.") }
        let bytes = try ConformanceRunner.bytes(a.object!, character)
        var options = AgentOptions()
        if let list = a["samples"]?.list { slot.random = ScriptedRandom(list.map { Int($0.int ?? 0) }); options.random = slot.random }
        switch a["idle"] {
        case .bool(true)?: options.idle = IdleOptions(enabled: true)
        case .object?: options.idle = IdleOptions(enabled: true, firstDelayMs: Double(In.int(a["idle"]!, "firstDelayMs", 4000)),
                                                  intervalMs: Double(In.int(a["idle"]!, "intervalMs", 4000)), playsBeforeNextLevel: Int(In.int(a["idle"]!, "plays", 10)))
        default: options.idle = IdleOptions(enabled: false)
        }
        if In.flag(a, "speechProvider") { slot.speech = ScriptedSpeechProvider(session: self) }
        options.seed = In.int(a, "seed", 0); options.name = slot.id
        options.initialVisibility = In.flag(a, "visible", true) ? .visible : .hidden
        options.initialPosition = AgentPoint(x: Double(In.int(a, "x", 0)), y: Double(In.int(a, "y", 0)))
        options.soundEffects = In.flag(a, "soundEffects", true)
        let id = slot.id
        options.audio = { [unowned self] in RecordingSink(session: self, agent: id, channel: "effects") }
        options.speechAudio = { [unowned self] in RecordingSink(session: self, agent: id, channel: "speech") }
        options.speech = slot.speech
        options.speechOptions = SpeechOptions(voiceId: In.textOrNil(a, "voice"), enabled: In.flagOrNil(a, "speechEnabled"))
        options.movement = MovementOptions(speed: Double(In.int(a, "speed", 400)))
        slot.agent = try host.load(bytes: bytes, sourceName: slot.id, options: options)
        if let balloon = In.flagOrNil(a, "balloon") { slot.agent.balloonEnabled = balloon }
        return slot
    }
    /// Moves the clock to `target`; an agent whose creation time is passed is created at exactly that time on the way (no host advance
    /// there).
    func moveClock(_ host: AgentHost, _ target: Double) throws {
        while let next = pending.first, Double(next.at) <= target {
            clock.set(max(clock.nowMs, Double(next.at))); pending.removeFirst()
            slots.append(try load(host, next.input))
        }
        clock.set(target)
    }
    func slotOf(_ step: CValue) throws -> Slot {
        let id = In.textOrNil(step, "agent") ?? slots[0].id
        guard let s = slots.first(where: { $0.id == id }) else { throw ConformanceError("fixture", "Unknown agent: " + id) }
        return s
    }
    func requestOf(_ step: CValue, _ key: String, _ fallback: Slot) throws -> AgentRequest {
        var slot = fallback; let id: Int64
        if let reference = step[key], case .object = reference {
            guard let s = slots.first(where: { $0.id == (reference["agent"]?.string ?? "") }) else { throw ConformanceError("fixture", "Unknown agent in a request reference.") }
            slot = s; id = try In.int(reference, "request")
        } else { id = try In.int(step, key) }
        guard let r = slot.requests[id] else { throw ConformanceError("fixture", "Request #\(id) of agent \(slot.id) was not submitted by this script.") }
        return r
    }

    // MARK: Steps

    func step(_ host: AgentHost, _ index: Int, _ step: CValue) throws {
        let op = try In.text(step, "op")
        switch op {
        case "advance": try moveClock(host, clock.nowMs + Double(try In.int(step, "ms"))); try tick(host); return
        case "run":
            var remaining = try In.int(step, "ms"); let size = In.int(step, "step", 10)
            if size < 1 { throw ConformanceError("fixture", "A run step is at least 1 ms.") }
            while remaining > 0 { let d = min(size, remaining); try moveClock(host, clock.nowMs + Double(d)); remaining -= d; try tick(host) }
            return
        case "runUntilIdle":
            let size = In.int(step, "step", 10); let end = clock.nowMs + Double(In.int(step, "maxMs", 30_000))
            try tick(host)
            while clock.nowMs < end && slots.contains(where: { !$0.unloaded && ($0.agent.activeRequest != nil || !$0.agent.queuedRequests.isEmpty) }) {
                try moveClock(host, clock.nowMs + Double(size)); try tick(host)
            }
            return
        case "nextDue":
            // R2 (Runtime.md §4.7): the host's earliest due time, or one agent's.
            let due: Double?
            if step["agent"] != nil { let s = try slotOf(step); due = s.unloaded ? nil : s.agent.nextDueTime() } else { due = host.nextDueTime() }
            calls.append(.object(["step": .int(Int64(index)), "op": .string(op), "result": try due.map { .int(try Canonical.milli($0)) } ?? .null]))
            return
        case "runDue": try runDue(host, index, try In.int(step, "ms")); return
        default: break
        }
        let slot = try slotOf(step); let agent = slot.agent!
        do {
            switch op {
            case "play": track(slot, try agent.play(try In.text(step, "animation"), interrupt: In.flag(step, "interrupt")))
            case "playState": track(slot, try agent.playState(try In.text(step, "state"), interrupt: In.flag(step, "interrupt")))
            case "show": track(slot, try agent.show(fast: In.flag(step, "fast")))
            case "hide": track(slot, try agent.hide(fast: In.flag(step, "fast")))
            case "moveTo": track(slot, try agent.moveTo(x: Double(try In.int(step, "x")), y: Double(try In.int(step, "y")), speed: step["speed"]?.int.map(Double.init)))
            case "gestureAt": track(slot, try agent.gestureAt(x: Double(try In.int(step, "x")), y: Double(try In.int(step, "y"))))
            case "think": track(slot, try agent.think(try In.text(step, "text"), interrupt: In.flag(step, "interrupt")))
            case "speak": try speak(slot, step)
            case "speechReady":
                guard let provider = slot.speech else { throw ConformanceError("fixture", "The agent has no speech provider.") }
                try provider.completeDeferred()
            case "wait": track(slot, try agent.wait(for: try requestOf(step, "target", slot)))
            case "timedWait":
                let ms = try In.int(step, "ms")
                track(slot, try agent.wait(milliseconds: ms < Int64(Int32.min) || ms > Int64(Int32.max) ? -1 : Int(ms), interrupt: In.flag(step, "interrupt")))
            case "cancel": calls.append(.object(["step": .int(Int64(index)), "op": .string(op), "result": .bool(try requestOf(step, "request", slot).cancel())]))
            case "stopAll": calls.append(.object(["step": .int(Int64(index)), "op": .string(op), "result": .int(Int64(agent.stopAll(try kinds(step))))]))
            case "reset": agent.reset()
            case "pause": agent.pause()
            case "resume": agent.resume()
            case "setPosition": try agent.setPosition(x: Double(try In.int(step, "x")), y: Double(try In.int(step, "y")))
            case "dismissBalloon": agent.dismissBalloon()
            case "set":
                if let idle = In.flagOrNil(step, "idle") { agent.idleEnabled = idle }
                if let effects = In.flagOrNil(step, "soundEffects") { agent.soundEffects = effects }
                if let balloon = In.flagOrNil(step, "balloon") { agent.balloonEnabled = balloon }
                if step["speechEnabled"] != nil { agent.speechEnabled = In.flagOrNil(step, "speechEnabled") }
            case "unload": host.unload(agent); slot.unloaded = true
            default: throw ConformanceError("fixture", "Unknown script operation: " + op)
            }
        } catch is InvalidArgumentError {
            // Misuse of the API throws (Runtime.md §4.2); a script may contain such a call on purpose: it is recorded, not hidden.
            calls.append(.object(["step": .int(Int64(index)), "op": .string(op), "throws": .string("invalid-argument")]))
        } catch is AgentDisposedError {
            calls.append(.object(["step": .int(Int64(index)), "op": .string(op), "throws": .string("disposed")]))
        }
    }
    func kinds(_ step: CValue) throws -> RequestKind {
        guard let names = step["kinds"]?.list else { return In.textOrNil(step, "kinds") == "all" ? .all : .stopAllDefault }
        var kinds: RequestKind = []
        for n in names {
            guard let name = n.string, let k = RequestKind(name: name) else { throw ConformanceError("fixture", "Unknown request kind.") }
            kinds.insert(k)
        }
        return kinds
    }
    func track(_ slot: Slot, _ request: AgentRequest) { slot.requests[request.id] = request }
    /// The `runDue` step (R2): advances the host only at the times `AgentHost.nextDueTime()` names until `ms` passed, then at the end. A
    /// due time equal to the processed time (asynchronously due work) is advanced at once; naming the same time again after that is a
    /// runner error (the query would never progress).
    func runDue(_ host: AgentHost, _ index: Int, _ ms: Int64) throws {
        if ms < 0 { throw ConformanceError("fixture", "A runDue step is at least 0 ms.") }
        let end = clock.nowMs + Double(ms); var times = [CValue](); var again = false
        while true {
            let now = clock.nowMs
            let due = host.nextDueTime()
            if let due, due < now { throw ConformanceError("runtime", "NextDueTime is before the processed time.") }
            let target = min(due ?? .infinity, end)
            if target <= now {
                if due != now { break } // at the end
                if again { throw ConformanceError("runtime", "NextDueTime names the processed time again after advancing to it.") }
                again = true
            } else { again = false }
            try moveClock(host, target); times.append(.int(try Canonical.milli(target))); try tick(host)
            if target >= end && host.nextDueTime() != target { break }
        }
        calls.append(.object(["step": .int(Int64(index)), "op": .string("runDue"), "result": .list(times)]))
    }
    func speak(_ slot: Slot, _ step: CValue) throws {
        let text = try In.text(step, "text")
        let options = SpeakOptions(balloon: In.flagOrNil(step, "balloon"), interrupt: In.flag(step, "interrupt"))
        let spec = step["speech"]
        if let encoded = step["encoded"], case .object = encoded {
            // R3 (Runtime.md §16.5): encoded audio with a declared duration; "sink" scripts what the platform output does with it.
            let data = try ConformanceRunner.base64(try In.text(encoded, "data"))
            let declared = try In.int(encoded, "durationMs")
            let audio = try EncodedAudio(data: data, mediaType: try In.text(encoded, "type"),
                                         durationMs: declared < Int64(Int32.min) || declared > Int64(Int32.max) ? -1 : Int(declared))
            let behavior = In.textOrNil(encoded, "sink") ?? "plays"
            if !["plays", "unsupported", "decoder-error", "playback-error"].contains(behavior) {
                throw ConformanceError("fixture", "Unknown encoded sink behavior: " + behavior)
            }
            outputs[ObjectIdentifier(audio)] = (audio, behavior, In.int(encoded, "decodedMs", Int64(audio.durationMs)))
            track(slot, try slot.agent.speak(text, audio: audio, options: options))
            return
        }
        if In.flag(step, "recorded") {
            guard let spec else { throw ConformanceError("fixture", "Recorded speech needs a 'speech' object.") }
            let s = try ScriptedSpeechProvider.build(spec, voice: nil)
            track(slot, try slot.agent.speak(SpeechContent(text: text, audio: s.audio, durationMs: s.durationMs, words: spec["words"] != nil ? s.words : nil,
                                                           mouth: spec["visemes"] != nil ? s.visemes : nil), options: options))
            return
        }
        slot.speech?.next = spec
        defer { slot.speech?.next = nil }
        track(slot, try slot.agent.speak(text, options: options))
    }

    // MARK: Observation

    func tick(_ host: AgentHost) throws {
        for e in host.advance() {
            if let slot = slots.first(where: { $0.agent.id == e.agentId }) { events.append(try TraceEvents.describe(e, agent: slot.id)) }
        }
        for slot in slots where !slot.unloaded {
            let frame = slot.agent.currentFrame
            var key: String?
            if frame.hasImage {
                let k = "\(frame.animation)/\(frame.frame)" + (frame.mouth.map { "/\($0.rawValue)" } ?? "")
                key = k
                if slot.images[k] == nil { slot.images[k] = .string(compose(slot.agent)) }
            }
            var sample: [String: CValue] = ["agent": .string(slot.id), "animation": .int(Int64(frame.animation)), "frame": .int(Int64(frame.frame)),
                                            "mouth": frame.mouth.map { .int(Int64($0.rawValue)) } ?? .null, "blank": .bool(frame.blank), "visible": .bool(frame.visible),
                                            "x": .int(try Canonical.milli(frame.position.x)), "y": .int(try Canonical.milli(frame.position.y)),
                                            "image": key.map(CValue.string) ?? .null]
            let text = Canonical.serialize(.object(sample))
            if slot.shown == text { continue }
            slot.shown = text
            sample["t"] = .int(try Canonical.milli(clock.nowMs))
            frames.append(.object(sample))
        }
    }
    func compose(_ agent: CharacterAgent) -> String {
        do { return try agent.composeFrame().map { SHA256.hex($0.pixels) } ?? "none" }
        catch { if let code = ConformanceRunner.errorCode(error) { return "error:" + code }; return "error:unknown" }
    }
    /// What the scripted platform output does with each encoded audio a `speak` step sent (R3); the audio is kept for its identity.
    var outputs: [ObjectIdentifier: (audio: EncodedAudio, behavior: String, decodedMs: Int64)] = [:]
    func outputOf(_ audio: EncodedAudio) -> (behavior: String, decodedMs: Int64) {
        outputs[ObjectIdentifier(audio)].map { ($0.behavior, $0.decodedMs) } ?? ("plays", Int64(audio.durationMs))
    }
    func recordEncoded(agent: String, _ sent: EncodedAudio, offsetMs: Double) {
        do {
            audio.append(.object(["t": .int(try Canonical.milli(clock.nowMs)), "agent": .string(agent), "channel": .string("speech"), "op": .string("play"),
                                  "encoded": .string(SHA256.hex(sent.data)), "type": .string(sent.mediaType),
                                  "duration": .int(try Canonical.milli(Double(sent.durationMs))), "offset": .int(try Canonical.milli(offsetMs))]))
        } catch let e as ConformanceError { record(e) } catch { record(ConformanceError("non-finite", "\(error)")) }
    }
    func recordAudio(agent: String, channel: String, op: String, clip: WaveAudio?, offsetMs: Double) {
        do {
            var o: [String: CValue] = ["t": .int(try Canonical.milli(clock.nowMs)), "agent": .string(agent), "channel": .string(channel), "op": .string(op)]
            if let clip { o["pcm16"] = Pcm.hash(clip); o["duration"] = .int(try Canonical.milli(clip.durationMs)); o["offset"] = .int(try Canonical.milli(offsetMs)) }
            audio.append(.object(o))
        } catch let e as ConformanceError { record(e) } catch { record(ConformanceError("non-finite", "\(error)")) }
    }

    func request(_ slot: Slot, _ r: AgentRequest) throws -> CValue {
        .object(["agent": .string(slot.id), "id": .int(r.id), "kind": .string(r.kind.name), "status": .string(r.status.rawValue), "reason": .string(r.reason.rawValue),
                 "code": r.failureCode.isEmpty ? .null : .string(r.failureCode),
                 "started": try r.startedAtMs.map { .int(try Canonical.milli($0)) } ?? .null, "ended": try r.endedAtMs.map { .int(try Canonical.milli($0)) } ?? .null])
    }
    func finalState(_ slot: Slot) throws -> CValue {
        if slot.unloaded { return .object(["unloaded": .bool(true)]) }
        let a = slot.agent!, f = a.currentFrame
        return .object(["visibility": .string(a.visibility.rawValue), "x": .int(try Canonical.milli(a.position.x)), "y": .int(try Canonical.milli(a.position.y)),
                        "idleLevel": .int(Int64(a.idleLevel)), "animation": .int(Int64(f.animation)), "frame": .int(Int64(f.frame)), "blank": .bool(f.blank),
                        "active": a.activeRequest.map { .int($0.id) } ?? .null, "queued": .int(Int64(a.queuedRequests.count)), "paused": .bool(a.isPaused),
                        "balloon": .bool(a.balloon.visible)])
    }

    /// An output that plays nothing and records what the runtime sends to it: every clip started and every stop that cuts a clip still
    /// sounding.
    final class RecordingSink: EncodedAudioSink {
        unowned let session: ScriptSession
        let agent: String, channel: String
        var soundingUntil = -1.0
        init(session: ScriptSession, agent: String, channel: String) { self.session = session; self.agent = agent; self.channel = channel }
        /// Encoded speech (R3): recorded as sent; the scripted behavior then plays it for its decoded length or reports a problem
        /// synchronously (an output that does not sound records no stop).
        func playEncoded(_ audio: EncodedAudio, offsetMs: Double, problem: @escaping @Sendable (String) -> Void) {
            session.recordEncoded(agent: agent, audio, offsetMs: offsetMs)
            let (behavior, decodedMs) = session.outputOf(audio)
            switch behavior {
            case "plays": soundingUntil = session.nowMs + Double(decodedMs) - offsetMs
            case "unsupported": soundingUntil = -1; problem("the output cannot play " + audio.mediaType)
            case "decoder-error": soundingUntil = -1; problem("the decoder rejected the audio")
            default: soundingUntil = -1; problem("the output failed")
            }
        }
        func play(_ clip: WaveAudio, offsetMs: Double) {
            session.recordAudio(agent: agent, channel: channel, op: "play", clip: clip, offsetMs: offsetMs)
            soundingUntil = session.nowMs + clip.durationMs - offsetMs
        }
        func stop() {
            if soundingUntil > session.nowMs { session.recordAudio(agent: agent, channel: channel, op: "stop", clip: nil, offsetMs: 0) }
            soundingUntil = -1
        }
        func close() {}
    }
}

/// A random source that returns the samples a fixture lists; bounded integers use the documented rejection over percent samples.
/// Running out of samples is a fixture error (reported after the step).
final class ScriptedRandom: RandomSource {
    let samples: [Int]
    var next = 0
    var exhausted = false
    init(_ samples: [Int]) { self.samples = samples }
    func nextPercent() -> Int {
        if next < samples.count { next += 1; return samples[next - 1] }
        exhausted = true; return 0
    }
    func nextInt(_ bound: Int) -> Int { percentRejection(bound) }
}

/// The scripted speech provider of conformance scripts: it returns exactly the speech a step describes.
final class ScriptedSpeechProvider: SpeechProvider {
    static let english = SpeechVoice(id: "conformance-en-US-female", name: "Conformance English", language: "en-US", gender: .female, provider: "Conformance")
    static let czech = SpeechVoice(id: "conformance-cs-CZ-male", name: "Conformance Czech", language: "cs-CZ", gender: .male, provider: "Conformance")
    unowned let session: ScriptSession
    var deferred: [(SpeechSynthesis, SpeechAudio)] = []
    var next: CValue?
    init(session: ScriptSession) { self.session = session }
    var name: String { "Conformance" }
    func voices() -> [SpeechVoice] { [Self.english, Self.czech] }
    func synthesize(_ request: SpeechSynthesisRequest) -> SpeechSynthesis {
        guard let spec = next else {
            session.record(ConformanceError("fixture", "A Speak step of an agent with a speech provider needs a 'speech' object."))
            return .failed("no speech object")
        }
        if In.flag(spec, "fail") { return .failed("scripted failure") }
        do {
            let result = try Self.build(spec, voice: request.voice)
            if !In.flag(spec, "deferred") { return .completed(result) }
            let pending = SpeechSynthesis(); deferred.append((pending, result)); return pending
        } catch let e as ConformanceError { session.record(e); return .failed("fixture") }
        catch { session.record(ConformanceError("fixture", "\(error)")); return .failed("fixture") }
    }
    /// Completes the oldest deferred synthesis (script step `speechReady`).
    func completeDeferred() throws {
        if deferred.isEmpty { throw ConformanceError("fixture", "No deferred synthesis is pending.") }
        let (task, result) = deferred.removeFirst(); task.complete(result)
    }
    static func build(_ spec: CValue, voice: SpeechVoice?) throws -> SpeechAudio {
        let duration = try In.int(spec, "durationMs")
        func n(_ v: CValue) throws -> Int64 { guard let x = v.int else { throw ConformanceError("fixture", "Expected an integer.") }; return x }
        let words = try In.listOrEmpty(spec, "words").map { w -> SpeechWordMark in
            let l = w.list ?? []; return SpeechWordMark(offsetMs: Double(try n(l[0])), textStart: Int(try n(l[1])), textLength: Int(try n(l[2])))
        }
        let visemes = try In.listOrEmpty(spec, "visemes").map { c -> VisemeCue in
            let l = c.list ?? []; return VisemeCue(timeMs: Double(try n(l[0])), shape: l[1].int.flatMap { MouthShape(rawValue: Int($0)) })
        }
        let phonemes = try In.listOrEmpty(spec, "phonemes").map { p -> SpeechPhoneme in
            let l = p.list ?? []; return SpeechPhoneme(offsetMs: Double(try n(l[0])), durationMs: Double(try n(l[1])), ipa: l[2].string ?? "")
        }
        return SpeechAudio(audio: In.flag(spec, "audio") ? try silence(duration) : nil, durationMs: Double(duration), words: words, visemes: visemes,
                           phonemes: phonemes, voice: voice)
    }
    /// Silent 8 kHz, 8-bit, mono PCM (8 samples of value 0x80 per millisecond).
    static func silence(_ durationMs: Int64) throws -> WaveAudio {
        let samples = Int(durationMs * 8)
        var b = [UInt8](repeating: 0x80, count: 44 + samples)
        func put(_ at: Int, _ s: String) { for (i, c) in s.utf8.enumerated() { b[at + i] = c } }
        func u32(_ at: Int, _ v: UInt32) { for i in 0..<4 { b[at + i] = UInt8(truncatingIfNeeded: v >> (8 * UInt32(i))) } }
        func u16(_ at: Int, _ v: UInt16) { b[at] = UInt8(truncatingIfNeeded: v); b[at + 1] = UInt8(truncatingIfNeeded: v >> 8) }
        put(0, "RIFF"); u32(4, UInt32(36 + samples)); put(8, "WAVE"); put(12, "fmt "); u32(16, 16)
        u16(20, 1); u16(22, 1); u32(24, 8000); u32(28, 8000); u16(32, 1); u16(34, 8); put(36, "data"); u32(40, UInt32(samples))
        return try WaveAudio.read(b)
    }
}

/// The canonical form of typed runtime events (Conformance.md §6.3).
enum TraceEvents {
    static func point(_ p: AgentPoint) throws -> CValue { .list([.int(try Canonical.milli(p.x)), .int(try Canonical.milli(p.y))]) }
    static func describe(_ e: AgentEvent, agent: String) throws -> CValue {
        func i(_ v: some BinaryInteger) -> CValue { .int(Int64(v)) }
        var o: [String: CValue]
        switch e.kind {
        case .requestQueued(let r, let k, _): o = ["type": .string("request-queued"), "request": i(r), "kind": .string(k.name)]
        case .requestStarted(let r, let k, _, let a): o = ["type": .string("request-started"), "request": i(r), "kind": .string(k.name), "animation": i(a)]
        case .requestCompleted(let r, let k, _): o = ["type": .string("request-completed"), "request": i(r), "kind": .string(k.name)]
        case .requestCancelled(let r, let k, _, let reason): o = ["type": .string("request-cancelled"), "request": i(r), "kind": .string(k.name), "reason": .string(reason.rawValue)]
        case .requestFailed(let r, let k, _, _, let code): o = ["type": .string("request-failed"), "request": i(r), "kind": .string(k.name), "code": .string(code)]
        case .animationStarted(let r, let a, _, let f, let cause):
            o = ["type": .string("animation-started"), "request": i(r), "animation": i(a), "frame": i(f), "cause": .string(cause)]
        case .frame(let r, let a, let f, let isReturn, let resting):
            o = ["type": .string("frame"), "request": i(r), "animation": i(a), "frame": i(f), "return": .bool(isReturn), "resting": .bool(resting)]
        case .soundCue(let r, let a, let f, let s): o = ["type": .string("sound-cue"), "request": i(r), "animation": i(a), "frame": i(f), "sound": i(s)]
        case .stateRequested(let r, let s): o = ["type": .string("state-requested"), "request": i(r), "state": .string(s)]
        case .paused: o = ["type": .string("paused")]
        case .resumed: o = ["type": .string("resumed")]
        case .visibility(let v): o = ["type": .string("visibility"), "value": .string(v.rawValue)]
        case .idleLevel(let l): o = ["type": .string("idle-level"), "level": i(l)]
        case .moveStarted(let r, let from, let to, let d):
            o = ["type": .string("move-started"), "request": i(r), "from": try point(from), "to": try point(to), "duration": .int(try Canonical.milli(d))]
        case .moveEnded(let r, let p, let c): o = ["type": .string("move-ended"), "request": i(r), "position": try point(p), "completed": .bool(c)]
        case .position(let p): o = ["type": .string("position"), "position": try point(p)]
        case .scale(let s): o = ["type": .string("scale"), "scale": .int(try Canonical.milli(s))]
        case .speechStarted(let r, let text, let voice, let lip, let d, _):
            o = ["type": .string("speech-started"), "request": i(r), "text": .string(text), "voice": voice.map(CValue.string) ?? .null,
                 "lipSync": .string(lip.rawValue), "duration": .int(try Canonical.milli(d))]
        case .speechWord(let r, let w, let s, let l): o = ["type": .string("speech-word"), "request": i(r), "word": i(w), "start": i(s), "length": i(l)]
        case .speechEnded(let r, let c): o = ["type": .string("speech-ended"), "request": i(r), "completed": .bool(c)]
        case .mouth(let r, let s): o = ["type": .string("mouth"), "request": i(r), "shape": s.map { .int(Int64($0.rawValue)) } ?? .null]
        case .balloon(let b):
            if !b.visible { o = ["type": .string("balloon"), "visible": .bool(false)] }
            else {
                o = ["type": .string("balloon"), "request": i(b.requestId), "visible": .bool(true), "kind": .string(b.kind.rawValue), "revealed": i(b.revealedLength),
                     "complete": .bool(b.complete), "lines": i(b.lines.count), "visibleLines": .list(b.visibleLines.map(CValue.string)), "anchor": try point(b.anchor)]
            }
        case .runtimeError(let source, _): o = ["type": .string("runtime-error"), "source": .string(source)]
        }
        o["t"] = .int(try Canonical.milli(e.timeMs)); o["agent"] = .string(agent)
        return .object(o)
    }
}
