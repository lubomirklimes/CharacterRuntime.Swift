// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeAcs

/// One indexed image placed at a frame offset (character-canvas pixels).
public struct IndexedLayer {
    public let image: IndexedImage
    public let x: Int
    public let y: Int
    public init(image: IndexedImage, x: Int, y: Int) { self.image = image; self.x = x; self.y = y }
}

/// Frame composition rules shared by every composition path.
public enum Compositor {
    /// Paint order for ACS frame layers: the last listed image first and layer 0 last, so layer 0 is in front.
    public static func nativeFrameOrder<T>(_ layers: [T]) -> [T] { Array(layers.reversed()) }

    /// Composes one frame from its layers in record order (nil = an image that cannot be decoded): native paint order, and drawing stops
    /// at the first undecodable layer from the back.
    public static func composeIndexedFrame(width: Int, height: Int, layers: [IndexedLayer?], palette: [UInt32], transparent: UInt8,
                                           maxBytes: Int = 16 * 1024 * 1024) throws -> RgbaBitmap {
        try composeIndexed(width: width, height: height, layers: takeWhileDrawable(nativeFrameOrder(layers)), palette: palette, transparent: transparent, maxBytes: maxBytes)
    }
    /// The mouth rule: frame layers in native order, Replace Body omits layer 0, the overlay is drawn last; drawing stops at the first
    /// undecodable entry.
    public static func composeIndexedMouthFrame(width: Int, height: Int, frameLayers: [IndexedLayer?], overlay: IndexedLayer?, replaceBody: Bool,
                                                palette: [UInt32], transparent: UInt8, maxBytes: Int = 16 * 1024 * 1024) throws -> RgbaBitmap {
        if frameLayers.isEmpty { throw InvalidArgumentError("A mouth overlay needs at least one frame layer.") }
        var layers = nativeFrameOrder(frameLayers)
        if replaceBody { layers.removeLast() }
        layers.append(overlay)
        return try composeIndexed(width: width, height: height, layers: takeWhileDrawable(layers), palette: palette, transparent: transparent, maxBytes: maxBytes)
    }
    static func takeWhileDrawable(_ layers: [IndexedLayer?]) -> [IndexedLayer] {
        var result = [IndexedLayer]()
        for l in layers { guard let l else { break }; result.append(l) }
        return result
    }
    /// Paints indexed layers in the given order: color-key pixels are skipped, all others are written as opaque palette colors.
    public static func composeIndexed(width: Int, height: Int, layers: [IndexedLayer], palette: [UInt32], transparent: UInt8,
                                      maxBytes: Int = 16 * 1024 * 1024) throws -> RgbaBitmap {
        let bytes = width * height * 4
        if width < 1 || height < 1 || bytes > maxBytes { throw InvalidArgumentError("Canvas exceeds dimension/byte policy.") }
        var colors = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            let c: UInt32 = i < palette.count ? palette[i] : 0
            // RGBA bytes in memory order (little-endian word).
            colors[i] = (c >> 16) & 0xFF | ((c >> 8) & 0xFF) << 8 | (c & 0xFF) << 16 | 0xFF00_0000
        }
        var output = [UInt32](repeating: 0, count: width * height)
        output.withUnsafeMutableBufferPointer { target in
            for layer in layers {
                let image = layer.image, stride = image.stride
                let left = max(0, layer.x), top = max(0, layer.y)
                let right = min(width, layer.x + image.width), bottom = min(height, layer.y + image.height)
                if left >= right || top >= bottom { continue }
                image.indices.withUnsafeBufferPointer { source in
                    for y in top..<bottom {
                        let row = (image.height - 1 - (y - layer.y)) * stride - layer.x
                        let d = y * width
                        for x in left..<right {
                            let index = source[row + x]
                            if index == transparent { continue }
                            target[d + x] = colors[Int(index)]
                        }
                    }
                }
            }
        }
        var rgba = [UInt8](repeating: 0, count: bytes)
        rgba.withUnsafeMutableBytes { raw in
            output.withUnsafeBytes { src in
                // Words were built in little-endian byte order (R lowest); store them so on every host.
                for (i, w) in src.bindMemory(to: UInt32.self).enumerated() { raw.storeBytes(of: w.littleEndian, toByteOffset: i * 4, as: UInt32.self) }
            }
        }
        return try RgbaBitmap(width: width, height: height, pixels: rgba)
    }
}

