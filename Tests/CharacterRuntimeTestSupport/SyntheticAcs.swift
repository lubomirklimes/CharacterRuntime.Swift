// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Builds small, synthetic ACS 2.x files for tests. No third-party character data is used.

import CharacterRuntimeAcs

public struct SyntheticFrame {
    public var layers: [(image: UInt32, x: Int16, y: Int16)]
    public var sound: Int16 = -1
    public var ticks: UInt16 = 10
    public var exit: Int16 = -1
    public var branches: [(target: UInt16, percent: UInt16)] = []
    public var mouths: [MouthOverlayRecord] = []
    public init(layers: [(image: UInt32, x: Int16, y: Int16)] = [(0, 0, 0)], sound: Int16 = -1, ticks: UInt16 = 10, exit: Int16 = -1,
                branches: [(target: UInt16, percent: UInt16)] = [], mouths: [MouthOverlayRecord] = []) {
        self.layers = layers; self.sound = sound; self.ticks = ticks; self.exit = exit; self.branches = branches; self.mouths = mouths
    }
}

public struct SyntheticAnimation {
    public var name: String
    public var frames: [SyntheticFrame]
    public var returnType: UInt8 = 2
    public var returnName = ""
    public init(_ name: String, frames: [SyntheticFrame], returnType: UInt8 = 2, returnName: String = "") {
        self.name = name; self.frames = frames; self.returnType = returnType; self.returnName = returnName
    }
}

public struct SyntheticImage {
    public var width: Int, height: Int
    /// Palette indices, top-down rows without padding.
    public var indices: [UInt8]
    public var compressed = false
    public init(width: Int, height: Int, indices: [UInt8]) { self.width = width; self.height = height; self.indices = indices }
    public static func filled(_ width: Int, _ height: Int, _ index: UInt8) -> SyntheticImage {
        SyntheticImage(width: width, height: height, indices: [UInt8](repeating: index, count: width * height))
    }
}

/// A synthetic ACS 2.1 character.
public struct SyntheticAcs {
    public var width: UInt16 = 4
    public var height: UInt16 = 4
    public var transparentIndex: UInt8 = 0
    public var style: UInt32 = 0x0000_0110 // voice none, balloon none
    public var name = "Synthetic"
    public var palette: [UInt32] = [0x00FF00FF, 0x00FF0000, 0x0000FF00, 0x000000FF]
    public var states: [(String, [String])] = []
    public var animations: [SyntheticAnimation] = []
    public var images: [SyntheticImage] = [.filled(4, 4, 1)]
    public var sounds: [[UInt8]] = []
    public init() {}

