// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeAcs

public enum SpeechVoiceGender: String, Sendable { case unknown, female, male, neutral }

/// An installed (modern) voice of a speech provider. `id` is the provider's own identifier; it is never stored in ACS metadata.
public struct SpeechVoice: Hashable, Sendable {
    public let id: String
    public let name: String
    /// BCP 47 language, for example en-US or cs-CZ (empty when unknown).
    public let language: String
    public let gender: SpeechVoiceGender
    public let provider: String
    public init(id: String, name: String, language: String, gender: SpeechVoiceGender, provider: String) {
        self.id = id; self.name = name; self.language = language; self.gender = gender; self.provider = provider
    }
}

/// A word of the spoken text: where it starts in the audio and in the text (UTF-16 offsets).
public struct SpeechWordMark: Hashable, Sendable {
    public let offsetMs: Double
    public let textStart: Int
    public let textLength: Int
    public init(offsetMs: Double, textStart: Int, textLength: Int) { self.offsetMs = offsetMs; self.textStart = textStart; self.textLength = textLength }
}
/// A phoneme in IPA as reported by a provider.
public struct SpeechPhoneme: Hashable, Sendable {
    public let offsetMs: Double
    public let durationMs: Double
    public let ipa: String
    public init(offsetMs: Double, durationMs: Double, ipa: String) { self.offsetMs = offsetMs; self.durationMs = durationMs; self.ipa = ipa }
}
/// A timed mouth shape (nil = the frame's own mouth).
public struct VisemeCue: Hashable, Sendable {
    public let timeMs: Double
    public let shape: MouthShape?
    public init(timeMs: Double, shape: MouthShape?) { self.timeMs = timeMs; self.shape = shape }
}

/// One synthesis request.
public struct SpeechSynthesisRequest: Sendable {
    public let text: String
    public let voice: SpeechVoice?
    /// Speaking rate relative to the voice's normal rate (100 = normal).
    public let ratePercent: Int
    public init(text: String, voice: SpeechVoice?, ratePercent: Int = 100) { self.text = text; self.voice = voice; self.ratePercent = ratePercent }
}

/// Synthesized or recorded speech: audio (optional), duration and optional timing (milliseconds from the start of the audio).
public struct SpeechAudio: Sendable {
    public let audio: WaveAudio?
    public let durationMs: Double
    public let words: [SpeechWordMark]
    /// Provider mouth timing already mapped to ACS shapes.
    public let visemes: [VisemeCue]
    public let phonemes: [SpeechPhoneme]
    public let voice: SpeechVoice?
    public let note: String
    public init(audio: WaveAudio?, durationMs: Double, words: [SpeechWordMark] = [], visemes: [VisemeCue] = [], phonemes: [SpeechPhoneme] = [],
                voice: SpeechVoice? = nil, note: String = "") {
        self.audio = audio; self.durationMs = durationMs; self.words = words; self.visemes = visemes; self.phonemes = phonemes; self.voice = voice; self.note = note
    }
}

/// Pre-recorded speech: the balloon text, the audio and optional cues relative to the start of the audio.
public struct SpeechContent: Sendable {
    public let text: String
    public let audio: WaveAudio?
    public let durationMs: Double?
    public let words: [SpeechWordMark]?
    public let mouth: [VisemeCue]?
    public init(text: String, audio: WaveAudio?, durationMs: Double? = nil, words: [SpeechWordMark]? = nil, mouth: [VisemeCue]? = nil) {
        self.text = text; self.audio = audio; self.durationMs = durationMs; self.words = words; self.mouth = mouth
    }
}

