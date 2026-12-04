// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// One archive entry that passed every check of CharacterPack.md §10.1.
final class ZipEntry: @unchecked Sendable {
    // @unchecked: `dataOffset`, `end` and `descriptorLength` are set only while the reader builds the directory; immutable afterwards.
    let name: String
    let index: Int
    let isDirectory: Bool
    let method: UInt16
    let flags: UInt16
    let crc: UInt32
    let compressedSize: Int
    let uncompressedSize: Int
    let localOffset: Int
    /// Offset of the first compressed byte (after the local header, name and local extra field).
    var dataOffset: Int
    /// End of the entry's range: its data plus its data descriptor.
    var end: Int
    /// 12 or 16 for an entry with a data descriptor (flag bit 3), else 0.
    var descriptorLength = 0
    var hasDescriptor: Bool { flags & 8 != 0 }

    init(name: String, index: Int, method: UInt16, flags: UInt16, crc: UInt32, compressedSize: Int, uncompressedSize: Int, localOffset: Int, dataOffset: Int) {
        self.name = name; self.index = index; isDirectory = name.utf8.last == UInt8(ascii: "/"); self.method = method; self.flags = flags
        self.crc = crc; self.compressedSize = compressedSize; self.uncompressedSize = uncompressedSize; self.localOffset = localOffset
        self.dataOffset = dataOffset; end = dataOffset + compressedSize
    }
}

/// The verified central directory of an archive.
final class ZipDirectory: Sendable {
    /// Entries in central-directory order.
    let entries: [ZipEntry]
    let centralDirectoryOffset: Int
    let centralDirectorySize: Int
    private let byName: [Ordinal: ZipEntry]
    init(entries: [ZipEntry], centralDirectoryOffset: Int, centralDirectorySize: Int) {
        self.entries = entries; self.centralDirectoryOffset = centralDirectoryOffset; self.centralDirectorySize = centralDirectorySize
        var map = [Ordinal: ZipEntry](minimumCapacity: entries.count)
        for e in entries { map[Ordinal(e.name)] = e }
        byName = map
    }
    func find(_ name: String) -> ZipEntry? { byName[Ordinal(name)] }
}

/// The restricted ZIP profile of CharacterPack.md §10.1: the end record, the central directory and every local header and data
/// descriptor, checked in the order of the section's table; the first violated check is the result. Nothing is inflated here.
enum ZipReader {
    static let endSignature: UInt32 = 0x06054b50, centralSignature: UInt32 = 0x02014b50, localSignature: UInt32 = 0x04034b50
    static let descriptorSignature: UInt32 = 0x08074b50, zip64LocatorSignature: UInt32 = 0x07064b50
    static let endLength = 22, centralLength = 46, localLength = 30, maxEndSearch = 22 + 0xFFFF
    /// General-purpose flag bits of encryption: 0 (encrypted), 6 (strong encryption), 13 (encrypted central directory).
    static let encryptionFlags: UInt16 = 1 | 1 << 6 | 1 << 13

    struct Failure: Error { let diagnostic: PackDiagnostic }
    static func fail(_ code: String, _ path: String, _ message: String) -> Failure { Failure(diagnostic: .make(code, path, message)) }

    struct Central {
        let index: Int
        let versionMadeBy, versionNeeded, flags, method: UInt16
        let crc: UInt32
        let compressedSize, uncompressedSize: Int
        let diskStart: UInt16
        let externalAttributes: UInt32
        let localOffset: Int
        let name: [UInt8]
        let extra: [UInt8]
        let isAscii: Bool
        /// The name as text: ASCII as is; other bytes decoded as UTF-8 with U+FFFD for invalid sequences (diagnostics only).
        let displayName: String
        var isDirectoryName: Bool { name.last == UInt8(ascii: "/") }
    }

    /// The verified directory, or the first violated check (`Failure`). Input failures are thrown as `PackInputError`.
    static func read(_ input: PackInput, _ limits: PackLimits) throws -> Result<ZipDirectory, PackDiagnostic> {
        do { return .success(try readDirectory(input, limits)) }
        catch let f as Failure { return .failure(f.diagnostic) }
    }

