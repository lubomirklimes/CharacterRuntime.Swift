// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Encoded recorded speech (extension R3) through the AVFoundation adapter. The audio is synthetic, built here: Apple platforms have no MP3
// encoder, so the MPEG-1 Layer III frames are written bit by bit (ISO/IEC 11172-3). No recordings are used.

import Testing
import Foundation
import AVFoundation
@testable import CharacterRuntimeApple
@testable import CharacterRuntimeCore
import CharacterRuntimeAcs
import CharacterRuntimeTestSupport

/// Synthetic MPEG audio for the tests.
enum SyntheticMp3 {
    /// The samples of one MPEG-1 Layer III frame (two granules of 576).
    static let samplesPerFrame = 1152
    /// `frames` MPEG-1 Layer III frames (44.1 kHz, 128 kbit/s, mono, 417 bytes each) whose granules each hold one spectral line `line` of
    /// a long block (the tone at (line + ½) × 44100 / 1152 Hz) with quantized value 1 and global gain `gain` (210 = unit amplitude).
    /// Every frame is self-contained (main_data_begin 0).
    static func tone(frames: Int, line: Int = 10, gain: Int = 200) -> [UInt8] {
        precondition(line >= 0 && line < 576 && gain >= 0 && gain < 256)
        let pairs = line / 2 + 1 // big_values: the pairs up to and including the line
        // Huffman table 1: (0,0) "1", (0,1) "001", (1,0) "01", (1,1) "000"; a sign bit follows every nonzero value.
        var granule = Bits()
        for p in 0..<pairs {
            if p < pairs - 1 { granule.put(1, 1); continue }
            if line % 2 == 0 { granule.put(0b01, 2) } else { granule.put(0b001, 3) }
            granule.put(0, 1) // positive
        }
        let part23 = granule.count
        var side = Bits()
        side.put(0, 9); side.put(0, 5); side.put(0, 4) // main_data_begin, private bits, scfsi
        for _ in 0..<2 {
            side.put(UInt32(part23), 12); side.put(UInt32(pairs), 9); side.put(UInt32(gain), 8); side.put(0, 4) // part2_3_length, big_values, global_gain, scalefac_compress
            side.put(0, 1) // window_switching_flag: long blocks
            side.put(1, 5); side.put(1, 5); side.put(1, 5) // table_select (table 1 in every region)
            side.put(0, 4); side.put(0, 3) // region0_count, region1_count
            side.put(0, 1); side.put(0, 1); side.put(0, 1) // preflag, scalefac_scale, count1table_select
        }
        var main = Bits(); main.append(granule); main.append(granule)
        var frame: [UInt8] = [0xFF, 0xFB, 0x90, 0xC4] + side.bytes + main.bytes
        precondition(side.bytes.count == 17)
        frame += [UInt8](repeating: 0, count: 417 - frame.count)
        return Array([[UInt8]](repeating: frame, count: frames).joined())
    }
    /// `frames` silent MPEG-1 Layer III frames (empty granules), as stored in an MP3 file.
    static func silence(frames: Int) -> [UInt8] {
        Array([[UInt8]](repeating: [0xFF, 0xFB, 0x90, 0xC4] + [UInt8](repeating: 0, count: 413), count: frames).joined())
    }
    /// A 16-bit mono PCM WAVE file of a sine tone.
    static func sineWave(ms: Int, hz: Double = 440, rate: Int = 22050) -> [UInt8] {
        let n = ms * rate / 1000
        return WaveAudio.pcm16((0..<n).map { Int16(12000 * sin(2 * Double.pi * hz * Double($0) / Double(rate))) }, channels: 1, rate: rate)
    }
    struct Bits {
        private(set) var bytes: [UInt8] = []
        private(set) var count = 0
        mutating func put(_ value: UInt32, _ width: Int) {
            for i in stride(from: width - 1, through: 0, by: -1) {
                if count % 8 == 0 { bytes.append(0) }
                if (value >> UInt32(i)) & 1 == 1 { bytes[bytes.count - 1] |= UInt8(0x80 >> (count % 8)) }
                count += 1
            }
        }
        mutating func append(_ other: Bits) {
            for i in 0..<other.count { put(UInt32((other.bytes[i / 8] >> (7 - UInt8(i % 8))) & 1), 1) }
        }
    }
}

