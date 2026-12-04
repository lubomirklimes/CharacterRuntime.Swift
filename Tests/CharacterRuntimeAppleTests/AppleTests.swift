// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
import CoreGraphics
import AVFoundation
@testable import CharacterRuntimeApple
import CharacterRuntimeCore
import CharacterRuntimeTestSupport

@Suite(.timeLimit(.minutes(2))) struct RendererTests {
    /// Reads a CGImage back as straight RGBA bytes.
    func pixels(_ image: CGImage, width: Int, height: Int, scale: CGFloat = 1) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        }
        return out
    }
    @Test func imagesArePixelExact() throws {
        let source = try CharacterFile.open(SyntheticAcs.runtime().build(), sourceName: "t")
        let renderer = FrameRenderer(resources: CharacterResources(source: source))
        let image = try renderer.image(animation: 0, frame: 2) // image 3: a ring of opaque pixels around transparent corners
        let composed = try source.document.decodeImage(3)
        #expect(image.width == 4 && image.height == 4 && image.alphaInfo == .last)
        #expect(pixels(image, width: 4, height: 4) == composed.pixels) // opaque or fully transparent: premultiplied equals straight
    }
    @Test func nearestNeighborScalingKeepsHardEdges() throws {
        let source = try CharacterFile.open(SyntheticAcs.runtime().build(), sourceName: "t")
        let renderer = FrameRenderer(resources: CharacterResources(source: source))
        let frame = AgentFrame(animation: 0, frame: 2, mouth: nil, blank: false, visible: true, position: .zero, scale: 1, width: 4, height: 4)
        var out = [UInt8](repeating: 0, count: 8 * 8 * 4)
        try out.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            try renderer.draw(frame, in: ctx, contentsScale: 2, canvasHeight: 4) // a 2× (Retina) backing store
        }
        let values = Set(stride(from: 3, to: out.count, by: 4).map { out[$0] })
        #expect(values == [0, 255]) // no interpolated (partially transparent) pixels
        #expect(Array(out[0..<4]) == [0, 0, 0, 0] && Array(out[(1 * 32 + 2 * 4)..<(1 * 32 + 2 * 4 + 4)]) == [0xFF, 0, 0, 255])
    }
    @Test func cacheIsBoundedAndShared() throws {
        let source = try CharacterFile.open(SyntheticAcs.runtime().build(), sourceName: "t")
        let renderer = FrameRenderer(resources: CharacterResources(source: source), budgetBytes: 64)
        let a = try renderer.image(animation: 0, frame: 0), b = try renderer.image(animation: 1, frame: 0)
        #expect(a === b && renderer.hits == 1)
        _ = try renderer.image(animation: 0, frame: 1)
        #expect(renderer.cachedBytes <= 64)
        renderer.clear()
        #expect(renderer.cachedBytes == 0)
    }
}

@Suite(.timeLimit(.minutes(2))) struct AudioAdapterTests {
    @Test func pcmBuffersFromEverySupportedLayout() throws {
        let clip = try WaveAudio.read(SyntheticAcs.pcm16(ms: 100))
        let buffer = try #require(try AudioBuffers.buffer(clip))
        #expect(buffer.frameLength == 800 && buffer.format.sampleRate == 8000 && buffer.format.channelCount == 1)
        #expect(buffer.floatChannelData![0][1] == Float(64) / 32768)
        let late = try #require(try AudioBuffers.buffer(clip, offsetMs: 50))
        #expect(late.frameLength == 400)
        #expect(try AudioBuffers.buffer(clip, offsetMs: 100) == nil)
        let mu = try WaveAudio.read(WaveAudio.pcm16([0, 1000, -1000, 0], channels: 2, rate: 22050))
        let stereo = try #require(try AudioBuffers.buffer(mu))
        #expect(stereo.format.channelCount == 2 && stereo.frameLength == 2 && stereo.floatChannelData![1][0] == Float(1000) / 32768)
    }
    /// The machine's real output device (native integration; the same adapter on an offline output is verified deterministically by
    /// `SharedOutputTests` and the encoded playback tests).
    @Test(.nativeAudio) func sinkReportsWhatItDid() throws {
        let sink = AVAudioSink()
        sink.play(try WaveAudio.read(SyntheticAcs.pcm16(ms: 50)), offsetMs: 0)
        // Without an output device the engine cannot start: the status says so instead of claiming playback.
        #expect(sink.status.hasPrefix("Playing") || sink.status.hasPrefix("Audio unavailable"))
        sink.stop(); sink.close()
    }
}

