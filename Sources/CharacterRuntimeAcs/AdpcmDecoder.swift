// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Bounded decoders for Microsoft ADPCM (tag 2) and IMA/DVI ADPCM (tag 0x11). Output is interleaved signed 16-bit PCM. Header values
/// outside the documented layout are rejected, never guessed.
public enum AdpcmDecoder {
    public static let msAdpcm = 2, imaAdpcm = 0x11
    static let msAdaptation = [230, 230, 230, 230, 307, 409, 512, 614, 768, 614, 512, 409, 307, 230, 230, 230]
    static let msStandard: [(Int, Int)] = [(256, 0), (512, -256), (0, 0), (192, 64), (240, 0), (460, -208), (392, -232)]
    static let imaIndex = [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8]
    static let imaStep = [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
                          157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552,
                          1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487,
                          12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767]

    public struct Format: Sendable {
        public let tag, channels, sampleRate, blockAlign, bitsPerSample, samplesPerBlock: Int
        public let coefficients: [(Int, Int)]
    }

    public static func readFormat(_ tag: Int, _ fmt: [UInt8]) throws -> Format {
        if fmt.count < 20 { throw InvalidArgumentError("ADPCM format chunk lacks the documented cbSize/wSamplesPerBlock extension.") }
        let channels = Int(LE.u16(fmt, 2)); let rate = LE.u32(fmt, 4)
        let align = Int(LE.u16(fmt, 12)), bits = Int(LE.u16(fmt, 14)), extra = Int(LE.u16(fmt, 16))
        if channels < 1 || channels > 2 || rate < 4000 || rate > 96000 || bits != 4 { throw InvalidArgumentError("ADPCM requires 4-bit mono/stereo at 4..96 kHz.") }
        if 18 + extra > fmt.count || extra < 2 { throw InvalidArgumentError("ADPCM cbSize exceeds its format chunk.") }
        let perBlock = Int(LE.u16(fmt, 18))
        if tag == msAdpcm {
            if extra < 4 { throw InvalidArgumentError("Microsoft ADPCM requires wNumCoef.") }
            let count = Int(LE.u16(fmt, 20))
            if count < 7 || count > 256 || extra < 4 + count * 4 { throw InvalidArgumentError("Microsoft ADPCM coefficient table is missing or truncated.") }
            var coefficients = [(Int, Int)]()
            for i in 0..<count { coefficients.append((Int(LE.i16(fmt, 22 + i * 4)), Int(LE.i16(fmt, 24 + i * 4)))) }
            for i in 0..<7 where coefficients[i] != msStandard[i] {
                throw UnsupportedError("Microsoft ADPCM with nonstandard predictor coefficients is preserved but not decoded.")
            }
            let header = 7 * channels
            if align <= header || perBlock != 2 + (align - header) * 2 / channels { throw InvalidArgumentError("Microsoft ADPCM block alignment and samples-per-block disagree.") }
            return Format(tag: tag, channels: channels, sampleRate: Int(rate), blockAlign: align, bitsPerSample: bits, samplesPerBlock: perBlock, coefficients: coefficients)
        }
        if tag == imaAdpcm {
            let header = 4 * channels
            if align <= header || (align - header) % (4 * channels) != 0 || perBlock != 1 + (align - header) * 2 / channels {
                throw InvalidArgumentError("IMA ADPCM block alignment and samples-per-block disagree.")
            }
            return Format(tag: tag, channels: channels, sampleRate: Int(rate), blockAlign: align, bitsPerSample: bits, samplesPerBlock: perBlock, coefficients: [])
        }
        throw UnsupportedError("WAVE codec \(tag) is not ADPCM.")
    }

    static func headerBytes(_ f: Format) -> Int { f.tag == msAdpcm ? 7 * f.channels : 4 * f.channels }
    static func partialSamples(_ f: Format, _ bytes: Int) -> Int {
        let header = headerBytes(f); if bytes < header { return 0 }
        // The Windows IMA codec ignores a trailing partial block; Microsoft ADPCM decodes the bytes present.
        return f.tag == msAdpcm ? 2 + (bytes - header) * 2 / f.channels : 0
    }
    static func clamp(_ v: Int) -> Int16 { Int16(min(max(v, -32768), 32767)) }

