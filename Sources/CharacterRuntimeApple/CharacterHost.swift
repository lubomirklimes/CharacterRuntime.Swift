// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import CoreGraphics
import CharacterRuntimeCore
#if canImport(UIKit)
import UIKit
#endif

/// Session settings of a character loaded by `CharacterHost`.
public struct CharacterOptions {
    /// Initial top-left position in points.
    public var position = CGPoint.zero
    /// Presentation scale (1 = one character pixel per point).
    public var scale = 1.0
    /// Initial visibility (characters start hidden, as in every CharacterRuntime host: call `show()`).
    public var visible = false
    /// Idle animations while the character is visible and has nothing to do.
    public var idle = true
    /// Frame sound effects.
    public var soundEffects = true
    /// Speech provider; nil uses the host's shared `speechProvider`.
    public var speech: SpeechProvider?
    /// Speak synthesizes audio. Nil follows the character's Style TTS bit; `true` lets a character without TTS metadata speak;
    /// `false` presents speech without audio (balloon and approximate lip-sync only).
    public var speechEnabled: Bool? = true
    /// Explicit voice identifier (`AVSpeechSynthesisVoice.identifier`); nil chooses by the character's legacy language and gender.
    public var voiceId: String?
    /// Speaking rate in percent of the voice's normal rate.
    public var speechRatePercent = 100
    /// Seed of the character's random stream.
    public var seed: Int64 = 0
    /// Byte budgets of decoded images and composed frames, and of presented images.
    public var resources = ResourceBudget()
    public var imageBudgetBytes = 32 * 1024 * 1024
    public init() {}
}

/// Why a host is suspended. Suspension is an operating-system or host matter, not a runtime request: suspended characters are paused
/// with the runtime's pause (their requests keep their state and continue on resumption), audio stops and display updates stop.
public enum HostSuspension: String, Sendable, CaseIterable {
    /// The application moved to the background.
    case application
    /// The system interrupted audio (for example a phone call).
    case audioInterruption
    /// The host application asked for it (`suspend(.host)`).
    case host
}

/// A lifecycle notification of a host.
public enum HostLifecycleEvent: Sendable, Equatable {
    case suspended(HostSuspension)
    case resumed(HostSuspension)
    /// The audio output route lost its device (for example headphones were unplugged); playing sounds were stopped.
    case audioRouteLost
    /// The system reported memory pressure; decoded images and composed frames were released (they are decoded again on demand).
    case memoryPressureReleasedCaches
}

/// Hosts characters on Apple platforms: one runtime clock, a main-run-loop timer that advances every character in a fixed order, Core
/// Graphics frame images, one shared AVAudioEngine and one shared speech provider. Presentation (windows, layers, views) is the
/// application's: observe `onFrame`/`onTick` and draw `HostedCharacter.image` or call `HostedCharacter.draw(in:)`.
///
/// On iOS the host suspends itself in the background and during audio interruptions, stops sounds when the output route is lost and
/// releases caches under memory pressure. It configures the shared `AVAudioSession` only with `AudioSessionPolicy.automatic` and only
/// when the application left it at the system default.
@MainActor
public final class CharacterHost {
    public let runtime: AgentHost
    public private(set) var characters: [HostedCharacter] = []
    /// The speech provider characters use unless their options name another one (pitch and volume apply to all of them).
    public let speechProvider: AVSpeechProvider
    /// The engine every character's effects and speech play through.
    public let audioOutput = AudioEngineOutput()
    /// Receives every event of every character after each tick.
    public var onEvents: (([AgentEvent]) -> Void)?
    /// Called after every tick (frames, balloons and positions may have changed).
    public var onTick: (() -> Void)?
    /// Receives suspension, resumption, route and memory notifications.
    public var onLifecycle: ((HostLifecycleEvent) -> Void)?
    public let frameRate: Double
    /// Active suspension reasons; the host runs when this is empty.
    public private(set) var suspensions: Set<HostSuspension> = []
    private var pausedBySuspension: [ObjectIdentifier] = []
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var disposed = false

    public init(frameRate: Double = 60, clock: AgentClock = SystemClock(), audioSession: AudioSessionPolicy = .automatic,
                speechProvider: AVSpeechProvider = AVSpeechProvider()) {
        self.frameRate = frameRate
        self.speechProvider = speechProvider
        runtime = AgentHost(clock: clock)
        AudioSessionSupport.configure(audioSession)
        observeSystem()
    }

    /// Opens a character file (off the main thread) and adds it to the host.
    public func loadCharacter(from url: URL, options: CharacterOptions = CharacterOptions()) async throws -> HostedCharacter {
        let source = try await Task.detached(priority: .userInitiated) { () throws -> CharacterSource in
            // Files from document providers need security-scoped access while they are read.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try CharacterFile.open(contentsOf: url)
        }.value
        return try add(source, options: options)
    }
    /// Adds a character from bytes in memory.
    public func loadCharacter(bytes: [UInt8], name: String, options: CharacterOptions = CharacterOptions()) throws -> HostedCharacter {
        try add(try CharacterFile.open(bytes, sourceName: name), options: options)
    }
    /// Adds another instance of an already opened character (shares nothing mutable with it; the file is not read again).
    public func loadCharacter(source: CharacterSource, options: CharacterOptions = CharacterOptions()) throws -> HostedCharacter {
        try add(source, options: options)
    }

