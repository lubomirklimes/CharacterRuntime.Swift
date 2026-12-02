// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// Where a runtime image index of an ACS 1.5 character comes from.
public struct Acs15ImageOrigin: Hashable, Sendable {
    public let legacyAnimation: Int
    public let isMouth: Bool
    public let pixelOffset, pixelLength, width, height, regionLength: Int
}
/// Where a runtime sound index of an ACS 1.5 character comes from.
public struct Acs15SoundOrigin: Hashable, Sendable { public let legacyAnimation, dataOffset, length: Int }

/// The conventions that map ACS 1.5 content to the ACS 2.x-shaped record model (CharacterRuntime conventions, not verified
/// Microsoft Agent behavior).
public enum Acs15Conversion {
    public static let defaultLanguage: UInt16 = 0x0409
    public static let exitFrame: Int16 = -1
    /// Return type: 0 (named return) when the list entry names a return animation, otherwise 2 (none).
    public static func returnType(_ entry: Acs15AnimationEntry) -> UInt8 { entry.returnName.isEmpty ? 2 : 0 }
    /// The ACS 2.1 TTS block of a legacy TTS block (no voice part).
    public static func ttsBlock(_ tts: Acs15Tts) -> [UInt8] {
        CharacterMetadataCodec.write(TtsMetadata(engine: tts.engine, mode: tts.mode, speed: tts.speed, pitch: tts.pitch, voice: nil))
    }
    /// The ACS 2.1 balloon block of a legacy balloon block (a 3-byte tail is extended with one zero byte).
    public static func balloonBlock(_ b: Acs15Balloon) -> [UInt8] {
        var tail = [UInt8](repeating: 0, count: 4)
        for i in 0..<min(4, b.tail.count) { tail[i] = b.tail[i] }
        return CharacterMetadataCodec.write(BalloonMetadata(lines: b.lines, charsPerLine: b.charactersPerLine, foreColor: b.foreground, backColor: b.background,
                                                            borderColor: b.border, fontName: b.fontName, fontHeight: b.fontHeight, fontWeight: b.fontWeight,
                                                            unknownWord1: LE.u16(tail, 0), unknownWord2: LE.u16(tail, 2)))
    }
    /// An ACS 2.x 14-byte mouth record: shape, Replace 0, image index, position, anchor (0, 0).
    public static func mouthRecord(_ mouth: Acs15Mouth, image: UInt16) -> [UInt8] {
        MouthOverlayRecord(type: mouth.shape, replaceFlag: 0, imageIndex: UInt32(image), x: mouth.x, y: mouth.y, unknownX: 0, unknownY: 0).bytes
    }
}

/// Byte budget of the decoded-stream cache of one `Acs15Document`.
public struct Acs15StreamBudget: Sendable {
    public var decodedStreamBytes = 8 * 1024 * 1024
    public init() {}
}

/// An ACS 1.5 character opened for direct playback: the raw legacy model and an ACS 2.x-shaped inspection model, with images and sounds
/// decoded on demand from a byte-bounded LRU of decoded streams. Damaged animations are reported in `unavailable` and are not part of
/// `character`. Thread-safe: the stream cache is guarded by a lock.
public final class Acs15Document: AcsDocumentProtocol, @unchecked Sendable {
    // @unchecked: the mutable stream cache is only touched while holding `gate`; everything else is immutable.
    public let file: Acs15File
    public let character: Character
    public let limits: DecodeLimits
    public let source: String
    public let decodePalette: [UInt32]
    public let decodeTransparentIndex: UInt8
    public let budget: Acs15StreamBudget
    /// Layout of each legacy animation (nil for an unavailable one).
    public let layouts: [Acs15AnimationLayout?]
    public let unavailable: [Acs15AnimationError]
    public let imageOrigins: [Acs15ImageOrigin]
    public let soundOrigins: [Acs15SoundOrigin]
    /// Observations (checksum discrepancies, empty mouth records, unlisted streams, missing references).
    public let findings: [String]

    let gate = NSLock()
    var cache: [Int: [UInt8]] = [:]
    var lru: [Int] = []          // most recently used first
    var cachedBytes = 0
    public private(set) var decompressions = 0

