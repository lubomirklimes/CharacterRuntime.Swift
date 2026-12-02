// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// One stream that is a direct child of the root storage of a `CompoundFile`.
public struct CompoundFileStream: Hashable, Sendable {
    public let name: String
    public let length: Int
    public let entryIndex: Int
    public let inMiniStream: Bool
}

/// Limits of `CompoundFile` (hostile-input bounds).
public struct CompoundFileLimits: Sendable {
    public var maxFileBytes = AcsReader.maxFileBytes
    public var maxStreamBytes = 64 * 1024 * 1024
    public var maxDirectoryEntries = 65_536
    public var maxTotalStreamBytes = AcsReader.maxFileBytes
    public init() {}
}

/// A bounded, read-only reader of the subset of the Compound File Binary format ([MS-CFB]) that ACS 1.5 characters use: versions
/// 3 and 4, DIFAT (also chained), FAT and mini FAT chains, the root mini stream and the root storage's direct child streams, looked up
/// ignoring case. Every sector and chain is checked (range, cycles, ownership); failures are `AcsFormatError` with code `container`
/// (structure) or `limit` (policy). No platform API is used.
public final class CompoundFile: Sendable {
    static let maxRegSect: UInt32 = 0xFFFF_FFFA, difSect: UInt32 = 0xFFFF_FFFC, fatSect: UInt32 = 0xFFFF_FFFD
    static let endOfChain: UInt32 = 0xFFFF_FFFE, freeSect: UInt32 = 0xFFFF_FFFF, noStream: UInt32 = 0xFFFF_FFFF
    static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    let bytes: [UInt8]
    let sectorCount: Int
    let fat: [UInt32]
    let miniFat: [UInt32]
    let miniStream: [UInt8]
    let lookup: [[UInt16]: (stream: CompoundFileStream, start: UInt32)]
    public let majorVersion: Int
    public let minorVersion: Int
    public let sectorSize: Int
    public let miniSectorSize: Int
    public let difatSectors: Int
    public let rootClsid: AcsGuid
    /// Root streams in directory order.
    public let streams: [CompoundFileStream]
    public let nestedStorages: Int

    public static func hasSignature(_ data: [UInt8]) -> Bool { data.count >= 8 && Array(data[0..<8]) == signature }

    static func error(_ message: String) -> AcsFormatError { AcsFormatError("container", message) }
    static func limit(_ message: String) -> AcsFormatError { AcsFormatError("limit", message) }
    static func normalize(_ name: String) -> [UInt16] { OrdinalText.foldKey(name) }

    struct Entry { let name: String; let type: UInt8; let left, right, child: UInt32; let clsid: AcsGuid; let start: UInt32; let size: Int }

