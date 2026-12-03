// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import AVFoundation
import CharacterRuntimeCore

/// Converts runtime sounds into `AVAudioPCMBuffer`s: PCM (8/16-bit, and everything the portable decoder turned into 16-bit PCM) is
/// converted directly; MPEG Layer-3 streams are decoded by the system (`AVAudioFile`).
public enum AudioBuffers {
    /// A float, deinterleaved buffer of `clip`, starting `offsetMs` into it (nil when the offset is past the end).
    public static func buffer(_ clip: WaveAudio, offsetMs: Double = 0) throws -> AVAudioPCMBuffer? {
        switch clip.playableFormat {
        case .pcmWave: return try pcm(clip, offsetMs: offsetMs)
        case .mpegLayer3: return try mpeg(clip, offsetMs: offsetMs)
        }
    }

    static func pcm(_ clip: WaveAudio, offsetMs: Double) throws -> AVAudioPCMBuffer? {
        guard let samples = clip.pcm16Samples(), clip.channels > 0 else { throw UnsupportedError("The sound has no PCM data.") }
        let channels = clip.channels
        let total = samples.count / 2 / channels
        let skip = min(total, Int(offsetMs * Double(clip.sampleRate) / 1000))
        let frames = total - skip
        if frames <= 0 { return nil }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(clip.sampleRate), channels: AVAudioChannelCount(channels), interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let data = buffer.floatChannelData
        else { throw UnsupportedError("The audio format \(clip.sampleRate) Hz, \(channels) channels is not available.") }
        buffer.frameLength = AVAudioFrameCount(frames)
        samples.withUnsafeBufferPointer { s in
            for frame in 0..<frames {
                for c in 0..<channels {
                    let at = ((skip + frame) * channels + c) * 2
                    let v = Int16(bitPattern: UInt16(s[at]) | UInt16(s[at + 1]) << 8)
                    data[c][frame] = Float(v) / 32768
                }
            }
        }
        return buffer
    }

    static func mpeg(_ clip: WaveAudio, offsetMs: Double) throws -> AVAudioPCMBuffer? {
        // AVAudioFile reads from a URL: the stream is written to a private temporary file that is removed at once.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("characterruntime-\(UUID().uuidString).mp3")
        try Data(clip.playableBytes).write(to: url, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        let skip = AVAudioFramePosition(offsetMs * file.processingFormat.sampleRate / 1000)
        if skip >= file.length { return nil }
        file.framePosition = skip
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length - skip)) else {
            throw UnsupportedError("The MPEG audio cannot be buffered.")
        }
        try file.read(into: buffer)
        return buffer
    }

    /// The decoded PCM of encoded speech audio (`EncodedAudio`, extension R3), starting `offsetMs` into it (nil when the offset is past the
    /// end of the decoded audio). The system decodes it (`AVAudioFile`); malformed data throws. Diagnostics and tests: `AVAudioSink`
    /// streams the file instead of decoding it whole.
    public static func buffer(_ audio: EncodedAudio, offsetMs: Double = 0) throws -> AVAudioPCMBuffer? {
        let file = try EncodedAudioFile.open(audio.data)
        let skip = EncodedAudioFile.frames(offsetMs, file.processingFormat.sampleRate)
        if skip >= file.length { return nil }
        file.framePosition = skip
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(clamping: file.length - skip)) else {
            throw UnsupportedError("The decoded audio cannot be buffered.")
        }
        try file.read(into: buffer)
        return buffer
    }
}