    /// Decodes whole and trailing partial blocks.
    public static func decode(_ format: Format, _ data: [UInt8], maxSamplesPerChannel: Int) throws -> [Int16] {
        let blocks = data.count / format.blockAlign, rest = data.count % format.blockAlign
        let frames = blocks * format.samplesPerBlock + (rest > 0 ? partialSamples(format, rest) : 0)
        if frames <= 0 { throw InvalidArgumentError("ADPCM data chunk contains no complete block header.") }
        if frames > maxSamplesPerChannel { throw UnsupportedError("Decoded ADPCM exceeds the sound duration policy.") }
        var output = [Int16](repeating: 0, count: frames * format.channels)
        var written = 0, offset = 0
        while offset < data.count {
            let length = min(format.blockAlign, data.count - offset)
            if length < headerBytes(format) || (format.tag == imaAdpcm && length < format.blockAlign) { break }
            written += format.tag == msAdpcm ? try decodeMs(format, data, offset, length, &output, written) : try decodeIma(format, data, offset, length, &output, written)
            offset += format.blockAlign
        }
        return written == output.count ? output : Array(output[0..<written])
    }

    static func decodeMs(_ f: Format, _ d: [UInt8], _ start: Int, _ length: Int, _ output: inout [Int16], _ base: Int) throws -> Int {
        let ch = f.channels
        var predictor = [0, 0], delta = [0, 0], s1 = [0, 0], s2 = [0, 0]
        var p = start
        for c in 0..<ch {
            predictor[c] = Int(d[p]); p += 1
            if predictor[c] >= f.coefficients.count { throw InvalidArgumentError("Microsoft ADPCM block predictor is outside the coefficient table.") }
        }
        for c in 0..<ch { delta[c] = Int(LE.i16(d, p)); p += 2 }
        for c in 0..<ch { s1[c] = Int(LE.i16(d, p)); p += 2 }
        for c in 0..<ch { s2[c] = Int(LE.i16(d, p)); p += 2 }
        var o = base
        for c in 0..<ch { output[o] = Int16(truncatingIfNeeded: s2[c]); o += 1 }
        for c in 0..<ch { output[o] = Int16(truncatingIfNeeded: s1[c]); o += 1 }
        var channel = 0
        let end = start + length
        while p < end {
            for half in 0..<2 {
                let nibble = half == 0 ? Int(d[p]) >> 4 : Int(d[p]) & 15, signed = nibble >= 8 ? nibble - 16 : nibble
                let (c0, c1) = f.coefficients[predictor[channel]]
                let prediction = (s1[channel] * c0 + s2[channel] * c1) >> 8
                let sample = clamp(prediction + signed * delta[channel])
                s2[channel] = s1[channel]; s1[channel] = Int(sample)
                delta[channel] = max(16, msAdaptation[nibble] * delta[channel] / 256)
                output[o] = sample; o += 1; channel = (channel + 1) % ch
            }
            p += 1
        }
        return o - base
    }

    static func decodeIma(_ f: Format, _ d: [UInt8], _ start: Int, _ length: Int, _ output: inout [Int16], _ base: Int) throws -> Int {
        let ch = f.channels
        var predictor = [0, 0], index = [0, 0]
        for c in 0..<ch {
            predictor[c] = Int(LE.i16(d, start + c * 4)); index[c] = Int(d[start + c * 4 + 2])
            if index[c] > 88 || d[start + c * 4 + 3] != 0 { throw InvalidArgumentError("IMA ADPCM block header has an invalid step index or reserved byte.") }
            output[base + c] = Int16(truncatingIfNeeded: predictor[c])
        }
        let o = base + ch, groups = (length - 4 * ch) / (4 * ch)
        for g in 0..<groups {
            for c in 0..<ch {
                let at = start + 4 * ch + (g * ch + c) * 4
                for n in 0..<8 {
                    let byte = Int(d[at + (n >> 1)])
                    let nibble = (n & 1) == 0 ? byte & 15 : byte >> 4
                    let step = imaStep[index[c]]
                    var diff = step >> 3
                    if nibble & 4 != 0 { diff += step }
                    if nibble & 2 != 0 { diff += step >> 1 }
                    if nibble & 1 != 0 { diff += step >> 2 }
                    predictor[c] = Int(clamp(nibble & 8 != 0 ? predictor[c] - diff : predictor[c] + diff))
                    index[c] = min(max(index[c] + imaIndex[nibble], 0), 88)
                    output[o + (g * 8 + n) * ch + c] = Int16(truncatingIfNeeded: predictor[c])
                }
            }
        }
        return ch + groups * 8 * ch
    }
}
