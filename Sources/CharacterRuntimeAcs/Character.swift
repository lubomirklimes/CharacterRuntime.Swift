// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A block of the file: offset and size in bytes.
public struct Locator: Hashable, Sendable {
    public let offset: UInt32
    public let size: UInt32
    public init(offset: UInt32, size: UInt32) { self.offset = offset; self.size = size }
}

/// An image or sound record: its block and the stored checksum word.
public struct Asset: Hashable, Sendable {
    public let block: Locator
    public let checksum: UInt32
    public init(block: Locator, checksum: UInt32) { self.block = block; self.checksum = checksum }
}

/// One localized name record.
public struct LocalizedName: Hashable, Sendable {
    public let language: UInt16
    public let name: String
    public let description: String
    public let extraDescription: String
    public init(language: UInt16, name: String, description: String, extraDescription: String) {
        self.language = language; self.name = name; self.description = description; self.extraDescription = extraDescription
    }
}

/// One image layer of a frame: the image index and its offset on the character canvas.
public struct Layer: Hashable, Sendable {
    public let image: UInt32
    public let x: Int16
    public let y: Int16
    public init(image: UInt32, x: Int16, y: Int16) { self.image = image; self.x = x; self.y = y }
}

/// One animation frame as stored.
public struct Frame: Hashable, Sendable {
    public let layers: [Layer]
    /// Sound index, or −1 for none.
    public let sound: Int16
    /// Duration in 1/100 s.
    public let durationTicks: UInt16
    /// Exit frame: N jumps, −1 ends, −2 continues with the branches.
    public let exitFrame: Int16
    /// Packed branches: low word target frame, high word probability in percent.
    public let branches: [UInt32]
    /// The raw 14-byte mouth overlay records.
    public let mouthOverlayBytes: [UInt8]
    public init(layers: [Layer], sound: Int16, durationTicks: UInt16, exitFrame: Int16, branches: [UInt32], mouthOverlayBytes: [UInt8]) {
        self.layers = layers; self.sound = sound; self.durationTicks = durationTicks; self.exitFrame = exitFrame
        self.branches = branches; self.mouthOverlayBytes = mouthOverlayBytes
    }
    /// The duration in milliseconds.
    public var durationMs: Int { Int(durationTicks) * 10 }
}

/// One animation as stored.
public struct Animation: Hashable, Sendable {
    /// The name in the animation index (the lookup name).
    public let name: String
    /// The name stored in the animation block.
    public let storedName: String
    /// 0 = named return, 1 = exit branches, 2 = none.
    public let returnType: UInt8
    public let returnName: String
    public let frames: [Frame]
    /// Bytes after the last frame that are not interpreted (request playback refuses such animations).
    public let uninterpretedTrailingBytes: Int
    public let trailingBytes: [UInt8]
    public let sourceBlock: Locator?
    public init(name: String, storedName: String, returnType: UInt8, returnName: String, frames: [Frame], uninterpretedTrailingBytes: Int,
                trailingBytes: [UInt8] = [], sourceBlock: Locator? = nil) {
        self.name = name; self.storedName = storedName; self.returnType = returnType; self.returnName = returnName; self.frames = frames
        self.uninterpretedTrailingBytes = uninterpretedTrailingBytes; self.trailingBytes = trailingBytes; self.sourceBlock = sourceBlock
    }
}

/// Preserved data that is not interpreted (kind, file offset, bytes).
public struct RetainedBlock: Hashable, Sendable {
    public let kind: String
    public let offset: UInt32
    public let bytes: [UInt8]
    public init(kind: String, offset: UInt32, bytes: [UInt8]) { self.kind = kind; self.offset = offset; self.bytes = bytes }
}

/// A state and the animation names it lists, in file order.
public struct CharacterState: Hashable, Sendable {
    public let name: String
    public let animations: [String]
    public init(name: String, animations: [String]) { self.name = name; self.animations = animations }
}

/// The inspection model of one character (ACS 2.x as stored, or ACS 1.5 in the same shape). Immutable.
public struct Character: Sendable {
    public let major: UInt16
    public let minor: UInt16
    public let id: AcsGuid
    public let width: UInt16
    public let height: UInt16
    public let transparentIndex: UInt8
    public let style: UInt32
    public let unknownHeader: UInt32
    public let names: [LocalizedName]
    /// Palette words as stored (0x00RRGGBB).
    public let palette: [UInt32]
    /// States in file order (names differing only in case are distinct states).
    public let states: [CharacterState]
    public let animations: [Animation]
    public let images: [Asset]
    public let sounds: [Asset]
    public let sections: [Locator]
    public let warnings: [String]
    public let retainedBlocks: [RetainedBlock]

    public init(major: UInt16, minor: UInt16, id: AcsGuid, width: UInt16, height: UInt16, transparentIndex: UInt8, style: UInt32,
                unknownHeader: UInt32, names: [LocalizedName], palette: [UInt32], states: [CharacterState], animations: [Animation],
                images: [Asset], sounds: [Asset], sections: [Locator], warnings: [String], retainedBlocks: [RetainedBlock]) {
        self.major = major; self.minor = minor; self.id = id; self.width = width; self.height = height; self.transparentIndex = transparentIndex
        self.style = style; self.unknownHeader = unknownHeader; self.names = names; self.palette = palette; self.states = states
        self.animations = animations; self.images = images; self.sounds = sounds; self.sections = sections; self.warnings = warnings
        self.retainedBlocks = retainedBlocks
    }

    /// The animations of the state stored exactly as `name`, or nil.
    public func state(named name: String) -> CharacterState? { states.first { OrdinalText.equals($0.name, name) } }
    /// The first state (file order) whose name equals `name` ignoring case.
    public func stateKey(_ name: String) -> String? { states.first { OrdinalText.equalsIgnoringCase($0.name, name) }?.name }
}
