// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): an independently written, bounded reader of the ACS 2.x layout.

/// Reads the ACS 2.x binary format (conformance/specifications/ACS.md) into the inspection model. Bounded: every block, count and
/// string is checked before use; failures are `AcsFormatError` with the specification's codes.
public enum AcsReader {
    /// Largest accepted file (256 MiB).
    public static let maxFileBytes = 256 * 1024 * 1024
    static let maxRecords = 100_000

    /// True when `head` starts with the ACS 2.x signature C3 AB CD AB (format detection only).
    public static func hasSignature(_ head: [UInt8]) -> Bool { head.count >= 4 && LE.u32(head, 0) == 0xabcd_abc3 }

    final class Budget { var retained = 0; var stringUnits = 0 }

    struct Cursor {
        let bytes: [UInt8]
        var pos: Int
        let end: Int
        let budget: Budget
        var position: Int { pos }
        var remaining: Int { end - pos }
        mutating func take(_ count: Int) throws -> Range<Int> {
            if count < 0 || count > remaining { throw AcsFormatError("bounds", "Truncated block at \(pos), need \(count), remaining \(remaining).") }
            let r = pos..<(pos + count); pos += count; return r
        }
        mutating func skip(_ count: UInt32) throws {
            if count > UInt32(Int32.max) { throw AcsFormatError("limit", "Skip exceeds limit.") }
            _ = try take(Int(count))
        }
        mutating func u8() throws -> UInt8 { let r = try take(1); return bytes[r.lowerBound] }
        mutating func u16() throws -> UInt16 { let r = try take(2); return LE.u16(bytes, r.lowerBound) }
        mutating func i16() throws -> Int16 { let r = try take(2); return LE.i16(bytes, r.lowerBound) }
        mutating func u32() throws -> UInt32 { let r = try take(4); return LE.u32(bytes, r.lowerBound) }
        mutating func count(_ minimumBytes: Int, _ maximum: Int = AcsReader.maxRecords) throws -> Int {
            let count = try u32()
            if count > UInt32(maximum) || Int(count) > remaining / minimumBytes { throw AcsFormatError("limit", "Invalid/excessive record count.") }
            return Int(count)
        }
        mutating func string() throws -> String {
            let length = try u32()
            if length == 0 { return "" }
            if length > 65536 { throw AcsFormatError("limit", "String exceeds 65536 UTF-16 units.") }
            budget.stringUnits += Int(length)
            if budget.stringUnits > 16 * 1024 * 1024 { throw AcsFormatError("limit", "Aggregate parsed strings exceed 16 million UTF-16 units.") }
            let r = try take(Int(length) * 2)
            guard let value = UTF16Text.decode(bytes, r.lowerBound, units: Int(length)) else {
                throw AcsFormatError("unsupported-string", "Unpaired UTF-16 code units cannot be losslessly represented.")
            }
            if try u16() != 0 { throw AcsFormatError("string-terminator", "Expected UTF-16 NUL terminator.") }
            return value
        }
    }

