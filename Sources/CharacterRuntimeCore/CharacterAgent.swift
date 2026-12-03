// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeAcs

/// Idle scheduling settings (defaults measured on Microsoft Agent 6.1).
public struct IdleOptions: Sendable {
    public var enabled = true
    public var firstDelayMs = 4000.0
    public var intervalMs = 4000.0
    /// Idle animations at levels 1 and 2 before progressing to the next level.
    public var playsBeforeNextLevel = 10
    public init(enabled: Bool = true, firstDelayMs: Double = 4000, intervalMs: Double = 4000, playsBeforeNextLevel: Int = 10) {
        self.enabled = enabled; self.firstDelayMs = firstDelayMs; self.intervalMs = intervalMs; self.playsBeforeNextLevel = playsBeforeNextLevel
    }
    var isValid: Bool { firstDelayMs.isFinite && firstDelayMs >= 0 && intervalMs.isFinite && intervalMs >= 0 && playsBeforeNextLevel >= 1 }
}

/// Movement settings. `speed` is in logical units per second; 0 or less moves instantly.
public struct MovementOptions: Sendable {
    public var speed = 400.0
    public var maxDurationMs = 60_000.0
    public init(speed: Double = 400, maxDurationMs: Double = 60_000) { self.speed = speed; self.maxDurationMs = maxDurationMs }
}

/// Session settings of a `CharacterAgent`. Nothing here is written into the character's metadata.
public struct AgentOptions {
    /// The time source of `advance()` and of every submission (default: a new `SystemClock`).
    public var clock: AgentClock?
    /// Seed of the agent's `AgentRandom` (ignored when `random` is set).
    public var seed: Int64 = 0
    public var random: RandomSource?
    /// Creates the sound-effect output. Nil: effects are timed but not heard.
    public var audio: (() -> AudioSink)?
    /// Creates the speech output (a second voice). Nil: uses `audio`.
    public var speechAudio: (() -> AudioSink)?
    /// Frame sound effects are selected and their durations extend requests.
    public var soundEffects = true
    public var speech: SpeechProvider?
    public var speechOptions = SpeechOptions()
    public var idle = IdleOptions()
    public var balloon = BalloonOptions()
    public var movement = MovementOptions()
    public var initialVisibility = AgentVisibility.hidden
    public var initialPosition = AgentPoint.zero
    public var scale = 1.0
    public var resources = ResourceBudget()
    public var limits = AgentLimits()
    /// Display name for logs (default: the character's name).
    public var name: String?
    public init() {}
}

/// Descriptive metadata of the loaded character.
public struct AgentCharacterInfo: Sendable {
    public let name: String
    public let description: String
    public let width: Int
    public let height: Int
    public let style: UInt32
    public let tts: TtsMetadata?
    public let balloon: BalloonMetadata?
    public let ttsProblem: String?
    public let balloonProblem: String?
    public var hasTts: Bool { CharacterStyle.hasTts(style) }
    public var hasBalloon: Bool { CharacterStyle.hasBalloon(style) }
}

/// What a host presents for one agent at the current time.
public struct AgentFrame: Hashable, Sendable {
    /// Source animation index of the shown frame, or −1.
    public let animation: Int
    /// Source frame index of the shown frame, or −1.
    public let frame: Int
    /// The mouth overlay to apply (speech lip-sync), or nil.
    public let mouth: MouthShape?
    /// The shown frame has no image layers: nothing is drawn.
    public let blank: Bool
    /// False while hidden.
    public let visible: Bool
    /// Top-left corner of the character in logical units.
    public let position: AgentPoint
    public let scale: Double
    public let width: Int
    public let height: Int
    /// True when there is a frame to draw.
    public var hasImage: Bool { visible && !blank && animation >= 0 && frame >= 0 }
    public init(animation: Int, frame: Int, mouth: MouthShape?, blank: Bool, visible: Bool, position: AgentPoint, scale: Double, width: Int, height: Int) {
        self.animation = animation; self.frame = frame; self.mouth = mouth; self.blank = blank; self.visible = visible; self.position = position
        self.scale = scale; self.width = width; self.height = height
    }
}

/// The speech an agent presents now.
public struct SpeechState: Sendable {
    public let requestId: Int64
    public let text: String
    public let startedAtMs: Double
    public let durationMs: Double
    public let voice: String?
    public let lipSync: LipSyncSource
    public let mouth: MouthShape?
    public let revealedLength: Int
    public let hasAudio: Bool
}

/// Thrown by calls on a disposed agent.
public struct AgentDisposedError: Error, CustomStringConvertible, Sendable {
    public init() {}
    public var description: String { "The agent was disposed." }
}

private final class AgentIds: @unchecked Sendable {
    // @unchecked: `next` is only accessed while holding `gate`.
    static let shared = AgentIds()
    private let gate = NSLock(); private var next = 0
    func take() -> Int { gate.lock(); defer { gate.unlock() }; next += 1; return next }
}

