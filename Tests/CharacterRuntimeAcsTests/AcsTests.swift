// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeAcs
import CharacterRuntimeCore
import CharacterRuntimeTestSupport

/// LSB-first bit writer for hand-made LZ streams.
struct BitWriter {
    var bytes: [UInt8] = [0]
    var bit = 8
    mutating func put(_ value: Int, _ count: Int) {
        for i in 0..<count {
            if bit >> 3 >= bytes.count { bytes.append(0) }
            if (value >> i) & 1 != 0 { bytes[bit >> 3] |= UInt8(1 << (bit & 7)) }
            bit += 1
        }
    }
    mutating func literal(_ b: UInt8) { put(0, 1); put(Int(b), 8) }
    /// A near back-reference (distance 1…64) with length 2…: class bits 1,0, distance − 1, then the length prefix.
    mutating func near(distance: Int, length: Int) {
        put(1, 1); put(0, 1); put(distance - 1, 6)
        var k = 0; while (1 << (k + 1)) + 1 <= length { k += 1 }
        let rest = length - 1 - (1 << k)
        for _ in 0..<k { put(1, 1) }; put(0, 1); put(rest, k)
    }
    func finish() -> [UInt8] { bytes + [UInt8](repeating: 0xFF, count: 8) }
}

func conformanceInput(_ name: String) throws -> [UInt8] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(contentsOf: root.appendingPathComponent("conformance/inputs/\(name).b64"), encoding: .utf8)
    return [UInt8](Data(base64Encoded: text.filter { !$0.isWhitespace })!)
}

@Suite struct BinaryReaderTests {
    @Test func littleEndianValues() {
        let b: [UInt8] = [0x34, 0x12, 0xFF, 0xFF, 0x78, 0x56, 0x34, 0x12]
        #expect(LE.u16(b, 0) == 0x1234)
        #expect(LE.i16(b, 2) == -1)
        #expect(LE.u32(b, 4) == 0x1234_5678)
        #expect(LE.u64(b, 0) == 0x1234_5678_FFFF_1234)
    }
    @Test func strictUtf16RefusesUnpairedSurrogates() {
        #expect(UTF16Text.decode([0x48, 0xD83D, 0xDE00]) == "H😀")
        #expect(UTF16Text.decode([0xD83D]) == nil)
        #expect(UTF16Text.decode([0xDE00, 0x41]) == nil)
    }
    @Test func guidTextUsesWindowsMemoryOrder() {
        let g = AcsGuid(bytes: Array(0..<16))
        #expect(g.description == "03020100-0504-0706-0809-0a0b0c0d0e0f")
    }
    @Test func ordinalComparisons() {
        #expect(OrdinalText.equalsIgnoringCase("Greet", "gREET"))
        #expect(!OrdinalText.equalsIgnoringCase("é", "e\u{301}")) // no normalization: different code units
        #expect(OrdinalText.less("B", "a"))
        #expect(OrdinalText.equalsIgnoringCase("ěšč", "ĚŠČ"))
    }
}

