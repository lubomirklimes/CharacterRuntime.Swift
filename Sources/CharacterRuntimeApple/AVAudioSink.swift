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
}

/// One AVAudioEngine shared by several `AVAudioSink`s (each sink is one player node). The engine starts on first use and is started again
/// after the system changed its configuration (for example an output route change). Thread-safe.
public final class AudioEngineOutput: @unchecked Sendable {
    // @unchecked: the engine graph and flags are only changed while holding `gate`.
    let gate = NSLock()
    let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var closed = false
    /// Number of times the engine was stopped by a configuration change (diagnostics).
    public private(set) var configurationChanges = 0

    public init() {
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.gate.lock(); self.configurationChanges += 1; self.gate.unlock()
        }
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
public final class AVAudioSink: AudioSink, @unchecked Sendable {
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
    /// Volume of this voice (0…1).
    public var volume: Float { get { player.volume } set { player.volume = newValue } }
    /// What the sink did last (played, skipped, or why it failed).
    public var status: String { output.gate.lock(); defer { output.gate.unlock() }; return statusValue }
    /// Clips that finished playing (for diagnostics and tests).
    public var completedClips: Int { counter.lock(); defer { counter.unlock() }; return completed }

    /// A sink with an engine of its own.
    public convenience init() { self.init(output: AudioEngineOutput(), ownsOutput: true) }
    /// A sink that plays through a shared engine.
    public convenience init(output: AudioEngineOutput) { self.init(output: output, ownsOutput: false) }
    private init(output: AudioEngineOutput, ownsOutput: Bool) {
        self.output = output; self.ownsOutput = ownsOutput
        output.gate.lock(); output.engine.attach(player); output.gate.unlock()
    }

    public func play(_ clip: WaveAudio, offsetMs: Double) {
        output.gate.lock(); defer { output.gate.unlock() }
        if closed { return }
        do {
            guard let buffer = try AudioBuffers.buffer(clip, offsetMs: offsetMs) else { statusValue = "Skipped: offset past the end."; return }
            player.stop()
            if connected != buffer.format || !output.engine.isRunning {
                output.engine.disconnectNodeOutput(player)
                output.engine.connect(player, to: output.engine.mainMixerNode, format: buffer.format)
                connected = buffer.format
            }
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
    public func stop() {
        output.gate.lock(); defer { output.gate.unlock() }
        counter.lock(); generation += 1; counter.unlock()
        player.stop()
    }
    public func close() {
        output.gate.lock()
        if closed { output.gate.unlock(); return }
        closed = true; player.stop(); output.engine.detach(player)
        output.gate.unlock()
        if ownsOutput { output.close() }
    }
}