/// One running character: it owns the request scheduler (one FIFO queue for every request kind), the random stream, visibility,
/// position, scale, idle scheduling, speech, lip-sync, the word balloon and typed events. It has no thread and no timer: hosts call
/// `advance()` from their render loop and present `currentFrame` (headless: `composeFrame()`).
///
/// Threading: every member is thread-safe (one recursive lock); events are returned to the thread that calls `advance`; request
/// continuations resume asynchronously.
public final class CharacterAgent: @unchecked Sendable {
    // @unchecked: all mutable state is guarded by `gate`.
    private let gate = NSRecursiveLock()
    private let options: AgentOptions
    private var pending: [(event: AgentEvent, position: Int)] = []
    private(set) var balloonController: BalloonController!
    private var idle: IdleBehavior!
    private var speechSink: AudioSink?
    private var visibilityStorage: AgentVisibility
    private var positionValue: AgentPoint
    private var scaleValue: Double
    private var now = 0.0, pausedAt = 0.0
    private var disposed = false, paused = false
    var move: MoveActivity?
    var speech: SpeakActivity?
    private var frameValue: AgentFrame!
    private var lastTraceValue: [AnimationEvent] = []
    private var provider: SpeechProvider?
    private var voiceDecision: SpeechVoiceDecision?
    private var voiceIdValue: String?
    private var speechEnabledValue: Bool?
    private var balloonEnabledValue: Bool
    private var speechRateValue: Int
    private var speechAudioStatusValue = "No speech audio yet."

    public let id: Int
    public let name: String
    public let source: CharacterSource
    public let info: AgentCharacterInfo
    public let clock: AgentClock
    /// Advanced: the bounded image and frame caches of this agent.
    public let resources: CharacterResources
    /// Advanced: the request scheduler (diagnostic trace, queue inspection).
    public let scheduler: AnimationScheduler
    /// Advanced: the sound-effect clips and voice.
    public let audio: AgentAudio
    public var character: Character { source.character }
    /// Called for every event, in time order, on the thread that calls `advance`.
    public var eventHandler: ((AgentEvent) -> Void)?

    /// Creates an agent for a character source.
    public init(source: CharacterSource, options: AgentOptions = AgentOptions()) throws {
        if !options.idle.isValid { throw InvalidArgumentError("Invalid idle options.") }
        if !options.scale.isFinite || options.scale <= 0 { throw InvalidArgumentError("Scale must be positive.") }
        self.source = source; self.options = options
        id = AgentIds.shared.take()
        clock = options.clock ?? SystemClock()
        name = options.name ?? source.character.names.first?.name ?? URL(fileURLWithPath: source.source).deletingPathExtension().lastPathComponent
        resources = CharacterResources(source: source, budget: options.resources)
        let characterRef = source.character
        audio = AgentAudio(createSink: options.audio ?? { NullAudioSink() }, character: { characterRef }, limits: options.limits)
        audio.enabled = options.soundEffects
        scheduler = try AnimationScheduler.create(source.character, random: options.random ?? AgentRandom(seed: options.seed), unavailable: source.unavailableAnimations)
        visibilityStorage = options.initialVisibility; positionValue = options.initialPosition; scaleValue = options.scale
        provider = options.speech; voiceIdValue = options.speechOptions.voiceId; speechEnabledValue = options.speechOptions.enabled
        speechRateValue = options.speechOptions.ratePercent
        let tts = CharacterMetadataCodec.tts(source.character), balloon = CharacterMetadataCodec.balloon(source.character)
        let localized = source.character.names.first { $0.language == 0x0409 } ?? source.character.names.first
        info = AgentCharacterInfo(name: localized?.name ?? "", description: localized?.description ?? "", width: Int(source.character.width),
                                  height: Int(source.character.height), style: source.character.style, tts: tts.value, balloon: balloon.value,
                                  ttsProblem: tts.problem, balloonProblem: balloon.problem)
        balloonEnabledValue = info.hasBalloon
        balloonController = BalloonController { [unowned self] kind, time in self.raise(kind, time) }
        idle = IdleBehavior(agent: self, options: options.idle)
        scheduler.idle = idle
        scheduler.effectDurationMs = { [unowned self] a, f in self.audio.effectDuration(a, f) }
        scheduler.requestChanged = { [unowned self] record in self.onRequestChanged(record) }
        scheduler.prepareAnimation = { [unowned self] index in self.prepareForStart(index) }
        now = clock.nowMs
        scheduler.startIdleReference(now) // idle counts from the agent's creation, not from time 0 (Runtime.md §12)
        updateFrame()
    }