/// Counters of one cache.
public struct CacheStatistics: Sendable {
    public let bytes, peakBytes, budgetBytes, entries, hits, misses, evictions, bypassed: Int
}

/// A least-recently-used cache bounded by accounted bytes. Not thread-safe: the owner serializes access.
final class ByteBudgetCache<Key: Hashable, Value> {
    private var map: [Key: (value: Value, cost: Int, tick: UInt64)] = [:]
    private var tick: UInt64 = 0
    private var bytes = 0, peak = 0, hits = 0, misses = 0, evictions = 0, bypassed = 0
    let budgetBytes: Int
    init(budgetBytes: Int) { precondition(budgetBytes >= 0); self.budgetBytes = budgetBytes }
    var count: Int { map.count }
    func get(_ key: Key) -> Value? {
        guard var entry = map[key] else { misses += 1; return nil }
        hits += 1; tick += 1; entry.tick = tick; map[key] = entry
        return entry.value
    }
    /// Stores `value`, evicting least recently used entries until it fits. False when the value alone exceeds the budget.
    @discardableResult func add(_ key: Key, _ value: Value, cost: Int) -> Bool {
        if let existing = map.removeValue(forKey: key) { bytes -= existing.cost }
        if cost > budgetBytes { bypassed += 1; return false }
        while bytes + cost > budgetBytes, let oldest = map.min(by: { $0.value.tick < $1.value.tick }) {
            map.removeValue(forKey: oldest.key); bytes -= oldest.value.cost; evictions += 1
        }
        tick += 1; map[key] = (value, cost, tick); bytes += cost; peak = max(peak, bytes)
        return true
    }
    func clear() { map.removeAll(); bytes = 0 }
    var statistics: CacheStatistics {
        CacheStatistics(bytes: bytes, peakBytes: peak, budgetBytes: budgetBytes, entries: map.count, hits: hits, misses: misses, evictions: evictions, bypassed: bypassed)
    }
}

/// The identity of one composed frame's pixels: generation, canvas, the ordered layer set and the mouth overlay. Equal keys compose to
/// identical pixels, so frames are shared across animations.
public struct FrameKey: Hashable, Sendable {
    public let generation: Int
    public let width: Int
    public let height: Int
    public let layers: [Layer]
    /// The mouth overlay image, or −1 for a plain frame.
    public let mouthImage: Int
    public let mouthX: Int16
    public let mouthY: Int16
    public let replaceBody: Bool
    init(generation: Int, width: Int, height: Int, layers: [Layer], mouth: MouthOverlayRecord?) {
        self.generation = generation; self.width = width; self.height = height; self.layers = layers
        mouthImage = mouth.map { Int($0.image) } ?? -1; mouthX = mouth?.x ?? 0; mouthY = mouth?.y ?? 0; replaceBody = mouth?.replaceFlag == 1
    }
}

/// Byte budgets of one `CharacterResources`.
public struct ResourceBudget: Sendable {
    /// Decoded indexed images kept (1 byte per pixel).
    public var imageCacheBytes = 64 * 1024 * 1024
    /// Composed canvas RGBA frames kept.
    public var frameCacheBytes = 16 * 1024 * 1024
    public init() {}
}

/// Resource counters (snapshot).
public struct ResourceStatistics: Sendable {
    public let images: CacheStatistics
    public let frames: CacheStatistics
    public let imageDecodes, compositions, mouthCompositions, animationChecks: Int
}

/// Portable, bounded resource management for one character source: decoded indexed images and composed RGBA frames are produced on
/// demand and kept in byte-bounded LRU caches shared by every animation, preview and request. Thread-safe.
public final class CharacterResources: @unchecked Sendable {
    // @unchecked: every mutable member is accessed under `gate`; decoding and composition run outside the lock on immutable inputs.
    private let gate = NSLock()
    private let images: ByteBudgetCache<UInt32, IndexedImage>
    private let frames: ByteBudgetCache<FrameKey, RgbaBitmap>
    private var undecodable = Set<UInt32>()
    private var checks: [Int: Result<[String], Error>] = [:]
    private var decodes = 0, compositions = 0, mouthCompositions = 0, animationChecks = 0
    private var closed = false
    public let source: CharacterSource
    public let budget: ResourceBudget
    /// The content generation (an ACS file never changes; `invalidate()` starts a new one).
    public private(set) var generation = 1