@Suite struct AcsHeaderTests {
    @Test func parsesSyntheticCharacter() throws {
        var acs = SyntheticAcs.runtime()
        acs.style = 0x0000_0110
        let c = try AcsReader.read(acs.build())
        #expect(c.major == 2 && c.minor == 1)
        #expect(c.width == 4 && c.height == 4)
        #expect(c.names.first?.name == "Synthetic")
        #expect(c.animations.map(\.name).prefix(2) == ["Greet", "Wave"])
        #expect(c.animations[1].frames[0].branches == [UInt32(2) | UInt32(50) << 16])
        #expect(c.states.map(\.name).contains("IdlingLevel1"))
        #expect(c.images.count == 4 && c.sounds.count == 1)
        #expect(c.stateKey("speaking") == "Speaking")
    }
    @Test func rejectsBadSignatureAndTruncation() throws {
        let bytes = SyntheticAcs.runtime().build()
        var bad = bytes; bad[0] = 0
        #expect(throws: AcsFormatError("signature", "Expected ACS signature C3 AB CD AB.")) { try AcsReader.read(bad) }
        let acf = [0xC4, 0xAB, 0xCD, 0xAB] + Array(bytes[4...])
        #expect(code { try AcsReader.read(acf) } == "unsupported-format")
        #expect(code { try AcsReader.read(Array(bytes.prefix(20))) } == "bounds")
        #expect(code { try AcsReader.read([]) } == "bounds")
    }
    @Test func rejectsInvalidLocatorsAndDuplicateStates() throws {
        var bytes = SyntheticAcs.runtime().build()
        LE.put32(&bytes, 4, UInt32(bytes.count + 10))
        #expect(code { try AcsReader.read(bytes) } == "bounds")
        var dup = SyntheticAcs.runtime(); dup.states.append(("Showing", ["Show"]))
        #expect(code { try AcsReader.read(dup.build()) } == "duplicate-state")
        var badImage = SyntheticAcs.runtime(); badImage.animations[0].frames[0].layers = [(99, 0, 0)]
        #expect(code { try AcsReader.read(badImage.build()) } == "asset-reference")
    }
    @Test func statesThatDifferInCaseAreDistinct() throws {
        var acs = SyntheticAcs.runtime(); acs.states.append(("showing", ["Hide"]))
        let c = try AcsReader.read(acs.build())
        #expect(c.states.filter { OrdinalText.equalsIgnoringCase($0.name, "Showing") }.count == 2)
        #expect(c.stateKey("SHOWING") == "Showing") // the first in file order
    }
    @Test func balloonAndTtsMetadataRoundTrip() {
        let tts = TtsMetadata(engine: AcsGuid(bytes: Array(0..<16)), mode: .empty, speed: -1, pitch: 120,
                              voice: TtsVoice(language: 0x0405, languageText: "Czech", gender: 2, age: 30, style: ""))
        let block = CharacterMetadataCodec.write(tts)
        #expect(CharacterMetadataCodec.readTts(block).value == tts)
        #expect(CharacterMetadataCodec.readTts(block + [0]).problem != nil)
        let balloon = BalloonMetadata(lines: 2, charsPerLine: 30, foreColor: 0, backColor: 0xE1FFFF, borderColor: 0, fontName: "Tahoma", fontHeight: -13,
                                      fontWeight: 400, unknownWord1: 0, unknownWord2: 1)
        #expect(CharacterMetadataCodec.readBalloon(CharacterMetadataCodec.write(balloon)).value == balloon)
    }
    @Test func conformanceBaselineParses() throws {
        let doc = try AcsDocument(bytes: try conformanceInput("baseline"), source: "baseline")
        #expect(doc.character.major == 2)
        #expect(!doc.character.animations.isEmpty)
        for i in 0..<doc.character.images.count { _ = try? doc.decodeImage(UInt32(i)) }
    }
}

@Suite struct CompressionTests {
    @Test func decodesLiteralsAndOverlappingBackReference() throws {
        var w = BitWriter(); w.literal(0x61); w.literal(0x62); w.near(distance: 2, length: 4)
        let out = try ImageCompression.decode(w.finish(), targetSize: 6)
        #expect(out == Array("ababab".utf8))
    }
    @Test func runOfOneByte() throws {
        var w = BitWriter(); w.literal(7); w.near(distance: 1, length: 9)
        #expect(try ImageCompression.decode(w.finish(), targetSize: 10) == [UInt8](repeating: 7, count: 10))
    }
    @Test func refusesMalformedStreams() {
        var w = BitWriter(); w.literal(1); w.near(distance: 5, length: 2)
        #expect(code { try ImageCompression.decode(w.finish(), targetSize: 3) } == "compression") // distance beyond output
        #expect(code { try ImageCompression.decode([1, 0, 0, 255, 255, 255, 255, 255], targetSize: 1) } == "compression") // header byte
        #expect(code { try ImageCompression.decode([0, 0, 0], targetSize: 1) } == "compression") // too short
        var t = BitWriter(); t.literal(1)
        #expect(code { try ImageCompression.decode(t.finish(), targetSize: 100) } == "compression") // truncated
        #expect(code { try ImageCompression.decode(t.finish(), targetSize: ImageCompression.maxDecodedBytes + 1) } == "compression")
    }
    @Test func completeStreamModeRequiresEndMarker() throws {
        var w = BitWriter(); w.literal(9)
        w.put(1, 1); w.put(1, 1); w.put(1, 1); w.put(1, 1); w.put(0xFFFFF, 20) // end marker
        while w.bit & 7 != 0 { w.put(1, 1) } // 1-padding to the byte boundary
        let stream = w.finish()
        #expect(try ImageCompression.decode(stream, targetSize: 1, requireCompleteStream: true) == [9])
        var x = BitWriter(); x.literal(9); x.literal(1)
        #expect(code { try ImageCompression.decode(x.finish(), targetSize: 1, requireCompleteStream: true) } == "compression")
    }
}

