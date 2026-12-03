// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeAcs

/// The content checks of CharacterPack.md §8 (step 4 of every entry read, §10.2) and the MP3 frame walk of §8.1.
package enum ContentChecks {
    /// Nil when `bytes` pass the content check of `mediaType` (one of the media types of §8), otherwise the reason.
    package static func check(_ mediaType: String, _ bytes: [UInt8]) -> String? {
        switch mediaType {
        case "image/png":
            return bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) ? nil : "The data does not start with the PNG signature."
        case "image/jpeg":
            return bytes.starts(with: [0xFF, 0xD8, 0xFF]) ? nil : "The data does not start with the JPEG SOI marker FF D8 FF."
        case "audio/wav": return wave(bytes)
        case "audio/mpeg": return Mp3.check(bytes)
        case "text/plain", "text/markdown": return Utf8Validation.isValid(bytes) ? nil : "The text is not valid UTF-8."
        case "application/json": return Rfc8259.isValid(bytes) ? nil : "The data is not valid UTF-8 JSON (RFC 8259)."
        default: return nil
        }
    }

    /// The runtime's portable WAVE decoder must read the data (its codecs and policies). The decoder is foreign code facing untrusted
    /// bytes: any failure it reports is a mismatch.
    private static func wave(_ bytes: [UInt8]) -> String? {
        do { _ = try WaveAudio.read(bytes); return nil }
        catch { return "The portable WAVE decoder cannot read the data: \(error)" }
    }

    /// MPEG-1 and MPEG-2 Layer III recordings (§8, §8.1).
    enum Mp3 {
        /// The frame walk of §8.1: frames, samples per frame, sample rate, and the estimate ⌊frames × samplesPerFrame × 1000 ÷ sampleRate⌋.
        struct Walk {
            let frames, samplesPerFrame, sampleRate: Int
            var estimateMs: Int { frames * samplesPerFrame * 1000 / sampleRate }
        }

        /// Length of an ID3v2 tag at the start (10-byte header, synchsafe size, optional 10-byte footer of version 4), 0 when there is
        /// none, −1 when the tag header is malformed.
        static func id3v2Length(_ b: [UInt8]) -> Int {
            if !b.starts(with: [0x49, 0x44, 0x33]) { return 0 }
            if b.count < 10 || b[3] < 2 || b[3] > 4 || b[4] == 0xFF || (b[6] | b[7] | b[8] | b[9]) >= 0x80 { return -1 }
            let size = Int(b[6]) << 21 | Int(b[7]) << 14 | Int(b[8]) << 7 | Int(b[9])
            let length = 10 + size + (b[3] == 4 && b[5] & 0x10 != 0 ? 10 : 0)
            return length <= b.count ? length : -1
        }

        /// A Layer III frame header of MPEG-1 or MPEG-2 (MPEG-2.5 is not part of the profile) whose emphasis is not the reserved value 2.
        static func header(_ b: [UInt8], _ at: Int) -> MpegAudioFrames.Header? {
            guard at >= 0, at <= b.count, let h = MpegAudioFrames.header(b, at), h.version == 1 || h.version == 2, b[at + 3] & 3 != 2 else { return nil }
            return h
        }

        /// The content check of §8: a valid frame header at offset 0 or after one ID3v2 tag at offset 0, and the next frame header (same
        /// MPEG version and sample rate) where the first frame's length says.
        static func check(_ b: [UInt8]) -> String? {
            let start = id3v2Length(b)
            if start < 0 { return "The ID3v2 tag at offset 0 is malformed." }
            guard let first = header(b, start) else {
                return start == 0 ? "No MPEG-1/2 Layer III frame header at offset 0." : "No MPEG-1/2 Layer III frame header after the ID3v2 tag."
            }
            let next = start + first.length
            guard next <= b.count, let second = header(b, next), second.version == first.version, second.sampleRate == first.sampleRate else {
                return "No matching frame header where the first frame's length says the next frame starts."
            }
            return nil
        }

        /// The frame walk of §8.1 from the first frame to the end of the data (an ID3v1 tag of 128 bytes at the end is skipped). Returns
        /// the walk, or the problem.
        static func walkFrames(_ b: [UInt8]) -> Result<Walk, ContentProblem> {
            if let problem = check(b) { return .failure(ContentProblem(message: problem)) }
            var p = id3v2Length(b)
            let end = b.count
            let tag = end - 128 >= p && b[(end - 128)...].starts(with: [0x54, 0x41, 0x47]) ? end - 128 : -1
            let first = header(b, p)!
            var frames = 0
            while p != end && p != tag {
                guard let h = header(b, p), h.version == first.version, h.sampleRate == first.sampleRate else {
                    return .failure(ContentProblem(message: "The frame walk finds no matching frame header at offset \(p)."))
                }
                if p + h.length > end { return .failure(ContentProblem(message: "The frame at offset \(p) extends past the end of the data.")) }
                p += h.length
                frames += 1
            }
            return .success(Walk(frames: frames, samplesPerFrame: first.samplesPerFrame, sampleRate: first.sampleRate))
        }

        /// True when the estimate differs from the declared duration by more than max(500, durationMs ÷ 20) ms (§8.1).
        static func isDurationMismatch(_ estimateMs: Int, _ durationMs: Int) -> Bool { abs(estimateMs - durationMs) > max(500, durationMs / 20) }
    }
}

struct ContentProblem: Error { let message: String }
