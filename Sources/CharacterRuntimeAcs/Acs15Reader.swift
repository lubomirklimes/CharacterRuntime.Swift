// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): read-only ACS 1.5 support (decoded versions 1.30 and 1.31,
// conformance/specifications/ACS15.md).

public struct Acs15Version: Hashable, Sendable, CustomStringConvertible {
    public let word: UInt32
    public var major: UInt16 { UInt16(truncatingIfNeeded: word >> 16) }
    public var minor: UInt16 { UInt16(truncatingIfNeeded: word) }
    public var description: String { "\(major).\(minor)" }
}

public struct Acs15Tts: Hashable, Sendable { public let engine, mode: AcsGuid; public let speed: Int32; public let pitch: Int16 }
public struct Acs15Balloon: Hashable, Sendable {
    public let lines, charactersPerLine: UInt8
    public let foreground, background, border: UInt32
    public let fontName: String
    public let fontHeight: Int32
    public let fontWeight: UInt16
    /// The version-dependent tail (4 bytes in 1.31, 3 bytes in 1.30), kept verbatim.
    public let tail: [UInt8]
}
public struct Acs15AnimationEntry: Hashable, Sendable { public let name, streamName, returnName: String; public let checksum: UInt32 }
public struct Acs15State: Hashable, Sendable { public let name: String; public let animations: [String] }
public struct Acs15Envelope: Hashable, Sendable {
    public let streamLength: Int; public let versionWord, checksum: UInt32; public let flag: UInt8; public let decodedSize, encodedSize: UInt32
}
public struct Acs15Header: Sendable {
    public let version: Acs15Version
    public let animations: [Acs15AnimationEntry]
    public let id: AcsGuid
    public let name, description, extraDescription: String
    public let width, height: UInt16
    public let transparentIndex: UInt8
    public let style: UInt32
    public let tts: Acs15Tts?
    public let balloon: Acs15Balloon?
    public let palette: [UInt32]
    public let states: [Acs15State]
}
public struct Acs15Sound: Hashable, Sendable { public let dataOffset, length: Int }
public struct Acs15Image: Hashable, Sendable { public let pixelOffset, pixelLength: Int; public let flag: UInt8; public let regionOffset, regionLength: Int }
public struct Acs15Mouth: Hashable, Sendable {
    public let shape: UInt8; public let pixelLength: UInt32; public let flag: UInt8; public let x, y, width, height: Int16; public let pixelOffset: Int
    public var isEmpty: Bool { pixelLength == 0 }
}
public struct Acs15Frame: Hashable, Sendable {
    public static let noImage: UInt16 = 0xFFFF
    public let image: UInt16; public let sound: Int16; public let duration, word6, word8: UInt16; public let branches: [UInt32]; public let mouths: [Acs15Mouth]
}
public struct Acs15AnimationLayout: Sendable {
    public let name, streamName: String
    public let envelope: Acs15Envelope
    public let decodedSize: Int
    public let sounds: [Acs15Sound]
    public let images: [Acs15Image]
    public let frames: [Acs15Frame]
    public var checksumMismatch = false
}
/// Why an animation stream cannot be loaded. `category`: missing-stream, envelope, compression or structure.
public struct Acs15AnimationError: Error, Hashable, Sendable { public let name, streamName, category, kind, message: String }

/// An opened ACS 1.5 compound file: the container and the raw header.
public final class Acs15File: Sendable {
    public let container: CompoundFile
    public let header: Acs15Header
    /// Root streams that are neither char.acf nor named by the animation list.
    public let unlistedStreams: [String]
    init(container: CompoundFile, header: Acs15Header, unlisted: [String]) { self.container = container; self.header = header; unlistedStreams = unlisted }
}