    private static func readDirectory(_ input: PackInput, _ limits: PackLimits) throws -> ZipDirectory {
        let size = input.length
        // Row 1: size; the end record is the last end signature within the last 65,557 bytes, and its comment ends the archive exactly.
        if size > limits.maxPackageBytes { throw fail(PackCodes.sizeLimit, "", "The archive has \(size) bytes; the limit is \(limits.maxPackageBytes).") }
        if size < endLength { throw fail(PackCodes.archiveStructure, "", "The archive is too small to hold an end-of-central-directory record.") }
        let tailLength = min(size, maxEndSearch)
        let tailStart = size - tailLength
        let tail = try input.bytes(tailStart, tailLength)
        guard let found = lastEndSignature(tail) else {
            throw fail(PackCodes.archiveStructure, "", "No end-of-central-directory signature in the last \(maxEndSearch) bytes.")
        }
        if found + endLength > tailLength {
            throw fail(PackCodes.archiveStructure, "", "The last end-of-central-directory signature leaves no room for a whole end record.")
        }
        if found + endLength + Int(u16(tail, found + 20)) != tailLength {
            throw fail(PackCodes.archiveStructure, "", "The end record's comment does not end the archive exactly (trailing data or a truncated comment).")
        }
        let end = tailStart + found
        let disk = u16(tail, found + 4), centralDisk = u16(tail, found + 6), onDisk = u16(tail, found + 8), total = u16(tail, found + 10)
        let centralSize = u32(tail, found + 12), centralOffset32 = u32(tail, found + 16)

        // Row 2: no ZIP64, single disk, consistent counts, central directory directly before the end record.
        if onDisk == 0xFFFF || total == 0xFFFF || centralSize == 0xFFFF_FFFF || centralOffset32 == 0xFFFF_FFFF {
            throw fail(PackCodes.unsupportedArchiveFeature, "", "ZIP64 end-of-central-directory values are not supported.")
        }
        // The locator is looked for unconditionally: other readers follow it even when the classic central directory also ends at the
        // end record.
        if end >= 20 {
            let locator = try input.bytes(end - 20, 4)
            if u32(locator, 0) == zip64LocatorSignature {
                throw fail(PackCodes.unsupportedArchiveFeature, "", "A ZIP64 end-of-central-directory locator is present; ZIP64 is not supported.")
            }
        }
        if disk != 0 || centralDisk != 0 { throw fail(PackCodes.unsupportedArchiveFeature, "", "Multi-disk archives are not supported.") }
        if onDisk != total { throw fail(PackCodes.archiveStructure, "", "The end record's two entry counts differ.") }
        let centralOffset = Int(centralOffset32)
        if centralOffset + Int(centralSize) != end { throw fail(PackCodes.archiveStructure, "", "The central directory does not end exactly at the end record.") }

        // The central records must fill the central directory exactly.
        var reader = WindowReader(input, windowBytes: 64 * 1024)
        var records = [Central]()
        records.reserveCapacity(Int(total))
        var position = centralOffset
        for i in 0..<Int(total) {
            if position + centralLength > end { throw fail(PackCodes.archiveStructure, "", "The central directory is shorter than its records.") }
            let h = try reader.bytes(position, centralLength)
            if u32(h, 0) != centralSignature { throw fail(PackCodes.archiveStructure, "", "Central record \(i) has no central-directory signature.") }
            let nameLength = Int(u16(h, 28)), extraLength = Int(u16(h, 30)), commentLength = Int(u16(h, 32))
            let next = position + centralLength + nameLength + extraLength + commentLength
            if next > end { throw fail(PackCodes.archiveStructure, "", "Central record \(i) extends past the central directory.") }
            let name = try reader.bytes(position + centralLength, nameLength)
            let extra = try reader.bytes(position + centralLength + nameLength, extraLength)
            let ascii = name.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
            records.append(Central(index: i, versionMadeBy: u16(h, 4), versionNeeded: u16(h, 6), flags: u16(h, 8), method: u16(h, 10), crc: u32(h, 16),
                                   compressedSize: Int(u32(h, 20)), uncompressedSize: Int(u32(h, 24)), diskStart: u16(h, 34),
                                   externalAttributes: u32(h, 38), localOffset: Int(u32(h, 42)), name: name, extra: extra, isAscii: ascii,
                                   displayName: String(decoding: name, as: UTF8.self)))
            position = next
        }
        if position != end { throw fail(PackCodes.archiveStructure, "", "The central directory size disagrees with its records.") }
        // Row 2 (single disk): every entry starts on disk 0.
        for r in records where r.diskStart != 0 {
            throw fail(PackCodes.unsupportedArchiveFeature, r.displayName, "The entry starts on another disk (multi-disk archives are not supported).")
        }

        // Row 3: entry count (the records above are bounded by the central directory size, at most 65,535 of them).
        if Int(total) > limits.maxEntries { throw fail(PackCodes.entryLimit, "", "The archive has \(total) entries; the limit is \(limits.maxEntries).") }

        // Row 4: per central record features.
        for r in records {
            let path = r.displayName
            if r.versionNeeded > 20 { throw fail(PackCodes.unsupportedArchiveFeature, path, "Version needed to extract \(r.versionNeeded) is above 20.") }
            if r.flags & encryptionFlags != 0 { throw fail(PackCodes.unsupportedArchiveFeature, path, "The entry is encrypted.") }
            if r.method != 0 && r.method != 8 {
                throw fail(PackCodes.unsupportedArchiveFeature, path, "Compression method \(r.method) is not supported (only 0 stored and 8 deflate).")
            }
            if r.method == 0 && r.compressedSize != r.uncompressedSize {
                throw fail(PackCodes.unsupportedArchiveFeature, path, "A stored entry's compressed and uncompressed sizes differ.")
            }
            if hasExtra(r.extra, zip64ExtraId) { throw fail(PackCodes.unsupportedArchiveFeature, path, "The entry has a ZIP64 extra field.") }
            if hasExtra(r.extra, unicodePathExtraId) { throw fail(PackCodes.unsupportedArchiveFeature, path, "The entry has a Unicode Path extra field (0x7075).") }
        }
        // Row 5: names.
        for r in records {
            if !r.isAscii { throw fail(PackCodes.invalidPath, r.displayName, "The entry name is not ASCII.") }
            let directory = r.isDirectoryName
            let valid = directory ? PackPaths.isValid(Array(r.name.dropLast())) && r.uncompressedSize == 0 && r.compressedSize == 0 : PackPaths.isValid(r.name)
            if !valid {
                throw fail(PackCodes.invalidPath, r.displayName, directory ? "The directory entry is not a valid path followed by '/' with both sizes 0."
                    : "The entry name is not a valid path (CharacterPack.md §6.1).")
            }
        }
        // Row 6: file types from the high external-attribute bits, whatever the made-by host.
        for r in records {
            let type = r.externalAttributes >> 28 & 0xF
            let directory = r.isDirectoryName
            if type == 0xA { throw fail(PackCodes.symlink, r.displayName, "The entry is a symbolic link.") }
            if type != 0 && type != 4 && type != 8 {
                throw fail(PackCodes.invalidEntry, r.displayName, "The entry's file type 0x\(String(type << 12, radix: 16, uppercase: true)) is not a regular file or directory.")
            }
            if (type == 4 && !directory) || (type == 8 && directory) {
                throw fail(PackCodes.invalidEntry, r.displayName, "The entry's file type disagrees with its name (directories end with '/').")
            }
            if !directory && r.externalAttributes & 0x10 != 0 {
                throw fail(PackCodes.invalidEntry, r.displayName, "A file entry has the directory attribute.")
            }
        }
        // Row 7: duplicates (names are ASCII from here on).
        var names = Set<[UInt8]>()
        for r in records where !names.insert(r.name).inserted { throw fail(PackCodes.duplicateEntry, r.displayName, "Two central records have this name.") }
        // Row 8: sizes.
        var sum = 0
        for r in records {
            if r.uncompressedSize > limits.maxEntryBytes {
                throw fail(PackCodes.sizeLimit, r.displayName, "The entry's uncompressed size \(r.uncompressedSize) exceeds the limit \(limits.maxEntryBytes).")
            }
            sum += r.uncompressedSize
            if sum > limits.maxTotalBytes { throw fail(PackCodes.sizeLimit, r.displayName, "The total uncompressed size exceeds the limit \(limits.maxTotalBytes).") }
        }
        // Row 9: no path is both a file and a directory.
        var directories = Set<[UInt8]>()
        for r in records {
            var name = r.name[...]
            while name.last == UInt8(ascii: "/") { name = name.dropLast() }
            if r.isDirectoryName { directories.insert(Array(name)) }
            for slash in name.indices where name[slash] == UInt8(ascii: "/") { directories.insert(Array(name[name.startIndex..<slash])) }
        }
        for r in records where !r.isDirectoryName && directories.contains(r.name) {
            throw fail(PackCodes.pathCollision, r.displayName, "The name is both a file and a directory.")
        }

        // Row 10: local headers.
        var entries = [ZipEntry]()
        entries.reserveCapacity(records.count)
        var localReader = WindowReader(input, windowBytes: 4096)
        for r in records {
            let path = r.displayName
            // The local header (fixed part, name and extra field) lies before the central directory: at an offset in the central
            // directory, the end record or past the archive there is no local header, whatever bytes are found (row 10, not row 12).
            if r.localOffset + localLength > centralOffset {
                throw fail(PackCodes.archiveStructure, path, "No local header at the central record's offset (it is not before the central directory).")
            }
            let local = try localReader.bytes(r.localOffset, localLength)
            if u32(local, 0) != localSignature { throw fail(PackCodes.archiveStructure, path, "No local header at the central record's offset.") }
            let flags = u16(local, 6), method = u16(local, 8)
            let crc = u32(local, 14), compressed = Int(u32(local, 18)), uncompressed = Int(u32(local, 22))
            let nameLength = Int(u16(local, 26)), extraLength = Int(u16(local, 28))
            if flags != r.flags || method != r.method { throw fail(PackCodes.archiveStructure, path, "The local header's flags or method differ from the central record.") }
            let data = r.localOffset + localLength + nameLength + extraLength
            if data > centralOffset {
                throw fail(PackCodes.archiveStructure, path, "The local header's name and extra field run into the central directory.")
            }
            // Data or a descriptor running into the central directory or past the archive is found by rows 11 and 12.
            let sameName = try nameLength == r.name.count && localReader.bytes(r.localOffset + localLength, nameLength) == r.name
            if !sameName {
                throw fail(PackCodes.archiveStructure, path, "The local header's name differs from the central record.")
            }
            let descriptor = r.flags & 8 != 0
            func agrees(_ local: Int, _ central: Int) -> Bool { local == central || (descriptor && local == 0) }
            if !agrees(Int(crc), Int(r.crc)) || !agrees(compressed, r.compressedSize) || !agrees(uncompressed, r.uncompressedSize) {
                throw fail(PackCodes.archiveStructure, path, "The local header's CRC-32 or sizes differ from the central record.")
            }
            // A ZIP64 extra field in the local header is refused like one in the central record.
            // ZIP64 and Unicode Path extra fields in the local header are refused like those in the central record.
            let localExtra = try localReader.bytes(r.localOffset + localLength + nameLength, extraLength)
            if hasExtra(localExtra, zip64ExtraId) { throw fail(PackCodes.unsupportedArchiveFeature, path, "The local header has a ZIP64 extra field.") }
            if hasExtra(localExtra, unicodePathExtraId) {
                throw fail(PackCodes.unsupportedArchiveFeature, path, "The local header has a Unicode Path extra field (0x7075).")
            }
            entries.append(ZipEntry(name: path, index: r.index, method: r.method, flags: r.flags, crc: r.crc, compressedSize: r.compressedSize,
                                    uncompressedSize: r.uncompressedSize, localOffset: r.localOffset, dataOffset: data))
        }

        // Row 11: data descriptors: the 16- or 12-byte form whose fields match and whose end is where the next range begins.
        let sorted = entries.sorted { $0.localOffset != $1.localOffset ? $0.localOffset < $1.localOffset : $0.index < $1.index }
        for (k, e) in sorted.enumerated() where e.hasDescriptor {
            let next = k + 1 < sorted.count ? sorted[k + 1].localOffset : centralOffset
            let dataEnd = e.dataOffset + e.compressedSize
            func matches(_ length: Int) throws -> Bool {
                if dataEnd + length != next || dataEnd + length > size { return false }
                let d = try input.bytes(dataEnd, length)
                let fields = length == 16 ? 4 : 0
                if length == 16 && u32(d, 0) != descriptorSignature { return false }
                return u32(d, fields) == e.crc && Int(u32(d, fields + 4)) == e.compressedSize && Int(u32(d, fields + 8)) == e.uncompressedSize
            }
            let sixteen = try matches(16), twelve = try matches(12)
            if sixteen == twelve {
                throw fail(PackCodes.archiveStructure, e.name, sixteen ? "The data descriptor is ambiguous."
                    : "No 12- or 16-byte data descriptor matches the central record and ends where the next range begins.")
            }
            e.descriptorLength = sixteen ? 16 : 12
            e.end = dataEnd + e.descriptorLength
        }

        // Row 12: the entry ranges tile the bytes before the central directory exactly.
        var expected = 0
        for e in sorted {
            if e.localOffset < expected { throw fail(PackCodes.overlappingEntries, e.name, "The entry's range overlaps the previous entry.") }
            if e.localOffset > expected {
                throw fail(PackCodes.archiveStructure, e.name, expected == 0 ? "Data precedes the first local header." : "Unaccounted bytes precede the entry (a gap).")
            }
            expected = e.end
        }
        if expected > centralOffset { throw fail(PackCodes.overlappingEntries, sorted.last?.name ?? "", "The last entry's range overlaps the central directory.") }
        if expected < centralOffset { throw fail(PackCodes.archiveStructure, "", "Unaccounted bytes precede the central directory.") }
        return ZipDirectory(entries: entries, centralDirectoryOffset: centralOffset, centralDirectorySize: Int(centralSize))
    }