@Suite(.timeLimit(.minutes(2))) struct SpeechAdapterTests {
    @Test func rateMappingIsBounded() {
        #expect(AVSpeechProvider.rate(percent: 100) == AVSpeechUtteranceDefaultSpeechRate)
        #expect(AVSpeechProvider.rate(percent: 10_000) <= AVSpeechUtteranceMaximumSpeechRate)
        #expect(AVSpeechProvider.rate(percent: 1) >= AVSpeechUtteranceMinimumSpeechRate)
    }
    @Test(.nativeSpeech) func voicesAreReported() {
        let voices = AVSpeechProvider().voices()
        #expect(voices.allSatisfy { !$0.id.isEmpty && $0.provider == "AVSpeechSynthesizer" })
    }
    @Test func collectorBuildsTimedSpeech() throws {
        let collector = AVSpeechProvider.Collector(text: "Hello brave world", voice: nil, maxDurationMs: 60_000)
        let format = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22050)!
        buffer.frameLength = 22050
        collector.append(buffer)
        let speech = try collector.finish().get()
        #expect(abs(speech.durationMs - 1000) < 1e-6 && speech.audio != nil)
        #expect(speech.words.map(\.textStart) == [0, 6, 12]) // no markers: distributed by text position
    }
    /// Synthesis by the system speech services (native integration). AVSpeechSynthesizer calls back on the main run loop, so the wait
    /// suspends (never blocks) the main actor; a synthesis that has not finished within the limit is cancelled, which stops and releases
    /// its synthesizer.
    @Test(.nativeSpeech) @MainActor func synthesizesThroughTheProviderContract() async throws {
        let provider = AVSpeechProvider()
        guard let voice = provider.voices().first(where: { $0.language.hasPrefix("en") }) else { // no voices installed
            if NativeIntegration.speechRequired { Issue.record("No English voice is installed.") }
            return
        }
        let synthesis = provider.synthesize(SpeechSynthesisRequest(text: "Hello.", voice: voice))
        let deadline = Date().addingTimeInterval(20)
        while synthesis.result == nil && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let outcome = synthesis.result
        if outcome == nil { synthesis.cancel() }
        switch outcome {
        case .completed(let audio)?: #expect(audio.durationMs > 0 && audio.audio?.sampleRate ?? 0 > 0)
        case .failed(let message)?:
            // Speech engines are a capability of the machine (CI runners may have none); CHARACTERRUNTIME_REQUIRE_SPEECH=1 makes it mandatory.
            if ProcessInfo.processInfo.environment["CHARACTERRUNTIME_REQUIRE_SPEECH"] == "1" { Issue.record("Synthesis failed: \(message)") }
        default:
            if ProcessInfo.processInfo.environment["CHARACTERRUNTIME_REQUIRE_SPEECH"] == "1" { Issue.record("Synthesis did not finish.") }
        }
    }
}

@Suite(.timeLimit(.minutes(2))) @MainActor struct HostTests {
    /// The asynchronous request API on a manual clock. The application manages the audio session (the shared iOS session is native
    /// integration: `automaticAudioSessionPolicy`), sound effects and speech are off: no audio or speech service is used. Every wait is
    /// bounded: a request that never ends fails the test with its name instead of holding it.
    @Test func hostedCharacterPlaysThroughAsyncRequests() async throws {
        let clock = ManualClock()
        let host = CharacterHost(clock: clock, audioSession: .managedByApplication)
        defer { host.dispose() }
        var options = CharacterOptions(); options.idle = false; options.speech = nil; options.soundEffects = false
        let character = try host.loadCharacter(bytes: SyntheticAcs.runtime().build(), name: "synthetic", options: options)
        host.stop()
        let playDone = Finished()
        let play = Task { defer { playDone.set() }; return try await character.play("Greet") }
        try #require(await eventually(within: 10) { character.agent.activeRequest != nil }, "Greet was not submitted") // at t = 0
        for _ in 0..<40 { clock.advance(10); host.tick(); await Task.yield() }
        let result = try await value(of: play, finished: playDone, within: 10, "play(\"Greet\") at logical \(clock.nowMs) ms")
        #expect(result.isCompleted && result.endedAtMs == 300)
        #expect(character.image == nil && character.frame.animation == 0) // characters start hidden
        let showDone = Finished()
        let show = Task { defer { showDone.set() }; return try await character.show(fast: true) }
        try #require(await eventually(within: 10) { character.agent.isVisibleOrShowing }, "Show was not submitted")
        clock.advance(10); host.tick()
        _ = try await value(of: show, finished: showDone, within: 10, "show(fast: true) at logical \(clock.nowMs) ms")
        #expect(character.isVisible && character.image != nil)
        let failedDone = Finished()
        let failed = Task { defer { failedDone.set() }; return try await character.play("Missing") }
        await #expect(throws: AgentRequestError.self) { try await value(of: failed, finished: failedDone, within: 10, "play(\"Missing\")") }
        host.remove(character)
        #expect(host.characters.isEmpty)
    }
    /// `AudioSessionPolicy.automatic` on the shared iOS audio session (native integration: activating the session uses the audio
    /// hardware). On macOS there is no audio session and nothing is changed.
    @Test(.nativeAudio) func automaticAudioSessionPolicy() {
        let host = CharacterHost(clock: ManualClock(), audioSession: .automatic)
        defer { host.dispose() }
        #if os(iOS)
        // The host sets .playback (mixing with others) when the session was at the system default; a category chosen before is kept. A
        // session still at the default means it could not be configured (no audio hardware): a failure only when audio is required.
        let session = AVAudioSession.sharedInstance()
        if session.category == .soloAmbient {
            if NativeIntegration.audioRequired { Issue.record("The shared audio session was not configured.") }
        } else if session.category == .playback {
            #expect(session.categoryOptions.contains(.mixWithOthers), "options \(session.categoryOptions.rawValue)")
        }
        #else
        #expect(!AudioSessionSupport.configure(.automatic))
        #endif
    }
}

/// The README example (compiled, not run: it needs a character file).
@MainActor
func readmeExample(characterURL: URL) async throws {
    let host = CharacterHost()
    let character = try await host.loadCharacter(from: characterURL)
    character.onFrame = { c in _ = c.image }
    try await character.show()
    try await character.play("Greet")
    try await character.speak("Hello!")
    try await character.move(to: CGPoint(x: 300, y: 200))
}
