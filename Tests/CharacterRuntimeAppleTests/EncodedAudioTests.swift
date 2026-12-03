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

@Suite struct EncodedDecodingTests {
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
        let sink = AVAudioSink(), log = ProblemLog()
        sink.playEncoded(audio, offsetMs: 0, problem: log.report)
        if decoded == nil {
            #expect(log.messages.count == 1 && log.messages[0].contains("could not be decoded"), "\(name): \(log.messages)")
            #expect(sink.status.hasPrefix("Audio unavailable"))
        }
        #expect(!sink.isPlayingNow || decoded != nil)
        sink.close()
    }
}

@Suite struct EncodedPlaybackTests {
    static let deviceRequired = ProcessInfo.processInfo.environment["CHARACTERRUNTIME_REQUIRE_AUDIO"] == "1"
    static func tone(_ frames: Int, declared: Int) throws -> EncodedAudio {
        try EncodedAudio(data: SyntheticMp3.tone(frames: frames), mediaType: EncodedAudio.mpeg, durationMs: declared)
    }

    @Test func theEngineRendersTheWholeDecodedSegment() async throws {
        let sink = AVAudioSink(), log = ProblemLog()
        sink.playEncoded(try Self.tone(12, declared: 300), offsetMs: 0, problem: log.report) // ≈ 313 ms decoded
        guard sink.status.hasPrefix("Playing encoded") else {
            // No output device (CI): the problem is reported instead of claiming playback.
            #expect(log.messages.count == 1 && log.messages[0].contains("audio output failed"), "\(sink.status)")
            if Self.deviceRequired { Issue.record("No audio output: \(sink.status)") }
            sink.close(); return
        }
        #expect(log.messages.isEmpty && sink.isPlayingNow)
        let started = Date(), deadline = started.addingTimeInterval(3)
        while sink.completedClips == 0 && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        let elapsed = Date().timeIntervalSince(started)
        // The player node played back every frame of the ≈ 313 ms segment, in real time (rendered by the engine's output).
        #expect(sink.completedClips == 1)
        #expect(elapsed > 0.25 && elapsed < 2.5, "played back after \(elapsed) s")
        sink.close()
    }
    @Test func aClosedOutputIsAnOutputFailure() throws {
        let output = AudioEngineOutput()
        let sink = AVAudioSink(output: output), log = ProblemLog()
        output.close()
        sink.playEncoded(try Self.tone(4, declared: 100), offsetMs: 0, problem: log.report)
        #expect(log.messages.count == 1 && log.messages[0].contains("audio output failed"))
        #expect(!sink.isPlayingNow)
        sink.close()
        let closed = ProblemLog()
        sink.playEncoded(try Self.tone(4, declared: 100), offsetMs: 0, problem: closed.report)
        #expect(closed.messages == ["the audio output was closed"])
    }
    @Test func anOffsetPastTheDecodedAudioPlaysNothingAndIsNoProblem() throws {
        let sink = AVAudioSink(), log = ProblemLog()
        sink.playEncoded(try Self.tone(4, declared: 2000), offsetMs: 1500, problem: log.report) // ≈ 104 ms decoded
        #expect(log.messages.isEmpty && sink.status.hasPrefix("Skipped") && !sink.isPlayingNow)
        sink.close()
    }

    /// An agent whose speech output is the real adapter, on a manual clock.
    final class Rig {
        let clock = ManualClock()
        let host: AgentHost
        let agent: CharacterAgent
        let sink = AVAudioSink()
        init() throws {
            host = AgentHost(clock: clock)
            var o = AgentOptions(); o.initialVisibility = .visible; o.idle = IdleOptions(enabled: false)
            let s = sink; o.speechAudio = { s }
            agent = try host.load(bytes: SyntheticAcs.runtime().build(), sourceName: "a", options: o)
            agent.balloonEnabled = true
        }
        var engineAvailable: Bool { sink.status.hasPrefix("Playing encoded") }
        func step(to t: Double) -> [AgentEvent] { clock.set(t); return host.advance() }
        static func errors(_ events: [AgentEvent]) -> [Double] {
            events.compactMap { if case .runtimeError("speech-audio", _) = $0.kind { return $0.timeMs }; return nil }
        }
        static func speechEnd(_ events: [AgentEvent]) -> Double? {
            events.first { if case .speechEnded = $0.kind { return true }; return false }?.timeMs
        }
    }