    public init(source: CharacterSource, budget: ResourceBudget = ResourceBudget()) {
        self.source = source; self.budget = budget
        images = ByteBudgetCache(budgetBytes: budget.imageCacheBytes); frames = ByteBudgetCache(budgetBytes: budget.frameCacheBytes)
    }

    private var document: AcsDocumentProtocol { source.document }
    private var character: Character { source.character }

    public var statistics: ResourceStatistics {
        gate.lock(); defer { gate.unlock() }
        return ResourceStatistics(images: images.statistics, frames: frames.statistics, imageDecodes: decodes, compositions: compositions,
                                  mouthCompositions: mouthCompositions, animationChecks: animationChecks)
    }

    /// Drops every cached resource and starts a new generation.
    public func invalidate() { gate.lock(); generation += 1; images.clear(); frames.clear(); undecodable.removeAll(); checks.removeAll(); gate.unlock() }

    /// Validates an animation like a whole-animation decode (same refusals; memoized, including a refusal) without composing it. Images
    /// decoded on the way warm the image cache. Returns the preview warnings.
    @discardableResult
    public func checkAnimation(_ animation: Int) throws -> [String] {
        gate.lock()
        if let known = checks[animation] { gate.unlock(); return try known.get() }
        let g = generation
        gate.unlock()
        let result: Result<[String], Error>
        do { result = .success(try AnimationCheck.check(document, animation) { index, image in self.publish(g, index, image) }) }
        catch { result = .failure(error) }
        gate.lock(); animationChecks += 1; if g == generation && !closed { checks[animation] = result }; gate.unlock()
        return try result.get()
    }

    /// The pixel identity of a frame's own layers.
    public func frameKey(_ animation: Int, _ frame: Int) -> FrameKey {
        FrameKey(generation: generation, width: Int(character.width), height: Int(character.height), layers: character.animations[animation].frames[frame].layers, mouth: nil)
    }
    /// The key of a mouth frame (performs the mouth refusal checks).
    public func mouthKey(_ animation: Int, _ frame: Int, _ shape: MouthShape) throws -> FrameKey {
        FrameKey(generation: generation, width: Int(character.width), height: Int(character.height), layers: character.animations[animation].frames[frame].layers,
                 mouth: try AnimationCheck.selectMouthRecord(document, animation, frame, shape))
    }
    /// Composes the frame's own layers (an image-less frame is a blank canvas), from the cache when an identical layer set was composed.
    public func composeFrame(_ animation: Int, _ frame: Int) throws -> RgbaBitmap { try compose(frameKey(animation, frame)) }
    /// The frame with one mouth overlay applied.
    public func composeMouthFrame(_ animation: Int, _ frame: Int, _ shape: MouthShape) throws -> RgbaBitmap { try compose(try mouthKey(animation, frame, shape)) }

    /// Composes the pixels of `key`.
    public func compose(_ key: FrameKey) throws -> RgbaBitmap {
        gate.lock()
        let g = generation
        if key.generation == g, let hit = frames.get(key) { gate.unlock(); return hit }
        gate.unlock()
        var layers = [IndexedLayer?]()
        for l in key.layers { layers.append(try image(g, l.image).map { IndexedLayer(image: $0, x: Int(l.x), y: Int(l.y)) }) }
        let bitmap: RgbaBitmap
        let w = Int(character.width), h = Int(character.height)
        if key.mouthImage < 0 {
            bitmap = try Compositor.composeIndexedFrame(width: w, height: h, layers: layers, palette: document.decodePalette,
                                                        transparent: document.decodeTransparentIndex, maxBytes: document.limits.maxBitmapBytes)
            gate.lock(); compositions += 1; gate.unlock()
        } else {
            let overlay = try image(g, UInt32(key.mouthImage)).map { IndexedLayer(image: $0, x: Int(key.mouthX), y: Int(key.mouthY)) }
            bitmap = try Compositor.composeIndexedMouthFrame(width: w, height: h, frameLayers: layers, overlay: overlay, replaceBody: key.replaceBody,
                                                             palette: document.decodePalette, transparent: document.decodeTransparentIndex,
                                                             maxBytes: document.limits.maxBitmapBytes)
            gate.lock(); mouthCompositions += 1; gate.unlock()
        }
        gate.lock(); if g == generation && !closed { frames.add(key, bitmap, cost: bitmap.byteLength) }; gate.unlock()
        return bitmap
    }

