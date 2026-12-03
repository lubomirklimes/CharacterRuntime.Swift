// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT); the inflation itself uses the system zlib (CharacterPack.md §2.3).

import CZlib

/// Steps 1 and 2 of an entry read (CharacterPack.md §10.2): raw DEFLATE inflation with the system zlib, bounded on both sides, then
/// size and CRC-32.
///
/// zlib's `inflate` reports exactly how much input it consumed (`avail_in`) and the end of the stream (`Z_STREAM_END`), so the method of
/// §10.2 step 1 is applied directly: every compressed byte but the last is fed (in slices of at most `sliceBytes`), then the last byte
/// alone; the output buffer never exceeds the declared size plus one probe byte.
/// * the stream ending before the last byte was fed, or ending with fed input left unconsumed, is trailing data inside the entry;
/// * every byte consumed without the stream ending is truncation;
/// * output reaching the probe byte means the stream would exceed the declared size (inflation stops there);
/// * `Z_DATA_ERROR` (and any other zlib failure) is malformed data; the system zlib refuses every malformed stream of §10.2 step 1
///   (stored-block length check, incomplete and over-subscribed codes, symbols 286/287 and 30/31, distances too far back).
/// Every failure is `decompression`.
enum EntryInflater {
    /// Largest slice of compressed input handed to zlib at once.
    static let sliceBytes = 64 * 1024
    /// First size of the output buffer of a deflated entry; it grows (doubling, capped at the declared size + 1) only as output arrives,
    /// so a small archive declaring a large size allocates in proportion to what it actually inflates (CharacterPack.md §13).
    static let initialOutputBytes = 64 * 1024

    /// The verified bytes, or the `decompression` diagnostic. Input failures throw `PackInputError`.
    static func read(_ input: PackInput, _ entry: ZipEntry) throws -> Result<[UInt8], PackDiagnostic> {
        var output = [UInt8]()
        var problem = try inflate(input, entry, &output)
        if problem == nil && Crc32.compute(output) != entry.crc { problem = "The CRC-32 of the entry differs from the central record." }
        if let problem { return .failure(.make(PackCodes.decompression, entry.name, problem)) }
        return .success(output)
    }

    /// Nil on success (with `output` holding exactly the declared size), otherwise why the data is refused.
    static func inflate(_ input: PackInput, _ entry: ZipEntry, _ output: inout [UInt8]) throws -> String? {
        let declared = entry.uncompressedSize
        if entry.method == 0 {
            // Stored: the bytes exist in the archive (the size was checked against the archive by the ZIP profile).
            output = try input.bytes(entry.dataOffset, declared)
            return nil
        }
        return try inflateDeflate(entry.compressedSize, declared, &output) { offset, count, destination in
            try input.read(entry.dataOffset + offset, count, into: destination)
        }
    }

    /// Inflates `compressedSize` bytes delivered by `fetch(offset, count, destination)` into exactly `declared` bytes (the testable core).
    static func inflateDeflate(_ compressedSize: Int, _ declared: Int, _ output: inout [UInt8],
                               fetch: (Int, Int, UnsafeMutableRawPointer) throws -> Void) throws -> String? {
        output = []
        if compressedSize == 0 { return "A deflated entry has no compressed bytes (at least one final block is required)." }
        let capacity = declared + 1   // the declared size plus one probe byte
        output = [UInt8](repeating: 0, count: min(capacity, initialOutputBytes))
        var produced = 0
        // zlib keeps the address of its z_stream in its state, so the stream lives at one stable heap address (not inout-to-pointer).
        let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        stream.initialize(to: z_stream())
        defer { stream.deinitialize(count: 1); stream.deallocate() }
        let initResult = inflateInit2_(stream, -15, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
        if initResult != Z_OK { return "The inflater cannot be initialized (zlib \(initResult))." }
        defer { inflateEnd(stream) }
        let slice = UnsafeMutableRawPointer.allocate(byteCount: sliceBytes, alignment: 1)
        defer { slice.deallocate() }

        var fed = 0          // compressed bytes handed to zlib so far
        while true {
            if stream.pointee.avail_in == 0 && fed < compressedSize {
                // Every byte but the last in slices, then the last byte alone.
                let beforeLast = compressedSize - 1 - fed
                let take = beforeLast > 0 ? min(beforeLast, sliceBytes) : 1
                try fetch(fed, take, slice)
                stream.pointee.next_in = slice.assumingMemoryBound(to: Bytef.self)
                stream.pointee.avail_in = uInt(take)
                fed += take
            }
            if produced == output.count {
                if output.count >= capacity { return "Inflation would exceed the declared uncompressed size." }
                output.append(contentsOf: repeatElement(0, count: min(capacity, output.count * 2) - output.count))
            }
            let result: Int32 = output.withUnsafeMutableBufferPointer { buffer in
                stream.pointee.next_out = buffer.baseAddress! + produced
                stream.pointee.avail_out = uInt(buffer.count - produced)
                let r = CZlib.inflate(stream, Z_NO_FLUSH)
                produced = buffer.count - Int(stream.pointee.avail_out)
                stream.pointee.next_out = nil
                return r
            }
            if result == Z_STREAM_END { break }
            if result != Z_OK && result != Z_BUF_ERROR {
                let message = stream.pointee.msg.map { String(cString: $0) } ?? "zlib \(result)"
                return "The DEFLATE data is malformed (\(message))."
            }
            // Z_OK or Z_BUF_ERROR: zlib stopped because its input or its output space ran out.
            if produced > declared { return "Inflation would exceed the declared uncompressed size." }
            if stream.pointee.avail_in == 0 && fed == compressedSize && produced < output.count {
                return "The DEFLATE stream is truncated: the input ends before the final block ends."
            }
        }
        if produced > declared { return "Inflation would exceed the declared uncompressed size." }
        if fed < compressedSize || stream.pointee.avail_in > 0 {
            return "The final DEFLATE block ends before the last compressed byte (trailing data inside the entry)."
        }
        if produced != declared { return "The inflated size is smaller than the declared uncompressed size." }
        output.removeSubrange(produced...)
        return nil
    }
}

/// CRC-32 of ZIP (PKWARE APPNOTE 4.4.7), computed by the system zlib.
enum Crc32 {
    static func compute(_ data: [UInt8]) -> UInt32 {
        var crc: uLong = CZlib.crc32(0, nil, 0)
        data.withUnsafeBufferPointer { buffer in
            var p = 0
            while p < buffer.count {
                let n = min(buffer.count - p, 1 << 30)
                crc = CZlib.crc32(crc, buffer.baseAddress! + p, uInt(n))
                p += n
            }
        }
        return UInt32(truncatingIfNeeded: crc)
    }
}
