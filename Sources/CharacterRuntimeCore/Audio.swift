// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeAcs

/// A platform audio output (one voice). `play` replaces whatever the voice plays; `offsetMs` skips the start of the clip.
public protocol AudioSink: AnyObject {
    func play(_ clip: WaveAudio, offsetMs: Double)
    func stop()
    /// Releases the output (called once).
    func close()
}

/// A speech output that can also play `EncodedAudio` (extension R3, Runtime.md §16.5). An output without this protocol cannot play encoded
/// audio: the speech is then silent with one `speech-audio` runtime error.
public protocol EncodedAudioSink: AudioSink {
    /// Stops what the voice plays and starts `audio` `offsetMs` milliseconds into it (decoding as the platform does). A problem — no decoder
    /// for the media type, a decoder error, a playback failure — is reported through `problem`, during the call or later from any thread,
    /// and the voice stays silent from that point. The runtime calls `stop()` at the end of the speech (decoded audio longer than the
    /// declared duration is cut there) and when the speech is cancelled, interrupted or paused; it restarts the audio at the logical offset
    /// on resume.
    func playEncoded(_ audio: EncodedAudio, offsetMs: Double, problem: @escaping @Sendable (String) -> Void)
}

/// An output that plays nothing (agents without audio still time their sound effects).
public final class NullAudioSink: AudioSink {
    public init() {}
    public func play(_ clip: WaveAudio, offsetMs: Double) {}
    public func stop() {}
    public func close() {}
}

/// Audio budgets of a session.
public struct AgentLimits: Sendable {
    /// Sound clips kept (including sounds that could not be decoded).
    public var maxSounds = 256
    /// Decoded sound bytes kept.
    public var maxSoundBytes = 64 * 1024 * 1024
    public init() {}
}

/// One effect voice: the latest eligible cue per update, at most 250 ms catch-up; a pause or the cancellation of the owning request
/// stops it.
public final class AudioEventPlayer {
    private let sink: AudioSink
    private let soundIndex: (Int, Int) -> Int
    private let lookup: (Int) -> WaveAudio?
    private var owner: Int64 = 0
    private var silentReturn = false
    private var enabledValue = false
    public private(set) var status = "Muted"
    init(sink: AudioSink, soundIndex: @escaping (Int, Int) -> Int, lookup: @escaping (Int) -> WaveAudio?) {
        self.sink = sink; self.soundIndex = soundIndex; self.lookup = lookup
    }
    public var enabled: Bool {
        get { enabledValue }
        set { if enabledValue == newValue { return }; enabledValue = newValue; if !newValue { stop(); status = "Muted" } else { status = "Ready for sound effects." } }
    }
    public func stop() { sink.stop(); owner = 0 }
    public func process(_ entries: [AnimationEvent], now: Double) {
        var latest: AnimationEvent?; var clip: WaveAudio?
        for e in entries {
            if e.kind == "paused" || (e.kind == "cancelled" && (e.requestId == owner || latest?.requestId == e.requestId)) { stop(); latest = nil; clip = nil }
            if e.kind == "transition" { silentReturn = e.detail == "interrupt-exit" }
            if e.kind != "frame" || silentReturn { continue }
            let index = soundIndex(e.animationIndex, e.frameIndex)
            if index < 0 { continue }
            guard let sound = lookup(index) else { status = "Unsupported sound \(index); skipped."; continue }
            latest = e; clip = sound
        }
        guard enabledValue, let latest, let clip else { return }
        let late = max(0, now - latest.timeMs)
        if late > 250 || late >= clip.durationMs { status = "Skipped late sound cue."; return }
        sink.stop(); sink.play(clip, offsetMs: late); owner = latest.requestId
        status = "Effect request #\(owner) at \(Int(latest.timeMs)) ms."
    }
    func close() { stop(); sink.close() }
}

/// Host-neutral sound effects of one session: a bounded clip cache, the nominal effect durations the scheduler waits for, and one
/// effect voice over a platform `AudioSink` (created on first use).
public final class AgentAudio {
    private let createSink: () -> AudioSink
    private let character: () -> Character?
    private let limits: AgentLimits
    private var clips: [Int: WaveAudio?] = [:]
    private var bytes = 0
    private var enabledValue = false
    public private(set) var player: AudioEventPlayer?
    /// Notices of sounds that were skipped while preparing (the latest last).
    public private(set) var notices: [String] = []

    public init(createSink: @escaping () -> AudioSink, character: @escaping () -> Character?, limits: AgentLimits = AgentLimits()) {
        self.createSink = createSink; self.character = character; self.limits = limits
    }
    /// Global sound switch: effects play and their durations count only while enabled.
    public var enabled: Bool {
        get { enabledValue }
        set { enabledValue = newValue; player?.enabled = newValue }
    }
    public func hasClip(_ index: Int) -> Bool { clips[index] != nil }
    @discardableResult public func ensurePlayer() -> AudioEventPlayer {
        if player == nil {
            player = AudioEventPlayer(sink: createSink(), soundIndex: { [unowned self] a, f in
                guard let c = self.character() else { return -1 }
                return Int(c.animations[a].frames[f].sound)
            }, lookup: { [unowned self] i in self.clips[i] ?? nil })
        }
        player!.enabled = enabledValue
        return player!
    }
    /// Selects and plays the effect cue of these scheduler records.
    public func process(_ events: [AnimationEvent], now: Double) {
        if enabledValue { ensurePlayer() }
        player?.process(events, now: now)
    }
    /// Nominal duration of the effect started by a frame (0 when sound is off or the clip is unsupported).
    public func effectDuration(_ animation: Int, _ frame: Int) -> Double {
        guard enabledValue, let c = character() else { return 0 }
        let index = Int(c.animations[animation].frames[frame].sound)
        guard index >= 0, let clip = clips[index] ?? nil else { return 0 }
        return clip.durationMs
    }
    /// Decodes the sounds used by `animations` that are not prepared yet, within the session budgets.
    public func prepare(_ source: CharacterSource, animations: [Int]) throws {
        var needed = [Int](); var seen = Set<Int>()
        for a in animations { for f in source.character.animations[a].frames where f.sound >= 0 { if seen.insert(Int(f.sound)).inserted { needed.append(Int(f.sound)) } } }
        for index in needed {
            if clips[index] != nil { continue }
            if clips.count >= limits.maxSounds { notices.append("Sound cache limit (\(limits.maxSounds) entries). Further effects skipped."); break }
            var clip: WaveAudio?
            do {
                clip = try source.readSound(index)
                if clip!.byteLength + bytes > limits.maxSoundBytes { clip = nil; notices.append("Audio cache limit; effect skipped.") }
            } catch is UnsupportedError { notices.append("Sound \(index) is not supported.") }
            catch is InvalidArgumentError { notices.append("Sound \(index) is malformed.") }
            clips[index] = .some(clip); bytes += clip?.byteLength ?? 0
        }
    }
    /// Stops the voice and forgets every prepared clip.
    public func reset() { player?.stop(); clips.removeAll(); bytes = 0 }
    func close() { player?.close(); player = nil }
}