@Suite struct ImageTests {
    @Test func paletteConversionAndTransparency() throws {
        var acs = SyntheticAcs()
        acs.images = [SyntheticImage(width: 3, height: 2, indices: [0, 1, 2, 3, 0, 1])]
        acs.animations = [SyntheticAnimation("A", frames: [SyntheticFrame()])]
        let doc = try AcsDocument(bytes: acs.build(), source: "t")
        let rgba = try doc.decodeImage(0)
        #expect(rgba.width == 3 && rgba.height == 2)
        #expect(Array(rgba.pixels[0..<4]) == [0, 0, 0, 0]) // the key index is transparent black
        #expect(Array(rgba.pixels[4..<8]) == [0xFF, 0, 0, 255]) // 0x00FF0000 = red
        #expect(Array(rgba.pixels[8..<12]) == [0, 0xFF, 0, 255])
        #expect(Array(rgba.pixels[12..<16]) == [0, 0, 0xFF, 255])
        let indexed = try doc.decodeIndexedImage(0)
        #expect(indexed.stride == 4 && indexed.visibleIndices() == [0, 1, 2, 3, 0, 1])
    }
    @Test func indexOutsidePaletteIsUndecodable() throws {
        var acs = SyntheticAcs()
        acs.palette = [0, 0x00FFFFFF]
        acs.images = [SyntheticImage(width: 2, height: 1, indices: [1, 5])]
        acs.animations = [SyntheticAnimation("A", frames: [SyntheticFrame()])]
        let doc = try AcsDocument(bytes: acs.build(), source: "t")
        do { _ = try doc.decodeImage(0); Issue.record("The image decoded.") }
        catch let error as AcsFormatError { #expect(error.code == "palette" && error.isUndecodableImage) }
    }
    @Test func compositionPaintsLayerZeroInFront() throws {
        var acs = SyntheticAcs()
        acs.images = [.filled(2, 2, 1), .filled(4, 4, 2)]
        acs.animations = [SyntheticAnimation("A", frames: [SyntheticFrame(layers: [(0, 1, 1), (1, 0, 0)])])]
        let source = AcsCharacterSource(try AcsDocument(bytes: acs.build(), source: "t"))
        let bitmap = try CharacterResources(source: source).composeFrame(0, 0)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(bitmap.pixels[((y * 4 + x) * 4)..<((y * 4 + x) * 4 + 4)]) }
        #expect(pixel(0, 0) == [0, 0xFF, 0, 255]) // layer 1 (green) behind
        #expect(pixel(1, 1) == [0xFF, 0, 0, 255]) // layer 0 (red) in front, offset (1, 1)
        #expect(pixel(3, 3) == [0, 0xFF, 0, 255])
    }
    @Test func mouthOverlayReplacesBodyAndRespectsEligibility() throws {
        let record = MouthOverlayRecord(type: 3, replaceFlag: 1, imageIndex: 0, x: 0, y: 0, unknownX: 0, unknownY: 0)
        let records = try MouthOverlayRecord.read(record.bytes)
        #expect(records == [record])
        #expect(MouthEligibility.check(records, shape: 3, layerCount: 1, imageCount: 2).canDraw)
        #expect(MouthEligibility.check(records, shape: 2, layerCount: 1, imageCount: 2).refusal == "mouth-shape-missing")
        #expect(MouthEligibility.check(records, shape: 3, layerCount: 0, imageCount: 2).refusal == "mouth-no-layers")
        #expect(MouthEligibility.check(records, shape: 7, layerCount: 1, imageCount: 2).refusal == "mouth-shape")
        #expect(MouthEligibility.check(records + records, shape: 3, layerCount: 1, imageCount: 2).refusal == "mouth-shape-duplicate")
        let far = MouthOverlayRecord(type: 3, replaceFlag: 0, imageIndex: 70_000, x: 0, y: 0, unknownX: 0, unknownY: 0)
        #expect(MouthEligibility.check([far], shape: 3, layerCount: 1, imageCount: 2).refusal == "mouth-image-out-of-range")
        let flag = MouthOverlayRecord(type: 3, replaceFlag: 2, imageIndex: 0, x: 0, y: 0, unknownX: 0, unknownY: 0)
        #expect(MouthEligibility.check([flag], shape: 3, layerCount: 1, imageCount: 2).refusal == "mouth-replace-flag")
        #expect(code { try MouthOverlayRecord.read([1, 2, 3]) } == "mouth-record")
    }
}

