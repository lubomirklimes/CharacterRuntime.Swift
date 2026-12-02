// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Character Style bits of the ACS 2.1 header (conformance/specifications/ACS.md §3.1).
public enum CharacterStyle {
    public static let voiceNone: UInt32 = 0x10, voiceTts: UInt32 = 0x20, balloonNone: UInt32 = 0x100, balloonOn: UInt32 = 0x200
    public static let sizeToText: UInt32 = 0x10000, noAutoHide: UInt32 = 0x20000, noAutoPace: UInt32 = 0x40000, systemCharacter: UInt32 = 0x100000
    /// True when the TTS block is present.
    public static func hasTts(_ style: UInt32) -> Bool { style & voiceTts != 0 }
    /// True when the balloon block is present.
    public static func hasBalloon(_ style: UInt32) -> Bool { style & balloonOn != 0 }
}

/// The ACS TTS block. The engine and mode identify historical SAPI 4 engines; they are reported, never reproduced.
public struct TtsMetadata: Hashable, Sendable {
    public let engine: AcsGuid
    public let mode: AcsGuid
    public let speed: Int32
    public let pitch: Int16
    public let voice: TtsVoice?
    public init(engine: AcsGuid, mode: AcsGuid, speed: Int32, pitch: Int16, voice: TtsVoice?) {
        self.engine = engine; self.mode = mode; self.speed = speed; self.pitch = pitch; self.voice = voice
    }
}

/// Optional voice part of the TTS block.
public struct TtsVoice: Hashable, Sendable {
    /// Windows LANGID.
    public let language: UInt16
    public let languageText: String
    /// 0 neutral, 1 female, 2 male (SAPI 4 convention).
    public let gender: UInt16
    public let age: UInt16
    public let style: String
    public init(language: UInt16, languageText: String, gender: UInt16, age: UInt16, style: String) {
        self.language = language; self.languageText = languageText; self.gender = gender; self.age = age; self.style = style
    }
}

/// The ACS balloon block. Colors are COLORREF words (0x00BBGGRR).
public struct BalloonMetadata: Hashable, Sendable {
    public let lines: UInt8
    public let charsPerLine: UInt8
    public let foreColor: UInt32
    public let backColor: UInt32
    public let borderColor: UInt32
    public let fontName: String
    /// LOGFONT-style height (negative = character height in pixels).
    public let fontHeight: Int32
    public let fontWeight: UInt16
    public let unknownWord1: UInt16
    public let unknownWord2: UInt16
    public init(lines: UInt8, charsPerLine: UInt8, foreColor: UInt32, backColor: UInt32, borderColor: UInt32, fontName: String, fontHeight: Int32,
                fontWeight: UInt16, unknownWord1: UInt16, unknownWord2: UInt16) {
        self.lines = lines; self.charsPerLine = charsPerLine; self.foreColor = foreColor; self.backColor = backColor; self.borderColor = borderColor
        self.fontName = fontName; self.fontHeight = fontHeight; self.fontWeight = fontWeight; self.unknownWord1 = unknownWord1; self.unknownWord2 = unknownWord2
    }
}

/// Typed, lossless reading and writing of the TTS and balloon blocks.
public enum CharacterMetadataCodec {
    public static let maxString = 65536

    struct Reader {
        let data: [UInt8]
        var position = 0
        var end: Bool { position == data.count }
        var remaining: Int { data.count - position }
        mutating func take(_ count: Int) -> Int? {
            if count < 0 || count > data.count - position { return nil }
            defer { position += count }
            return position
        }
        mutating func u8() -> UInt8? { take(1).map { data[$0] } }
        mutating func u16() -> UInt16? { take(2).map { LE.u16(data, $0) } }
        mutating func i16() -> Int16? { take(2).map { LE.i16(data, $0) } }
        mutating func u32() -> UInt32? { take(4).map { LE.u32(data, $0) } }
        mutating func i32() -> Int32? { take(4).map { LE.i32(data, $0) } }
        mutating func guid() -> AcsGuid? { take(16).map { AcsGuid(bytes: Array(data[$0..<($0 + 16)])) } }
        /// ACS STR: u32 unit count, the units, and a u16 0 terminator only when the count is above 0.
        mutating func string() -> (String?, String?) {
            guard let count = u32() else { return (nil, "Truncated string.") }
            if count == 0 { return ("", nil) }
            if count > UInt32(CharacterMetadataCodec.maxString) { return (nil, "String exceeds 65536 UTF-16 units.") }
            guard let at = take(Int(count) * 2), let terminator = u16() else { return (nil, "Truncated string.") }
            if terminator != 0 { return (nil, "String is not NUL-terminated.") }
            guard let value = UTF16Text.decode(data, at, units: Int(count)) else { return (nil, "String contains unpaired UTF-16 units.") }
            return (value, nil)
        }
    }

