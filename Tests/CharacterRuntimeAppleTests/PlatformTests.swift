// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
import CoreGraphics
import AVFoundation
@testable import CharacterRuntimeApple
import CharacterRuntimeCore
import CharacterRuntimeTestSupport

/// A synthetic MPEG-1 Layer III stream: `frames` silent frames (128 kbit/s, 44.1 kHz, mono; empty granules decode to silence).
func silentMp3Wave(frames: Int) -> [UInt8] {
    var stream = [UInt8]()
    for _ in 0..<frames { stream += [0xFF, 0xFB, 0x90, 0xC4] + [UInt8](repeating: 0, count: 413) } // 417-byte frames
    var w = [UInt8]()
    func ascii(_ s: String) { w += Array(s.utf8) }
    func u32(_ v: Int) { for i in 0..<4 { w.append(UInt8((v >> (8 * i)) & 255)) } }
    func u16(_ v: Int) { w.append(UInt8(v & 255)); w.append(UInt8(v >> 8)) }
    ascii("RIFF"); u32(4 + 8 + 30 + 8 + stream.count + (stream.count & 1)); ascii("WAVE")
    ascii("fmt "); u32(30); u16(0x55); u16(1); u32(44100); u32(16000); u16(1); u16(0)
    u16(12); u16(1); u32(2); u16(417); u16(1); u16(1393) // MPEGLAYER3WAVEFORMAT extension
    ascii("data"); u32(stream.count); w += stream; if stream.count & 1 == 1 { w.append(0) }
    return w
}

@Suite(.timeLimit(.minutes(2))) struct Mp3Tests {
    @Test func syntheticLayer3StreamIsValidatedAndDecodedBySystem() throws {
        let wave = try WaveAudio.read(silentMp3Wave(frames: 20))
        #expect(wave.playableFormat == .mpegLayer3 && wave.sampleRate == 44100 && wave.channels == 1)
        #expect(abs(wave.durationMs - 20 * 1152 * 1000 / 44100.0) < 1e-6)
        let buffer = try #require(try AudioBuffers.buffer(wave))
        #expect(buffer.format.sampleRate == 44100 && buffer.frameLength > 0)
        let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        #expect(samples.allSatisfy { abs($0) < 1e-4 }) // silent frames decode to silence
    }
    @Test func truncatedStreamIsMalformed() {
        var bytes = silentMp3Wave(frames: 1)
        bytes.replaceSubrange(58..<62, with: [0, 0, 0, 0]) // no frame header left
        #expect(throws: InvalidArgumentError.self) { try WaveAudio.read(bytes) }
    }
}