@Suite struct AudioDecodingTests {
    func riff(tag: UInt16, channels: UInt16, rate: UInt32, align: UInt16, bits: UInt16, fmtExtra: [UInt8] = [], data: [UInt8]) -> [UInt8] {
        var w = ByteWriter()
        let fmtSize = 16 + fmtExtra.count
        w.ascii("RIFF"); w.u32(UInt32(4 + 8 + fmtSize + 8 + data.count + (data.count & 1))); w.ascii("WAVE")
        w.ascii("fmt "); w.u32(UInt32(fmtSize)); w.u16(tag); w.u16(channels); w.u32(rate); w.u32(rate * UInt32(align)); w.u16(align); w.u16(bits)
        w.append(fmtExtra)
        w.ascii("data"); w.u32(UInt32(data.count)); w.append(data); if data.count & 1 == 1 { w.u8(0) }
        return w.bytes
    }
    @Test func pcm8And16() throws {
        let p16 = try WaveAudio.read(SyntheticAcs.pcm16(ms: 100))
        #expect(p16.sampleRate == 8000 && p16.bitsPerSample == 16 && abs(p16.durationMs - 100) < 1e-9)
        let p8 = try WaveAudio.read(riff(tag: 1, channels: 1, rate: 8000, align: 1, bits: 8, data: [0x80, 0x00, 0xFF, 0x80]))
        #expect(p8.pcm16Samples() == [0, 0, 0, 0x80, 0x00, 0x7F, 0, 0])
    }
    @Test func g711AndFloat() throws {
        #expect(WaveCodecs.muLawToPcm(0xFF) == 0 && WaveCodecs.muLawToPcm(0x00) == -32124)
        #expect(WaveCodecs.aLawToPcm(0xD5) == 8 && WaveCodecs.aLawToPcm(0x2A) == -32256)
        #expect(WaveCodecs.floatToPcm(1.0) == 32767 && WaveCodecs.floatToPcm(-1.0) == -32768 && WaveCodecs.floatToPcm(.nan) == 0)
        #expect(WaveCodecs.floatToPcm(0.5 / 32768) == 0) // half to even
        let mu = try WaveAudio.read(riff(tag: 7, channels: 1, rate: 8000, align: 1, bits: 8, data: [0xFF, 0x00]))
        #expect(mu.sourceCodec == 7 && mu.bitsPerSample == 16 && mu.pcm16Samples()?.count == 4)
        var floats = ByteWriter(); floats.u32(Float(0.25).bitPattern); floats.u32(Float(-0.25).bitPattern)
        let f = try WaveAudio.read(riff(tag: 3, channels: 1, rate: 8000, align: 4, bits: 32, data: floats.bytes))
        #expect(f.pcm16Samples() == [0x00, 0x20, 0x00, 0xE0])
    }
    @Test func imaAdpcmBlock() throws {
        // One mono block: header (predictor 0, index 0) and 4 bytes = 8 samples; samples per block = 1 + 4 × 2 = 9.
        var extra = ByteWriter(); extra.u16(2); extra.u16(9)
        let block: [UInt8] = [0, 0, 0, 0, 0x77, 0x77, 0x77, 0x77]
        let wave = try WaveAudio.read(riff(tag: 0x11, channels: 1, rate: 8000, align: 8, bits: 4, fmtExtra: extra.bytes, data: block))
        #expect(wave.sourceCodec == 0x11 && wave.channels == 1)
        #expect((wave.pcm16Samples()?.count ?? 0) == 9 * 2)
    }
    @Test func unsupportedAndMalformed() {
        #expect(throws: UnsupportedError.self) { try WaveAudio.read(riff(tag: 0x31, channels: 1, rate: 8000, align: 65, bits: 0, data: [1])) }
        #expect(throws: UnsupportedError.self) { try WaveAudio.read(Array("not a wave file".utf8)) }
        #expect(throws: InvalidArgumentError.self) { try WaveAudio.read(riff(tag: 1, channels: 1, rate: 8000, align: 2, bits: 16, data: [1, 2, 3])) }
    }
}

@Suite struct Acs15Tests {
    @Test func compoundFileRejectsGarbage() {
        #expect(code { try CompoundFile([UInt8](repeating: 0, count: 600)) } == "container")
        #expect(code { try Acs15Reader.open([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) } == "container")
    }
    @Test func opensVersion131AndPlays() throws {
        let source = try CharacterFile.open(try conformanceInput("acs15-fixture131"), sourceName: "acs15")
        #expect(source.format == .acs15)
        let c = source.character
        #expect(c.major == 1 && c.minor == 31)
        #expect(!c.animations.isEmpty)
        let resources = CharacterResources(source: source)
        let a = c.animations.firstIndex { !$0.frames.isEmpty && !$0.frames[0].layers.isEmpty }!
        let bitmap = try resources.composeFrame(a, 0)
        #expect(bitmap.width == Int(c.width))
    }
    @Test func damagedStreamsAreReportedNotFatal() throws {
        let source = try CharacterFile.open(try conformanceInput("acs15-damaged131"), sourceName: "damaged")
        #expect(!source.unavailableAnimations.isEmpty)
    }
    @Test func truncatedFileIsAContainerError() throws {
        let bytes = try conformanceInput("acs15-plain131")
        #expect(throws: AcsFormatError.self) { try CharacterFile.open(Array(bytes.prefix(700)), sourceName: "t") }
    }
}

/// The code of the AcsFormatError thrown by `body`, or nil.
func code(_ body: () throws -> Any) -> String? {
    do { _ = try body(); return nil } catch let e as AcsFormatError { return e.code } catch { return "other" }
}