    struct W {
        var b: [UInt8] = []
        mutating func u8(_ v: UInt8) { b.append(v) }
        mutating func u16(_ v: UInt16) { b.append(UInt8(v & 0xFF)); b.append(UInt8(v >> 8)) }
        mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
        mutating func u32(_ v: UInt32) { for i in 0..<4 { b.append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
        mutating func str(_ s: String) {
            let units = Array(s.utf16); u32(UInt32(units.count))
            if !units.isEmpty { for u in units { u16(u) }; u16(0) }
        }
        mutating func set32(_ at: Int, _ v: UInt32) { for i in 0..<4 { b[at + i] = UInt8((v >> (8 * UInt32(i))) & 0xFF) } }
    }

    /// The file bytes.
    public func build() -> [UInt8] {
        var w = W()
        w.u32(0xABCD_ABC3)
        for _ in 0..<8 { w.u32(0) } // locators, patched below
        func locate(_ slot: Int, _ start: Int) { w.set32(4 + slot * 8, UInt32(start)); w.set32(8 + slot * 8, UInt32(w.b.count - start)) }
        // Names block
        let namesStart = w.b.count
        w.u16(1); w.u16(0x0409); w.str(name); w.str("A synthetic test character."); w.str("")
        let namesSize = w.b.count - namesStart
        // Header block
        let headerStart = w.b.count
        w.u16(1); w.u16(2); w.u32(UInt32(namesStart)); w.u32(UInt32(namesSize))
        for i in 0..<16 { w.u8(UInt8(i)) }
        w.u16(width); w.u16(height); w.u8(transparentIndex); w.u32(style); w.u32(2)
        w.u32(UInt32(palette.count)); for c in palette { w.u32(c) }
        w.u8(0) // no icon
        w.u16(UInt16(states.count)); for (s, list) in states { w.str(s); w.u16(UInt16(list.count)); for a in list { w.str(a) } }
        locate(0, headerStart)
        // Images
        var imageBlocks = [(Int, Int)]()
        for image in images {
            let start = w.b.count, stride = (image.width + 3) & ~3
            var padded = [UInt8](repeating: 0, count: stride * image.height)
            for y in 0..<image.height { for x in 0..<image.width { padded[(image.height - 1 - y) * stride + x] = image.indices[y * image.width + x] } }
            w.u8(1); w.u16(UInt16(image.width)); w.u16(UInt16(image.height)); w.u8(0); w.u32(UInt32(padded.count)); w.b.append(contentsOf: padded)
            imageBlocks.append((start, w.b.count - start))
        }
        var soundBlocks = [(Int, Int)]()
        for sound in sounds { let start = w.b.count; w.b.append(contentsOf: sound); soundBlocks.append((start, sound.count)) }
        // Animation blocks
        var animationBlocks = [(Int, Int)]()
        for a in animations {
            let start = w.b.count
            w.str(a.name); w.u8(a.returnType); w.str(a.returnName); w.u16(UInt16(a.frames.count))
            for f in a.frames {
                w.u16(UInt16(f.layers.count)); for l in f.layers { w.u32(l.image); w.i16(l.x); w.i16(l.y) }
                w.i16(f.sound); w.u16(f.ticks); w.i16(f.exit)
                w.u8(UInt8(f.branches.count)); for b in f.branches { w.u32(UInt32(b.target) | UInt32(b.percent) << 16) }
                w.u8(UInt8(f.mouths.count)); for m in f.mouths { w.b.append(contentsOf: m.bytes) }
            }
            animationBlocks.append((start, w.b.count - start))
        }
        // Indexes
        let animationIndex = w.b.count
        w.u32(UInt32(animations.count)); for (a, block) in zip(animations, animationBlocks) { w.str(a.name); w.u32(UInt32(block.0)); w.u32(UInt32(block.1)) }
        locate(1, animationIndex)
        let imageIndex = w.b.count
        w.u32(UInt32(images.count)); for block in imageBlocks { w.u32(UInt32(block.0)); w.u32(UInt32(block.1)); w.u32(0) }
        locate(2, imageIndex)
        if !sounds.isEmpty {
            let soundIndex = w.b.count
            w.u32(UInt32(sounds.count)); for block in soundBlocks { w.u32(UInt32(block.0)); w.u32(UInt32(block.1)); w.u32(0) }
            locate(3, soundIndex)
        }
        return w.b
    }

    /// A 16-bit mono PCM RIFF of `ms` milliseconds at 8 kHz (a ramp).
    public static func pcm16(ms: Int, rate: Int = 8000) -> [UInt8] {
        let samples = (0..<(ms * rate / 1000)).map { Int16(truncatingIfNeeded: $0 * 64) }
        return WaveAudio.pcm16(samples, channels: 1, rate: rate)
    }

    /// A character with a state for every runtime service: Greet (3 × 100 ms), Wave (branching), Showing, Hiding, Idle, Moving, Speaking.
    public static func runtime() -> SyntheticAcs {
        var c = SyntheticAcs()
        c.images = [.filled(4, 4, 1), .filled(4, 4, 2), .filled(2, 2, 3), SyntheticImage(width: 4, height: 4, indices: [0, 1, 1, 0, 1, 2, 2, 1, 1, 2, 2, 1, 0, 1, 1, 0])]
        let mouth = MouthOverlayRecord(type: 1, replaceFlag: 0, imageIndex: 2, x: 1, y: 2, unknownX: 0, unknownY: 0)
        c.animations = [
            SyntheticAnimation("Greet", frames: [SyntheticFrame(layers: [(0, 0, 0)]), SyntheticFrame(layers: [(1, 0, 0)]), SyntheticFrame(layers: [(3, 0, 0)])]),
            SyntheticAnimation("Wave", frames: [SyntheticFrame(layers: [(0, 0, 0)], branches: [(2, 50)]), SyntheticFrame(layers: [(1, 0, 0)]),
                                                SyntheticFrame(layers: [(3, 0, 0)])]),
            SyntheticAnimation("Show", frames: [SyntheticFrame(layers: [(1, 0, 0)], ticks: 20)]),
            SyntheticAnimation("Hide", frames: [SyntheticFrame(layers: [(0, 0, 0)], ticks: 20)]),
            SyntheticAnimation("Idle1", frames: [SyntheticFrame(layers: [(3, 0, 0)], ticks: 30)]),
            SyntheticAnimation("Move", frames: [SyntheticFrame(layers: [(1, 0, 0)], ticks: 10, exit: 1), SyntheticFrame(layers: [(0, 0, 0)], ticks: 10)]),
            SyntheticAnimation("Talk", frames: [SyntheticFrame(layers: [(0, 0, 0)], ticks: 50, mouths: [mouth])]),
            SyntheticAnimation("Beep", frames: [SyntheticFrame(layers: [(0, 0, 0)], sound: 0, ticks: 5)]),
        ]
        c.states = [("Showing", ["Show"]), ("Hiding", ["Hide"]), ("IdlingLevel1", ["Idle1"]), ("MovingLeft", ["Move"]), ("MovingRight", ["Move"]),
                    ("Speaking", ["Talk"]), ("GesturingLeft", ["Wave"])]
        c.sounds = [pcm16(ms: 200)]
        return c
    }
}
