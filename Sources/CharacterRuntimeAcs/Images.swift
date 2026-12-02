// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The fixed 10-byte header of an ACS image record.
public struct ImageRecordHeader: Hashable, Sendable {
    public let flag: UInt8
    public let width: UInt16
    public let height: UInt16
    public let compression: UInt8
    public let dataLength: UInt32
    /// Bytes per stored scanline (rows are padded to 4 bytes).
    public var stride: Int { (Int(width) + 3) & ~3 }
    /// Length of the padded, bottom-up indexed pixel data.
    public var paddedLength: Int { stride * Int(height) }
}

/// The low-level layout of an ACS image record: header, payload bounds, auxiliary suffix and payload expansion.
public enum ImageRecordFormat {
    public static let headerLength = 10
    public static func readHeader(_ record: ArraySlice<UInt8>) -> ImageRecordHeader? {
        guard record.count >= headerLength else { return nil }
        let b = Array(record.prefix(headerLength))
        return ImageRecordHeader(flag: b[0], width: LE.u16(b, 1), height: LE.u16(b, 3), compression: b[5], dataLength: LE.u32(b, 6))
    }
    public static func payloadFits(_ record: ArraySlice<UInt8>, _ header: ImageRecordHeader) -> Bool {
        UInt64(header.dataLength) <= UInt64(record.count - headerLength)
    }
    /// Expands a payload into padded indexed pixels (1 = LZ, 0 = stored); nil for another compression flag.
    public static func expandIndices(_ payload: ArraySlice<UInt8>, compression: UInt8, paddedLength: Int) throws -> [UInt8]? {
        switch compression {
        case 1: return try ImageCompression.decode(Array(payload), targetSize: paddedLength)
        case 0: return Array(payload)
        default: return nil
        }
    }
}

/// A decoded ACS image: palette indices, one byte per pixel, rows bottom-up and padded to four bytes (the ACS storage order).
/// Immutable; it holds no palette.
public final class IndexedImage: Sendable {
    public let width: Int
    public let height: Int
    /// Bytes per stored row.
    public let stride: Int
    /// Bottom-up, row-padded palette indices.
    public let indices: [UInt8]
    public var byteLength: Int { indices.count }
    public init(width: Int, height: Int, padded: [UInt8]) throws {
        if width < 1 || height < 1 { throw InvalidArgumentError("Invalid image dimensions.") }
        let stride = (width + 3) & ~3
        if stride * height != padded.count { throw InvalidArgumentError("Indexed scanline byte count mismatch.") }
        self.width = width; self.height = height; self.stride = stride; self.indices = padded
    }
    /// The palette index at visible (top-down) coordinates.
    public func at(_ x: Int, _ y: Int) -> UInt8 { indices[(height - 1 - y) * stride + x] }
    /// The visible indices top-down without row padding.
    public func visibleIndices() -> [UInt8] {
        var visible = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = (height - 1 - y) * stride
            for x in 0..<width { visible[y * width + x] = indices[row + x] }
        }
        return visible
    }
}

/// A top-down, straight-alpha RGBA8 bitmap. Immutable.
public final class RgbaBitmap: Sendable {
    public let width: Int
    public let height: Int
    /// Straight-alpha RGBA8 pixels, top-down rows without padding.
    public let pixels: [UInt8]
    public var byteLength: Int { pixels.count }
    public init(width: Int, height: Int, pixels: [UInt8]) throws {
        if width < 1 || height < 1 || width * height * 4 != pixels.count { throw InvalidArgumentError("Invalid bitmap dimensions/byte count.") }
        self.width = width; self.height = height; self.pixels = pixels
    }
    init(unchecked width: Int, _ height: Int, _ pixels: [UInt8]) { self.width = width; self.height = height; self.pixels = pixels }
}

/// Decode limits of a document.
public struct DecodeLimits: Hashable, Sendable {
    public var maxDimension = 2048
    public var maxBitmapBytes = 16 * 1024 * 1024
    public var maxAnimationBytes = 128 * 1024 * 1024
    public var maxImageCacheBytes = 128 * 1024 * 1024
    public var maxImages = 20_000
    public var maxLayersPerFrame = 1024
    public init() {}
}

/// Image checks and expansion shared by the ACS 2.x and ACS 1.5 documents.
public enum ImageDecoding {
    static func checkDimensions(_ width: Int, _ height: Int, _ limits: DecodeLimits) throws {
        if width < 1 || height < 1 || width > limits.maxDimension || height > limits.maxDimension || width * height * 4 > limits.maxBitmapBytes {
            throw AcsFormatError("image-limit", "Dimensions \(width)x\(height) exceed decode policy or are empty.")
        }
    }
    /// The checks of an indexed image in their order: dimensions, padded length, palette size, then every visible pixel top-down.
    public static func validateIndexed(_ indices: ArraySlice<UInt8>, width: Int, height: Int, palette: [UInt32], transparent: UInt8,
                                       limits: DecodeLimits = DecodeLimits()) throws {
        try checkDimensions(width, height, limits)
        let stride = (width + 3) & ~3
        if indices.count != stride * height { throw AcsFormatError("image-length", "Indexed scanline byte count mismatch.") }
        if palette.count > 256 { throw AcsFormatError("palette", "Palette has more than 256 entries.") }
        if palette.count == 256 { return }
        let base = indices.startIndex
        for y in 0..<height {
            let row = base + (height - 1 - y) * stride
            for x in 0..<width {
                let i = indices[row + x]
                if i != transparent && Int(i) >= palette.count { throw AcsFormatError("palette", "Pixel index \(i) is outside palette.") }
            }
        }
    }
    /// Expands indexed pixels to straight-alpha RGBA (the key index is 0,0,0,0; every other pixel opaque).
    public static func expand(_ indices: [UInt8], width: Int, height: Int, palette: [UInt32], transparent: UInt8,
                              limits: DecodeLimits = DecodeLimits()) throws -> RgbaBitmap {
        try checkDimensions(width, height, limits)
        let stride = (width + 3) & ~3
        if indices.count != stride * height { throw AcsFormatError("image-length", "Indexed scanline byte count mismatch.") }
        if palette.count > 256 { throw AcsFormatError("palette", "Palette has more than 256 entries.") }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = indices[(height - 1 - y) * stride + x]; let at = (y * width + x) * 4
                if i == transparent { continue }
                if Int(i) >= palette.count { throw AcsFormatError("palette", "Pixel index \(i) is outside palette.") }
                let color = palette[Int(i)]
                rgba[at] = UInt8(truncatingIfNeeded: color >> 16); rgba[at + 1] = UInt8(truncatingIfNeeded: color >> 8)
                rgba[at + 2] = UInt8(truncatingIfNeeded: color); rgba[at + 3] = 255
            }
        }
        return RgbaBitmap(unchecked: width, height, rgba)
    }
}