/// Encoded audio that the portable runtime does not decode: recorded speech from encoded audio with a declared duration (extension R3,
/// Runtime.md §16.5; CharacterPack.md §8.1). The runtime times the speech by `durationMs` only and hands the bytes to the speech output
/// (`EncodedAudioSink`); decoding is a platform service and its result never changes logical behavior. Immutable.
///
/// Media types: `audio/mpeg` (MPEG-1/2 Layer III). WAVE audio (`audio/wav`) is decoded portably instead: it is spoken as recorded speech
/// with `WaveAudio` (`CharacterAgent.speak(_:options:)` with `SpeechContent`), timed by its decoded duration.
public final class EncodedAudio: @unchecked Sendable, CustomStringConvertible {
    // @unchecked: every stored property is an immutable value.
    /// The media type of MPEG Layer III audio.
    public static let mpeg = "audio/mpeg"
    /// The longest declared duration (the speech duration limit, Runtime.md §19).
    public static let maxDurationMs = 600_000
    /// The encoded bytes, as stored.
    public let data: [UInt8]
    /// The media type in its canonical lowercase form.
    public let mediaType: String
    /// The declared logical duration in milliseconds: the speech's duration on every platform, whatever the decoded length.
    public let durationMs: Int
    public var length: Int { data.count }

    /// - Parameters:
    ///   - data: the encoded bytes, as stored.
    ///   - mediaType: `EncodedAudio.mpeg` (compared without regard to ASCII case); another type is misuse (`InvalidArgumentError`).
    ///   - durationMs: the declared logical duration, 0 … `maxDurationMs` milliseconds; another value is misuse (`InvalidArgumentError`).
    public init(data: [UInt8], mediaType: String, durationMs: Int) throws {
        if !Self.asciiEqualIgnoringCase(mediaType, Self.mpeg) {
            throw InvalidArgumentError("Encoded speech audio must be \(Self.mpeg) (audio/wav is decoded portably: speak it as SpeechContent).")
        }
        if durationMs < 0 || durationMs > Self.maxDurationMs { throw InvalidArgumentError("The declared duration is 0 to \(Self.maxDurationMs) ms.") }
        self.data = data; self.mediaType = Self.mpeg; self.durationMs = durationMs
    }
    /// - Parameter data: the encoded bytes (copied).
    public convenience init(data: Data, mediaType: String, durationMs: Int) throws { try self.init(data: [UInt8](data), mediaType: mediaType, durationMs: durationMs) }

    static func asciiEqualIgnoringCase(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        if x.count != y.count { return false }
        func fold(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 0x20 : c }
        for i in 0..<x.count where fold(x[i]) != fold(y[i]) { return false }
        return true
    }
    public var description: String { "\(mediaType), \(data.count) bytes, declared \(durationMs) ms" }
}

/// The pending result of one synthesis. A provider completes it once (possibly later, from any thread); the runtime polls it at logical
/// times, so the scheduler never waits on a thread. Thread-safe.
public final class SpeechSynthesis: @unchecked Sendable {
    // @unchecked: all mutable state is guarded by `gate`.
    public enum Outcome: Sendable { case completed(SpeechAudio), failed(String), cancelled }
    private let gate = NSLock()
    private var outcome: Outcome?
    private var cancelHandlers: [@Sendable () -> Void] = []
    private var isCancelled = false
    public init() {}
    public static func completed(_ audio: SpeechAudio) -> SpeechSynthesis { let s = SpeechSynthesis(); s.complete(audio); return s }
    public static func failed(_ message: String) -> SpeechSynthesis { let s = SpeechSynthesis(); s.fail(message); return s }
    /// Completes the synthesis (only the first outcome counts).
    public func complete(_ audio: SpeechAudio) { finish(.completed(audio)) }
    public func fail(_ message: String) { finish(.failed(message)) }
    private func finish(_ value: Outcome) { gate.lock(); if outcome == nil { outcome = value }; gate.unlock() }
    /// The outcome, or nil while the provider is still working.
    public var result: Outcome? { gate.lock(); defer { gate.unlock() }; return outcome }
    /// Registers work to stop when the runtime no longer needs the result.
    public func onCancel(_ handler: @escaping @Sendable () -> Void) {
        gate.lock(); let run = isCancelled; if !run { cancelHandlers.append(handler) }; gate.unlock()
        if run { handler() }
    }
    /// Called by the runtime when the request ends.
    public func cancel() {
        gate.lock()
        if isCancelled { gate.unlock(); return }
        isCancelled = true; if outcome == nil { outcome = .cancelled }
        let handlers = cancelHandlers; cancelHandlers = []
        gate.unlock()
        for h in handlers { h() }
    }
}

