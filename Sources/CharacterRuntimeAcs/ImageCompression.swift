// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The bounded ACS LZ bitstream decoder (conformance/specifications/ACS.md §8). Decodes exactly the verified token format; it does
/// not compose or interpret pixels. Every failure is an `AcsFormatError` with code `compression`.
public enum ImageCompression {
    public static let maxDecodedBytes = 16 * 1024 * 1024

    /// Decodes `source` to exactly `targetSize` bytes. With `requireCompleteStream` the stream must end with the end marker,
    /// 1-padding to a byte boundary and only 0xFF bytes (the region-suffix mode).
    public static func decode(_ source: [UInt8], targetSize: Int, requireCompleteStream: Bool = false) throws -> [UInt8] {
        if targetSize < 0 || targetSize > maxDecodedBytes { throw error("Decoded size exceeds policy.") }
        if source.count < 8 || source[0] != 0 || source.suffix(5).contains(where: { $0 != 255 }) { throw error("Missing compressed stream header/trailer.") }
        var output = [UInt8](repeating: 0, count: targetSize)
        try source.withUnsafeBufferPointer { src in
            try output.withUnsafeMutableBufferPointer { out in
                var bits = Bits(source: src)
                var position = 0
                while position < targetSize {
                    if try bits.read(1) == 0 { out[position] = UInt8(truncatingIfNeeded: try bits.read(8)); position += 1; continue }
                    var distance: Int, bias = 1
                    if try bits.read(1) == 0 { distance = try bits.read(6) + 1 }
                    else if try bits.read(1) == 0 { distance = try bits.read(9) + 65 }
                    else if try bits.read(1) == 0 { distance = try bits.read(12) + 577 }
                    else {
                        let value = try bits.read(20)
                        if value == 0xfffff { throw error("End marker before expected output length.") }
                        distance = value + 4673; bias = 2
                    }
                    var k = 0
                    while try bits.read(1) != 0 { k += 1; if k > 11 { throw error("Run length prefix exceeds supported limit.") } }
                    let length = (1 << k) + (try bits.read(k)) + bias
                    if distance > position || length > targetSize - position { throw error("Invalid back-reference distance or length.") }
                    for _ in 0..<length { out[position] = out[position - distance]; position += 1 }
                }
                if requireCompleteStream {
                    if try bits.read(24) != 0xffffff { throw error("Missing final compressed end marker.") }
                    try bits.requireOnes()
                }
            }
        }
        return output
    }

    static func error(_ message: String) -> AcsFormatError { AcsFormatError("compression", message) }

    struct Bits {
        let source: UnsafeBufferPointer<UInt8>
        var bit = 8
        init(source: UnsafeBufferPointer<UInt8>) { self.source = source }
        var remaining: Int { source.count * 8 - bit }
        mutating func read(_ count: Int) throws -> Int {
            if bit + count > source.count * 8 { throw ImageCompression.error("Truncated compressed bitstream.") }
            var value = 0
            for i in 0..<count {
                value |= ((Int(source[bit >> 3]) >> (bit & 7)) & 1) << i
                bit += 1
            }
            return value
        }
        mutating func requireOnes() throws {
            while bit & 7 != 0 && remaining > 0 { if try read(1) != 1 { throw ImageCompression.error("Unknown bits after compressed end marker.") } }
            var at = bit >> 3
            while at < source.count { if source[at] != 255 { throw ImageCompression.error("Unknown bytes after compressed end marker.") }; at += 1 }
            bit = source.count * 8
        }
    }
}
