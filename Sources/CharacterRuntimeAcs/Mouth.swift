// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The seven ACS mouth overlay shapes, in record type order (type byte 0…6).
public enum MouthShape: Int, CaseIterable, Sendable {
    case closed = 0, wide1, wide2, wide3, wide4, medium, narrow
}

/// One 14-byte mouth overlay record (conformance/specifications/ACS.md §5).
public struct MouthOverlayRecord: Hashable, Sendable {
    public let type: UInt8
    public let replaceFlag: UInt8
    /// Bytes +2…+5: one little-endian 32-bit image index.
    public let imageIndex: UInt32
    public let x: Int16
    public let y: Int16
    public let unknownX: Int16
    public let unknownY: Int16
    public init(type: UInt8, replaceFlag: UInt8, imageIndex: UInt32, x: Int16, y: Int16, unknownX: Int16, unknownY: Int16) {
        self.type = type; self.replaceFlag = replaceFlag; self.imageIndex = imageIndex; self.x = x; self.y = y; self.unknownX = unknownX; self.unknownY = unknownY
    }
    /// The low 16 bits of the image index.
    public var image: UInt16 { UInt16(truncatingIfNeeded: imageIndex) }

    /// Reads the records of a frame.
    public static func read(_ bytes: [UInt8]) throws -> [MouthOverlayRecord] {
        if bytes.count % 14 != 0 || bytes.count > 255 * 14 { throw AcsFormatError("mouth-record", "Invalid mouth record length.") }
        var records = [MouthOverlayRecord]()
        var i = 0
        while i < bytes.count {
            records.append(MouthOverlayRecord(type: bytes[i], replaceFlag: bytes[i + 1], imageIndex: LE.u32(bytes, i + 2), x: LE.i16(bytes, i + 6),
                                              y: LE.i16(bytes, i + 8), unknownX: LE.i16(bytes, i + 10), unknownY: LE.i16(bytes, i + 12)))
            i += 14
        }
        return records
    }
    /// The 14-byte form of the record.
    public var bytes: [UInt8] {
        var w = ByteWriter(); w.u8(type); w.u8(replaceFlag); w.u32(imageIndex); w.i16(x); w.i16(y); w.i16(unknownX); w.i16(unknownY)
        return w.bytes
    }
}

/// The facts of the mouth rule for one shape on one frame.
public struct MouthShapeCheck: Sendable {
    public let shapeDefined: Bool
    public let hasLayers: Bool
    public let recordCount: Int
    public let matches: Int
    public let record: MouthOverlayRecord?
    public let imageCount: Int
    public var tooManyRecords: Bool { recordCount > MouthEligibility.maxRecords }
    public var imageOutOfRange: Bool { matches == 1 && !MouthEligibility.isImageInRange(record!, imageCount) }
    public var reservedFlags: Bool { matches == 1 && !MouthEligibility.isRenderable(record!, imageCount) }
    /// The rule: the shape can be drawn on this frame.
    public var canDraw: Bool { shapeDefined && hasLayers && !tooManyRecords && matches == 1 && !reservedFlags }
    /// The refusal code of the rule in its normative order (Conformance.md §7), or nil when the shape is drawn.
    public var refusal: String? {
        if !shapeDefined { return "mouth-shape" }
        if !hasLayers { return "mouth-no-layers" }
        if tooManyRecords { return "mouth-too-many-records" }
        if matches == 0 { return "mouth-shape-missing" }
        if matches > 1 { return "mouth-shape-duplicate" }
        if imageOutOfRange { return MouthEligibility.imageOutOfRangeCode }
        if reservedFlags { return "mouth-replace-flag" }
        return nil
    }
}

/// Which mouth overlay records the renderer can show (one definition used by every mouth path).
public enum MouthEligibility {
    public static let maxRecords = 7
    public static let imageOutOfRangeCode = "mouth-image-out-of-range"
    public static let sixteenBitImageRange = 0x10000
    public static func isRenderable(_ record: MouthOverlayRecord, _ imageCount: Int = sixteenBitImageRange) -> Bool {
        record.replaceFlag <= 1 && isImageInRange(record, imageCount)
    }
    public static func isImageInRange(_ record: MouthOverlayRecord, _ imageCount: Int) -> Bool { Int(record.imageIndex) < imageCount }
    /// Evaluates the rule for shape number `shape` (any integer; 0…6 are defined).
    public static func check(_ records: [MouthOverlayRecord], shape: Int, layerCount: Int, imageCount: Int = sixteenBitImageRange) -> MouthShapeCheck {
        var first: MouthOverlayRecord?; var matches = 0
        for record in records where Int(record.type) == shape { if first == nil { first = record }; matches += 1 }
        return MouthShapeCheck(shapeDefined: shape >= 0 && shape <= 6, hasLayers: layerCount > 0, recordCount: records.count, matches: matches,
                               record: first, imageCount: imageCount)
    }
}
