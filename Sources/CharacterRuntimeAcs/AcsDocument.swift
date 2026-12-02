// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// The image and sound decoding surface shared by ACS 2.x (`AcsDocument`) and ACS 1.5 (`Acs15Document`) characters.
public protocol AcsDocumentProtocol: AnyObject, Sendable {
    var character: Character { get }
    var limits: DecodeLimits { get }
    /// Where the character came from (diagnostics only).
    var source: String { get }
    var decodePalette: [UInt32] { get }
    var decodeTransparentIndex: UInt8 { get }
    func decodeIndexedImage(_ index: UInt32) throws -> IndexedImage
    func decodeImage(_ index: UInt32) throws -> RgbaBitmap
    func readSound(_ index: Int) throws -> WaveAudio
}

/// An opened ACS 2.x file: the inspection model plus on-demand image and sound decoding. The file bytes are private and never
/// exposed or modified. Immutable and thread-safe.
public final class AcsDocument: AcsDocumentProtocol {
    let bytes: [UInt8]
    let imageBlocks: [Locator]
    let soundBlocks: [Locator]
    public let character: Character
    public let limits: DecodeLimits
    public let source: String
    public let decodePalette: [UInt32]
    public let decodeTransparentIndex: UInt8

    /// Opens an ACS 2.x file from bytes in memory. `source` only labels diagnostics.
    public init(bytes: [UInt8], source: String, limits: DecodeLimits = DecodeLimits()) throws {
        if bytes.count > AcsReader.maxFileBytes { throw AcsFormatError("limit", "File exceeds 256 MiB policy.") }
        self.bytes = bytes; self.limits = limits; self.source = source
        character = try AcsReader.read(bytes)
        imageBlocks = character.images.map { $0.block }; soundBlocks = character.sounds.map { $0.block }
        decodePalette = character.palette; decodeTransparentIndex = character.transparentIndex
        if character.images.count > limits.maxImages { throw AcsFormatError("image-limit", "Image count exceeds decode policy.") }
        try ImageDecoding.checkDimensions(Int(character.width), Int(character.height), limits)
    }
    /// Opens an ACS 2.x file (memory-mapped read; the bytes are copied once).
    public convenience init(contentsOf url: URL, limits: DecodeLimits = DecodeLimits()) throws {
        try self.init(bytes: try CharacterFiles.readBounded(url), source: url.path, limits: limits)
    }

    func record(_ block: Locator) -> ArraySlice<UInt8> { bytes[Int(block.offset)..<(Int(block.offset) + Int(block.size))] }

    public func readSound(_ index: Int) throws -> WaveAudio {
        guard index >= 0 && index < soundBlocks.count else { throw InvalidArgumentError("Sound index \(index) is out of range.") }
        return try WaveAudio.read(Array(record(soundBlocks[index])))
    }

    /// Decodes image `index` to its palette indices (bottom-up, padded rows), with the same checks as `decodeImage`.
    public func decodeIndexedImage(_ index: UInt32) throws -> IndexedImage {
        guard Int(index) < imageBlocks.count else { throw AcsFormatError("image-index", "Missing image reference.") }
        let (padded, width, height) = try Self.parseImageRecord(record(imageBlocks[Int(index)]), limits)
        try ImageDecoding.validateIndexed(padded[...], width: width, height: height, palette: decodePalette, transparent: decodeTransparentIndex, limits: limits)
        return try IndexedImage(width: width, height: height, padded: padded)
    }
    /// Decodes image `index` to straight-alpha RGBA with color-key transparency.
    public func decodeImage(_ index: UInt32) throws -> RgbaBitmap {
        guard Int(index) < imageBlocks.count else { throw AcsFormatError("image-index", "Missing image reference.") }
        let (padded, width, height) = try Self.parseImageRecord(record(imageBlocks[Int(index)]), limits)
        return try ImageDecoding.expand(padded, width: width, height: height, palette: decodePalette, transparent: decodeTransparentIndex, limits: limits)
    }

    static func parseImageRecord(_ record: ArraySlice<UInt8>, _ limits: DecodeLimits) throws -> ([UInt8], Int, Int) {
        guard let header = ImageRecordFormat.readHeader(record) else { throw AcsFormatError("image-bounds", "Image header is truncated.") }
        let width = Int(header.width), height = Int(header.height)
        if header.flag != 1 { throw AcsFormatError("unsupported-image", "Unsupported/empty image flag \(header.flag).") }
        try ImageDecoding.checkDimensions(width, height, limits)
        let expected = header.paddedLength
        if expected > ImageCompression.maxDecodedBytes { throw AcsFormatError("image-limit", "Indexed output exceeds decompressor policy.") }
        if !ImageRecordFormat.payloadFits(record, header) { throw AcsFormatError("image-bounds", "Image payload exceeds its declared asset block.") }
        let start = record.startIndex + ImageRecordFormat.headerLength
        let payload = record[start..<(start + Int(header.dataLength))]
        if header.compression == 0 && payload.count != expected { throw AcsFormatError("image-length", "Uncompressed scanlines do not match padded dimensions.") }
        guard let indices = try ImageRecordFormat.expandIndices(payload, compression: header.compression, paddedLength: expected) else {
            throw AcsFormatError("unsupported-image", "Unknown compression flag \(header.compression).")
        }
        let tail = record[(start + Int(header.dataLength))...]
        if !tail.isEmpty {
            // Observed auxiliary region: compressed size, decoded size, region stream. Not applied.
            let t = Array(tail)
            if t.count < 8 || Int(LE.u32(t, 0)) > t.count - 8 { throw AcsFormatError("unsupported-region", "Unrecognized auxiliary region envelope.") }
        }
        return (indices, width, height)
    }
}

/// Reading of character files with the 256 MiB file policy.
public enum CharacterFiles {
    public static func readBounded(_ url: URL) throws -> [UInt8] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attributes?[.size] as? NSNumber, size.intValue > AcsReader.maxFileBytes { throw AcsFormatError("limit", "File exceeds 256 MiB policy.") }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.count > AcsReader.maxFileBytes { throw AcsFormatError("limit", "File exceeds 256 MiB policy.") }
        return [UInt8](data)
    }
}