/// The narrow, portable speech-provider contract (Runtime.md §16). The runtime depends on no speech technology; Apple hosts use
/// `AVSpeechProvider` (CharacterRuntimeApple), tests use deterministic providers.
public protocol SpeechProvider: AnyObject {
    var name: String { get }
    /// The voices the provider can use now.
    func voices() throws -> [SpeechVoice]
    /// Starts synthesis of `request`; the returned object may already be complete.
    func synthesize(_ request: SpeechSynthesisRequest) -> SpeechSynthesis
}

/// Session speech settings (never written to the character's TTS metadata).
public struct SpeechOptions: Sendable {
    /// Explicit modern voice; nil selects by the character's legacy language and gender.
    public var voiceId: String?
    /// Speak synthesizes audio. Nil follows the character's Style TTS bit.
    public var enabled: Bool?
    public var ratePercent: Int
    public init(voiceId: String? = nil, enabled: Bool? = nil, ratePercent: Int = 100) { self.voiceId = voiceId; self.enabled = enabled; self.ratePercent = ratePercent }
}

/// Per-call Speak settings.
public struct SpeakOptions: Sendable {
    /// Show the balloon for this call (nil = the agent's setting).
    public var balloon: Bool?
    public var interrupt: Bool
    public init(balloon: Bool? = nil, interrupt: Bool = false) { self.balloon = balloon; self.interrupt = interrupt }
}

/// Which voice a session uses and why. Historical SAPI 4 voices are never claimed to be reproduced.
public struct SpeechVoiceDecision: Sendable {
    public let voice: SpeechVoice?
    public let reason: String
}

/// Chooses a modern voice for a character (Runtime.md §16.2): the explicit voice when installed; otherwise the first voice matching the
/// legacy language and gender, then the language, then the base language, then the provider's first voice.
public enum SpeechVoiceSelector {
    public static func select(_ voices: [SpeechVoice], legacy: TtsMetadata?, explicitVoiceId: String?) -> SpeechVoiceDecision {
        let legacyText = legacy == nil ? "The character has no TTS metadata" : "The character's TTS metadata names engine \(legacy!.engine) mode \(legacy!.mode)"
        if voices.isEmpty { return SpeechVoiceDecision(voice: nil, reason: legacyText + "; no installed voice is available, so speech has no audio.") }
        if let explicit = explicitVoiceId {
            if let chosen = voices.first(where: { OrdinalText.equalsIgnoringCase($0.id, explicit) }) {
                return SpeechVoiceDecision(voice: chosen, reason: "Host-selected voice '\(chosen.name)'. \(legacyText); it is kept unchanged and not reproduced.")
            }
            return SpeechVoiceDecision(voice: voices[0], reason: "Host-selected voice '\(explicit)' is not installed; using '\(voices[0].name)'.")
        }
        let language: String? = legacy?.voice.map { culture($0.language) }
        let gender: SpeechVoiceGender = legacy?.voice?.gender == 1 ? .female : legacy?.voice?.gender == 2 ? .male : .unknown
        func sameLanguage(_ v: SpeechVoice) -> Bool { language != nil && OrdinalText.equalsIgnoringCase(v.language, language!) }
        func base(_ s: String) -> String { String(s.split(separator: "-", omittingEmptySubsequences: false).first ?? "") }
        func sameBase(_ v: SpeechVoice) -> Bool { language != nil && OrdinalText.equalsIgnoringCase(base(v.language), base(language!)) }
        if let pick = voices.first(where: { sameLanguage($0) && gender != .unknown && $0.gender == gender }) ?? voices.first(where: sameLanguage)
            ?? voices.first(where: sameBase) {
            return SpeechVoiceDecision(voice: pick, reason: "\(legacyText), which CharacterRuntime does not provide; using installed voice '\(pick.name)' (\(pick.language)).")
        }
        return SpeechVoiceDecision(voice: voices[0], reason: "\(legacyText); no installed voice matches \(language ?? "its language"), using '\(voices[0].name)'.")
    }

