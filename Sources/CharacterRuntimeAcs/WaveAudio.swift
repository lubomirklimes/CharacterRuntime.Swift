// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// How the playable bytes of a `WaveAudio` are encoded.
public enum WavePlayableFormat: Sendable {
    /// A PCM RIFF/WAVE file (8/16-bit PCM as stored, or 16-bit PCM decoded from ADPCM, G.711 or float).
    case pcmWave
    /// An MPEG audio Layer III elementary stream (the source data chunk, unchanged); decoding is a platform capability.
    case mpegLayer3
}

/// A bounded RIFF/WAVE sound. PCM 8/16-bit plays as stored; Microsoft ADPCM (2), IMA ADPCM (0x11), G.711 A-law (6) and µ-law (7)
/// and IEEE float (3) are decoded portably into 16-bit PCM; MPEG Layer-3 (0x55) is validated by its frame headers and handed to the
/// platform unchanged. Other codecs are refused with `UnsupportedError`; malformed files of a supported codec with
/// `InvalidArgumentError`. Immutable.
public final class WaveAudio: Sendable {
    public static let maxBytes = 16 * 1024 * 1024
    public static let maxDurationMs = 60_000.0
    let bytes: [UInt8]
    public let channels: Int
    public let sampleRate: Int
    /// Bits per sample of the playable PCM (16 for decoded sources; 0 for an MPEG stream).
    public let bitsPerSample: Int
    public let durationMs: Double
    /// WAVE format tag of the source.
    public let sourceCodec: Int
    /// Exact length of the source RIFF envelope.
    public let envelopeLength: Int
    public let playableFormat: WavePlayableFormat
    /// Length of the playable bytes.
    public var byteLength: Int { bytes.count }
    /// The playable bytes: the source envelope for PCM, a derived 16-bit PCM RIFF for decoded codecs, the data chunk for MPEG.
    public var playableBytes: [UInt8] { bytes }
    /// File extension a file-based platform player needs.
    public var fileExtension: String { playableFormat == .mpegLayer3 ? ".mp3" : ".wav" }
    public var codecName: String { WaveAudio.name(sourceCodec) }

    init(_ bytes: [UInt8], channels: Int, rate: Int, bits: Int, duration: Double, codec: Int, envelope: Int, format: WavePlayableFormat = .pcmWave) {
        self.bytes = bytes; self.channels = channels; sampleRate = rate; bitsPerSample = bits; durationMs = duration; sourceCodec = codec
        envelopeLength = envelope; playableFormat = format
    }

    public static func name(_ tag: Int) -> String {
        switch tag {
        case 1: return "PCM"
        case AdpcmDecoder.msAdpcm: return "Microsoft ADPCM"
        case AdpcmDecoder.imaAdpcm: return "IMA ADPCM"
        case WaveCodecs.ieeeFloat: return "IEEE float"
        case WaveCodecs.aLaw: return "A-law"
        case WaveCodecs.muLaw: return "µ-law"
        case MpegAudioFrames.tag: return "MPEG Layer-3"
        case 0x22: return "DSP Group TrueSpeech"
        case 0x31: return "GSM 6.10"
        case 0xFFFE: return "WAVE_FORMAT_EXTENSIBLE"
        default: return "codec \(tag)"
        }
    }
    /// True for the format tags `read` decodes or hands to the platform.
    public static func isPlayableCodec(_ tag: Int) -> Bool {
        [1, AdpcmDecoder.msAdpcm, AdpcmDecoder.imaAdpcm, WaveCodecs.ieeeFloat, WaveCodecs.aLaw, WaveCodecs.muLaw, MpegAudioFrames.tag].contains(tag)
    }

    static func tag(_ d: [UInt8], _ at: Int, _ text: String) -> Bool { Array(d[at..<(at + 4)]) == Array(text.utf8) }