    private func add(_ source: CharacterSource, options: CharacterOptions) throws -> HostedCharacter {
        if disposed { throw AgentDisposedError() }
        var o = runtime.options()
        o.seed = options.seed; o.scale = options.scale
        o.initialPosition = AgentPoint(x: Double(options.position.x), y: Double(options.position.y))
        o.initialVisibility = options.visible ? .visible : .hidden
        o.idle = IdleOptions(enabled: options.idle); o.soundEffects = options.soundEffects
        let output = audioOutput
        o.audio = { AVAudioSink(output: output) }; o.speechAudio = { AVAudioSink(output: output) }
        o.speech = options.speech ?? speechProvider
        o.speechOptions = SpeechOptions(voiceId: options.voiceId, enabled: options.speechEnabled, ratePercent: options.speechRatePercent)
        o.resources = options.resources
        let agent = try runtime.add(try CharacterAgent(source: source, options: o))
        let character = HostedCharacter(agent: agent, renderer: FrameRenderer(resources: agent.resources, budgetBytes: options.imageBudgetBytes))
        characters.append(character)
        if !suspensions.isEmpty { agent.pause(); pausedBySuspension.append(ObjectIdentifier(agent)) }
        start()
        return character
    }

    /// Removes a character: its requests are cancelled, its audio stopped and its caches released.
    public func remove(_ character: HostedCharacter) {
        guard characters.contains(where: { $0 === character }) else { return }
        characters.removeAll { $0 === character }
        pausedBySuspension.removeAll { $0 == ObjectIdentifier(character.agent) }
        runtime.unload(character.agent)
        character.release()
        if characters.isEmpty { stop() }
    }

    /// Starts the presentation timer (idempotent; not while suspended).
    public func start() {
        guard timer == nil, suspensions.isEmpty, !disposed else { return }
        // The timer runs on the main run loop; it invalidates itself once the host is gone.
        let t = Timer(timeInterval: 1 / frameRate, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated { if let self { self.tick() } else { timer.invalidate() } }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    /// Stops the presentation timer.
    public func stop() { timer?.invalidate(); timer = nil }

    /// Advances every character to the clock's time and refreshes the images of characters whose frame changed.
    public func tick() {
        let events = runtime.advance()
        for c in characters { c.refresh() }
        if !events.isEmpty { onEvents?(events) }
        onTick?()
    }

    /// Suspends the host for `reason`: display updates stop, sounds stop and every character that is not already paused is paused with the
    /// runtime's pause. Requests are not cancelled.
    public func suspend(_ reason: HostSuspension = .host) {
        guard !disposed, !suspensions.contains(reason) else { return }
        let first = suspensions.isEmpty
        suspensions.insert(reason)
        if first {
            tick()
            stop()
            for c in characters where !c.agent.isPaused {
                c.agent.pause(); pausedBySuspension.append(ObjectIdentifier(c.agent))
            }
            for c in characters { c.agent.audio.player?.stop() }
            tick()
        }
        onLifecycle?(.suspended(reason))
    }
    /// Ends the suspension `reason`; when no reason remains, the characters the suspension paused resume and display updates restart.
    public func resume(_ reason: HostSuspension = .host) {
        guard suspensions.remove(reason) != nil else { return }
        if suspensions.isEmpty {
            let paused = Set(pausedBySuspension); pausedBySuspension = []
            for c in characters where paused.contains(ObjectIdentifier(c.agent)) { c.agent.resume() }
            if !characters.isEmpty { start() }
            tick()
        }
        onLifecycle?(.resumed(reason))
    }

    /// Releases decoded images and composed frames of every character (they are decoded again on demand).
    public func releaseCaches() {
        for c in characters { c.renderer.clear(); c.agent.resources.invalidate() }
    }

    /// Removes every character, stops the timer and the audio engine and stops observing the system. Idempotent.
    public func dispose() {
        if disposed { return }
        for c in characters { remove(c) }
        stop()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        audioOutput.close()
        runtime.dispose()
        disposed = true
    }
    public var isDisposed: Bool { disposed }

    private func observeSystem() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ object: Any? = nil, _ body: @escaping @MainActor (CharacterHost, Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { if let self { body(self, note) } }
            })
        }
        #if canImport(UIKit) && !os(watchOS)
        on(UIApplication.didEnterBackgroundNotification) { host, _ in host.suspend(.application) }
        on(UIApplication.willEnterForegroundNotification) { host, _ in host.resume(.application) }
        on(UIApplication.didReceiveMemoryWarningNotification) { host, _ in host.releaseCaches(); host.onLifecycle?(.memoryPressureReleasedCaches) }
        #endif
        #if os(iOS)
        on(AudioSessionSupport.interruptionNotification) { host, note in
            switch AudioSessionSupport.interruption(note) {
            case .began?: host.suspend(.audioInterruption)
            case .ended?: host.resume(.audioInterruption)
            case nil: break
            }
        }
        on(AudioSessionSupport.routeChangeNotification) { host, note in
            if AudioSessionSupport.deviceLost(note) {
                // Encoded speech that was playing is reported first (stopping the voice forgets its playback; R3, at most one error per speech).
                host.audioOutput.reportOutputProblem("the audio output device was lost")
                for c in host.characters { c.agent.audio.player?.stop(); c.agent.stopSpeechOutput() }
                host.onLifecycle?(.audioRouteLost)
            }
        }
        #endif
    }
}