    public init(bytes: [UInt8], source: String, limits: DecodeLimits = DecodeLimits(), budget: Acs15StreamBudget = Acs15StreamBudget()) throws {
        self.source = source; self.limits = limits; self.budget = budget
        file = try Acs15Reader.open(bytes)
        let h = file.header
        if Int(h.width) > limits.maxDimension || Int(h.height) > limits.maxDimension || Int(h.width) * Int(h.height) * 4 > limits.maxBitmapBytes {
            throw AcsFormatError("image-limit", "Dimensions \(h.width)x\(h.height) exceed decode policy or are empty.")
        }
        decodePalette = h.palette; decodeTransparentIndex = h.transparentIndex
        var layouts = [Acs15AnimationLayout?](repeating: nil, count: h.animations.count)
        var unavailable = [Acs15AnimationError](), findings = [String]()
        var imageList = [Acs15ImageOrigin](), soundList = [Acs15SoundOrigin](), animations = [Animation]()
        var emptyMouths = 0
        for (a, entry) in h.animations.enumerated() {
            let layout: Acs15AnimationLayout
            switch Acs15Reader.loadAnimation(file, a) {
            case .failure(let error): unavailable.append(error); continue
            case .success(let content): layout = content.layout
            }
            layouts[a] = layout
            if layout.checksumMismatch { findings.append("Animation '\(entry.name)': stream checksum differs from the char.acf value.") }
            let imageBase = imageList.count, soundBase = soundList.count
            for im in layout.images {
                imageList.append(Acs15ImageOrigin(legacyAnimation: a, isMouth: false, pixelOffset: im.pixelOffset, pixelLength: im.pixelLength,
                                                  width: Int(h.width), height: Int(h.height), regionLength: im.regionLength))
            }
            for so in layout.sounds { soundList.append(Acs15SoundOrigin(legacyAnimation: a, dataOffset: so.dataOffset, length: so.length)) }
            var frames = [Frame]()
            for (f, fr) in layout.frames.enumerated() {
                if fr.word6 != 0 || fr.word8 != 0 { findings.append("Animation '\(entry.name)' frame \(f): unknown frame words are \(fr.word6), \(fr.word8).") }
                var mouths = [UInt8]()
                for mo in fr.mouths {
                    if mo.isEmpty { emptyMouths += 1; continue }
                    let global = imageList.count
                    if global > Int(UInt16.max) { throw AcsFormatError("limit", "More than 65,536 images cannot be referenced by mouth records.") }
                    imageList.append(Acs15ImageOrigin(legacyAnimation: a, isMouth: true, pixelOffset: mo.pixelOffset, pixelLength: Int(mo.pixelLength),
                                                      width: Int(mo.width), height: Int(mo.height), regionLength: 0))
                    mouths.append(contentsOf: Acs15Conversion.mouthRecord(mo, image: UInt16(global)))
                }
                let layers = fr.image == Acs15Frame.noImage ? [] : [Layer(image: UInt32(imageBase + Int(fr.image)), x: 0, y: 0)]
                let sound: Int16 = fr.sound < 0 ? fr.sound : Int16(soundBase + Int(fr.sound))
                frames.append(Frame(layers: layers, sound: sound, durationTicks: fr.duration, exitFrame: Acs15Conversion.exitFrame, branches: fr.branches,
                                    mouthOverlayBytes: mouths))
            }
            animations.append(Animation(name: entry.name, storedName: entry.name, returnType: Acs15Conversion.returnType(entry), returnName: entry.returnName,
                                        frames: frames, uninterpretedTrailingBytes: 0))
        }
        if imageList.count > limits.maxImages { throw AcsFormatError("image-limit", "Image count exceeds decode policy.") }
        if emptyMouths > 0 { findings.append("\(emptyMouths) empty mouth record(s) (size 0) are not converted.") }
        for s in file.unlistedStreams { findings.append("Stream '\(s)' is not named by the animation list (ignored).") }
        self.layouts = layouts; self.unavailable = unavailable; self.findings = findings
        imageOrigins = imageList; soundOrigins = soundList
        var retained = [RetainedBlock]()
        if let tts = h.tts { retained.append(RetainedBlock(kind: "tts", offset: 0, bytes: Acs15Conversion.ttsBlock(tts))) }
        if let balloon = h.balloon { retained.append(RetainedBlock(kind: "balloon", offset: 0, bytes: Acs15Conversion.balloonBlock(balloon))) }
        let empty = Asset(block: Locator(offset: 0, size: 0), checksum: 0)
        character = Character(major: h.version.major, minor: h.version.minor, id: h.id, width: h.width, height: h.height, transparentIndex: h.transparentIndex,
                              style: h.style, unknownHeader: 0,
                              names: [LocalizedName(language: Acs15Conversion.defaultLanguage, name: h.name, description: h.description, extraDescription: h.extraDescription)],
                              palette: h.palette, states: h.states.map { CharacterState(name: $0.name, animations: $0.animations) }, animations: animations,
                              images: [Asset](repeating: empty, count: imageList.count), sounds: [Asset](repeating: empty, count: soundList.count),
                              sections: [], warnings: [], retainedBlocks: retained)
    }