    /// Reads a RIFF/WAVE record.
    public static func read(_ data: [UInt8]) throws -> WaveAudio {
        if data.count < 12 || data.count > maxBytes || !tag(data, 0, "RIFF") || !tag(data, 8, "WAVE") { throw UnsupportedError("Expected bounded RIFF/WAVE audio.") }
        let end = 8 + Int(LE.u32(data, 4))
        if end > data.count || end < 12 { throw InvalidArgumentError("Truncated RIFF payload.") }
        var channels = 0, rate = 0, bits = 0, align = 0, byteRate = 0, codec = 0, dataStart = -1, length = -1, factSamples = -1
        var fmt: [UInt8] = []; var format = false
        var p = 12
        while p < end {
            if p + 8 > end { throw InvalidArgumentError("Truncated WAVE chunk header.") }
            let size = Int(LE.u32(data, p + 4)); let next = p + 8 + size + (size & 1)
            if next > end { throw InvalidArgumentError("Truncated WAVE chunk.") }
            let body = Array(data[(p + 8)..<(p + 8 + size)])
            if tag(data, p, "fmt ") {
                if format || size < 16 { throw InvalidArgumentError("Invalid WAVE format chunk.") }
                format = true; fmt = body
                codec = Int(LE.u16(body, 0))
                if !isPlayableCodec(codec) { throw UnsupportedError("WAVE codec \(codec) (\(name(codec))) is preserved but unsupported.") }
                channels = Int(LE.u16(body, 2)); let rawRate = LE.u32(body, 4), rawByteRate = LE.u32(body, 8)
                if rawRate > 192_000 || rawByteRate > 768_000 { throw InvalidArgumentError("Sample/byte rate exceeds policy.") }
                rate = Int(rawRate); byteRate = Int(rawByteRate); align = Int(LE.u16(body, 12)); bits = Int(LE.u16(body, 14))
            } else if tag(data, p, "data") {
                if length >= 0 { throw InvalidArgumentError("Duplicate WAVE data.") }
                length = size; dataStart = p + 8
            } else if tag(data, p, "fact") && size >= 4 {
                factSamples = Int(LE.u32(body, 0))
            }
            p = next
        }
        if !format { throw InvalidArgumentError("Missing WAVE format chunk.") }
        if codec == 1 {
            if channels < 1 || channels > 2 || rate < 8000 || rate > 192_000 || (bits != 8 && bits != 16) || align != channels * (bits / 8)
                || byteRate != rate * align || length <= 0 || length % align != 0 {
                throw InvalidArgumentError("Unsupported or malformed PCM format/data.")
            }
            let duration = Double(length) * 1000.0 / Double(byteRate)
            if duration > maxDurationMs { throw UnsupportedError("Sound exceeds 60 second policy.") }
            return WaveAudio(Array(data[0..<end]), channels: channels, rate: rate, bits: bits, duration: duration, codec: 1, envelope: end)
        }
        if codec == WaveCodecs.aLaw || codec == WaveCodecs.muLaw || codec == WaveCodecs.ieeeFloat {
            let g711 = codec != WaveCodecs.ieeeFloat
            if channels < 1 || channels > 2 || rate < 4000 || rate > 192_000 || (g711 ? bits != 8 : (bits != 32 && bits != 64))
                || align != channels * (bits / 8) || byteRate != rate * align || length <= 0 {
                throw InvalidArgumentError("Unsupported or malformed \(name(codec)) format/data.")
            }
            var count = length / align
            if count <= 0 { throw InvalidArgumentError("\(name(codec)) sound has no complete sample frame.") }
            if factSamples > 0 && factSamples < count { count = factSamples }
            let duration = Double(count) * 1000.0 / Double(rate)
            if duration > maxDurationMs { throw UnsupportedError("Sound exceeds 60 second policy.") }
            let pcm = try WaveCodecs.decode(codec, bits, Array(data[dataStart..<(dataStart + count * align)]))
            return WaveAudio(pcm16(pcm, channels: channels, rate: rate), channels: channels, rate: rate, bits: 16, duration: duration, codec: codec, envelope: end)
        }
        if codec == MpegAudioFrames.tag {
            if channels < 1 || channels > 2 || length <= 0 { throw InvalidArgumentError("Malformed MPEG Layer-3 format/data.") }
            let stream = Array(data[dataStart..<(dataStart + length)])
            let walk = try MpegAudioFrames.read(stream, maxFrames: Int(maxDurationMs * 48000 / 1000 / 576) + 1)
            if walk.sampleRate != rate || walk.channels != channels {
                throw InvalidArgumentError("MPEG Layer-3 frames (\(walk.sampleRate) Hz, \(walk.channels) channels) disagree with the format chunk.")
            }
            if walk.durationMs > maxDurationMs { throw UnsupportedError("Sound exceeds 60 second policy.") }
            return WaveAudio(stream, channels: channels, rate: rate, bits: 0, duration: walk.durationMs, codec: codec, envelope: end, format: .mpegLayer3)
        }
        let adpcm = try AdpcmDecoder.readFormat(codec, fmt)
        if length <= 0 { throw InvalidArgumentError("ADPCM sound has no data chunk.") }
        let samples = try AdpcmDecoder.decode(adpcm, Array(data[dataStart..<(dataStart + length)]),
                                              maxSamplesPerChannel: Int(Double(adpcm.sampleRate) * maxDurationMs / 1000))
        var frames = samples.count / adpcm.channels
        if factSamples > 0 && factSamples < frames { frames = factSamples }
        if frames <= 0 { throw InvalidArgumentError("ADPCM sound decodes to no samples.") }
        return WaveAudio(pcm16(Array(samples[0..<(frames * adpcm.channels)]), channels: adpcm.channels, rate: adpcm.sampleRate), channels: adpcm.channels,
                         rate: adpcm.sampleRate, bits: 16, duration: Double(frames) * 1000.0 / Double(adpcm.sampleRate), codec: codec, envelope: end)
    }