    /// Opens a character from bytes and creates an agent for it.
    public convenience init(bytes: [UInt8], sourceName: String, options: AgentOptions = AgentOptions()) throws {
        try self.init(source: try CharacterFile.open(bytes, sourceName: sourceName), options: options)
    }
    /// Opens a character file and creates an agent for it.
    public convenience init(contentsOf url: URL, options: AgentOptions = AgentOptions()) throws {
        try self.init(source: try CharacterFile.open(contentsOf: url), options: options)
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T { gate.lock(); defer { gate.unlock() }; return try body() }

    // MARK: State

    /// The names of the animations, in file order.
    public var animationNames: [String] { character.animations.map { $0.name } }
    /// The states and the animations they list, in file order.
    public var states: [CharacterState] { character.states }
    public var visibility: AgentVisibility { locked { visibilityStorage } }
    /// True while the character is visible or appearing.
    public var isVisibleOrShowing: Bool { locked { visibilityStorage == .visible || visibilityStorage == .showing } }
    public var position: AgentPoint { locked { move?.positionAt(shown) ?? positionValue } }
    /// Presentation time: the pause time while paused, otherwise the current time.
    private var shown: Double { paused ? pausedAt : now }
    func frozen(_ time: Double) -> Double { paused ? min(time, pausedAt) : time }
    public var scale: Double {
        get { locked { scaleValue } }
        set {
            precondition(newValue.isFinite && newValue > 0, "Scale must be positive.")
            locked { if scaleValue == newValue { return }; scaleValue = newValue; raise(.scale(newValue), now); updateFrame() }
        }
    }
    public var isPaused: Bool { locked { paused } }
    public var balloon: BalloonState { locked { balloonController.state } }
    public var currentFrame: AgentFrame { locked { frameValue } }
    /// The idle level the next idle animation uses (1–3), or 0 when the character has no idle states.
    public var idleLevel: Int { locked { idle.level } }
    public var activeRequest: AgentRequest? { locked { scheduler.planOf(scheduler.activeRequestId)?.tag as? AgentRequest } }
    public var queuedRequests: [AgentRequest] { locked { scheduler.queuedIds.compactMap { scheduler.planOf($0)?.tag as? AgentRequest } } }
    /// The scheduler records of the latest `advance`.
    public var lastTrace: [AnimationEvent] { locked { lastTraceValue } }
    /// The speech currently presented (nil when not speaking).
    public var speechState: SpeechState? {
        locked {
            guard let s = speech?.state(shown) else { return nil }
            return paused ? SpeechState(requestId: s.requestId, text: s.text, startedAtMs: s.startedAtMs, durationMs: s.durationMs, voice: s.voice,
                                        lipSync: s.lipSync, mouth: nil, revealedLength: s.revealedLength, hasAudio: s.hasAudio) : s
        }
    }

    // MARK: Session settings

    public var idleEnabled: Bool { get { locked { idle.enabled } } set { locked { idle.setEnabled(newValue, now) } } }
    public var idleOptions: IdleOptions {
        get { locked { idle.options } }
        set { precondition(newValue.isValid, "Invalid idle options."); locked { idle.options = newValue } }
    }
    /// Frame sound effects play (session setting).
    public var soundEffects: Bool { get { locked { audio.enabled } } set { locked { audio.enabled = newValue } } }
    /// Word balloons for Speak/Think (default: the character's Style balloon bit).
    public var balloonEnabled: Bool { get { locked { balloonEnabledValue } } set { locked { balloonEnabledValue = newValue } } }
    public var speechProvider: SpeechProvider? { get { locked { provider } } set { locked { provider = newValue; voiceDecision = nil } } }
    /// Explicit modern voice (nil = choose by the character's legacy language and gender).
    public var voiceId: String? { get { locked { voiceIdValue } } set { locked { voiceIdValue = newValue; voiceDecision = nil } } }
    /// Speak synthesizes audio (nil = follow the character's Style TTS bit).
    public var speechEnabled: Bool? { get { locked { speechEnabledValue } } set { locked { speechEnabledValue = newValue } } }
    /// Speaking rate of later Speak requests in percent of the voice's normal rate (session setting, 10…1000).
    public var speechRatePercent: Int {
        get { locked { speechRateValue } }
        set { locked { speechRateValue = min(max(newValue, 10), 1000) } }
    }
    /// The voice Speak uses now, and why.
    public var currentVoiceDecision: SpeechVoiceDecision { locked { decide() } }
    /// What happened to the latest speech audio.
    public var speechAudioStatus: String { locked { speechAudioStatusValue } }
    /// Whether speech audio has an output.
    public var hasSpeechOutput: Bool { options.speechAudio != nil || options.audio != nil }

    private func decide() -> SpeechVoiceDecision {
        if let voiceDecision { return voiceDecision }
        guard let provider else {
            let d = SpeechVoiceDecision(voice: nil, reason: "No speech provider is configured; Speak shows the balloon and approximate mouth movement without audio.")
            voiceDecision = d; return d
        }
        let d: SpeechVoiceDecision
        do { d = SpeechVoiceSelector.select(try provider.voices(), legacy: info.tts, explicitVoiceId: voiceIdValue) }
        catch { d = SpeechVoiceDecision(voice: nil, reason: "Speech provider \(provider.name) failed to list voices: \(error)") }
        voiceDecision = d; return d
    }

    // MARK: Requests

    /// Plays an animation (matched ignoring case).
    @discardableResult public func play(_ animation: String, interrupt: Bool = false) throws -> AgentRequest {
        try submit(.play, animation, interrupt: interrupt) { h in
            let p = RequestPlan(kind: .play, name: animation); p.animation = animation; p.tag = h
            p.refusal = self.check(animation); p.refusalCode = RequestFailureCodes.resource
            return p
        }
    }
    /// Plays one animation of a state, chosen when the request starts. State requests are interruptible.
    @discardableResult public func playState(_ state: String, interrupt: Bool = false) throws -> AgentRequest {
        let key = stateKey(state)
        return try submit(.state, state, interrupt: interrupt) { h in
            let p = RequestPlan(kind: .state, name: state); p.stateName = key ?? state; p.tag = h; p.interruptible = true
            p.refusal = key == nil ? "Unknown state: " + state : self.usableAnimations(key!).isEmpty ? "State \(key!) has no usable animation." : nil
            p.refusalCode = key == nil ? RequestFailureCodes.unknownState : RequestFailureCodes.stateUnusable
            p.chooseAnimation = { [unowned self] _ in self.chooseState(key!) }
            return p
        }
    }
    /// Shows the character: the Showing state animation (unless `fast` or missing), then visible.
    @discardableResult public func show(fast: Bool = false) throws -> AgentRequest { try submitVisibility(true, fast) }
    /// Hides the character: the Hiding state animation (unless `fast` or missing), then hidden.
    @discardableResult public func hide(fast: Bool = false) throws -> AgentRequest { try submitVisibility(false, fast) }
    private func submitVisibility(_ show: Bool, _ fast: Bool) throws -> AgentRequest {
        let activity = VisibilityActivity(agent: self, show: show)
        return try submit(show ? .show : .hide, show ? "Show" : "Hide", interrupt: false) { h in
            let p = RequestPlan(kind: show ? .show : .hide, name: show ? "Show" : "Hide"); p.tag = h; p.activity = activity
            p.chooseAnimation = { _ in activity.choose(fast: fast) }
            return p
        }
    }
    /// Moves the top-left corner to (`x`, `y`) at `speed` units per second (nil = the default speed; ≤ 0 = instantly), playing the
    /// directional Moving state.
    @discardableResult public func moveTo(x: Double, y: Double, speed: Double? = nil) throws -> AgentRequest {
        if !x.isFinite || !y.isFinite { throw InvalidArgumentError("The target must be finite.") }
        let v = speed ?? options.movement.speed
        if v.isNaN { throw InvalidArgumentError("The speed must be a number.") }
        let activity = MoveActivity(agent: self, target: AgentPoint(x: x, y: y), speed: v, maxDurationMs: options.movement.maxDurationMs)
        let name = "MoveTo \(x),\(y)"
        return try submit(.move, name, interrupt: false) { h in
            let p = RequestPlan(kind: .move, name: name); p.tag = h; p.activity = activity; p.holdUntilActivityDone = true
            p.chooseAnimation = { ctx in activity.choose(ctx.timeMs) }
            return p
        }
    }
    /// Gestures toward (`x`, `y`) with the character-relative Gesturing state (a point on the screen's left is the character's right).
    @discardableResult public func gestureAt(x: Double, y: Double) throws -> AgentRequest {
        if !x.isFinite || !y.isFinite { throw InvalidArgumentError("The target must be finite.") }
        let name = "GestureAt \(x),\(y)"
        return try submit(.gesture, name, interrupt: false) { h in
            let p = RequestPlan(kind: .gesture, name: name); p.tag = h
            p.chooseAnimation = { [unowned self] ctx in
                guard let state = self.gestureState(AgentPoint(x: x, y: y), ctx.timeMs), self.visibilityStorage != .hidden else { return nil }
                return self.chooseState(state)
            }
            return p
        }
    }
    /// Speaks `text`: synthesized audio when speech is enabled and a provider is configured, lip-sync, the balloon, and the Speaking state
    /// when the shown frame has no mouth overlays.
    @discardableResult public func speak(_ text: String, options speak: SpeakOptions = SpeakOptions()) throws -> AgentRequest {
        try checkText(text)
        return try speakCore(text, nil, speak, .speech)
    }
    /// Speaks pre-recorded audio with optional cues.
    @discardableResult public func speak(_ content: SpeechContent, options speak: SpeakOptions = SpeakOptions()) throws -> AgentRequest {
        try checkText(content.text)
        return try speakCore(content.text, content, speak, .speech)
    }
    /// Speaks recorded speech from encoded audio with a declared duration (extension R3, Runtime.md §16.5): the speech is timed by
    /// `audio.durationMs` only (balloon, completion, the held Speaking animation, idle), the mouth follows the spelling approximation, and
    /// the encoded audio goes to the speech output (`EncodedAudioSink`). A platform that cannot decode or play it changes nothing logical:
    /// the speech is silent and one `speech-audio` runtime error is raised. Text over the limit is misuse (`InvalidArgumentError`).
    @discardableResult public func speak(_ text: String, audio: EncodedAudio, options speak: SpeakOptions = SpeakOptions()) throws -> AgentRequest {
        try checkText(text)
        return try speakCore(text, nil, speak, .speech, encoded: audio)
    }
    /// Shows `text` in a thought balloon (no audio, no lip-sync), paced by reading time.
    @discardableResult public func think(_ text: String, interrupt: Bool = false) throws -> AgentRequest {
        try checkText(text)
        return try speakCore(text, nil, SpeakOptions(interrupt: interrupt), .thought)
    }
    private func speakCore(_ text: String, _ content: SpeechContent?, _ speak: SpeakOptions, _ kind: BalloonKind, encoded: EncodedAudio? = nil) throws -> AgentRequest {
        let requestKind: RequestKind = kind == .thought ? .think : .speak
        let units = Array(text.utf16)
        let name = (kind == .thought ? "Think: " : "Speak: ") + (units.count > 40 ? String(decoding: units[0..<40], as: UTF16.self) + "…" : text)
        return try submit(requestKind, name, interrupt: speak.interrupt) { h in
            let activity = SpeakActivity(agent: self, handle: h, text: text, kind: kind, content: content, showBalloon: speak.balloon ?? self.balloonEnabledValue,
                                         pacing: self.options.balloon, encoded: encoded)
            if kind == .speech && content == nil && encoded == nil {
                activity.startSynthesis(self.usesSpeech() ? self.provider : nil, voice: self.decide().voice, rate: self.speechRateValue)
            }
            let p = RequestPlan(kind: requestKind, name: name); p.tag = h; p.activity = activity; p.holdUntilActivityDone = true
            p.chooseAnimation = { [unowned self] ctx in
                if kind == .thought || self.visibilityStorage == .hidden || self.canSpeakOn(ctx.shownAnimation, ctx.shownFrame) { return nil }
                return self.stateKey("Speaking").flatMap { self.chooseState($0) }
            }
            return p
        }
    }
    private func usesSpeech() -> Bool { provider != nil && (speechEnabledValue ?? info.hasTts) }
    /// Why Speak would present speech without audio now (nil when it synthesizes audio and has an output).
    public var speechAudioProblem: String? { locked { speechAudioProblemCore() } }
    func speechAudioProblemCore() -> String? {
        if provider == nil { return "No speech provider is configured (speech audio off); paced without audio." }
        if speechEnabledValue == false { return "Speech audio off for this session; paced without audio." }
        if speechEnabledValue == nil && !info.hasTts { return "Speech audio off: the character's Style has TTS off and speechEnabled is not set; paced without audio." }
        if !hasSpeechOutput { return "Speech audio off: no speech audio output is configured." }
        return nil
    }
    /// A Speak started without audio: causes the host did not choose are runtime errors, so silence is never reported as playback.
    func reportNoSpeechAudio(_ time: Double, requestId: Int64, note: String) {
        speechAudioStatusValue = "No speech audio for #\(requestId): \(note)"
        if speechEnabledValue != false && (provider == nil || (speechEnabledValue == nil && !info.hasTts)) {
            raise(.runtimeError(source: "speech-audio", message: speechAudioStatusValue), time)
        }
    }
    private func checkText(_ text: String) throws {
        if text.utf16.count > options.balloon.maxTextLength { throw InvalidArgumentError("Text exceeds \(options.balloon.maxTextLength) characters.") }
    }
    /// Holds this agent's queue until `request` (of any agent) is terminal.
    @discardableResult public func wait(for request: AgentRequest) throws -> AgentRequest {
        let activity = WaitActivity(target: request)
        let name = "Wait #\(request.id) (\(request.agent?.name ?? "?"))"
        return try submit(.wait, name, interrupt: false, waitTarget: request) { h in
            let p = RequestPlan(kind: .wait, name: name); p.tag = h; p.activity = activity
            return p
        }
    }

    /// The longest timed wait (`wait(milliseconds:interrupt:)`), in milliseconds.
    public static let maxWaitMs = 600_000
    /// A timed Wait request (extension R1, Runtime.md §4.6): occupies this agent's queue for `milliseconds` from its start, then completes
    /// (kind `.wait`, no animation). `wait(milliseconds: 0)` on an empty queue completes inside this call. Like every request it can be
    /// cancelled, interrupted, stopped and paused; the agent does not idle while it waits.
    /// - Parameters:
    ///   - milliseconds: 0 … `maxWaitMs`; another value is misuse (the call throws `InvalidArgumentError` and submits nothing).
    ///   - interrupt: cancel the running request and the queue first (Runtime.md §4.2).
    @discardableResult public func wait(milliseconds: Int, interrupt: Bool = false) throws -> AgentRequest {
        if milliseconds < 0 || milliseconds > Self.maxWaitMs { throw InvalidArgumentError("A timed wait lasts 0 to \(Self.maxWaitMs) ms.") }
        let name = "Wait \(milliseconds) ms"
        return try submit(.wait, name, interrupt: interrupt) { h in
            let p = RequestPlan(kind: .wait, name: name); p.tag = h; p.activity = TimedWaitActivity(milliseconds: milliseconds)
            return p
        }
    }

    private func submit(_ kind: RequestKind, _ name: String, interrupt: Bool, waitTarget: AgentRequest? = nil,
                        _ build: (AgentRequest) -> RequestPlan) throws -> AgentRequest {
        try locked {
            if disposed { throw AgentDisposedError() }
            let t = nowTime()
            let handle = AgentRequest(agent: self, kind: kind, name: name, waitTarget: waitTarget)
            scheduler.submit(build(handle), t, interrupt: interrupt)
            scheduler.update(t) // work due at the submission time
            updateFrame()
            return handle
        }
    }
    /// Cancels one request of this agent.
    @discardableResult public func cancel(_ request: AgentRequest) -> Bool {
        guard request.agent === self else { return false }
        return locked {
            if disposed || request.id == 0 { return false }
            let done = scheduler.cancel(request.id, nowTime()); updateFrame(); return done
        }
    }
    /// Gracefully cancels queued and running requests of `kinds` (default: all but Show/Hide). Returns the number cancelled.
    @discardableResult public func stopAll(_ kinds: RequestKind = .stopAllDefault) -> Int {
        locked { if disposed { return 0 }; let n = scheduler.stopAll(nowTime(), kinds: kinds); updateFrame(); return n }
    }
    public func pause() {
        locked {
            if disposed || paused { return }
            let t = nowTime(); scheduler.pause(t); paused = true; pausedAt = t
            speech?.pause(); updateFrame()
        }
    }
    public func resume() {
        locked {
            if disposed || !paused { return }
            let t = nowTime(); scheduler.resume(t); paused = false
            balloonController.shift(t - pausedAt); speech?.resume(t); updateFrame()
        }
    }
    /// Cancels every request immediately (no exit path, no return), stops speech and sounds and hides the balloon. Visibility, position
    /// and scale are kept.
    public func reset() { locked { if !disposed { resetCore(nowTime(), .cancelledByCaller) } } }
    private func resetCore(_ t: Double, _ reason: RequestEndReason) {
        now = t
        scheduler.cancelAll(t, reason: reason)
        paused = false
        audio.player?.stop()
        stopSpeechAudio()
        balloonController.hide(t)
        updateFrame()
    }
    /// Sets the position immediately (not queued). A running MoveTo continues from here to its target.
    public func setPosition(x: Double, y: Double) throws {
        if !x.isFinite || !y.isFinite { throw InvalidArgumentError("The position must be finite.") }
        locked {
            let t = nowTime(); positionValue = AgentPoint(x: x, y: y); move?.restart(t, positionValue)
            raise(.position(positionValue), t); updateFrame()
        }
    }
    /// Hides the balloon now.
    public func dismissBalloon() { locked { balloonController.hide(nowTime()) } }

    // MARK: Time

    /// Advances to the clock's current time and returns the events since the previous call, in time order.
    @discardableResult public func advance() -> [AgentEvent] { advance(to: clock.nowMs) }
    /// Advances the agent to `time` (monotonic) and returns the events since the previous call, in time order.
    @discardableResult public func advance(to time: Double) -> [AgentEvent] {
        let (batch, handler): ([AgentEvent], ((AgentEvent) -> Void)?) = locked {
            if disposed { return ([], nil) }
            now = max(time, scheduler.clockMs)
            scheduler.update(now)
            let trace = scheduler.drainEvents(); lastTraceValue = trace
            if !trace.isEmpty { audio.process(trace, now: now) }
            if !paused { speech?.tick(now); balloonController.tick(now) }
            balloonController.move(balloonAnchor())
            // Causal order: a service event follows the scheduler records emitted before it; then a stable sort by logical time.
            var batch = [AgentEvent](); var next = 0
            for i in 0...trace.count {
                while next < pending.count && pending[next].position <= i { batch.append(pending[next].event); next += 1 }
                if i < trace.count { batch.append(contentsOf: AgentEvent.fromTrace(trace[i], scheduler: scheduler, character: character, agentId: id)) }
            }
            while next < pending.count { batch.append(pending[next].event); next += 1 }
            pending.removeAll()
            batch = batch.enumerated().sorted { $0.element.timeMs < $1.element.timeMs || ($0.element.timeMs == $1.element.timeMs && $0.offset < $1.offset) }.map { $0.element }
            updateFrame()
            return (batch, eventHandler)
        }
        if let handler { for e in batch { handler(e) } }
        return batch
    }
    /// The earliest logical time at which this agent has scheduled work that it has not processed, or nil when it has none (extension R2,
    /// Runtime.md §4.7). Work is: the end of the frame being shown (also on exit paths, returns and held animations), the end of the
    /// sound-effect clips a finished animation waits for, a request's activity (a movement's end, a timed wait's end, a speech word, mouth
    /// change or end, a speech that is ready to start after its synthesis finished), the due time of the next idle request and the
    /// balloon's hide time; and, at the processed time, the events and sound cues a call recorded that only `advance` delivers and starts.
    /// A paused agent has only the last; a disposed agent has none.
    ///
    /// The *processed time* of an agent is the latest time it has been advanced to or that a call on it has read from its clock (a
    /// submission, cancellation or pause processes the scheduler up to the clock's time). Every value is at least that time; it equals it
    /// only when work became due without logical time passing (a call recorded events, a speech provider or another agent's request
    /// finished after this agent processed that time), and `advance` at that time processes it. It is a read-only query: stepping a
    /// manual clock only to these times produces exactly the events of stepping it in 1 ms steps.
    public func nextDueTime() -> Double? {
        locked {
            if disposed { return nil }
            if !pending.isEmpty || scheduler.pendingEventCount > 0 { return now } // undelivered events and unstarted sound cues
            var due = scheduler.nextDue()
            if !paused {
                if let t = speech?.nextDue(), due == nil || t < due! { due = t }
                if let t = balloonController.hideAt, due == nil || t < due! { due = t }
            }
            return due.map { max($0, now) }
        }
    }
    private func nowTime() -> Double { let t = clock.nowMs; now = max(max(t, now), scheduler.clockMs); return now }
    var hostNow: Double { now }

    // MARK: Presentation

    private func updateFrame() {
        let a = scheduler.presentedAnimationIndex, f = scheduler.presentedFrameIndex
        let valid = a >= 0 && a < character.animations.count && f >= 0 && f < character.animations[a].frames.count
        let blank = valid && character.animations[a].frames[f].layers.isEmpty
        var mouth: MouthShape?
        if valid && !blank && !paused, let s = speech?.mouthAt(now), canDrawMouth(a, f, s) { mouth = s }
        frameValue = AgentFrame(animation: valid ? a : -1, frame: valid ? f : -1, mouth: mouth, blank: blank, visible: visibilityStorage != .hidden,
                                position: move?.positionAt(shown) ?? positionValue, scale: scaleValue, width: Int(character.width), height: Int(character.height))
    }
    /// Composes `currentFrame` (headless hosts; nil when nothing is shown).
    public func composeFrame() throws -> RgbaBitmap? {
        let f = currentFrame
        if !f.hasImage { return nil }
        if let m = f.mouth { return try resources.composeMouthFrame(f.animation, f.frame, m) }
        return try resources.composeFrame(f.animation, f.frame)
    }
    private func balloonAnchor() -> AgentPoint {
        let p = move?.positionAt(shown) ?? positionValue
        return AgentPoint(x: p.x + Double(character.width) * scaleValue / 2, y: p.y)
    }

    // MARK: Services used by activities (called under the lock, inside scheduler updates)

    func raise(_ kind: AgentEventKind, _ time: Double) { pending.append((AgentEvent(timeMs: time, agentId: id, kind: kind), scheduler.pendingEventCount)) }
    func setVisibility(_ time: Double, _ value: AgentVisibility) {
        if visibilityStorage == value { return }
        visibilityStorage = value; raise(.visibility(value), time)
        if value == .hidden { balloonController.hide(time) }
    }
    var visibilityState: AgentVisibility { visibilityStorage }
    func positionAt(_ time: Double) -> AgentPoint { move?.positionAt(time) ?? positionValue }
    func endMove(_ activity: MoveActivity, _ at: AgentPoint) { if move === activity { move = nil }; positionValue = at }
    var balloonStyle: BalloonStyle { BalloonStyle.forCharacter(style: character.style, balloon: info.balloon) }
    var anchor: AgentPoint { balloonAnchor() }
    /// The first state (file order) whose name equals `state` ignoring case.
    func stateKey(_ state: String) -> String? { character.stateKey(state) }
    /// The distinct usable animations of a state (by resolved name, first occurrence order).
    func usableAnimations(_ stateKey: String) -> [String] {
        guard let list = character.state(named: stateKey)?.animations else { return [] }
        var seen = Set<Int>(); var result = [String]()
        for n in list { let i = scheduler.indexOf(n); if i >= 0 && seen.insert(i).inserted { result.append(character.animations[i].name) } }
        return result
    }
    /// A draw in [0, count) from the agent's random stream (an invalid scripted sample selects 0).
    func drawIndex(_ count: Int) -> Int {
        let r = scheduler.random.nextInt(count)
        return r >= 0 && r < count ? r : 0
    }
    /// One animation of a state: the only usable one, or one random draw among several.
    func chooseState(_ stateKey: String) -> String? {
        let usable = usableAnimations(stateKey)
        switch usable.count { case 0: return nil; case 1: return usable[0]; default: return usable[drawIndex(usable.count)] }
    }
    /// Character-relative gesture direction with the Gesture* spelling as fallback.
    func gestureState(_ target: AgentPoint, _ time: Double) -> String? {
        let p = positionAt(time)
        let dx = target.x - (p.x + Double(character.width) * scaleValue / 2), dy = target.y - (p.y + Double(character.height) * scaleValue / 2)
        if dx == 0 && dy == 0 { return nil }
        let direction = abs(dx) >= abs(dy) ? (dx > 0 ? "Left" : "Right") : (dy < 0 ? "Up" : "Down")
        return stateKey("Gesturing" + direction) ?? stateKey("Gesture" + direction)
    }
    func check(_ animation: String) -> String? {
        let index = scheduler.indexOf(animation)
        if index < 0 { return nil } // the scheduler reports the unknown or unavailable animation
        return prepareForStart(index)
    }
    /// The resource check of a whole-animation decode (memoized) and the sound clips of one animation.
    private func prepareForStart(_ animation: Int) -> String? {
        do {
            try resources.checkAnimation(animation)
            try audio.prepare(source, animations: [animation])
            return nil
        } catch { return "Cannot prepare \(character.animations[animation].name): \(error)" }
    }
    func canSpeakOn(_ animation: Int, _ frame: Int) -> Bool {
        animation >= 0 && frame >= 0 && MouthShape.allCases.contains { canDrawMouth(animation, frame, $0) }
    }
    func canDrawMouth(_ animation: Int, _ frame: Int, _ shape: MouthShape) -> Bool {
        guard animation >= 0 && animation < character.animations.count && frame >= 0 && frame < character.animations[animation].frames.count else { return false }
        let f = character.animations[animation].frames[frame]
        if f.mouthOverlayBytes.isEmpty { return false }
        guard let records = try? MouthOverlayRecord.read(f.mouthOverlayBytes) else { return false }
        return MouthEligibility.check(records, shape: shape.rawValue, layerCount: f.layers.count, imageCount: character.images.count).canDraw
    }
    func playSpeech(_ clip: WaveAudio, start: Double) {
        if speechSink == nil { speechSink = (options.speechAudio ?? options.audio)?() }
        guard let sink = speechSink else {
            speechAudioStatusValue = "Speech audio not played: no speech audio output is configured."
            raise(.runtimeError(source: "speech-audio", message: speechAudioStatusValue), start)
            return
        }
        let offset = max(0, now - start)
        if offset < clip.durationMs { sink.stop(); sink.play(clip, offsetMs: offset); speechAudioStatusValue = "Speech audio sent to the output from \(Int(offset)) ms." }
        else {
            speechAudioStatusValue = "Speech audio skipped: it started \(Int(offset)) ms late, after its end."
            raise(.runtimeError(source: "speech-audio", message: speechAudioStatusValue), start)
        }
    }
    func stopSpeechAudio() { speechSink?.stop() }
    /// Sends encoded speech audio to the speech output at the offset of the logical time (R3). `time` is the logical time of this start
    /// (the speech start, or the resume time). Nothing here changes logical behavior: a problem only makes the speech silent and raises at
    /// most one `speech-audio` runtime error per speech.
    func playEncodedSpeech(_ speech: SpeakActivity, _ audio: EncodedAudio, start: Double, time: Double) {
        if speech.duration <= 0 { return } // nothing to hear: a declared duration of 0 sends nothing and reports nothing
        let problem: String?
        if speechSink == nil { speechSink = (options.speechAudio ?? options.audio)?() }
        let offset = max(0, now - start)
        if let sink = speechSink {
            if offset >= speech.duration { problem = "it would start \(Int(offset.rounded())) ms late, after the end of the speech; skipped" }
            else if let output = sink as? EncodedAudioSink {
                let playback = EncodedPlayback(agent: self, speech: speech)
                sink.stop()
                output.playEncoded(audio, offsetMs: offset, problem: playback.report)
                problem = playback.endCall()
                if problem == nil {
                    speechAudioStatusValue = "Encoded \(audio.mediaType) speech audio sent to the output from \(Int(offset.rounded())) ms (declared \(audio.durationMs) ms)."
                }
            } else { problem = "the speech output cannot play encoded \(audio.mediaType) audio" }
        } else { problem = "no speech audio output is configured (AgentOptions.speechAudio/audio)" }
        if let problem { reportEncodedProblem(speech, time, problem) }
    }
    private func reportEncodedProblem(_ speech: SpeakActivity, _ time: Double, _ problem: String) {
        speechAudioStatusValue = "Encoded speech audio not played: " + problem
        if speech.audioProblemReported { return }
        speech.audioProblemReported = true
        raise(.runtimeError(source: "speech-audio", message: speechAudioStatusValue), time)
    }
    /// A problem the speech output reported after its play call returned (any thread): raised at the time this agent has processed, at
    /// most once per speech, and only while that speech is presented.
    fileprivate func reportEncodedProblemLater(_ speech: SpeakActivity, _ problem: String) {
        locked { if !disposed && speech.isPresenting { reportEncodedProblem(speech, now, problem) } }
    }
    /// The problem callback of one encoded play call: a report during the call belongs to the call's logical time; a later one
    /// (asynchronous decoding or playback) to the time processed when it arrives.
    private final class EncodedPlayback: @unchecked Sendable {
        // @unchecked: the mutable state is guarded by `sync`; the agent and speech are only used under the agent's lock.
        private let sync = NSLock()
        private weak var agent: CharacterAgent?
        private let speech: SpeakActivity
        private var inCall = true
        private var immediate: String?
        init(agent: CharacterAgent, speech: SpeakActivity) { self.agent = agent; self.speech = speech }
        var report: @Sendable (String) -> Void { { [self] problem in self.receive(problem) } }
        private func receive(_ problem: String) {
            let text = problem.isEmpty ? "the speech output reported a problem" : problem
            sync.lock()
            if inCall { if immediate == nil { immediate = text }; sync.unlock(); return }
            sync.unlock()
            agent?.reportEncodedProblemLater(speech, text)
        }
        func endCall() -> String? { sync.lock(); defer { sync.unlock() }; inCall = false; return immediate }
    }
    /// Stops the speech output now (an output-device loss; the speech request itself keeps its timing).
    public func stopSpeechOutput() { locked { stopSpeechAudio() } }

    private func onRequestChanged(_ record: AnimationRequest) {
        if let handle = scheduler.planOf(record.id)?.tag as? AgentRequest { handle.update(record) }
    }

    /// Cancels every request (reason disposed), completes every handle, stops speech and sounds and releases what the agent owns.
    /// Idempotent.
    public func dispose() {
        locked {
            if disposed { return }
            resetCore(nowTime(), .disposed)
            disposed = true
            speechSink?.close(); speechSink = nil
            audio.close()
            resources.close()
        }
    }
    public var isDisposed: Bool { locked { disposed } }
}