    /// The culture name of a Windows LANGID (empty when unknown).
    public static func culture(_ langId: UInt16) -> String {
        let known: [UInt16: String] = [
            0x0409: "en-US", 0x0809: "en-GB", 0x0405: "cs-CZ", 0x0407: "de-DE", 0x040C: "fr-FR", 0x0410: "it-IT", 0x0C0A: "es-ES", 0x040A: "es-ES",
            0x0411: "ja-JP", 0x0412: "ko-KR", 0x0404: "zh-TW", 0x0804: "zh-CN", 0x0416: "pt-BR", 0x0816: "pt-PT", 0x0413: "nl-NL", 0x0419: "ru-RU",
            0x0415: "pl-PL", 0x041B: "sk-SK", 0x0406: "da-DK", 0x041D: "sv-SE", 0x0414: "nb-NO", 0x040B: "fi-FI", 0x040E: "hu-HU", 0x0408: "el-GR",
            0x041F: "tr-TR", 0x040D: "he-IL", 0x0401: "ar-SA",
        ]
        return known[langId] ?? ""
    }
}

/// Text segmentation shared by pacing, balloons and approximate lip-sync. Offsets are UTF-16 code units; lengths of words are counted
/// in text elements (extended grapheme clusters).
public enum SpeechText {
    public struct Word: Hashable, Sendable { public let start: Int; public let length: Int }

    /// .NET `char.IsWhiteSpace` for one UTF-16 unit.
    public static func isWhiteSpace(_ u: UInt16) -> Bool {
        switch u {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }
    /// Text elements (user-perceived characters).
    public static func length(_ text: String) -> Int { text.count }
    /// Maximal runs of non-whitespace UTF-16 units.
    public static func words(_ text: String) -> [Word] { words(Array(text.utf16)) }
    static func words(_ units: [UInt16]) -> [Word] {
        var result = [Word](); var start = -1
        for i in 0...units.count {
            let space = i == units.count || isWhiteSpace(units[i])
            if !space && start < 0 { start = i } else if space && start >= 0 { result.append(Word(start: start, length: i - start)); start = -1 }
        }
        return result
    }
    static func substring(_ units: [UInt16], _ start: Int, _ length: Int) -> String { String(decoding: units[start..<(start + length)], as: UTF16.self) }

    /// The runtime's reading-time pacing (Runtime.md §14): each word starts after the previous words' WordMs + CharacterMs per text
    /// element; the duration is at least MinimumMs.
    public static func paced(_ text: String, _ options: BalloonOptions) -> (duration: Double, words: [SpeechWordMark]) {
        let units = Array(text.utf16)
        var marks = [SpeechWordMark](); var t = 0.0
        for w in words(units) {
            marks.append(SpeechWordMark(offsetMs: t, textStart: w.start, textLength: w.length))
            t += options.wordMs + options.characterMs * Double(length(substring(units, w.start, w.length)))
        }
        return (max(options.minimumMs, t), marks)
    }
}

/// Where the mouth timing of a speech came from (Runtime.md §15).
public enum LipSyncSource: String, Sendable {
    case none, providerVisemes = "provider-visemes", phonemes, recordedCues = "recorded-cues", approximate
}

/// Speech-to-mouth mapping onto the seven ACS mouth shapes through the SAPI 5 viseme classes.
public enum LipSync {
    public static let maxCues = 4096