    /// A canonical 44-byte-header 16-bit PCM RIFF.
    public static func pcm16(_ samples: [Int16], channels: Int, rate: Int) -> [UInt8] {
        var w = ByteWriter(); let dataBytes = samples.count * 2
        w.bytes.reserveCapacity(44 + dataBytes)
        w.ascii("RIFF"); w.u32(UInt32(36 + dataBytes)); w.ascii("WAVEfmt "); w.u32(16); w.u16(1); w.u16(UInt16(channels)); w.u32(UInt32(rate))
        w.u32(UInt32(rate * channels * 2)); w.u16(UInt16(channels * 2)); w.u16(16); w.ascii("data"); w.u32(UInt32(dataBytes))
        for s in samples { w.i16(s) }
        return w.bytes
    }

    /// The playable PCM samples as interleaved 16-bit little-endian bytes (8-bit PCM widened as (sample − 128) × 256), or nil for MPEG.
    public func pcm16Samples() -> [UInt8]? {
        guard playableFormat == .pcmWave else { return nil }
        let riff = bytes
        var p = 12
        while p + 8 <= riff.count {
            let size = Int(LE.u32(riff, p + 4))
            if WaveAudio.tag(riff, p, "data") {
                let n = min(size, riff.count - p - 8)
                let data = riff[(p + 8)..<(p + 8 + n)]
                if bitsPerSample == 16 { return Array(data.prefix(n & ~1)) }
                var wide = [UInt8](); wide.reserveCapacity(n * 2)
                for b in data { let v = UInt16(bitPattern: Int16((Int(b) - 128) * 256)); wide.append(UInt8(truncatingIfNeeded: v)); wide.append(UInt8(truncatingIfNeeded: v >> 8)) }
                return wide
            }
            p += 8 + size + (size & 1)
        }
        return nil
    }
}

/// Portable sample conversions for G.711 µ-law (7) and A-law (6) and IEEE float (3). Float conversion: clamp(roundHalfEven(x × 32768)),
/// NaN → 0.
public enum WaveCodecs {
    public static let ieeeFloat = 3, aLaw = 6, muLaw = 7