    /// Parses a compound file held in memory.
    public init(_ data: [UInt8], limits: CompoundFileLimits = CompoundFileLimits()) throws {
        bytes = data
        if data.count > limits.maxFileBytes { throw Self.limit("Compound file exceeds the file size policy.") }
        if data.count < 512 { throw Self.error("Truncated compound-file header.") }
        if !Self.hasSignature(data) { throw Self.error("Missing compound-file signature.") }
        let h = data
        minorVersion = Int(LE.u16(h, 24)); majorVersion = Int(LE.u16(h, 26))
        if LE.u16(h, 28) != 0xFFFE { throw Self.error("Unsupported byte order mark.") }
        let sectorShift = Int(LE.u16(h, 30)), miniShift = Int(LE.u16(h, 32))
        if majorVersion == 3 ? sectorShift != 9 : majorVersion == 4 ? sectorShift != 12 : true {
            throw Self.error("Unsupported compound-file version \(majorVersion) with sector shift \(sectorShift).")
        }
        if miniShift != 6 { throw Self.error("Unsupported mini sector shift \(miniShift).") }
        let sectorSize = 1 << sectorShift
        self.sectorSize = sectorSize; miniSectorSize = 1 << miniShift
        let directorySectors = LE.u32(h, 40), fatSectors = LE.u32(h, 44), firstDirectory = LE.u32(h, 48)
        let miniCutoff = LE.u32(h, 56)
        let firstMiniFat = LE.u32(h, 60), miniFatSectors = LE.u32(h, 64), firstDifat = LE.u32(h, 68), difatSectorCount = LE.u32(h, 72)
        if majorVersion == 3 && directorySectors != 0 { throw Self.error("Version 3 compound files must not declare a directory sector count.") }
        if miniCutoff != 4096 { throw Self.error("Unsupported mini-stream cutoff \(miniCutoff).") }
        if data.count < sectorSize { throw Self.error("Truncated compound-file header sector.") }
        let body = data.count - sectorSize
        let count = (body + sectorSize - 1) / sectorSize
        if count > Int(Self.maxRegSect) { throw Self.limit("Too many sectors.") }
        let sectorCount = count
        self.sectorCount = sectorCount
        var owner = [Int](repeating: 0, count: sectorCount)
        let ownerFat = -1, ownerDifat = -2, ownerDirectory = -3, ownerMiniFat = -4, ownerMiniStream = -5
        func own(_ sector: UInt32, _ id: Int, _ what: String) throws {
            if sector >= UInt32(sectorCount) { throw Self.error("\(what) references sector \(sector) outside the file (\(sectorCount) sectors).") }
            let mark = id == 0 ? Int.min : id
            if owner[Int(sector)] == mark { throw Self.error("\(what) chain is cyclic (sector \(sector) repeats).") }
            if owner[Int(sector)] != 0 { throw Self.error("\(what) sector \(sector) is already used by another structure.") }
            owner[Int(sector)] = mark
        }
        func sector(_ s: UInt32) throws -> Int {
            let start = (Int(s) + 1) * sectorSize
            if s >= UInt32(sectorCount) || start >= data.count { throw Self.error("Sector \(s) is outside the file.") }
            if min(sectorSize, data.count - start) < sectorSize { throw Self.error("Sector \(s) is truncated.") }
            return start
        }

        // DIFAT: 109 header entries, then chained DIFAT sectors.
        if fatSectors > UInt32(sectorCount) { throw Self.error("FAT sector count exceeds the file.") }
        if difatSectorCount > UInt32(sectorCount) { throw Self.error("DIFAT sector count exceeds the file.") }
        var fatList = [UInt32]()
        var i = 0
        while i < 109 && fatList.count < Int(fatSectors) { fatList.append(LE.u32(h, 76 + 4 * i)); i += 1 }
        for j in fatList.count..<109 where LE.u32(h, 76 + 4 * j) != Self.freeSect { throw Self.error("Unused header DIFAT entries must be free.") }
        var difat = firstDifat; let perDifat = sectorSize / 4 - 1
        var difatSeen = 0
        while fatList.count < Int(fatSectors) {
            if difat == Self.endOfChain || difat == Self.freeSect { throw Self.error("DIFAT chain ends before every FAT sector is listed.") }
            difatSeen += 1
            if difatSeen > Int(difatSectorCount) { throw Self.error("DIFAT chain is longer than declared (or cyclic).") }
            try own(difat, ownerDifat, "DIFAT")
            let s = try sector(difat)
            var k = 0
            while k < perDifat && fatList.count < Int(fatSectors) { fatList.append(LE.u32(data, s + 4 * k)); k += 1 }
            difat = LE.u32(data, s + 4 * perDifat)
        }
        if difatSeen != Int(difatSectorCount) { throw Self.error("DIFAT sector count does not match the chain.") }
        if difatSectorCount == 0 && firstDifat != Self.endOfChain && firstDifat != Self.freeSect { throw Self.error("DIFAT start without DIFAT sectors.") }
        difatSectors = difatSeen

        // FAT
        let entriesPerSector = sectorSize / 4
        if fatList.count * entriesPerSector < sectorCount { throw Self.error("FAT does not cover every sector of the file.") }
        var fat = [UInt32](repeating: 0, count: sectorCount)
        for (index, sectorNumber) in fatList.enumerated() {
            try own(sectorNumber, ownerFat, "FAT")
            let s = try sector(sectorNumber)
            for j in 0..<entriesPerSector {
                let at = index * entriesPerSector + j
                let value = LE.u32(data, s + 4 * j)
                if at < sectorCount { fat[at] = value } else if value != Self.freeSect { throw Self.error("FAT entry \(at) beyond the last sector is not free.") }
            }
        }
        for s in fatList where fat[Int(s)] != Self.fatSect { throw Self.error("FAT sector \(s) is not marked as FAT in the FAT.") }
        for k in 0..<sectorCount where owner[k] == ownerDifat && fat[k] != Self.difSect { throw Self.error("DIFAT sector \(k) is not marked as DIFAT in the FAT.") }
        self.fat = fat

        func chain(_ start: UInt32, _ id: Int, _ what: String) throws -> [UInt32] {
            var result = [UInt32](); var s = start
            while s != Self.endOfChain {
                if s > Self.maxRegSect || s >= UInt32(sectorCount) { throw Self.error("\(what) chain references invalid sector \(s).") }
                if result.count >= sectorCount { throw Self.error("\(what) chain is cyclic.") }
                try own(s, id, what)
                result.append(s); s = fat[Int(s)]
            }
            return result
        }
        func checkFits(_ chain: [UInt32], _ size: Int, _ what: String) throws {
            if chain.count * sectorSize < size || (chain.count - 1) * sectorSize >= size { throw Self.error("\(what) size \(size) does not match its \(chain.count)-sector chain.") }
            let last = size - (chain.count - 1) * sectorSize
            if (Int(chain[chain.count - 1]) + 1) * sectorSize + last > data.count { throw Self.error("\(what) extends past the end of the file.") }
            for k in 0..<(chain.count - 1) where (Int(chain[k]) + 2) * sectorSize > data.count { throw Self.error("\(what) sector \(chain[k]) is truncated.") }
        }
        func readChain(_ chain: [UInt32], _ length: Int) -> [UInt8] {
            var result = [UInt8](); result.reserveCapacity(length)
            for s in chain {
                let n = min(sectorSize, length - result.count)
                let at = (Int(s) + 1) * sectorSize
                result.append(contentsOf: data[at..<(at + n)])
            }
            return result
        }

        // Directory
        let directoryChain = try chain(firstDirectory, ownerDirectory, "Directory")
        if directoryChain.isEmpty { throw Self.error("Empty directory chain.") }
        if majorVersion == 4 && directorySectors != 0 && Int(directorySectors) != directoryChain.count { throw Self.error("Directory sector count does not match the chain.") }
        let entryTotal = directoryChain.count * (sectorSize / 128)
        if entryTotal > limits.maxDirectoryEntries { throw Self.limit("Directory exceeds the entry policy.") }
        var directory = [UInt8](); directory.reserveCapacity(entryTotal * 128)
        for s in directoryChain { let at = try sector(s); directory.append(contentsOf: data[at..<(at + sectorSize)]) }
        let major = majorVersion
        func entryAt(_ index: UInt32) throws -> Entry {
            let e = Array(directory[(Int(index) * 128)..<(Int(index) * 128 + 128)])
            let type = e[66]
            if type == 0 { return Entry(name: "", type: 0, left: Self.noStream, right: Self.noStream, child: Self.noStream, clsid: .empty, start: 0, size: 0) }
            if type != 1 && type != 2 && type != 5 { throw Self.error("Directory entry \(index) has unsupported type \(type).") }
            let nameBytes = Int(LE.u16(e, 64))
            if nameBytes < 2 || nameBytes > 64 || nameBytes & 1 != 0 { throw Self.error("Directory entry \(index) has an invalid name length \(nameBytes).") }
            if LE.u16(e, nameBytes - 2) != 0 { throw Self.error("Directory entry \(index) name is not terminated.") }
            guard let name = UTF16Text.decode(e, 0, units: (nameBytes - 2) / 2) else { throw Self.error("Directory entry \(index) name is not valid UTF-16.") }
            if name.isEmpty && type != 5 { throw Self.error("Directory entry \(index) has an empty name.") }
            var size = LE.u64(e, 120)
            if major == 3 { size &= 0xFFFF_FFFF }
            if size > UInt64(limits.maxStreamBytes) { throw Self.limit(type == 5 ? "Root mini stream exceeds the stream policy." : "Stream '\(name)' exceeds the stream policy.") }
            return Entry(name: name, type: type, left: LE.u32(e, 68), right: LE.u32(e, 72), child: LE.u32(e, 76), clsid: AcsGuid(bytes: Array(e[80..<96])),
                         start: LE.u32(e, 116), size: Int(size))
        }
        let root = try entryAt(0)
        if root.type != 5 { throw Self.error("Directory entry 0 is not the root storage.") }
        rootClsid = root.clsid

        // Mini FAT and mini stream
        let miniFatChain = try chain(firstMiniFat, ownerMiniFat, "Mini FAT")
        if miniFatChain.count != Int(miniFatSectors) { throw Self.error("Mini FAT sector count does not match the chain.") }
        var miniFat = [UInt32](); miniFat.reserveCapacity(miniFatChain.count * entriesPerSector)
        for s in miniFatChain { let at = try sector(s); for j in 0..<entriesPerSector { miniFat.append(LE.u32(data, at + 4 * j)) } }
        self.miniFat = miniFat
        var miniStream = [UInt8]()
        if root.size != 0 {
            let c = try chain(root.start, ownerMiniStream, "Mini stream"); try checkFits(c, root.size, "Mini stream"); miniStream = readChain(c, root.size)
        }
        self.miniStream = miniStream
        let miniSectors = (root.size + miniSectorSize - 1) / miniSectorSize
        var miniOwner = [Int](repeating: 0, count: min(miniFat.count, miniSectors))
        let miniSectorSize = self.miniSectorSize
        func miniChain(_ start: UInt32, _ size: Int, _ id: Int, _ name: String) throws {
            if size == 0 { return }
            let needed = (size + miniSectorSize - 1) / miniSectorSize
            var remaining = size, s = start, n = 0
            while s != Self.endOfChain {
                if s >= UInt32(miniFat.count) || s >= UInt32(miniOwner.count) { throw Self.error("Stream '\(name)' mini chain references invalid mini sector \(s).") }
                n += 1
                if n > needed { throw Self.error("Stream '\(name)' mini chain is longer than its size (or cyclic).") }
                if miniOwner[Int(s)] != 0 { throw Self.error("Stream '\(name)' mini sector \(s) is already used by another stream.") }
                miniOwner[Int(s)] = id
                let used = min(miniSectorSize, remaining)
                if Int(s) * miniSectorSize + used > miniStream.count { throw Self.error("Stream '\(name)' extends past the mini stream.") }
                remaining -= used; s = miniFat[Int(s)]
            }
            if n != needed { throw Self.error("Stream '\(name)' size \(size) does not match its \(n)-sector mini chain.") }
        }

        // Root children: walk of the root's child tree (storages are counted, never entered).
        var list = [CompoundFileStream]()
        var lookup = [[UInt16]: (stream: CompoundFileStream, start: UInt32)]()
        var visited = [Bool](repeating: false, count: entryTotal)
        var pending = [UInt32]()
        if root.child != Self.noStream { pending.append(root.child) }
        visited[0] = true
        var storages = 0, declared = 0, streamId = 1
        while let id = pending.popLast() {
            if id >= UInt32(entryTotal) { throw Self.error("Directory reference \(id) outside the directory.") }
            if visited[Int(id)] { throw Self.error("Directory entry \(id) is referenced twice (cyclic or shared tree).") }
            visited[Int(id)] = true
            let e = try entryAt(id)
            if e.type != 1 && e.type != 2 { throw Self.error("Directory entry \(id) in the root tree is not a stream or storage.") }
            if e.left != Self.noStream { pending.append(e.left) }
            if e.right != Self.noStream { pending.append(e.right) }
            if e.type == 1 { storages += 1; continue }
            declared += e.size
            if declared > limits.maxTotalStreamBytes { throw Self.limit("Declared stream sizes exceed the aggregate policy.") }
            let mini = e.size > 0 && e.size < Int(miniCutoff)
            streamId += 1
            if mini { try miniChain(e.start, e.size, streamId, e.name) }
            else if e.size > 0 { try checkFits(try chain(e.start, streamId, "Stream '\(e.name)'"), e.size, "Stream '\(e.name)'") }
            let stream = CompoundFileStream(name: e.name, length: e.size, entryIndex: Int(id), inMiniStream: mini)
            let key = Self.normalize(e.name)
            if lookup[key] != nil { throw Self.error("Ambiguous root stream name '\(e.name)'.") }
            lookup[key] = (stream, e.start)
            list.append(stream)
        }
        list.sort { $0.entryIndex < $1.entryIndex }
        streams = list; nestedStorages = storages; self.lookup = lookup
    }

    /// The root stream named `name` (compared ignoring case), or nil.
    public func find(_ name: String) -> CompoundFileStream? { lookup[Self.normalize(name)]?.stream }

    /// Copies the content of a root stream.
    public func read(_ stream: CompoundFileStream) throws -> [UInt8] {
        guard let known = lookup[Self.normalize(stream.name)], known.stream == stream else { throw InvalidArgumentError("Stream does not belong to this file.") }
        let length = stream.length
        if length == 0 { return [] }
        var result = [UInt8](); result.reserveCapacity(length)
        var s = known.start
        if stream.inMiniStream {
            while result.count < length {
                let n = min(miniSectorSize, length - result.count); let at = Int(s) * miniSectorSize
                result.append(contentsOf: miniStream[at..<(at + n)]); s = miniFat[Int(s)]
            }
        } else {
            while result.count < length {
                let n = min(sectorSize, length - result.count); let at = (Int(s) + 1) * sectorSize
                result.append(contentsOf: bytes[at..<(at + n)]); s = fat[Int(s)]
            }
        }
        return result
    }

    /// Reads the root stream `name`, or nil when it does not exist.
    public func readStream(_ name: String) throws -> [UInt8]? { try find(name).map { try read($0) } }
}