    /// Image `index` as palette indices, or nil when it cannot be decoded (it and the layers in front of it are not drawn).
    func image(_ g: Int, _ index: UInt32) throws -> IndexedImage? {
        gate.lock()
        if g == generation {
            if undecodable.contains(index) { gate.unlock(); return nil }
            if let cached = images.get(index) { gate.unlock(); return cached }
        }
        gate.unlock()
        do {
            let image = try document.decodeIndexedImage(index)
            publish(g, index, image)
            return image
        } catch let e as AcsFormatError where e.isUndecodableImage {
            gate.lock(); decodes += 1; if g == generation && !closed { undecodable.insert(index) }; gate.unlock()
            return nil
        }
    }
    private func publish(_ g: Int, _ index: UInt32, _ image: IndexedImage) {
        gate.lock(); decodes += 1; if g == generation && !closed { images.add(index, image, cost: image.byteLength) }; gate.unlock()
    }

    /// Releases every cached resource. Later calls still work (results are computed, never cached).
    public func close() { gate.lock(); closed = true; images.clear(); frames.clear(); undecodable.removeAll(); checks.removeAll(); gate.unlock() }
}

/// Whole-animation checks and mouth record selection over an opened document (the refusals of the .NET `AcsComposition`).
public enum AnimationCheck {
    /// The mouth record a frame shows for `shape`, with the composition path's refusals.
    public static func selectMouthRecord(_ document: AcsDocumentProtocol, _ animation: Int, _ frame: Int, _ shape: MouthShape) throws -> MouthOverlayRecord {
        let c = document.character
        guard animation >= 0 && animation < c.animations.count && frame >= 0 && frame < c.animations[animation].frames.count else {
            throw AcsFormatError("mouth-frame", "Missing mouth source frame.")
        }
        let f = c.animations[animation].frames[frame]
        if f.layers.isEmpty { throw UnsupportedError("Mouth preview needs a frame with at least one image layer.") }
        let records = try MouthOverlayRecord.read(f.mouthOverlayBytes)
        let check = MouthEligibility.check(records, shape: shape.rawValue, layerCount: f.layers.count)
        if check.tooManyRecords || check.matches != 1 { throw UnsupportedError("Missing, duplicate or excessive mouth shape records.") }
        if !check.canDraw { throw UnsupportedError("Mouth record has unsupported flags/region dependencies.") }
        return check.record!
    }

    /// Checks one animation as a whole-animation decode would refuse it, decoding each distinct image once (`decoded` receives them).
    /// Returns the preview warnings (sorted).
    public static func check(_ document: AcsDocumentProtocol, _ animationIndex: Int, decoded: ((UInt32, IndexedImage) -> Void)? = nil) throws -> [String] {
        let c = document.character
        guard animationIndex >= 0 && animationIndex < c.animations.count else { throw AcsFormatError("animation-index", "Missing animation.") }
        let animation = c.animations[animationIndex]
        var warnings = Set(c.warnings)
        if animation.returnType != 2 || !animation.returnName.isEmpty { warnings.insert("Return/exit animation rules are not executed.") }
        var seen = Set<UInt32>(); var composedAny = false
        for (f, frame) in animation.frames.enumerated() {
            do {
                if frame.layers.count > document.limits.maxLayersPerFrame { throw AcsFormatError("layer-limit", "Too many frame layers.") }
                if frame.layers.isEmpty && composedAny { continue }
                for (n, layer) in frame.layers.enumerated() where seen.insert(layer.image).inserted {
                    do {
                        let image = try document.decodeIndexedImage(layer.image)
                        decoded?(layer.image, image)
                    } catch let e as AcsFormatError where e.isUndecodableImage {
                        warnings.insert("Image \(layer.image) cannot be decoded (\(e.code)); it and the layers in front of it are not drawn.")
                    } catch let e as AcsFormatError {
                        throw AcsFormatError(e.code, "layer \(n), image \(layer.image): \(e.message)")
                    }
                }
                composedAny = true
            } catch let e as AcsFormatError {
                throw AcsFormatError(e.code, "\(document.source): animation '\(animation.name)', frame \(f): \(e.message)")
            }
        }
        return warnings.sorted(by: OrdinalText.less)
    }
}