    public static func muLawToPcm(_ code: UInt8) -> Int16 {
        let u = Int(~code & 0xFF)
        let magnitude = (((u & 0x0F) << 3) + 0x84) << ((u & 0x70) >> 4)
        return Int16(truncatingIfNeeded: (u & 0x80) != 0 ? 0x84 - magnitude : magnitude - 0x84)
    }
    public static func aLawToPcm(_ code: UInt8) -> Int16 {
        let a = Int(code ^ 0x55)
        var magnitude = (a & 0x0F) << 4; let segment = (a & 0x70) >> 4
        switch segment { case 0: magnitude += 8; case 1: magnitude += 0x108; default: magnitude = (magnitude + 0x108) << (segment - 1) }
        return Int16(truncatingIfNeeded: (a & 0x80) != 0 ? magnitude : -magnitude)
    }
    public static func floatToPcm(_ sample: Double) -> Int16 {
        if sample.isNaN { return 0 }
        let scaled = (sample * 32768.0).rounded(.toNearestOrEven)
        return Int16(min(max(scaled, -32768), 32767))
    }
    static func decode(_ tag: Int, _ bitsPerSample: Int, _ data: [UInt8]) throws -> [Int16] {
        switch (tag, bitsPerSample) {
        case (muLaw, _): return data.map(muLawToPcm)
        case (aLaw, _): return data.map(aLawToPcm)
        case (ieeeFloat, 32):
            return (0..<(data.count / 4)).map { floatToPcm(Double(Float(bitPattern: LE.u32(data, $0 * 4)))) }
        case (ieeeFloat, 64):
            return (0..<(data.count / 8)).map { floatToPcm(Double(bitPattern: LE.u64(data, $0 * 8))) }
        default: throw UnsupportedError("WAVE codec \(tag) with \(bitsPerSample) bits is not a sample codec.")
        }
    }
}

/// MPEG audio Layer III frame headers (only the headers are parsed: boundaries, sample rate, channels and the frame count).
public enum MpegAudioFrames {
    public static let tag = 0x55
    public static let maxJunkBytes = 4096
    static let mpeg1Rates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
    static let mpeg2Rates = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0]

    public struct Header: Sendable { public let version, sampleRate, bitrateKbps, channels, length, samplesPerFrame: Int }
    public struct Walk: Sendable {
        public let version, sampleRate, channels, frames: Int
        public let samples: Int
        public var durationMs: Double { Double(samples) * 1000.0 / Double(sampleRate) }
    }

    public static func header(_ data: [UInt8], _ at: Int) -> Header? {
        if data.count - at < 4 { return nil }
        let h = LE.u32BE(data, at)
        if (h >> 21) & 0x7FF != 0x7FF { return nil }
        let versionBits = Int((h >> 19) & 3), layer = Int((h >> 17) & 3), rateIndex = Int((h >> 12) & 15), sampleIndex = Int((h >> 10) & 3)
        let padding = Int((h >> 9) & 1), mode = Int((h >> 6) & 3)
        if versionBits == 1 || layer != 1 || rateIndex == 0 || rateIndex == 15 || sampleIndex == 3 { return nil }
        let version = versionBits == 3 ? 1 : versionBits == 2 ? 2 : 25
        let baseRate = sampleIndex == 0 ? 44100 : sampleIndex == 1 ? 48000 : 32000
        let rate = version == 1 ? baseRate : version == 2 ? baseRate / 2 : baseRate / 4
        let kbps = version == 1 ? mpeg1Rates[rateIndex] : mpeg2Rates[rateIndex]
        let samples = version == 1 ? 1152 : 576
        let length = samples / 8 * kbps * 1000 / rate + padding
        return Header(version: version, sampleRate: rate, bitrateKbps: kbps, channels: mode == 3 ? 1 : 2, length: length, samplesPerFrame: samples)
    }

    public static func read(_ data: [UInt8], maxFrames: Int) throws -> Walk {
        var p = 0, junk = 0, frames = 0, first = -1, samples = 0
        var reference: Header?
        while p < data.count {
            if let h = header(data, p), reference == nil || (h.version == reference!.version && h.sampleRate == reference!.sampleRate && h.channels == reference!.channels) {
                if p + h.length > data.count { break }
                if first < 0 { first = p }
                if reference == nil { reference = h }
                frames += 1; samples += h.samplesPerFrame
                if frames > maxFrames { throw UnsupportedError("MPEG audio exceeds the sound duration policy.") }
                p += h.length; continue
            }
            if data.count - p < 4 && first >= 0 { break }
            junk += 1
            if junk > maxJunkBytes { throw InvalidArgumentError(first < 0 ? "No MPEG Layer III frame header found in the data chunk." : "MPEG Layer III frame sequence is interrupted by unknown bytes.") }
            p += 1
        }
        guard let r = reference, frames > 0 else { throw InvalidArgumentError("MPEG Layer III data chunk contains no complete frame.") }
        return Walk(version: r.version, sampleRate: r.sampleRate, channels: r.channels, frames: frames, samples: samples)
    }
}