/// One character of a `CharacterHost`, with asynchronous request methods. Each method submits a request and waits for its outcome; it
/// throws `AgentRequestError` when the request was cancelled or failed. The underlying `agent` offers the same requests as handles.
@MainActor
public final class HostedCharacter {
    public let agent: CharacterAgent
    public let renderer: FrameRenderer
    /// The current frame image (nil when nothing is shown).
    public private(set) var image: CGImage?
    /// The current frame description (position, scale, visibility, mouth).
    public private(set) var frame: AgentFrame
    /// The last presentation problem (nil when the last frame was presented).
    public private(set) var problem: String?
    /// Called after the frame or its image changed.
    public var onFrame: ((HostedCharacter) -> Void)?

    init(agent: CharacterAgent, renderer: FrameRenderer) {
        self.agent = agent; self.renderer = renderer; frame = agent.currentFrame
        refresh(force: true)
    }

    func refresh(force: Bool = false) {
        let current = agent.currentFrame
        if !force && current == frame { return }
        frame = current
        do { image = try renderer.image(for: current); problem = nil } catch { image = nil; problem = "\(error)" }
        onFrame?(self)
    }
    func release() { onFrame = nil; image = nil; renderer.clear() }

    public var info: AgentCharacterInfo { agent.info }
    public var animationNames: [String] { agent.animationNames }
    public var states: [CharacterState] { agent.states }
    public var position: CGPoint { CGPoint(x: frame.position.x, y: frame.position.y) }
    /// The character's rectangle on the stage (position and scaled canvas size).
    public var bounds: CGRect {
        CGRect(x: frame.position.x, y: frame.position.y, width: Double(frame.width) * frame.scale, height: Double(frame.height) * frame.scale)
    }
    public var isVisible: Bool { frame.visible }
    public var balloon: BalloonState { agent.balloon }

    /// True when the drawn pixel under `point` (stage coordinates) is not transparent.
    public func hitTest(_ point: CGPoint) -> Bool {
        (try? renderer.isOpaque(frame, at: AgentPoint(x: Double(point.x), y: Double(point.y)))) ?? false
    }

    @discardableResult public func show(fast: Bool = false) async throws -> RequestResult { try await agent.show(fast: fast).completed() }
    @discardableResult public func hide(fast: Bool = false) async throws -> RequestResult { try await agent.hide(fast: fast).completed() }
    @discardableResult public func play(_ animation: String) async throws -> RequestResult { try await agent.play(animation).completed() }
    @discardableResult public func play(state: String) async throws -> RequestResult { try await agent.playState(state).completed() }
    @discardableResult public func speak(_ text: String) async throws -> RequestResult { try await agent.speak(text).completed() }
    @discardableResult public func think(_ text: String) async throws -> RequestResult { try await agent.think(text).completed() }
    /// Speaks recorded speech from encoded (MP3) audio, timed by its declared duration (Runtime.md §16.5, extension R3).
    @discardableResult public func speak(_ text: String, audio: EncodedAudio) async throws -> RequestResult {
        try await agent.speak(text, audio: audio).completed()
    }
    /// Waits `milliseconds` in this character's queue (Runtime.md §4.6, extension R1).
    @discardableResult public func wait(milliseconds: Int) async throws -> RequestResult { try await agent.wait(milliseconds: milliseconds).completed() }
    @discardableResult public func move(to point: CGPoint, speed: Double? = nil) async throws -> RequestResult {
        try await agent.moveTo(x: Double(point.x), y: Double(point.y), speed: speed).completed()
    }
    @discardableResult public func gesture(at point: CGPoint) async throws -> RequestResult {
        try await agent.gestureAt(x: Double(point.x), y: Double(point.y)).completed()
    }
    @discardableResult public func stopAll(_ kinds: RequestKind = .stopAllDefault) -> Int { agent.stopAll(kinds) }
    public func pause() { agent.pause() }
    public func resume() { agent.resume() }
    public func reset() { agent.reset() }

    /// Draws the current frame into a Core Graphics context (nearest-neighbor, scaled by the frame's scale × `contentsScale`).
    public func draw(in context: CGContext, contentsScale: CGFloat = 1, flipped: Bool = false, canvasHeight: CGFloat = 0) {
        try? renderer.draw(frame, in: context, contentsScale: contentsScale, flipped: flipped, canvasHeight: canvasHeight)
    }
}