/// Read-only reader of ACS 1.5 characters: compound-file container, stream envelopes, LZ expansion and a strict field parser that
/// requires every decoded stream to be consumed exactly. Damaged animation streams are isolated and reported.
public enum Acs15Reader {
    public static let headerSignature: UInt32 = 0xABCD_ABC1
    public static let headerStream = "char.acf"
    static let maxString = 65536

    public static func isCandidate(_ bytes: [UInt8]) -> Bool { CompoundFile.hasSignature(bytes) }

    /// Opens and validates the container and the header.
    public static func open(_ bytes: [UInt8], limits: CompoundFileLimits = CompoundFileLimits()) throws -> Acs15File {
        if bytes.count > AcsReader.maxFileBytes { throw AcsFormatError("limit", "File exceeds 256 MiB policy.") }
        if !CompoundFile.hasSignature(bytes) { throw AcsFormatError("signature", "Not a compound file (ACS 1.5 characters are MS-CFB files).") }
        let container = try CompoundFile(bytes, limits: limits)
        guard let header = container.find(headerStream) else { throw AcsFormatError("unsupported-format", "Compound file has no char.acf stream; it is not an ACS 1.5 character.") }
        let raw = try container.read(header)
        if raw.count < 12 || LE.u32(raw, 0) != headerSignature { throw AcsFormatError("unsupported-format", "char.acf does not start with the ACS 1.5 signature C1 AB CD AB.") }
        let decoded = LE.u32(raw, 4), encoded = LE.u32(raw, 8)
        if UInt64(encoded) + 12 != UInt64(raw.count) { throw AcsFormatError("legacy-envelope", "char.acf encoded size \(encoded) does not match its stream (\(raw.count) bytes).") }
        if decoded > UInt32(ImageCompression.maxDecodedBytes) { throw AcsFormatError("limit", "char.acf decoded size exceeds the decompressor policy.") }
        let data: [UInt8]
        do { data = try ImageCompression.decode(Array(raw[12...]), targetSize: Int(decoded)) }
        catch let e as AcsFormatError { throw AcsFormatError("legacy-compression", "char.acf: " + e.message) }
        let parsed: Acs15Header
        do { parsed = try parseHeader(data) }
        catch let e as ParseError { throw AcsFormatError(e.code, "char.acf: " + e.message) }
        let listed = Set(parsed.animations.map { OrdinalText.foldKey($0.streamName) })
        let headerKey = OrdinalText.foldKey(headerStream)
        let unlisted = container.streams.map { $0.name }.filter { OrdinalText.foldKey($0) != headerKey && !listed.contains(OrdinalText.foldKey($0)) }
        return Acs15File(container: container, header: parsed, unlisted: unlisted)
    }