    /// The cues to use and their source: provider visemes, else phonemes, else the approximation from text and word marks.
    public static func build(_ speech: SpeechAudio, text: String, recorded: Bool) -> (cues: [VisemeCue], source: LipSyncSource) {
        if !speech.visemes.isEmpty { return (bound(speech.visemes, speech.durationMs), recorded ? .recordedCues : .providerVisemes) }
        if !speech.phonemes.isEmpty { return (bound(fromPhonemes(speech.phonemes, speech.durationMs), speech.durationMs), .phonemes) }
        if SpeechText.words(text).isEmpty { return ([], .none) }
        return (approximate(text, marks: speech.words, durationMs: speech.durationMs), .approximate)
    }

    /// Sorted, bounded cues ending closed at the speech end.
    public static func bound(_ cues: [VisemeCue], _ durationMs: Double) -> [VisemeCue] {
        let sorted = stableSort(cues.filter { $0.timeMs.isFinite && $0.timeMs >= 0 }) { $0.timeMs < $1.timeMs }
        var result = [VisemeCue]()
        for cue in sorted {
            if let last = result.last, last.shape == cue.shape { continue }
            if result.count >= maxCues - 1 { break }
            result.append(cue)
        }
        let end = max(durationMs, result.last?.timeMs ?? 0)
        if result.isEmpty || result.last!.shape != nil { result.append(VisemeCue(timeMs: end, shape: nil)) }
        return result
    }

    /// SAPI 5 viseme class of an IPA phoneme.
    public static func visemeOfPhoneme(_ ipa: String) -> Int {
        var p = ipa.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = p.last, "ː:ˈˌ".contains(last) { p.removeLast() }
        while let first = p.first, "ˈˌ".contains(first) { p.removeFirst() }
        switch p {
        case "", "_", ".": return 0
        case "æ", "ə", "ʌ", "a": return 1
        case "ɑ", "ɒ": return 2
        case "ɔ": return 3
        case "ɛ", "e", "eɪ", "ʊ": return 4
        case "ɝ", "ɚ", "ɜ": return 5
        case "j", "i", "ɪ", "ɨ", "y": return 6
        case "w", "u": return 7
        case "oʊ", "o", "əʊ": return 8
        case "aʊ": return 9
        case "ɔɪ": return 10
        case "aɪ": return 11
        case "h": return 12
        case "ɹ", "r", "ɾ": return 13
        case "l": return 14
        case "s", "z": return 15
        case "ʃ", "tʃ", "dʒ", "ʒ": return 16
        case "θ", "ð": return 17
        case "f", "v": return 18
        case "d", "t", "n": return 19
        case "k", "g", "ɡ", "ŋ": return 20
        case "p", "b", "m": return 21
        default:
            let units = Array(p.utf16)
            return units.count > 1 ? visemeOfPhoneme(String(decoding: units[0..<1], as: UTF16.self)) : 19
        }
    }

    public static func fromPhonemes(_ phonemes: [SpeechPhoneme], _ durationMs: Double) -> [VisemeCue] {
        phonemes.map { VisemeCue(timeMs: $0.offsetMs, shape: shape($0.ipa.isEmpty ? 0 : visemeOfPhoneme($0.ipa))) } + [VisemeCue(timeMs: durationMs, shape: nil)]
    }

    /// The ACS shape of a SAPI 5 viseme class; class 0 (silence) is the frame's own mouth.
    public static func shape(_ sapiViseme: Int) -> MouthShape? { sapiViseme == 0 ? nil : VisemeTimeline.fromSapi5Viseme(sapiViseme) }