    /// Parses an ACS 2.x file held in memory.
    public static func read(_ bytes: [UInt8]) throws -> Character {
        if bytes.count > maxFileBytes { throw AcsFormatError("limit", "File exceeds 256 MiB policy.") }
        let budget = Budget()
        var r = Cursor(bytes: bytes, pos: 0, end: bytes.count, budget: budget)
        let signature = try r.u32()
        if signature == 0xabcd_abc1 || signature == 0xe011_cfd0 { throw AcsFormatError("unsupported-version", "Legacy ACS/structured storage candidate; not supported.") }
        if signature == 0xabcd_abc4 { throw AcsFormatError("unsupported-format", "ACF is not ACS.") }
        if signature != 0xabcd_abc3 { throw AcsFormatError("signature", "Expected ACS signature C3 AB CD AB.") }
        var sections = [Locator]()
        for _ in 0..<4 { let o = try r.u32(); let s = try r.u32(); sections.append(Locator(offset: o, size: s)) }
        for loc in sections { try validate(bytes, loc) }
        var retained = [RetainedBlock]()
        func retain(_ range: Range<Int>) throws -> [UInt8] {
            budget.retained += range.count
            if budget.retained > maxFileBytes { throw AcsFormatError("limit", "Aggregate opaque retention exceeds 256 MiB policy (possibly overlapping blocks).") }
            return Array(bytes[range])
        }
        func keep(_ kind: String, _ start: Int, _ end: Int) throws {
            if end > start { retained.append(RetainedBlock(kind: kind, offset: UInt32(start), bytes: try retain(start..<end))) }
        }
        r = try section(bytes, sections[0], budget)
        let minor = try r.u16(), major = try r.u16()
        if major != 2 { throw AcsFormatError("unsupported-version", "Header version fields \(major).\(minor) are unrecognized.") }
        let namesLoc = Locator(offset: try r.u32(), size: try r.u32())
        try validate(bytes, namesLoc)
        let guid = AcsGuid(bytes: Array(bytes[try r.take(16)]))
        let width = try r.u16(), height = try r.u16()
        let transparent = try r.u8()
        let style = try r.u32(), unknown = try r.u32()
        if style & 0x20 != 0 {
            let start = r.position
            try r.skip(38)
            if try r.u8() != 0 { _ = try r.u16(); _ = try r.string(); try r.skip(4); _ = try r.string() }
            try keep("tts", start, r.position)
        }
        if style & 0x200 != 0 {
            let start = r.position
            try r.skip(14); _ = try r.string(); try r.skip(10)
            try keep("balloon", start, r.position)
        }
        let paletteCount = try r.count(4, 256)
        var palette = [UInt32](); palette.reserveCapacity(paletteCount)
        for _ in 0..<paletteCount { palette.append(try r.u32()) }
        let iconStart = r.position
        if try r.u8() != 0 { try r.skip(try r.u32()); try r.skip(try r.u32()) }
        try keep("icon", iconStart, r.position)
        var states = [CharacterState]()
        var stateNames = Set<[UInt16]>()
        let stateCount = Int(try r.u16())
        for _ in 0..<stateCount {
            let name = try r.string(); let count = Int(try r.u16())
            var gestures = [String]()
            for _ in 0..<count { gestures.append(try r.string()) }
            if !stateNames.insert(Array(name.utf16)).inserted {
                throw AcsFormatError("duplicate-state", "Duplicate state name.")
            }
            states.append(CharacterState(name: name, animations: gestures))
        }
        try keep("header-tail", r.position, r.position + r.remaining)
        var names = [LocalizedName]()
        if namesLoc.size != 0 {
            var n = try section(bytes, namesLoc, budget)
            let count = Int(try n.u16())
            for _ in 0..<count { names.append(LocalizedName(language: try n.u16(), name: try n.string(), description: try n.string(), extraDescription: try n.string())) }
            try keep("names-tail", n.position, n.position + n.remaining)
        }
        let images = try assets(bytes, sections[2], budget)
        let sounds = try assets(bytes, sections[3], budget)
        var a = try section(bytes, sections[1], budget)
        let animationCount = try a.count(12)
        var entries = [(name: String, block: Locator)]()
        for _ in 0..<animationCount {
            let name = try a.string(); let loc = Locator(offset: try a.u32(), size: try a.u32()); try validate(bytes, loc)
            entries.append((name, loc))
        }
        try keep("animation-index-tail", a.position, a.position + a.remaining)
        for (loc, kind, list) in [(sections[2], "image-index-tail", images), (sections[3], "sound-index-tail", sounds)] where loc.size > 0 {
            try keep(kind, Int(loc.offset) + 4 + list.count * 12, Int(loc.offset) + Int(loc.size))
        }
        var frameBudget = maxRecords, layerBudget = 1_000_000
        var warnings = Set<String>()
        var animations = [Animation]()
        for entry in entries {
            var f = try section(bytes, entry.block, budget)
            let stored = try f.string(); let returnType = try f.u8(); let returnName = try f.string()
            let count = Int(try f.u16()); frameBudget -= count
            if frameBudget < 0 { throw AcsFormatError("limit", "Total frame budget exceeded.") }
            var frames = [Frame](); frames.reserveCapacity(count)
            for j in 0..<count {
                let layersCount = Int(try f.u16()); layerBudget -= layersCount
                if layerBudget < 0 { throw AcsFormatError("limit", "Total layer budget exceeded.") }
                var layers = [Layer](); layers.reserveCapacity(layersCount)
                for _ in 0..<layersCount { layers.append(Layer(image: try f.u32(), x: try f.i16(), y: try f.i16())) }
                let sound = try f.i16(), duration = try f.u16(), exit = try f.i16()
                let branchCount = Int(try f.u8())
                var branches = [UInt32]()
                for _ in 0..<branchCount { branches.append(try f.u32()) }
                let overlays = Int(try f.u8())
                let mouth = Array(bytes[try f.take(overlays * 14)])
                if sound < -1 { warnings.insert("Unrecognized negative sound sentinel \(sound); preserved verbatim, playback semantics unknown.") }
                if layers.contains(where: { Int($0.image) >= images.count }) || Int(sound) >= sounds.count {
                    throw AcsFormatError("asset-reference", "Animation '\(entry.name)', frame \(j): image or sound reference out of range.")
                }
                frames.append(Frame(layers: layers, sound: sound, durationTicks: duration, exitFrame: exit, branches: branches, mouthOverlayBytes: mouth))
            }
            let trailing = f.remaining
            let tail = try retain(try f.take(f.remaining))
            animations.append(Animation(name: entry.name, storedName: stored, returnType: returnType, returnName: returnName, frames: frames,
                                        uninterpretedTrailingBytes: trailing, trailingBytes: tail, sourceBlock: entry.block))
        }
        // Capture only gaps outside all known blocks, never a hidden copy of the whole file.
        var coverage = sections + [namesLoc] + entries.map { $0.block } + (images + sounds).map { $0.block }
        coverage = coverage.filter { $0.size > 0 }
        coverage = stableSorted(coverage) { $0.offset < $1.offset }
        var covered = 36
        for block in coverage {
            if Int(block.offset) > covered { try keep("file-gap", covered, Int(block.offset)) }
            covered = max(covered, Int(block.offset) + Int(block.size))
        }
        try keep("file-trailer", covered, bytes.count)
        return Character(major: major, minor: minor, id: guid, width: width, height: height, transparentIndex: transparent, style: style,
                         unknownHeader: unknown, names: names, palette: palette, states: states, animations: animations, images: images,
                         sounds: sounds, sections: sections, warnings: warnings.sorted(by: OrdinalText.less), retainedBlocks: retained)
    }