    /// The decoded payload of a legacy animation stream (from the bounded cache, expanded again when evicted).
    public func decodedStream(_ legacyAnimation: Int) throws -> [UInt8] {
        guard legacyAnimation >= 0 && legacyAnimation < layouts.count, layouts[legacyAnimation] != nil else {
            throw AcsFormatError("animation-index", "Missing or unavailable legacy animation.")
        }
        gate.lock()
        if let data = cache[legacyAnimation] {
            lru.removeAll { $0 == legacyAnimation }; lru.insert(legacyAnimation, at: 0)
            gate.unlock(); return data
        }
        gate.unlock()
        let data: [UInt8]
        switch Acs15Reader.loadAnimation(file, legacyAnimation) {
        case .success(let content): data = content.decoded
        case .failure(let e): throw AcsFormatError("legacy-" + e.category, "Animation '\(e.name)' (\(e.streamName)): \(e.message)")
        }
        gate.lock(); defer { gate.unlock() }
        if cache[legacyAnimation] == nil {
            decompressions += 1; cache[legacyAnimation] = data; cachedBytes += data.count; lru.insert(legacyAnimation, at: 0)
            // Evict least recently used streams beyond the budget (the stream just used stays, even when it alone exceeds it).
            while cachedBytes > budget.decodedStreamBytes, let last = lru.last, last != legacyAnimation {
                lru.removeLast(); cachedBytes -= cache.removeValue(forKey: last)?.count ?? 0
            }
        }
        return data
    }

    /// Drops every cached decoded stream.
    public func clearStreamCache() { gate.lock(); cache.removeAll(); lru.removeAll(); cachedBytes = 0; gate.unlock() }

    public func decodeIndexedImage(_ index: UInt32) throws -> IndexedImage {
        guard Int(index) < imageOrigins.count else { throw AcsFormatError("image-index", "Missing image reference.") }
        let o = imageOrigins[Int(index)]
        if o.width < 1 || o.height < 1 || o.width > limits.maxDimension || o.height > limits.maxDimension || o.width * o.height * 4 > limits.maxBitmapBytes {
            throw AcsFormatError("image-limit", "Dimensions \(o.width)x\(o.height) exceed decode policy or are empty.")
        }
        let data = try decodedStream(o.legacyAnimation)[o.pixelOffset..<(o.pixelOffset + o.pixelLength)]
        try ImageDecoding.validateIndexed(data, width: o.width, height: o.height, palette: decodePalette, transparent: decodeTransparentIndex, limits: limits)
        return try IndexedImage(width: o.width, height: o.height, padded: Array(data))
    }
    public func decodeImage(_ index: UInt32) throws -> RgbaBitmap {
        let image = try decodeIndexedImage(index)
        return try ImageDecoding.expand(image.indices, width: image.width, height: image.height, palette: decodePalette, transparent: decodeTransparentIndex, limits: limits)
    }
    /// The original sound bytes (byte-exact).
    public func readSoundBytes(_ index: Int) throws -> [UInt8] {
        guard index >= 0 && index < soundOrigins.count else { throw InvalidArgumentError("Sound index \(index) is out of range.") }
        let o = soundOrigins[index]
        return Array(try decodedStream(o.legacyAnimation)[o.dataOffset..<(o.dataOffset + o.length)])
    }
    public func readSound(_ index: Int) throws -> WaveAudio { try WaveAudio.read(try readSoundBytes(index)) }
}