    /// Approximate lip-sync from spelling (not phoneme-accurate): each word's interval is divided equally among its UTF-16 units; each
    /// letter takes the SAPI 5 class of its usual sound; gaps between words close the mouth.
    public static func approximate(_ text: String, marks: [SpeechWordMark], durationMs: Double) -> [VisemeCue] {
        let units = Array(text.utf16)
        let words = SpeechText.words(units)
        if words.isEmpty || !(durationMs > 0) { return [] }
        var starts = [Double](repeating: 0, count: words.count), ends = [Double](repeating: -1, count: words.count)
        if !marks.isEmpty {
            for (i, w) in words.enumerated() {
                var start = i == 0 ? 0 : starts[i - 1]
                for m in marks where m.textStart >= w.start && m.textStart < w.start + w.length { start = m.offsetMs; break }
                starts[i] = start
            }
        } else {
            let total = Double(units.count)
            for (i, w) in words.enumerated() { starts[i] = durationMs * Double(w.start) / total }
        }
        for i in 0..<words.count {
            let next = i + 1 < words.count ? starts[i + 1] : durationMs
            let length = max(0, next - starts[i])
            ends[i] = starts[i] + min(length, max(length * 0.85, length - 80))
        }
        var cues = [VisemeCue]()
        for (i, word) in words.enumerated() {
            let start = starts[i], end = ends[i]
            if end <= start { continue }
            let step = (end - start) / Double(max(1, word.length))
            for k in 0..<word.length { cues.append(VisemeCue(timeMs: start + Double(k) * step, shape: shape(letterClass(units[word.start + k])))) }
            cues.append(VisemeCue(timeMs: end, shape: nil))
        }
        return bound(cues, durationMs)
    }

    /// The SAPI 5 viseme class used for a letter (one UTF-16 unit) by `approximate`.
    public static func letterClass(_ unit: UInt16) -> Int {
        guard let scalar = Unicode.Scalar(unit) else { return 0 }
        let lowered = scalar.properties.lowercaseMapping.unicodeScalars
        let c: Unicode.Scalar = lowered.count == 1 && lowered.first!.value <= 0xFFFF ? lowered.first! : scalar
        switch c {
        case "a", "á", "à", "â", "ä", "ã", "å", "ą": return 2
        case "e", "é", "ě", "è", "ê", "ë", "ę": return 4
        case "i", "í", "ì", "î", "ï", "y", "ý", "ÿ": return 6
        case "o", "ó", "ò", "ô", "ö", "õ", "ő": return 8
        case "u", "ú", "ů", "ù", "û", "ü", "ű", "w": return 7
        case "m", "b", "p": return 21
        case "f", "v": return 18
        default:
            switch c.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return 19
            default: return 0
            }
        }
    }

    static func stableSort<T>(_ items: [T], by less: (T, T) -> Bool) -> [T] {
        items.enumerated().sorted { a, b in less(a.element, b.element) || (!less(b.element, a.element) && a.offset < b.offset) }.map { $0.element }
    }
}

/// Externally timestamped ACS mouth shapes. Duplicate times use the last cue.
public final class VisemeTimeline {
    private var cues: [VisemeCue] = []
    public init() {}
    public var hasCues: Bool { !cues.isEmpty }
    /// Loads sorted cues (at most 4096; invalid times or order are dropped from that point).
    public func load(_ source: [VisemeCue]) {
        var copy = [VisemeCue](); var last = -1.0
        for cue in source.prefix(4096) {
            if !cue.timeMs.isFinite || cue.timeMs < 0 || cue.timeMs < last { break }
            last = cue.timeMs; copy.append(cue)
        }
        cues = copy
    }
    public func clear() { cues = [] }
    public func at(_ time: Double) -> MouthShape? {
        var lo = 0, hi = cues.count
        while lo < hi { let mid = lo + (hi - lo) / 2; if cues[mid].timeMs <= time { lo = mid + 1 } else { hi = mid } }
        return lo == 0 ? nil : cues[lo - 1].shape
    }
    /// The SAPI 5 viseme → ACS mouth shape table.
    public static func fromSapi5Viseme(_ id: Int) -> MouthShape {
        let shapes = [0, 2, 4, 5, 3, 2, 5, 6, 6, 5, 6, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0]
        precondition(id >= 0 && id < shapes.count, "SAPI 5 viseme classes are 0...21.")
        return MouthShape(rawValue: shapes[id])!
    }
}
