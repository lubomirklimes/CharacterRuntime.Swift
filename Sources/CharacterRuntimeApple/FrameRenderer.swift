// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import CoreGraphics
import CharacterRuntimeCore

/// Converts composed frames into `CGImage`s and draws them pixel-exactly. The composition itself (layer order, color key, mouth overlays)
/// is the portable runtime's (`CharacterResources`); this adapter only wraps the straight-alpha RGBA pixels without converting them and
/// keeps a byte-bounded LRU of the images, keyed by the frame's content key, so identical layer sets share one image across animations.
/// Thread-safe.
public final class FrameRenderer: @unchecked Sendable {
    // @unchecked: the cache is only accessed while holding `gate`; images are immutable.
    private let gate = NSLock()
    private var cache: [FrameKey: (image: CGImage, tick: UInt64)] = [:]
    private var tick: UInt64 = 0
    private var bytes = 0
    public let resources: CharacterResources
    /// Bytes of presented images kept (width × height × 4 each).
    public let budgetBytes: Int
    public private(set) var conversions = 0
    public private(set) var hits = 0

    public init(resources: CharacterResources, budgetBytes: Int = 32 * 1024 * 1024) {
        self.resources = resources; self.budgetBytes = budgetBytes
    }

    /// The image of `frame` (with its mouth overlay), or nil when nothing is shown (hidden, blank, or nothing played yet).
    public func image(for frame: AgentFrame) throws -> CGImage? {
        guard frame.hasImage else { return nil }
        let key = try frame.mouth.map { try resources.mouthKey(frame.animation, frame.frame, $0) } ?? resources.frameKey(frame.animation, frame.frame)
        return try image(for: key)
    }

    /// True when the pixel under `point` (stage coordinates) of the drawn `frame` is not transparent. Uses the composed RGBA frame,
    /// so the test follows exactly what is drawn (layers, mouth overlay, color key).
    public func isOpaque(_ frame: AgentFrame, at point: AgentPoint) throws -> Bool {
        guard frame.hasImage, frame.scale > 0 else { return false }
        let x = Int(((point.x - frame.position.x) / frame.scale).rounded(.down)), y = Int(((point.y - frame.position.y) / frame.scale).rounded(.down))
        guard x >= 0, y >= 0, x < frame.width, y < frame.height else { return false }
        let key = try frame.mouth.map { try resources.mouthKey(frame.animation, frame.frame, $0) } ?? resources.frameKey(frame.animation, frame.frame)
        let bitmap = try resources.compose(key)
        return bitmap.pixels[(y * bitmap.width + x) * 4 + 3] != 0
    }

    /// The image of a frame's own layers.
    public func image(animation: Int, frame: Int) throws -> CGImage { try image(for: resources.frameKey(animation, frame)) }

    func image(for key: FrameKey) throws -> CGImage {
        gate.lock()
        if var hit = cache[key] { tick += 1; hit.tick = tick; cache[key] = hit; hits += 1; gate.unlock(); return hit.image }
        gate.unlock()
        let bitmap = try resources.compose(key)
        let image = try FrameRenderer.makeImage(bitmap)
        let cost = bitmap.byteLength
        gate.lock(); defer { gate.unlock() }
        conversions += 1
        if cost <= budgetBytes {
            while bytes + cost > budgetBytes, let oldest = cache.min(by: { $0.value.tick < $1.value.tick }) {
                cache.removeValue(forKey: oldest.key); bytes -= oldest.value.image.width * oldest.value.image.height * 4
            }
            tick += 1; cache[key] = (image, tick); bytes += cost
        }
        return image
    }

    /// Wraps straight-alpha RGBA pixels in a `CGImage` (non-premultiplied, sRGB, no copy of pixel values beyond the data provider).
    public static func makeImage(_ bitmap: RgbaBitmap) throws -> CGImage {
        let data = Data(bitmap.pixels) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bitmap.width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw InvalidOperationError("Core Graphics could not create the frame image.") }
        return image
    }

    /// Draws `frame` into `context` with its top-left corner at the frame's position, scaled by the frame's scale times
    /// `contentsScale` (the display's backing scale), with nearest-neighbor sampling. The context uses a top-left origin when
    /// `flipped` is true (for example a flipped view), otherwise Core Graphics' bottom-left origin with `canvasHeight` points of height.
    public func draw(_ frame: AgentFrame, in context: CGContext, contentsScale: CGFloat = 1, flipped: Bool = false, canvasHeight: CGFloat = 0) throws {
        guard let image = try image(for: frame) else { return }
        let s = CGFloat(frame.scale) * contentsScale
        let w = CGFloat(image.width) * s, h = CGFloat(image.height) * s
        let x = CGFloat(frame.position.x) * contentsScale, yTop = CGFloat(frame.position.y) * contentsScale
        context.saveGState(); defer { context.restoreGState() }
        context.interpolationQuality = .none
        if flipped {
            // A top-left origin context: flip locally so the image is not drawn upside down.
            context.translateBy(x: x, y: yTop + h); context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        } else {
            context.draw(image, in: CGRect(x: x, y: canvasHeight * contentsScale - yTop - h, width: w, height: h))
        }
    }

    /// Drops every cached image.
    public func clear() { gate.lock(); cache.removeAll(); bytes = 0; gate.unlock() }
    public var cachedBytes: Int { gate.lock(); defer { gate.unlock() }; return bytes }
}