/// The peak absolute sample and the zero-crossing frequency of the first channel.
func analyze(_ buffer: AVAudioPCMBuffer) -> (peak: Float, hz: Double) {
    let n = Int(buffer.frameLength)
    guard n > 1, let data = buffer.floatChannelData else { return (0, 0) }
    let s = UnsafeBufferPointer(start: data[0], count: n)
    var crossings = 0
    for i in 1..<n where (s[i - 1] < 0) != (s[i] < 0) { crossings += 1 }
    return (s.map { abs($0) }.max() ?? 0, Double(crossings) / 2 / (Double(n) / buffer.format.sampleRate))
}

/// Problems reported by a sink, from any thread.
final class ProblemLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(String, Bool)] = []
    var report: @Sendable (String) -> Void { { [self] p in lock.lock(); items.append((p, Thread.isMainThread)); lock.unlock() } }
    var messages: [String] { lock.lock(); defer { lock.unlock() }; return items.map(\.0) }
}

/// An `AudioEngineOutput` in offline manual rendering mode: no output device and no real-time clock; the engine renders only the frames
/// a test pulls, so what the actual player node rendered (and when its completion arrives) is deterministic.
final class OfflineOutput {
    static let rate = 44100.0
    let output = AudioEngineOutput()
    private let buffer: AVAudioPCMBuffer
    /// Frames rendered so far, and the first channel of every rendered frame.
    private(set) var rendered = 0
    private(set) var samples: [Float] = []
    init() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2))
        try output.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        buffer = try #require(AVAudioPCMBuffer(pcmFormat: output.engine.manualRenderingFormat, frameCapacity: 1024))
    }
    /// Renders `frames` more frames (the engine must have been started by a sink).
    func render(_ frames: Int) throws {
        var left = frames
        while left > 0 {
            let n = min(left, 1024)
            output.gate.lock()
            let status = Result { try output.engine.renderOffline(AVAudioFrameCount(n), to: buffer) }
            output.gate.unlock()
            let s = try status.get()
            try #require(s == .success, "offline rendering status \(s.rawValue) after \(rendered) frames")
            let data = try #require(buffer.floatChannelData)
            samples += UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
            rendered += Int(buffer.frameLength); left -= n
        }
    }
    /// Rendered frames whose first channel is not silent, and the range they span.
    var audible: (count: Int, first: Int?, last: Int?) {
        let indices = samples.indices.filter { abs(samples[$0]) > 1e-4 }
        return (indices.count, indices.first, indices.last)
    }
    /// Waits for the player node's completion handler, which AVFoundation delivers on its own thread once the data is rendered (no
    /// real-time playback is involved: the limit only bounds a missing callback).
    static func completion(_ sink: AVAudioSink, _ count: Int = 1) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while sink.completedClips < count && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
        return sink.completedClips >= count
    }
    func close() { output.close() }
}

/// The peak absolute sample and the zero-crossing frequency of `s` at `rate`.
func analyze(_ s: ArraySlice<Float>, rate: Double) -> (peak: Float, hz: Double) {
    guard s.count > 1 else { return (0, 0) }
    var crossings = 0
    for i in s.indices.dropFirst() where (s[i - 1] < 0) != (s[i] < 0) { crossings += 1 }
    return (s.map { abs($0) }.max() ?? 0, Double(crossings) / 2 / (Double(s.count) / rate))
}

