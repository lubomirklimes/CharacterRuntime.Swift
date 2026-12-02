// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import AVFoundation
import CharacterRuntimeCore

/// A speech provider over `AVSpeechSynthesizer`: text is synthesized to PCM buffers (`write(_:toBufferCallback:)`), so the runtime plays
/// the speech through its own speech output and owns its timing, cancellation and lip-sync. Word timing comes from the synthesizer's
/// word markers where the system provides them (macOS 14, iOS 17 and later); otherwise word marks are distributed over the audio by text
/// position. The runtime's scheduler never depends on this class: it only polls the `SpeechSynthesis` it returns.
///
/// AVSpeechSynthesizer delivers its callbacks on the main run loop: synthesis completes while the main run loop runs (any app does).
public final class AVSpeechProvider: SpeechProvider, @unchecked Sendable {
    // @unchecked: `active` is only accessed while holding `gate`; settings are set before use.
    private let gate = NSLock()
    private var active: [ObjectIdentifier: AVSpeechSynthesizer] = [:]
    public let name = "AVSpeechSynthesizer"
    /// Pitch multiplier (0.5…2).
    public var pitchMultiplier: Float = 1
    /// Volume of the synthesized audio (0…1).
    public var volume: Float = 1
    /// Longest speech accepted (the runtime's sound policy).
    public var maxDurationMs = 60_000.0

    public init() {}

    public func voices() -> [SpeechVoice] {
        AVSpeechSynthesisVoice.speechVoices().map { v in
            let gender: SpeechVoiceGender
            switch v.gender { case .female: gender = .female; case .male: gender = .male; default: gender = .unknown }
            return SpeechVoice(id: v.identifier, name: v.name, language: v.language, gender: gender, provider: name)
        }
    }

    /// The speaking rate for a rate percentage (100 = the system default rate).
    public static func rate(percent: Int) -> Float {
        let r = AVSpeechUtteranceDefaultSpeechRate * Float(max(10, min(percent, 1000))) / 100
        return min(max(r, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    public func synthesize(_ request: SpeechSynthesisRequest) -> SpeechSynthesis {
        let result = SpeechSynthesis()
        let utterance = AVSpeechUtterance(string: request.text)
        if let id = request.voice?.id { utterance.voice = AVSpeechSynthesisVoice(identifier: id) }
        utterance.rate = AVSpeechProvider.rate(percent: request.ratePercent)
        utterance.pitchMultiplier = pitchMultiplier; utterance.volume = volume
        let collector = Collector(text: request.text, voice: request.voice, maxDurationMs: maxDurationMs)
        let synthesizer = AVSpeechSynthesizer()
        let key = ObjectIdentifier(synthesizer)
        gate.lock(); active[key] = synthesizer; gate.unlock()
        let finish: @Sendable () -> Void = { [weak self] in self?.gate.lock(); self?.active[key] = nil; self?.gate.unlock() }
        result.onCancel { [weak self] in
            DispatchQueue.main.async { self?.stop(key) }
        }
        let bufferCallback: AVSpeechSynthesizer.BufferCallback = { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                switch collector.finish() { case .success(let audio): result.complete(audio); case .failure(let e): result.fail("\(e)") }
                finish(); return
            }
            collector.append(pcm)
        }
        let start = {
            if #available(macOS 14.0, iOS 17.0, tvOS 17.0, *) {
                synthesizer.write(utterance, toBufferCallback: bufferCallback, toMarkerCallback: { markers in collector.markers(markers) })
            } else {
                synthesizer.write(utterance, toBufferCallback: bufferCallback)
            }
        }
        if Thread.isMainThread { start() } else { DispatchQueue.main.async(execute: start) }
        return result
    }

    /// Stops and releases the synthesizer of one request (main thread).
    private func stop(_ key: ObjectIdentifier) {
        gate.lock(); let synthesizer = active.removeValue(forKey: key); gate.unlock()
        synthesizer?.stopSpeaking(at: .immediate)
    }

    /// Collects the synthesized buffers and word markers of one utterance.
    final class Collector: @unchecked Sendable {
        // @unchecked: every member is accessed while holding `gate` (the synthesizer may call back on any thread).
        private let gate = NSLock()
        let text: String, voice: SpeechVoice?, maxDurationMs: Double
        var samples: [Int16] = []
        var sampleRate = 22_050.0
        var bytesPerFrame = 4
        var words: [(byteOffset: Int, start: Int, length: Int)] = []
        var failure: String?
        init(text: String, voice: SpeechVoice?, maxDurationMs: Double) { self.text = text; self.voice = voice; self.maxDurationMs = maxDurationMs }

        func append(_ pcm: AVAudioPCMBuffer) {
            gate.lock(); defer { gate.unlock() }
            sampleRate = pcm.format.sampleRate
            bytesPerFrame = Int(pcm.format.streamDescription.pointee.mBytesPerFrame)
            let n = Int(pcm.frameLength)
            if Double(samples.count + n) > maxDurationMs * sampleRate / 1000 { failure = "Speech exceeds the sound duration policy."; return }
            if let f = pcm.floatChannelData {
                for i in 0..<n { samples.append(Int16(max(-32768, min(32767, (f[0][i] * 32768).rounded())))) }
            } else if let s = pcm.int16ChannelData {
                for i in 0..<n { samples.append(s[0][i]) }
            } else { failure = "Unsupported synthesizer buffer format." }
        }
        @available(macOS 14.0, iOS 17.0, tvOS 17.0, *)
        func markers(_ markers: [AVSpeechSynthesisMarker]) {
            gate.lock(); defer { gate.unlock() }
            for m in markers where m.mark == .word { words.append((m.byteSampleOffset, m.textRange.location, m.textRange.length)) }
        }
        func finish() -> Result<SpeechAudio, UnsupportedError> {
            gate.lock(); defer { gate.unlock() }
            if let failure { return .failure(UnsupportedError(failure)) }
            if samples.isEmpty { return .failure(UnsupportedError("The synthesizer produced no audio.")) }
            let rate = Int(sampleRate.rounded())
            let audio: WaveAudio
            do { audio = try WaveAudio.read(WaveAudio.pcm16(samples, channels: 1, rate: rate)) }
            catch { return .failure(UnsupportedError("The synthesized audio is not playable: \(error)")) }
            var marks: [SpeechWordMark]
            if !words.isEmpty {
                marks = words.map { SpeechWordMark(offsetMs: Double($0.byteOffset) / Double(max(1, bytesPerFrame)) / sampleRate * 1000, textStart: $0.start, textLength: $0.length) }
            } else {
                // No markers: distribute the words over the audio by their position in the text.
                let units = max(1, text.utf16.count)
                marks = SpeechText.words(text).map { SpeechWordMark(offsetMs: audio.durationMs * Double($0.start) / Double(units), textStart: $0.start, textLength: $0.length) }
            }
            return .success(SpeechAudio(audio: audio, durationMs: audio.durationMs, words: marks, visemes: [], phonemes: [], voice: voice,
                                        note: "Synthesized by AVSpeechSynthesizer."))
        }
    }
}