    /// Loads one animation stream; damage is returned as an error.
    public static func loadAnimation(_ file: Acs15File, _ index: Int) -> Result<(layout: Acs15AnimationLayout, decoded: [UInt8]), Acs15AnimationError> {
        let entry = file.header.animations[index]
        func fail(_ category: String, _ kind: String, _ message: String) -> Result<(layout: Acs15AnimationLayout, decoded: [UInt8]), Acs15AnimationError> {
            .failure(Acs15AnimationError(name: entry.name, streamName: entry.streamName, category: category, kind: kind, message: message))
        }
        guard let stream = file.container.find(entry.streamName) else { return fail("missing-stream", "missing-stream", "Stream '\(entry.streamName)' does not exist.") }
        guard let raw = try? file.container.read(stream) else { return fail("missing-stream", "missing-stream", "Stream '\(entry.streamName)' cannot be read.") }
        if raw.count < 17 { return fail("envelope", "truncated-envelope", "Animation stream is shorter than its 17-byte envelope.") }
        let envelope = Acs15Envelope(streamLength: raw.count, versionWord: LE.u32(raw, 0), checksum: LE.u32(raw, 4), flag: raw[8],
                                     decodedSize: LE.u32(raw, 9), encodedSize: LE.u32(raw, 13))
        if envelope.versionWord != file.header.version.word { return fail("envelope", "version-mismatch", "Stream version word differs from char.acf.") }
        if envelope.flag != 1 { return fail("envelope", "unsupported-flag", "Stream flag byte \(envelope.flag) is not the only observed value 1.") }
        if UInt64(envelope.encodedSize) + 17 != UInt64(raw.count) { return fail("envelope", "encoded-size", "Encoded size \(envelope.encodedSize) does not match the stream (\(raw.count) bytes).") }
        if envelope.decodedSize > UInt32(ImageCompression.maxDecodedBytes) { return fail("envelope", "decoded-size", "Decoded size exceeds the decompressor policy.") }
        let data: [UInt8]
        do { data = try ImageCompression.decode(Array(raw[17...]), targetSize: Int(envelope.decodedSize)) }
        catch let e as AcsFormatError {
            let kind = e.message.hasPrefix("Invalid back-reference") ? "invalid-back-reference" : e.message.hasPrefix("End marker") ? "early-end-marker"
                : e.message.hasPrefix("Truncated") ? "truncated-bitstream" : "invalid-bitstream"
            return fail("compression", kind, e.message)
        } catch { return fail("compression", "invalid-bitstream", "\(error)") }
        do {
            var layout = try parseAnimation(data, entry, envelope, Int(file.header.width), Int(file.header.height))
            layout.checksumMismatch = envelope.checksum != entry.checksum
            return .success((layout, data))
        } catch let e as ParseError { return fail("structure", "malformed-content", e.message) }
        catch { return fail("structure", "malformed-content", "\(error)") }
    }

    struct ParseError: Error { let code: String; let message: String }

    struct Cursor {
        let bytes: [UInt8]
        var pos = 0
        var position: Int { pos }
        var remaining: Int { bytes.count - pos }
        mutating func take(_ count: Int, _ what: String) throws -> Int {
            if count < 0 || count > remaining { throw ParseError(code: "legacy-structure", message: "Truncated \(what) at \(pos) (need \(count), have \(remaining)).") }
            defer { pos += count }
            return pos
        }
        mutating func u8(_ w: String) throws -> UInt8 { bytes[try take(1, w)] }
        mutating func u16(_ w: String) throws -> UInt16 { LE.u16(bytes, try take(2, w)) }
        mutating func i16(_ w: String) throws -> Int16 { LE.i16(bytes, try take(2, w)) }
        mutating func u32(_ w: String) throws -> UInt32 { LE.u32(bytes, try take(4, w)) }
        mutating func i32(_ w: String) throws -> Int32 { LE.i32(bytes, try take(4, w)) }
        mutating func guid(_ w: String) throws -> AcsGuid { let at = try take(16, w); return AcsGuid(bytes: Array(bytes[at..<(at + 16)])) }
        mutating func length(_ what: String) throws -> Int {
            let at = pos; let n = try u32(what)
            if Int(n) > remaining { throw ParseError(code: "legacy-structure", message: "\(what) \(n) at \(at) exceeds the \(remaining) remaining bytes.") }
            return Int(n)
        }
        /// ACS 1.5 strings: u32 unit count and the units, without terminator.
        mutating func string(_ what: String) throws -> String {
            let at = pos; let n = try u32(what + " length")
            if n == 0 { return "" }
            if n > UInt32(Acs15Reader.maxString) { throw ParseError(code: "legacy-structure", message: "\(what) at \(at) declares \(n) UTF-16 units.") }
            let start = try take(Int(n) * 2, what)
            guard let s = UTF16Text.decode(bytes, start, units: Int(n)) else { throw ParseError(code: "unsupported-string", message: "\(what) at \(at) contains unpaired UTF-16 code units.") }
            return s
        }
    }