    static func assets(_ bytes: [UInt8], _ loc: Locator, _ budget: Budget) throws -> [Asset] {
        if loc.size == 0 { return [] }
        var r = try section(bytes, loc, budget)
        let count = try r.count(12)
        var result = [Asset](); result.reserveCapacity(count)
        for _ in 0..<count {
            let block = Locator(offset: try r.u32(), size: try r.u32()); try validate(bytes, block)
            result.append(Asset(block: block, checksum: try r.u32()))
        }
        return result
    }
    static func validate(_ bytes: [UInt8], _ loc: Locator) throws {
        if Int(loc.offset) > bytes.count || UInt64(loc.size) > UInt64(bytes.count) - UInt64(loc.offset) || (loc.size > 0 && loc.offset < 36) {
            throw AcsFormatError("bounds", "Invalid block \(loc.offset)+\(loc.size) in \(bytes.count) bytes.")
        }
    }
    static func section(_ bytes: [UInt8], _ loc: Locator, _ budget: Budget) throws -> Cursor {
        try validate(bytes, loc)
        return Cursor(bytes: bytes, pos: Int(loc.offset), end: Int(loc.offset) + Int(loc.size), budget: budget)
    }
}

/// A stable sort (the order of equal elements is kept, as LINQ's OrderBy does).
func stableSorted<T>(_ items: [T], by less: (T, T) -> Bool) -> [T] {
    items.enumerated().sorted { a, b in less(a.element, b.element) || (!less(b.element, a.element) && a.offset < b.offset) }.map { $0.element }
}