@Suite(.timeLimit(.minutes(2))) struct EncodedDecodingTests {
    @Test func aSyntheticToneMp3DecodesToANonSilentToneOfTheExpectedLength() throws {
        let audio = try EncodedAudio(data: SyntheticMp3.tone(frames: 40), mediaType: EncodedAudio.mpeg, durationMs: 1000)
        let buffer = try #require(try AudioBuffers.buffer(audio))
        #expect(buffer.format.sampleRate == 44100 && buffer.format.channelCount == 1)
        let frames = Double(buffer.frameLength), expected = Double(40 * SyntheticMp3.samplesPerFrame)
        #expect(frames <= expected && frames >= expected - 2 * 1152, "decoded \(frames) of \(expected) frames")
        // Skip the first granules (the decoder's overlap start) and analyze the steady tone.
        let steady = try #require(try AudioBuffers.buffer(audio, offsetMs: 100))
        let (peak, hz) = analyze(steady)
        let toneHz = 10.5 * 44100 / 1152
        #expect(peak > 0.01, "peak \(peak)")
        #expect(abs(hz - toneHz) < toneHz * 0.1, "zero-crossing frequency \(hz) Hz, tone \(toneHz) Hz")
    }
    @Test func silentFramesDecodeToSilence() throws {
        let audio = try EncodedAudio(data: SyntheticMp3.silence(frames: 20), mediaType: EncodedAudio.mpeg, durationMs: 500)
        let buffer = try #require(try AudioBuffers.buffer(audio))
        #expect(buffer.frameLength > 0 && analyze(buffer).peak < 1e-4)
    }
    @Test func theOffsetSkipsDecodedFrames() throws {
        let audio = try EncodedAudio(data: SyntheticMp3.tone(frames: 40), mediaType: EncodedAudio.mpeg, durationMs: 1000)
        let whole = try #require(try AudioBuffers.buffer(audio)), late = try #require(try AudioBuffers.buffer(audio, offsetMs: 500))
        #expect(whole.frameLength - late.frameLength == 22050)
        #expect(try AudioBuffers.buffer(audio, offsetMs: 5000) == nil) // past the end of the decoded audio
    }
    @Test func waveDataIsDecodedToo() throws {
        let file = try EncodedAudioFile.open(SyntheticMp3.sineWave(ms: 400))
        #expect(file.processingFormat.sampleRate == 22050 && file.length == 8820)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let (peak, hz) = analyze(buffer)
        #expect(peak > 0.3 && abs(hz - 440) < 10)
    }
    static let malformed: [(String, [UInt8])] = {
        let badBitrate: [UInt8] = [0xFF, 0xFB, 0xF0, 0xC4] + [UInt8](repeating: 0x55, count: 413)
        let random: [UInt8] = (0..<4000).map { UInt8(truncatingIfNeeded: $0 &* 7919 &+ 13) }
        return [("empty", []), ("text", Array("not audio at all, just text".utf8)), ("random", random),
                ("bad bitrate", badBitrate + badBitrate + badBitrate + badBitrate), ("truncated", Array(SyntheticMp3.tone(frames: 3).prefix(500)))]
    }()
    @Test(arguments: malformed)
    func malformedEncodedAudioIsAReportedProblemNeverACrash(_ name: String, _ bytes: [UInt8]) throws {
        let audio = try EncodedAudio(data: bytes, mediaType: EncodedAudio.mpeg, durationMs: 1000)
        // Decoding throws (or yields no frames): never a trap.
        let decoded = try? AudioBuffers.buffer(audio)
        #expect(decoded == nil || decoded!.frameLength == 0 || analyze(decoded!).peak.isFinite)
        let offline = try OfflineOutput(), log = ProblemLog()
        let sink = AVAudioSink(output: offline.output)
        defer { offline.close() }
        sink.playEncoded(audio, offsetMs: 0, problem: log.report)
        if decoded == nil {
            #expect(log.messages.count == 1 && log.messages[0].contains("could not be decoded"), "\(name): \(log.messages)")
            #expect(sink.status.hasPrefix("Audio unavailable"))
        }
        #expect(!sink.isPlayingNow || decoded != nil)
        sink.close()
    }
}