    static func parseHeader(_ d: [UInt8]) throws -> Acs15Header {
        var r = Cursor(bytes: d)
        let version = Acs15Version(word: try r.u32("version"))
        if version.major != 1 || (version.minor != 30 && version.minor != 31) {
            throw ParseError(code: "legacy-version", message: "Decoded version \(version) is not a supported ACS 1.5 version (1.30, 1.31).")
        }
        let count = Int(try r.u16("animation count"))
        var animations = [Acs15AnimationEntry]()
        var names = Set<[UInt16]>()
        for i in 0..<count {
            let entry = Acs15AnimationEntry(name: try r.string("animation name"), streamName: try r.string("stream name"), returnName: try r.string("return name"),
                                            checksum: try r.u32("checksum"))
            if entry.name.isEmpty { throw ParseError(code: "legacy-structure", message: "Animation \(i) has an empty name.") }
            if !names.insert(OrdinalText.foldKey(entry.name)).inserted { throw ParseError(code: "legacy-structure", message: "Duplicate animation name '\(entry.name)'.") }
            animations.append(entry)
        }
        let id = try r.guid("GUID")
        let name = try r.string("name"), description = try r.string("description"), extra = try r.string("extra description")
        let width = try r.u16("width"), height = try r.u16("height")
        if width == 0 || width > 2048 || height == 0 || height > 2048 { throw ParseError(code: "legacy-structure", message: "Character frame \(width)x\(height) is outside 1..2048.") }
        let transparent = try r.u8("transparent index")
        let style = try r.u32("style")
        var tts: Acs15Tts?, balloon: Acs15Balloon?
        if style & 0x20 != 0 { tts = Acs15Tts(engine: try r.guid("TTS engine"), mode: try r.guid("TTS mode"), speed: try r.i32("TTS speed"), pitch: try r.i16("TTS pitch")) }
        if style & 0x200 != 0 {
            let lines = try r.u8("balloon lines"), perLine = try r.u8("balloon characters per line")
            let fore = try r.u32("balloon foreground"), back = try r.u32("balloon background"), border = try r.u32("balloon border")
            let font = try r.string("balloon font"); let fontHeight = try r.i32("balloon font height"); let weight = try r.u16("balloon font weight")
            let n = version.minor >= 31 ? 4 : 3
            let at = try r.take(n, "balloon tail")
            balloon = Acs15Balloon(lines: lines, charactersPerLine: perLine, foreground: fore, background: back, border: border, fontName: font,
                                   fontHeight: fontHeight, fontWeight: weight, tail: Array(d[at..<(at + n)]))
        }
        let paletteCount = try r.u32("palette count")
        if paletteCount == 0 || paletteCount > 256 { throw ParseError(code: "legacy-structure", message: "Palette count \(paletteCount) is outside 1..256.") }
        var palette = [UInt32]()
        for _ in 0..<Int(paletteCount) { palette.append(try r.u32("palette entry")) }
        let stateCount = Int(try r.u16("state count"))
        var states = [Acs15State]()
        var stateNames = Set<[UInt16]>()
        for _ in 0..<stateCount {
            let state = try r.string("state name"); let members = Int(try r.u16("state member count"))
            var list = [String]()
            for _ in 0..<members { list.append(try r.string("state member")) }
            if !stateNames.insert(Array(state.utf16)).inserted { throw ParseError(code: "legacy-structure", message: "Duplicate state name '\(state)'.") }
            states.append(Acs15State(name: state, animations: list))
        }
        if r.remaining != 0 { throw ParseError(code: "legacy-structure", message: "\(r.remaining) trailing bytes after the states (exact consumption required).") }
        return Acs15Header(version: version, animations: animations, id: id, name: name, description: description, extraDescription: extra, width: width,
                           height: height, transparentIndex: transparent, style: style, tts: tts, balloon: balloon, palette: palette, states: states)
    }