    /// Parses a TTS block; returns the problem for truncated data, trailing bytes, a flag other than 0/1 or invalid strings.
    public static func readTts(_ block: [UInt8]) -> (value: TtsMetadata?, problem: String?) {
        var r = Reader(data: block)
        guard let engine = r.guid(), let mode = r.guid(), let speed = r.i32(), let pitch = r.i16(), let flag = r.u8() else { return (nil, "Truncated TTS block.") }
        var voice: TtsVoice?
        if flag > 1 { return (nil, "Unknown TTS flag \(flag).") }
        if flag == 1 {
            guard let language = r.u16() else { return (nil, "Truncated TTS block.") }
            let (text, p1) = r.string(); guard let text else { return (nil, p1 ?? "Truncated TTS block.") }
            guard let gender = r.u16(), let age = r.u16() else { return (nil, "Truncated TTS block.") }
            let (style, p2) = r.string(); guard let style else { return (nil, p2 ?? "Truncated TTS block.") }
            voice = TtsVoice(language: language, languageText: text, gender: gender, age: age, style: style)
        }
        if !r.end { return (nil, "\(r.remaining) unknown bytes after the TTS block.") }
        return (TtsMetadata(engine: engine, mode: mode, speed: speed, pitch: pitch, voice: voice), nil)
    }

    /// Parses a balloon block; returns the problem for truncated data, trailing bytes or invalid strings.
    public static func readBalloon(_ block: [UInt8]) -> (value: BalloonMetadata?, problem: String?) {
        var r = Reader(data: block)
        guard let lines = r.u8(), let chars = r.u8(), let fore = r.u32(), let back = r.u32(), let border = r.u32() else { return (nil, "Truncated balloon block.") }
        let (font, problem) = r.string(); guard let font else { return (nil, problem) }
        guard let height = r.i32(), let weight = r.u16(), let w1 = r.u16(), let w2 = r.u16() else { return (nil, "Truncated balloon block.") }
        if !r.end { return (nil, "\(r.remaining) unknown bytes after the balloon block.") }
        return (BalloonMetadata(lines: lines, charsPerLine: chars, foreColor: fore, backColor: back, borderColor: border, fontName: font,
                                fontHeight: height, fontWeight: weight, unknownWord1: w1, unknownWord2: w2), nil)
    }

    static func writeString(_ w: inout ByteWriter, _ value: String) {
        let units = Array(value.utf16)
        w.u32(UInt32(units.count))
        if !units.isEmpty { for u in units { w.u16(u) }; w.u16(0) }
    }
    public static func write(_ value: TtsMetadata) -> [UInt8] {
        var w = ByteWriter(); w.append(value.engine.bytes); w.append(value.mode.bytes); w.i32(value.speed); w.i16(value.pitch)
        if let v = value.voice { w.u8(1); w.u16(v.language); writeString(&w, v.languageText); w.u16(v.gender); w.u16(v.age); writeString(&w, v.style) } else { w.u8(0) }
        return w.bytes
    }
    public static func write(_ value: BalloonMetadata) -> [UInt8] {
        var w = ByteWriter(); w.u8(value.lines); w.u8(value.charsPerLine); w.u32(value.foreColor); w.u32(value.backColor); w.u32(value.borderColor)
        writeString(&w, value.fontName); w.i32(value.fontHeight); w.u16(value.fontWeight); w.u16(value.unknownWord1); w.u16(value.unknownWord2)
        return w.bytes
    }

    /// The typed TTS view of a character, from its retained `tts` block (nil value when absent).
    public static func tts(_ character: Character) -> (value: TtsMetadata?, problem: String?) {
        guard let block = character.retainedBlocks.first(where: { $0.kind == "tts" }) else { return (nil, nil) }
        return readTts(block.bytes)
    }
    /// The typed balloon view of a character (nil value when absent).
    public static func balloon(_ character: Character) -> (value: BalloonMetadata?, problem: String?) {
        guard let block = character.retainedBlocks.first(where: { $0.kind == "balloon" }) else { return (nil, nil) }
        return readBalloon(block.bytes)
    }
}