@Suite(.timeLimit(.minutes(2))) struct EncodedPlaybackTests {
    static let deviceRequired = NativeIntegration.audioRequired
    static func tone(_ frames: Int, declared: Int) throws -> EncodedAudio {
        try EncodedAudio(data: SyntheticMp3.tone(frames: frames), mediaType: EncodedAudio.mpeg, durationMs: declared)
    }

    /// The decoded ≈ 313 ms segment (12 frames, 13,824 samples at 44.1 kHz) as rendered by the actual player node of the adapter.
    static let segmentFrames = 12 * SyntheticMp3.samplesPerFrame
    @Test func theEngineRendersTheWholeDecodedSegment() throws {
        let offline = try OfflineOutput(), log = ProblemLog()
        let sink = AVAudioSink(output: offline.output)
        defer { sink.close(); offline.close() }
        sink.playEncoded(try Self.tone(12, declared: 300), offsetMs: 0, problem: log.report)
        #expect(log.messages.isEmpty, "problems: \(log.messages)")
        try #require(sink.status.hasPrefix("Playing encoded"), "status: \(sink.status)")
        #expect(sink.isPlayingNow)
        // Short of the end of the segment: still playing.
        try offline.render(Self.segmentFrames - 1024)
        #expect(sink.completedClips == 0, "completed after \(offline.rendered) of \(Self.segmentFrames) frames")
        try offline.render(1024 + 4096)
        #expect(OfflineOutput.completion(sink), "no completion after rendering \(offline.rendered) frames; status: \(sink.status)")
        #expect(sink.completedClips == 1)
        // Every decoded frame was rendered once, as the tone, and nothing after the segment.
        let audible = offline.audible
        let last = try #require(audible.last, "nothing audible in \(offline.rendered) rendered frames")
        #expect(last >= Self.segmentFrames - SyntheticMp3.samplesPerFrame && last < Self.segmentFrames,
                "last audible frame \(last) of a \(Self.segmentFrames)-frame segment")
        #expect(audible.count > Self.segmentFrames - 2 * SyntheticMp3.samplesPerFrame && audible.count <= Self.segmentFrames,
                "\(audible.count) audible frames of \(Self.segmentFrames)")
        let steady = offline.samples[4410..<Self.segmentFrames - 1152]
        let (peak, hz) = analyze(steady, rate: OfflineOutput.rate), toneHz = 10.5 * 44100 / 1152
        #expect(peak > 0.01, "peak \(peak)")
        #expect(abs(hz - toneHz) < toneHz * 0.1, "zero-crossing frequency \(hz) Hz, tone \(toneHz) Hz")
    }
    @Test func aReplacedSegmentNeverCompletesLate() throws {
        let offline = try OfflineOutput(), log = ProblemLog()
        let sink = AVAudioSink(output: offline.output)
        defer { sink.close(); offline.close() }
        sink.playEncoded(try Self.tone(40, declared: 1000), offsetMs: 0, problem: log.report)
        try offline.render(4096) // 4,096 of 46,080 frames: unfinished
        // Replacing it stops the player node, which delivers the first segment's completion inside stop(): a stale callback by the time
        // playEncoded returns, which must not count.
        sink.playEncoded(try Self.tone(12, declared: 300), offsetMs: 0, problem: log.report)
        #expect(sink.completedClips == 0, "a stale completion counted; status: \(sink.status)")
        try offline.render(Self.segmentFrames + 4096)
        #expect(OfflineOutput.completion(sink), "no completion after \(offline.rendered) rendered frames; status: \(sink.status)")
        #expect(sink.completedClips == 1, "\(sink.completedClips) completions")
        #expect(log.messages.isEmpty, "problems: \(log.messages)")
    }
    /// Real-time playback on the machine's output device, when there is one that plays in real time. Whether the device's render clock
    /// runs is detected explicitly (a host without audio hardware, or a virtual device that does not render, has none); the rendering
    /// itself is verified deterministically above. CHARACTERRUNTIME_REQUIRE_AUDIO=1 makes a missing device a failure. Native integration:
    /// opt-in on the iOS Simulator (`NativeIntegration`).
    @Test(.nativeAudio) func aRealTimeOutputDevicePlaysTheSegmentInRealTime() async throws {
        let sink = AVAudioSink(), log = ProblemLog()
        defer { sink.close() }
        sink.playEncoded(try Self.tone(12, declared: 300), offsetMs: 0, problem: log.report) // ≈ 313 ms decoded
        guard sink.status.hasPrefix("Playing encoded") else {
            // No output device: the problem is reported instead of claiming playback.
            #expect(log.messages.count == 1, "problems: \(log.messages); status: \(sink.status)")
            #expect(log.messages.first?.contains("audio output failed") == true, "problems: \(log.messages)")
            if Self.deviceRequired { Issue.record("No audio output: \(sink.status)") }
            return
        }
        #expect(log.messages.isEmpty, "problems: \(log.messages)")
        let node = sink.engineOutput.engine.outputNode
        let rate = node.outputFormat(forBus: 0).sampleRate
        func deviceSeconds() -> Double? {
            guard let t = node.lastRenderTime, t.isSampleTimeValid, rate > 0 else { return nil }
            return Double(t.sampleTime) / rate
        }
        // Wait until the device clock covered the segment and a margin, or the wall-clock limit for a device that does not render.
        let wallStart = Date(), wallLimit = wallStart.addingTimeInterval(5)
        var deviceStart: Double?
        while Date() < wallLimit {
            if deviceStart == nil { deviceStart = deviceSeconds() }
            if sink.completedClips > 0, let s = deviceStart, let now = deviceSeconds(), now - s > 0.25 { break }
            if let s = deviceStart, let now = deviceSeconds(), now - s > 1.5 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let wall = Date().timeIntervalSince(wallStart)
        guard let s = deviceStart, let now = deviceSeconds(), now - s > 1.5 || sink.completedClips > 0 else {
            let state = "device clock \(deviceStart.map { "\($0)" } ?? "none") → \(deviceSeconds().map { "\($0)" } ?? "none") s at \(rate) Hz after \(wall) s"
            if Self.deviceRequired { Issue.record("The output device does not render in real time: \(state)") }
            return // no real-time output on this machine: nothing to measure
        }
        let state = "device time \(now - s) s, wall \(wall) s, \(sink.completedClips) completions, status: \(sink.status), problems: \(log.messages)"
        #expect(sink.completedClips == 1, "\(state)")
        #expect(now - s > 0.25, "completed before the segment could be played in real time: \(state)")
        #expect(log.messages.isEmpty, "\(state)")
    }
    @Test func aClosedOutputIsAnOutputFailure() throws {
        let output = AudioEngineOutput()
        let sink = AVAudioSink(output: output), log = ProblemLog()
        output.close()
        sink.playEncoded(try Self.tone(4, declared: 100), offsetMs: 0, problem: log.report)
        #expect(log.messages.count == 1, "problems: \(log.messages)")
        #expect(log.messages.first?.contains("audio output failed") == true, "problems: \(log.messages)")
        #expect(!sink.isPlayingNow)
        sink.close()
        let closed = ProblemLog()
        sink.playEncoded(try Self.tone(4, declared: 100), offsetMs: 0, problem: closed.report)
        #expect(closed.messages == ["the audio output was closed"])
    }
    @Test func anOffsetPastTheDecodedAudioPlaysNothingAndIsNoProblem() throws {
        let offline = try OfflineOutput(), log = ProblemLog()
        let sink = AVAudioSink(output: offline.output)
        defer { sink.close(); offline.close() }
        sink.playEncoded(try Self.tone(4, declared: 2000), offsetMs: 1500, problem: log.report) // ≈ 104 ms decoded
        #expect(log.messages.isEmpty, "problems: \(log.messages)")
        #expect(sink.status.hasPrefix("Skipped"), "status: \(sink.status)")
        #expect(!sink.isPlayingNow)
    }

    /// An agent whose speech output is the real adapter on an offline output. Logical time (the manual clock), the audio rendered
    /// (`render`) and therefore when the player node's completion can arrive are all under the test's control; no output device is used.
    final class Rig {
        let clock = ManualClock()
        let host: AgentHost
        let agent: CharacterAgent
        let offline: OfflineOutput
        let sink: AVAudioSink
        init() throws {
            offline = try OfflineOutput()
            sink = AVAudioSink(output: offline.output)
            host = AgentHost(clock: clock)
            var o = AgentOptions(); o.initialVisibility = .visible; o.idle = IdleOptions(enabled: false)
            let s = sink; o.speechAudio = { s }
            agent = try host.load(bytes: SyntheticAcs.runtime().build(), sourceName: "a", options: o)
            agent.balloonEnabled = true
        }
        /// The adapter started the encoded audio (decoded, engine started, segment scheduled).
        var started: Bool { sink.status.hasPrefix("Playing encoded") }
        func step(to t: Double) -> [AgentEvent] { clock.set(t); return host.advance() }
        /// Renders `ms` milliseconds of audio (44.1 kHz frames).
        func render(ms: Double) throws { try offline.render(Int(ms * OfflineOutput.rate / 1000)) }
        func dispose() { host.dispose(); sink.close(); offline.close() }
        static func errors(_ events: [AgentEvent]) -> [Double] {
            events.compactMap { if case .runtimeError("speech-audio", _) = $0.kind { return $0.timeMs }; return nil }
        }
        /// The speech-audio errors, with their times and messages, and the adapter's state (failure diagnostics).
        func describe(_ events: [AgentEvent]) -> String {
            let errors = events.compactMap { e -> String? in
                if case .runtimeError("speech-audio", let message) = e.kind { return "at \(e.timeMs) ms: \(message)" }; return nil
            }
            return "speech-audio errors \(errors); logical time \(clock.nowMs) ms; rendered \(offline.rendered) frames; sink: \(sink.status); " +
                "\(sink.completedClips) completed; playing \(sink.isPlayingNow); configuration changes \(sink.engineOutput.configurationChanges)"
        }
        static func speechEnd(_ events: [AgentEvent]) -> Double? {
            events.first { if case .speechEnded = $0.kind { return true }; return false }?.timeMs
        }
    }

    @Test(arguments: [(12, 1500), (40, 400)]) // ≈ 313 ms decoded for 1,500 declared; ≈ 1,045 ms decoded for 400 declared
    func declaredDurationTimesTheSpeechWhetherTheDecodedAudioIsShorterOrLonger(_ frames: Int, _ declared: Int) throws {
        let rig = try Rig()
        defer { rig.dispose() }
        let speak = try rig.agent.speak("Hello there", audio: try Self.tone(frames, declared: declared))
        var events = rig.host.advance()
        try #require(rig.started, "\(rig.describe(events))")
        #expect(rig.sink.isPlayingNow)
        let decoded = frames * SyntheticMp3.samplesPerFrame
        let shorter = decoded < declared * 441 / 10
        if shorter {
            try rig.offline.render(decoded + 4096) // all of the decoded audio, long before the logical end
            #expect(OfflineOutput.completion(rig.sink), "\(rig.describe(events))")
        } else {
            try rig.render(ms: Double(declared) - 50) // the decoded audio is still playing at the logical end
            #expect(rig.sink.completedClips == 0, "\(rig.describe(events))")
        }
        events += rig.step(to: Double(declared) - 1)
        #expect(!speak.isTerminal)
        events += rig.step(to: Double(declared) + 100)
        #expect(Rig.speechEnd(events) == Double(declared), "\(rig.describe(events))")
        #expect(speak.status == .completed)
        #expect(!rig.sink.isPlayingNow) // longer decoded audio is cut at the declared end
        #expect(rig.sink.completedClips == (shorter ? 1 : 0), "the cut segment must not complete: \(rig.describe(events))")
        #expect(Rig.errors(events).isEmpty, "\(rig.describe(events))")
    }
    @Test func anOutputThatCannotStartIsOneErrorAndTheSameTiming() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        rig.offline.output.close() // the engine cannot start
        let speak = try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 800))
        var events = rig.host.advance()
        #expect(!rig.started && !rig.sink.isPlayingNow, "\(rig.describe(events))")
        events += rig.step(to: 900)
        #expect(Rig.errors(events) == [0], "\(rig.describe(events))")
        #expect(Rig.speechEnd(events) == 800, "\(rig.describe(events))")
        #expect(speak.status == .completed)
        #expect(rig.agent.speechAudioStatus.contains("audio output failed"), "\(rig.agent.speechAudioStatus)")
    }
    @Test func pauseStopsTheAdapterAndResumeRestartsItAtTheLogicalOffset() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        let speak = try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        var events = rig.host.advance()
        try #require(rig.started, "\(rig.describe(events))")
        try rig.render(ms: 300)
        events += rig.step(to: 300)
        rig.agent.pause()
        #expect(!rig.sink.isPlayingNow)
        events += rig.step(to: 900)
        rig.agent.resume()
        #expect(rig.sink.isPlayingNow, "\(rig.describe(events))")
        #expect(rig.sink.status.hasSuffix("from 300 ms."), "\(rig.sink.status)")
        #expect(rig.sink.completedClips == 0, "the paused segment must not complete: \(rig.describe(events))")
        try rig.render(ms: 500)
        events += rig.step(to: 1700)
        #expect(Rig.speechEnd(events) == 1600, "\(rig.describe(events))")
        #expect(speak.status == .completed)
        #expect(!rig.sink.isPlayingNow)
        #expect(Rig.errors(events).isEmpty, "\(rig.describe(events))")
    }
    @Test func cancellationStopsTheAdapter() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        let speak = try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        let events = rig.host.advance()
        try #require(rig.started, "\(rig.describe(events))")
        try rig.render(ms: 200)
        _ = rig.step(to: 200)
        speak.cancel()
        #expect(!rig.sink.isPlayingNow)
        #expect(speak.reason == .cancelledByCaller && speak.endedAtMs == 200)
        #expect(rig.sink.completedClips == 0, "the cancelled segment must not complete: \(rig.describe(events))")
    }
    @Test func aLateStartPlaysFromTheLogicalOffsetOrIsSkipped() throws {
        // The speech waits for Greet (300 ms); the host advances only later.
        let late = try Rig()
        defer { late.dispose() }
        try late.agent.play("Greet")
        try late.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        let lateEvents = late.step(to: 700) // the speech started at 300: the audio starts 400 ms in
        #expect(late.sink.status.hasSuffix("from 400 ms."), "\(late.describe(lateEvents))")
        #expect(Rig.errors(lateEvents).isEmpty, "\(late.describe(lateEvents))")
        let skipped = try Rig()
        defer { skipped.dispose() }
        try skipped.agent.play("Greet")
        try skipped.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        let events = skipped.step(to: 1500) // after the end of the speech: nothing is sent
        #expect(Rig.errors(events) == [300], "\(skipped.describe(events))")
        #expect(Rig.speechEnd(events) == 1300, "\(skipped.describe(events))")
        #expect(!skipped.sink.isPlayingNow)
        #expect(skipped.sink.status == "Idle.")
    }
    @Test func malformedAudioMakesTheSpeechSilentWithOneErrorAndTheSameTiming() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        let audio = try EncodedAudio(data: Array("definitely not mpeg".utf8), mediaType: EncodedAudio.mpeg, durationMs: 800)
        let speak = try rig.agent.speak("Hello there", audio: audio)
        var events = rig.host.advance()
        events += rig.step(to: 300); rig.agent.pause(); events += rig.step(to: 500); rig.agent.resume() // handed over again on resume
        events += rig.step(to: 1200)
        #expect(Rig.errors(events) == [0], "\(rig.describe(events))")
        #expect(Rig.speechEnd(events) == 1000, "\(rig.describe(events))")
        #expect(speak.status == .completed)
        #expect(rig.agent.speechAudioStatus.contains("could not be decoded"), "\(rig.agent.speechAudioStatus)")
    }
    @Test func anOutputLostDuringPlaybackIsReportedLaterAtTheProcessedTime() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000)) // ≈ 1,045 ms decoded
        var events = rig.host.advance()
        try #require(rig.started, "\(rig.describe(events))")
        try rig.render(ms: 250) // 250 of ≈ 1,045 ms rendered: the decoded audio is still playing
        events += rig.step(to: 250)
        try #require(rig.sink.completedClips == 0 && rig.sink.isPlayingNow, "\(rig.describe(events))")
        // The system stops the engine when the output configuration changes (a device lost); the notification arrives on another thread.
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.sink.engineOutput.engine); done.signal()
        }
        done.wait()
        #expect(rig.sink.engineOutput.configurationChanges == 1)
        #expect(rig.agent.nextDueTime() == 250, "the error waits for the next advance: \(rig.describe(events))")
        events += rig.step(to: 1100)
        #expect(Rig.errors(events) == [250], "\(rig.describe(events))")
        #expect(Rig.speechEnd(events) == 1000, "\(rig.describe(events))")
    }
    @Test func anOutputChangeAfterTheDecodedAudioFinishedIsNoProblem() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        try rig.agent.speak("Hello there", audio: try Self.tone(12, declared: 3000)) // ≈ 313 ms decoded, 3,000 ms declared
        var events = rig.host.advance()
        try #require(rig.started, "\(rig.describe(events))")
        try rig.offline.render(Self.segmentFrames + 4096) // the whole decoded segment was rendered
        #expect(OfflineOutput.completion(rig.sink), "\(rig.describe(events))")
        events += rig.step(to: 1000)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.sink.engineOutput.engine)
        #expect(rig.sink.engineOutput.configurationChanges == 1)
        events += rig.step(to: 3100)
        #expect(Rig.errors(events).isEmpty, "\(rig.describe(events))")
        #expect(Rig.speechEnd(events) == 3000, "\(rig.describe(events))")
    }
    @Test func anOutputChangeWhileTheDecodedAudioIsStillPlayingIsOneErrorAtTheProcessedTime() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        try rig.agent.speak("Hello there", audio: try Self.tone(12, declared: 3000))
        var events = rig.host.advance()
        try #require(rig.started, "\(rig.describe(events))")
        try rig.offline.render(Self.segmentFrames / 2) // half of the decoded segment
        events += rig.step(to: 150)
        try #require(rig.sink.completedClips == 0, "\(rig.describe(events))")
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.sink.engineOutput.engine)
        events += rig.step(to: 3100)
        #expect(Rig.errors(events) == [150], "\(rig.describe(events))")
        #expect(Rig.speechEnd(events) == 3000, "\(rig.describe(events))")
    }
    @Test func aDeviceLossReportedByTheHostBeforeStoppingIsOneError() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        var events = rig.host.advance()
        try #require(rig.started, "\(rig.describe(events))")
        try rig.render(ms: 200)
        events += rig.step(to: 200)
        try #require(rig.sink.completedClips == 0, "\(rig.describe(events))")
        // What CharacterHost does on an iOS route loss: report, then stop the voices; the engine's own notification may follow.
        rig.sink.engineOutput.reportOutputProblem("the audio output device was lost")
        rig.agent.stopSpeechOutput()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.sink.engineOutput.engine)
        rig.sink.engineOutput.reportOutputProblem("the audio output device was lost")
        events += rig.step(to: 1100)
        #expect(Rig.errors(events) == [200], "\(rig.describe(events))")
        #expect(Rig.speechEnd(events) == 1000, "\(rig.describe(events))")
        #expect(rig.agent.speechAudioStatus.contains("device was lost"), "\(rig.agent.speechAudioStatus)")
    }
    @Test func reportingAnOutputProblemWithNothingPlayingReportsNothing() throws {
        let rig = try Rig()
        defer { rig.dispose() }
        rig.sink.engineOutput.reportOutputProblem("lost")
        try rig.agent.speak("Hi", audio: try EncodedAudio(data: Array("bad".utf8), mediaType: EncodedAudio.mpeg, durationMs: 300))
        let events = rig.host.advance() + rig.step(to: 400)
        rig.sink.engineOutput.reportOutputProblem("lost")
        #expect(Rig.errors(events) == [0], "only the decoding problem: \(rig.describe(events))")
        #expect(Rig.errors(rig.step(to: 500)).isEmpty)
    }
}