    @Test func declaredDurationTimesTheSpeechWhetherTheDecodedAudioIsShorterOrLonger() throws {
        for (frames, declared) in [(12, 1500), (40, 400)] { // ≈ 313 ms decoded for 1,500 declared; ≈ 1,045 ms decoded for 400 declared
            let rig = try Rig()
            let speak = try rig.agent.speak("Hello there", audio: try Self.tone(frames, declared: declared))
            var events = rig.host.advance()
            let available = rig.engineAvailable
            #expect(available == rig.sink.isPlayingNow)
            if !available { #expect(Rig.errors(events) == [0]); if Self.deviceRequired { Issue.record("No audio output: \(rig.sink.status)") } }
            events += rig.step(to: Double(declared) - 1)
            #expect(!speak.isTerminal)
            events += rig.step(to: Double(declared) + 100)
            #expect(Rig.speechEnd(events) == Double(declared) && speak.status == .completed)
            #expect(!rig.sink.isPlayingNow) // longer decoded audio is cut at the declared end
            #expect(Rig.errors(events).count == (available ? 0 : 1))
            rig.host.dispose()
        }
    }
    @Test func pauseStopsTheAdapterAndResumeRestartsItAtTheLogicalOffset() throws {
        let rig = try Rig()
        let speak = try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        rig.host.advance()
        let available = rig.engineAvailable
        _ = rig.step(to: 300)
        rig.agent.pause()
        #expect(!rig.sink.isPlayingNow)
        _ = rig.step(to: 900)
        rig.agent.resume()
        if available {
            #expect(rig.sink.isPlayingNow && rig.sink.status.hasSuffix("from 300 ms."), "\(rig.sink.status)")
        }
        let events = rig.step(to: 1700)
        #expect(Rig.speechEnd(events) == 1600 && speak.status == .completed && !rig.sink.isPlayingNow)
        rig.host.dispose()
    }
    @Test func cancellationStopsTheAdapter() throws {
        let rig = try Rig()
        let speak = try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        rig.host.advance()
        _ = rig.step(to: 200)
        speak.cancel()
        #expect(!rig.sink.isPlayingNow && speak.reason == .cancelledByCaller && speak.endedAtMs == 200)
        rig.host.dispose()
    }
    @Test func aLateStartPlaysFromTheLogicalOffsetOrIsSkipped() throws {
        // The speech waits for Greet (300 ms); the host advances only later.
        let late = try Rig()
        try late.agent.play("Greet")
        try late.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        _ = late.step(to: 700) // the speech started at 300: the audio starts 400 ms in
        if late.engineAvailable { #expect(late.sink.status.hasSuffix("from 400 ms."), "\(late.sink.status)") }
        late.host.dispose()
        let skipped = try Rig()
        try skipped.agent.play("Greet")
        try skipped.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        let events = skipped.step(to: 1500) // after the end of the speech: nothing is sent
        #expect(Rig.errors(events) == [300] && Rig.speechEnd(events) == 1300 && !skipped.sink.isPlayingNow)
        #expect(skipped.sink.status == "Idle.")
        skipped.host.dispose()
    }
    @Test func malformedAudioMakesTheSpeechSilentWithOneErrorAndTheSameTiming() throws {
        let rig = try Rig()
        let audio = try EncodedAudio(data: Array("definitely not mpeg".utf8), mediaType: EncodedAudio.mpeg, durationMs: 800)
        let speak = try rig.agent.speak("Hello there", audio: audio)
        var events = rig.host.advance()
        events += rig.step(to: 300); rig.agent.pause(); events += rig.step(to: 500); rig.agent.resume() // handed over again on resume
        events += rig.step(to: 1200)
        #expect(Rig.errors(events) == [0] && Rig.speechEnd(events) == 1000 && speak.status == .completed)
        #expect(rig.agent.speechAudioStatus.contains("could not be decoded"))
        rig.host.dispose()
    }
    @Test func anOutputLostDuringPlaybackIsReportedLaterAtTheProcessedTime() throws {
        let rig = try Rig()
        try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        var events = rig.host.advance()
        guard rig.engineAvailable else { rig.host.dispose(); return } // nothing plays: nothing to lose
        events += rig.step(to: 250)
        // The system stops the engine when the output configuration changes (a device lost); the notification arrives on another thread.
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.sink.engineOutput.engine); done.signal()
        }
        done.wait()
        #expect(rig.agent.nextDueTime() == 250) // the error waits for the next advance
        events += rig.step(to: 1100)
        #expect(Rig.errors(events) == [250] && Rig.speechEnd(events) == 1000)
        rig.host.dispose()
    }
    @Test func anOutputChangeAfterTheDecodedAudioFinishedIsNoProblem() async throws {
        let rig = try Rig()
        try rig.agent.speak("Hello there", audio: try Self.tone(12, declared: 3000)) // ≈ 313 ms decoded, 3,000 ms declared
        var events = rig.host.advance()
        guard rig.engineAvailable else { rig.host.dispose(); return }
        let deadline = Date().addingTimeInterval(3)
        while rig.sink.completedClips == 0 && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(rig.sink.completedClips == 1)
        events += rig.step(to: 1000)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.sink.engineOutput.engine)
        events += rig.step(to: 3100)
        #expect(Rig.errors(events).isEmpty && Rig.speechEnd(events) == 3000)
        rig.host.dispose()
    }
    @Test func aDeviceLossReportedByTheHostBeforeStoppingIsOneError() throws {
        let rig = try Rig()
        try rig.agent.speak("Hello there", audio: try Self.tone(40, declared: 1000))
        var events = rig.host.advance()
        guard rig.engineAvailable else { rig.host.dispose(); return }
        events += rig.step(to: 200)
        // What CharacterHost does on an iOS route loss: report, then stop the voices; the engine's own notification may follow.
        rig.sink.engineOutput.reportOutputProblem("the audio output device was lost")
        rig.agent.stopSpeechOutput()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.sink.engineOutput.engine)
        rig.sink.engineOutput.reportOutputProblem("the audio output device was lost")
        events += rig.step(to: 1100)
        #expect(Rig.errors(events) == [200] && Rig.speechEnd(events) == 1000)
        #expect(rig.agent.speechAudioStatus.contains("device was lost"))
        rig.host.dispose()
    }
    @Test func reportingAnOutputProblemWithNothingPlayingReportsNothing() throws {
        let rig = try Rig()
        rig.sink.engineOutput.reportOutputProblem("lost")
        try rig.agent.speak("Hi", audio: try EncodedAudio(data: Array("bad".utf8), mediaType: EncodedAudio.mpeg, durationMs: 300))
        let events = rig.host.advance() + rig.step(to: 400)
        rig.sink.engineOutput.reportOutputProblem("lost")
        #expect(Rig.errors(events) == [0] && Rig.errors(rig.step(to: 500)).isEmpty) // only the decoding problem
        rig.host.dispose()
    }
}