    static let zip64ExtraId: UInt16 = 0x0001, unicodePathExtraId: UInt16 = 0x7075

    /// The offset of the highest end signature in `tail` (`tail.count - 4` down to 0), or nil.
    static func lastEndSignature(_ tail: [UInt8]) -> Int? {
        var i = tail.count - 4
        while i >= 0 {
            if u32(tail, i) == endSignature { return i }
            i -= 1
        }
        return nil
    }

    /// Whether the extra field holds a block with `id`: blocks of a 2-byte id and a 2-byte size from byte 0; a block header that starts
    /// at least 4 bytes before the end counts even when its data runs past the end.
    static func hasExtra(_ extra: [UInt8], _ id: UInt16) -> Bool {
        var p = 0
        while p + 4 <= extra.count {
            if u16(extra, p) == id { return true }
            p += 4 + Int(u16(extra, p + 2))
        }
        return false
    }

    /// Little-endian reads; callers guarantee `offset + 2` / `offset + 4` ≤ `b.count`.
    @inline(__always) static func u16(_ b: [UInt8], _ offset: Int) -> UInt16 { UInt16(b[offset]) | UInt16(b[offset + 1]) << 8 }
    @inline(__always) static func u32(_ b: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(b[offset]) | UInt32(b[offset + 1]) << 8 | UInt32(b[offset + 2]) << 16 | UInt32(b[offset + 3]) << 24
    }
}