/// Opens encoded audio bytes with the system decoders. `AVAudioFile` reads from a URL: the bytes are written to a private temporary file
/// that is unlinked as soon as it is open (the open file stays readable until the `AVAudioFile` is released; nothing is left behind).
enum EncodedAudioFile {
    /// RIFF/WAVE data is opened as WAVE; everything else as MPEG audio (MP3, with or without an ID3 tag).
    static func fileExtension(_ bytes: [UInt8]) -> String {
        bytes.count >= 12 && bytes[0..<4].elementsEqual("RIFF".utf8) && bytes[8..<12].elementsEqual("WAVE".utf8) ? "wav" : "mp3"
    }
    static func open(_ bytes: [UInt8]) throws -> AVAudioFile {
        if bytes.isEmpty { throw InvalidArgumentError("The encoded audio is empty.") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("characterruntime-\(UUID().uuidString).\(fileExtension(bytes))")
        try Data(bytes).write(to: url, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        if file.length <= 0 || file.processingFormat.sampleRate <= 0 || file.processingFormat.channelCount == 0 {
            throw InvalidArgumentError("The encoded audio has no decodable frames.")
        }
        return file
    }
    /// Whole frames in `ms` milliseconds at `rate` (0 for a non-finite or negative offset; clamped to the file range by the callers).
    static func frames(_ ms: Double, _ rate: Double) -> AVAudioFramePosition {
        let f = (ms * rate / 1000).rounded(.down)
        if !f.isFinite || f <= 0 { return 0 }
        return f >= Double(Int64.max / 2) ? Int64.max / 2 : AVAudioFramePosition(f)
    }
}

/// One AVAudioEngine shared by several `AVAudioSink`s (each sink is one player node). The engine starts on first use and is started again
/// after the system changed its configuration (for example an output route change). Thread-safe.
public final class AudioEngineOutput: @unchecked Sendable {
    // @unchecked: the engine graph and flags are only changed while holding `gate`.
    let gate = NSLock()
    let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var closed = false
    private var sinks: [WeakSink] = []
    private final class WeakSink { weak var sink: AVAudioSink?; init(_ sink: AVAudioSink) { self.sink = sink } }
    /// Number of times the engine was stopped by a configuration change (diagnostics).
    public private(set) var configurationChanges = 0

    public init() {
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.configurationChanged()
        }
    }
    func register(_ sink: AVAudioSink) { sinks.removeAll { $0.sink == nil }; sinks.append(WeakSink(sink)) } // under `gate`
    /// The system stopped the engine (an output device appeared or was lost): encoded speech that was playing is silent from here, which
    /// its sink reports to the runtime (R3); the next `play` starts the engine again.
    func configurationChanged() {
        gate.lock(); configurationChanges += 1; gate.unlock()
        reportOutputProblem("the audio output configuration changed (device added or lost); playback stopped")
    }
    /// Reports `problem` for the encoded speech each sink of this output is playing now (R3: the speech is silent from here), at most
    /// once per playback. Hosts call it when they learn the output device was lost, before they stop the voices (`CharacterHost` does on
    /// iOS route loss).
    public func reportOutputProblem(_ problem: String) {
        gate.lock()
        let reports = sinks.compactMap { $0.sink?.takeEncodedProblem() }
        gate.unlock()
        for report in reports { report(problem) } // never under a lock: the runtime takes the agent's lock
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// Starts the engine when it is not running (called under `gate`).
    func startIfNeeded() throws {
        if closed { throw InvalidOperationError("The audio output was closed.") }
        if !engine.isRunning { engine.prepare(); try engine.start() }
    }
    /// Stops the engine and releases its observer. Sinks attached to it stop playing.
    public func close() {
        gate.lock(); defer { gate.unlock() }
        if closed { return }
        closed = true; engine.stop()
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
    }
}

/// An `AudioSink` over AVAudioEngine: one player node (one voice). `play` replaces what the voice plays; buffers are released when
/// they finish. `status` reports what happened, because a call that returns does not prove audible output.
///
/// It is also an `EncodedAudioSink` (extension R3): `playEncoded` decodes MPEG Layer III (and RIFF/WAVE) audio with the system decoders
/// (`AVAudioFile`) and streams it from the logical offset through the same player node; a decoder or output problem is reported through
/// the runtime's callback (during the call, or later when the system stops the engine).
public final class AVAudioSink: EncodedAudioSink, @unchecked Sendable {
    // @unchecked: the player node and status are only changed while holding the output's `gate`.
    private let output: AudioEngineOutput
    private let ownsOutput: Bool
    private let counter = NSLock() // separate: AVAudioPlayerNode may call completion handlers synchronously from stop()
    private let player = AVAudioPlayerNode()
    private var connected: AVAudioFormat?
    private var generation = 0
    private var closed = false
    private var statusValue = "Idle."
    private var completed = 0
    // The encoded audio this voice plays now and its problem callback: guarded by `counter` (the playback completion clears them, and it
    // may run synchronously inside `player.stop()` while the output's `gate` is held).
    private var encodedFile: AVAudioFile?
    private var encodedProblem: (@Sendable (String) -> Void)?
    private func setEncoded(_ file: AVAudioFile?, _ problem: (@Sendable (String) -> Void)?) {
        counter.lock(); encodedFile = file; encodedProblem = problem; counter.unlock()
    }
    /// Volume of this voice (0…1).
    public var volume: Float { get { player.volume } set { player.volume = newValue } }
    /// What the sink did last (played, skipped, or why it failed).
    public var status: String { output.gate.lock(); defer { output.gate.unlock() }; return statusValue }
    /// Clips that finished playing (for diagnostics and tests).
    public var completedClips: Int { counter.lock(); defer { counter.unlock() }; return completed }
    /// The player node is playing now (diagnostics and tests).
    var isPlayingNow: Bool { output.gate.lock(); defer { output.gate.unlock() }; return player.isPlaying }
    /// The engine this voice plays through.
    var engineOutput: AudioEngineOutput { output }

    /// A sink with an engine of its own.
    public convenience init() { self.init(output: AudioEngineOutput(), ownsOutput: true) }
    /// A sink that plays through a shared engine.
    public convenience init(output: AudioEngineOutput) { self.init(output: output, ownsOutput: false) }
    private init(output: AudioEngineOutput, ownsOutput: Bool) {
        self.output = output; self.ownsOutput = ownsOutput
        output.gate.lock(); output.engine.attach(player); output.register(self); output.gate.unlock()
    }
    /// The problem callback of the encoded audio this voice plays now (nil once it finished playing or was stopped), which is then
    /// forgotten: a loss is reported at most once.
    func takeEncodedProblem() -> (@Sendable (String) -> Void)? {
        counter.lock(); defer { counter.unlock() }
        guard let report = encodedProblem, encodedFile != nil else { return nil }
        encodedProblem = nil; encodedFile = nil
        return report
    }
    private func connect(_ format: AVAudioFormat) {
        if connected != format || !output.engine.isRunning {
            output.engine.disconnectNodeOutput(player)
            output.engine.connect(player, to: output.engine.mainMixerNode, format: format)
            connected = format
        }
    }

    public func play(_ clip: WaveAudio, offsetMs: Double) {
        output.gate.lock(); defer { output.gate.unlock() }
        if closed { return }
        do {
            guard let buffer = try AudioBuffers.buffer(clip, offsetMs: offsetMs) else { statusValue = "Skipped: offset past the end."; return }
            player.stop(); setEncoded(nil, nil)
            connect(buffer.format)
            try output.startIfNeeded()
            counter.lock(); generation += 1; let g = generation; counter.unlock()
            player.scheduleBuffer(buffer) { [weak self] in
                guard let self else { return }
                self.counter.lock(); if self.generation == g { self.completed += 1 }; self.counter.unlock()
            }
            player.play()
            statusValue = "Playing \(clip.codecName) \(clip.sampleRate) Hz from \(Int(offsetMs)) ms."
        } catch {
            statusValue = "Audio unavailable: \(error)"
        }
    }
    /// Plays encoded speech audio from `offsetMs` (R3). Decoding is synchronous (the file is opened and its first packets parsed);
    /// playback streams from the file. A problem — malformed data, no decoder, an output that cannot start — is reported through
    /// `problem` (never while holding the output's lock) and leaves the voice silent; an offset past the end of the decoded audio plays
    /// nothing and is not a problem (decoded audio may be shorter than the declared duration).
    public func playEncoded(_ audio: EncodedAudio, offsetMs: Double, problem: @escaping @Sendable (String) -> Void) {
        var failure: String?
        output.gate.lock()
        if closed {
            output.gate.unlock()
            problem("the audio output was closed")
            return
        }
        counter.lock(); generation += 1; let g = generation; counter.unlock()
        player.stop(); setEncoded(nil, nil)
        do {
            let file: AVAudioFile
            do { file = try EncodedAudioFile.open(audio.data) }
            catch { throw EncodedFailure(message: "the \(audio.mediaType) audio could not be decoded: \(error)") }
            let skip = EncodedAudioFile.frames(offsetMs, file.processingFormat.sampleRate)
            if skip >= file.length {
                statusValue = "Skipped: offset \(wholeMs(offsetMs)) ms is past the end of the decoded audio."
            } else {
                connect(file.processingFormat)
                do { try output.startIfNeeded() } catch { throw EncodedFailure(message: "the audio output failed: \(error)") }
                setEncoded(file, problem)
                // Counted when the node rendered the last frame (not merely read it ahead). `.dataPlayedBack` is not used: it waits for
                // the output device's presentation clock and never arrives on an output without one (a device that does not render in
                // real time, manual rendering), which left finished audio "playing" until the logical end. Audio that finished is no
                // longer playing: a later output loss is not a problem of this speech.
                player.scheduleSegment(file, startingFrame: skip, frameCount: AVAudioFrameCount(clamping: file.length - skip), at: nil,
                                       completionCallbackType: .dataRendered) { [weak self] _ in
                    guard let self else { return }
                    self.counter.lock()
                    if self.generation == g { self.completed += 1; self.encodedFile = nil; self.encodedProblem = nil }
                    self.counter.unlock()
                }
                player.play()
                statusValue = "Playing encoded \(audio.mediaType) (\(Int(file.processingFormat.sampleRate)) Hz, \(file.length) frames) from \(wholeMs(offsetMs)) ms."
            }
        } catch let e as EncodedFailure {
            failure = e.message; statusValue = "Audio unavailable: " + e.message
        } catch {
            failure = "\(error)"; statusValue = "Audio unavailable: \(error)"
        }
        output.gate.unlock()
        if let failure { problem(failure) }
    }
    private struct EncodedFailure: Error { let message: String }
    private func wholeMs(_ ms: Double) -> Int { ms.isFinite ? Int(min(max(ms, 0), 1e12)) : 0 }

    public func stop() {
        output.gate.lock(); defer { output.gate.unlock() }
        counter.lock(); generation += 1; counter.unlock()
        player.stop(); setEncoded(nil, nil)
    }
    public func close() {
        output.gate.lock()
        if closed { output.gate.unlock(); return }
        closed = true; player.stop(); setEncoded(nil, nil); output.engine.detach(player)
        output.gate.unlock()
        if ownsOutput { output.close() }
    }
}