@Suite(.timeLimit(.minutes(2))) @MainActor struct LifecycleTests {
    func rig() throws -> (ManualClock, CharacterHost, HostedCharacter, HostedCharacter) {
        let clock = ManualClock()
        let host = CharacterHost(clock: clock, audioSession: .managedByApplication)
        var options = CharacterOptions(); options.idle = false; options.speechEnabled = false; options.soundEffects = false; options.visible = true
        let a = try host.loadCharacter(bytes: SyntheticAcs.runtime().build(), name: "a", options: options)
        let b = try host.loadCharacter(bytes: SyntheticAcs.runtime().build(), name: "b", options: options)
        host.stop()
        return (clock, host, a, b)
    }
    @Test func suspensionPausesRunningCharactersAndKeepsRequests() throws {
        let (clock, host, a, b) = try rig()
        var notes = [HostLifecycleEvent]()
        host.onLifecycle = { notes.append($0) }
        let play = try a.agent.play("Greet")
        b.pause() // paused by the application: the suspension must not resume it
        clock.advance(100); host.tick()
        host.suspend(.application)
        host.suspend(.audioInterruption)
        #expect(a.agent.isPaused && b.agent.isPaused)
        clock.advance(5_000); host.tick()
        #expect(play.status == .running) // a suspension is not a request: nothing is cancelled
        host.resume(.application)
        #expect(a.agent.isPaused) // still suspended for the audio interruption
        host.resume(.audioInterruption)
        #expect(!a.agent.isPaused && b.agent.isPaused)
        for _ in 0..<30 { clock.advance(10); host.tick() }
        #expect(play.status == .completed && play.endedAtMs == 5_300) // the paused time is not played
        #expect(notes == [.suspended(.application), .suspended(.audioInterruption), .resumed(.application), .resumed(.audioInterruption)])
        host.dispose()
    }
    @Test func removalDuringAnimationAndSpeechReleasesEverything() throws {
        let (clock, host, a, b) = try rig()
        let play = try a.agent.play("Greet"), speak = try b.agent.think("Removing during a thought")
        clock.advance(50); host.tick()
        host.remove(a); host.remove(b)
        #expect(play.reason == .disposed && speak.reason == .disposed)
        #expect(a.agent.isDisposed && a.image == nil && a.agent.resources.statistics.frames.entries == 0)
        #expect(host.characters.isEmpty)
        host.dispose()
        #expect(host.isDisposed)
        #expect(throws: AgentDisposedError.self) { try host.loadCharacter(bytes: SyntheticAcs.runtime().build(), name: "c") }
    }
    @Test func pixelAwareHitTesting() throws {
        let (clock, host, a, _) = try rig()
        try a.agent.setPosition(x: 10, y: 20)
        a.agent.scale = 2
        try a.agent.play("Greet")
        for _ in 0..<25 { clock.advance(10); host.tick() } // last frame: image 3, transparent corners
        #expect(a.frame.frame == 2)
        #expect(!a.hitTest(CGPoint(x: 10.5, y: 20.5)))   // pixel (0, 0): the color key
        #expect(a.hitTest(CGPoint(x: 13, y: 20.5)))      // pixel (1, 0): opaque
        #expect(!a.hitTest(CGPoint(x: 9, y: 25)))        // outside the canvas
        #expect(a.bounds == CGRect(x: 10, y: 20, width: 8, height: 8))
        host.dispose()
    }
    @Test func memoryPressureReleasesCachesThatRefillOnDemand() throws {
        let (clock, host, a, _) = try rig()
        try a.agent.play("Greet")
        for _ in 0..<5 { clock.advance(10); host.tick() }
        #expect(a.agent.resources.statistics.frames.entries > 0)
        host.releaseCaches()
        #expect(a.agent.resources.statistics.frames.entries == 0 && a.renderer.cachedBytes == 0)
        for _ in 0..<15 { clock.advance(10); host.tick() }
        #expect(a.image != nil)
        host.dispose()
    }
    @Test func speechRateIsASessionSetting() throws {
        let (_, host, a, _) = try rig()
        a.agent.speechRatePercent = 5_000
        #expect(a.agent.speechRatePercent == 1000)
        host.dispose()
    }
}

@Suite(.timeLimit(.minutes(2))) struct SharedOutputTests {
    /// Two voices on one engine, deterministically: an offline output renders both clips (no output device), both complete once, and
    /// closed sinks ignore later calls.
    @Test func sinksShareOneOfflineEngine() throws {
        let offline = try OfflineOutput()
        let first = AVAudioSink(output: offline.output), second = AVAudioSink(output: offline.output)
        defer { first.close(); second.close(); offline.close() }
        let clip = try WaveAudio.read(SyntheticAcs.pcm16(ms: 40))
        first.play(clip, offsetMs: 0); second.play(clip, offsetMs: 10)
        #expect(first.status == "Playing \(clip.codecName) 8000 Hz from 0 ms.", "\(first.status)")
        #expect(second.status == "Playing \(clip.codecName) 8000 Hz from 10 ms.", "\(second.status)")
        try offline.render(Int(OfflineOutput.rate / 10)) // 100 ms: both clips (40 and 30 ms) were consumed
        #expect(OfflineOutput.completion(first) && OfflineOutput.completion(second),
                "completions \(first.completedClips), \(second.completedClips) after \(offline.rendered) frames")
        #expect(offline.audible.count > 0, "nothing audible in \(offline.rendered) rendered frames")
        first.close()
        first.play(clip, offsetMs: 0) // a closed sink ignores later calls
        #expect(first.completedClips == 1)
    }
    /// The same on the machine's real output device (native integration).
    @Test(.nativeAudio) func sinksShareOneEngine() throws {
        let output = AudioEngineOutput()
        let first = AVAudioSink(output: output), second = AVAudioSink(output: output)
        let clip = try WaveAudio.read(SyntheticAcs.pcm16(ms: 40))
        first.play(clip, offsetMs: 0); second.play(clip, offsetMs: 10)
        for sink in [first, second] { #expect(sink.status.hasPrefix("Playing") || sink.status.hasPrefix("Audio unavailable")) }
        first.close(); second.close(); output.close()
        second.play(clip, offsetMs: 0) // closed sinks ignore later calls
    }
}