    static func parseAnimation(_ d: [UInt8], _ entry: Acs15AnimationEntry, _ envelope: Acs15Envelope, _ width: Int, _ height: Int) throws -> Acs15AnimationLayout {
        var r = Cursor(bytes: d)
        let stride = (width + 3) & ~3, framePixels = stride * height
        let soundCount = Int(try r.u16("sound count"))
        var sounds = [Acs15Sound]()
        for _ in 0..<soundCount {
            let length = try r.length("sound size")
            sounds.append(Acs15Sound(dataOffset: r.position, length: length)); _ = try r.take(length, "sound data")
        }
        let imageCount = Int(try r.u16("image count"))
        var images = [Acs15Image]()
        for i in 0..<imageCount {
            let at = r.position; let length = try r.length("image size")
            if length != framePixels { throw ParseError(code: "legacy-structure", message: "Image \(i) at \(at) declares \(length) pixel bytes; a \(width)x\(height) frame needs \(framePixels).") }
            let flag = try r.u8("image flag")
            if flag != 0 { throw ParseError(code: "legacy-structure", message: "Image \(i) at \(at) has flag \(flag); only 0 is supported.") }
            let pixels = r.position; _ = try r.take(length, "image pixels")
            let regionLength = try r.length("region size"); let region = r.position; _ = try r.take(regionLength, "region")
            images.append(Acs15Image(pixelOffset: pixels, pixelLength: length, flag: flag, regionOffset: region, regionLength: regionLength))
        }
        let frameCount = Int(try r.u16("frame count"))
        var frames = [Acs15Frame]()
        for i in 0..<frameCount {
            let at = r.position
            let image = try r.u16("frame image"), sound = try r.i16("frame sound"), duration = try r.u16("frame duration")
            let w6 = try r.u16("frame word +6"), w8 = try r.u16("frame word +8")
            if image != Acs15Frame.noImage && Int(image) >= imageCount { throw ParseError(code: "legacy-structure", message: "Frame \(i) at \(at) references image \(image) of \(imageCount).") }
            if sound < -1 || Int(sound) >= soundCount { throw ParseError(code: "legacy-structure", message: "Frame \(i) at \(at) references sound \(sound) of \(soundCount).") }
            let branchCount = Int(try r.u8("branch count")); var branches = [UInt32]()
            for _ in 0..<branchCount { branches.append(try r.u32("branch")) }
            let overlayCount = Int(try r.u8("mouth overlay count")); var mouths = [Acs15Mouth]()
            for m in 0..<overlayCount {
                let mAt = r.position; let shape = try r.u8("mouth shape"); let size = try r.u32("mouth size")
                if size == 0 { mouths.append(Acs15Mouth(shape: shape, pixelLength: 0, flag: 0, x: 0, y: 0, width: 0, height: 0, pixelOffset: 0)); continue }
                let flag = try r.u8("mouth flag"); let x = try r.i16("mouth x"), y = try r.i16("mouth y"), w = try r.i16("mouth width"), h = try r.i16("mouth height")
                if w < 1 || h < 1 || Int(size) != ((Int(w) + 3) & ~3) * Int(h) {
                    throw ParseError(code: "legacy-structure", message: "Frame \(i) mouth \(m) at \(mAt): \(size) bytes do not match a \(w)x\(h) bitmap.")
                }
                let pixels = r.position; _ = try r.take(Int(size), "mouth pixels")
                mouths.append(Acs15Mouth(shape: shape, pixelLength: size, flag: flag, x: x, y: y, width: w, height: h, pixelOffset: pixels))
            }
            frames.append(Acs15Frame(image: image, sound: sound, duration: duration, word6: w6, word8: w8, branches: branches, mouths: mouths))
        }
        if r.remaining != 0 { throw ParseError(code: "legacy-structure", message: "\(r.remaining) trailing bytes after the frames (exact consumption required).") }
        return Acs15AnimationLayout(name: entry.name, streamName: entry.streamName, envelope: envelope, decodedSize: d.count, sounds: sounds, images: images, frames: frames)
    }
}
