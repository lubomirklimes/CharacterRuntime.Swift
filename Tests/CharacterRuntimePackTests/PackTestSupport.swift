// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import CZlib
import CryptoKit
@testable import CharacterRuntimePack

/// Raw DEFLATE with the system zlib (window bits −15), for synthetic test streams.
enum TestDeflate {
    static func compress(_ data: [UInt8], level: Int32 = 6, finish: Bool = true) -> [UInt8] {
        var stream = z_stream()
        precondition(deflateInit2_(&stream, level, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK)
        defer { deflateEnd(&stream) }
        var input = data
        var output = [UInt8](repeating: 0, count: data.count + 1024)
        var produced = 0
        input.withUnsafeMutableBufferPointer { inBuf in
            stream.next_in = inBuf.baseAddress
            stream.avail_in = uInt(inBuf.count)
            output.withUnsafeMutableBufferPointer { outBuf in
                stream.next_out = outBuf.baseAddress
                stream.avail_out = uInt(outBuf.count)
                _ = deflate(&stream, finish ? Z_FINISH : Z_SYNC_FLUSH)
                produced = outBuf.count - Int(stream.avail_out)
            }
        }
        return Array(output[0..<produced])
    }
}

/// LSB-first bit writer for hand-made DEFLATE streams.
struct DeflateBits {
    var bytes = [UInt8]()
    var bit = 0
    mutating func put(_ value: Int, _ count: Int) {
        for i in 0..<count {
            if bit >> 3 >= bytes.count { bytes.append(0) }
            if (value >> i) & 1 != 0 { bytes[bit >> 3] |= UInt8(1 << (bit & 7)) }
            bit += 1
        }
    }
    /// A Huffman code, written most significant bit first.
    mutating func code(_ value: Int, _ length: Int) { for i in (0..<length).reversed() { put((value >> i) & 1, 1) } }
}

func sha256Hex(_ bytes: [UInt8]) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

/// A minimal ZIP writer for synthetic packages (no data descriptors unless asked).
struct TestZip {
    struct Entry {
        var name: String
        var data: [UInt8]
        var deflate = true
        var versionMadeBy: UInt16 = 20
        var externalAttributes: UInt32 = 0
        var flags: UInt16 = 0
        var method: UInt16? = nil
        var extra: [UInt8] = []
        /// The local header's extra field when it differs from the central one.
        var localExtra: [UInt8]? = nil
        /// Overrides the compressed bytes (to inject malformed DEFLATE).
        var rawCompressed: [UInt8]? = nil
        /// Overrides the declared uncompressed size.
        var declaredSize: Int? = nil
    }
    var entries: [Entry] = []
    var comment: [UInt8] = []

    mutating func add(_ name: String, _ data: [UInt8], deflate: Bool = true) { entries.append(Entry(name: name, data: data, deflate: deflate)) }

    func build() -> [UInt8] {
        var out = [UInt8](), central = [UInt8]()
        func u16(_ v: UInt16, _ to: inout [UInt8]) { to.append(UInt8(v & 0xFF)); to.append(UInt8(v >> 8)) }
        func u32(_ v: UInt32, _ to: inout [UInt8]) { for i in 0..<4 { to.append(UInt8(truncatingIfNeeded: v >> (8 * UInt32(i)))) } }
        for e in entries {
            let compressed = e.rawCompressed ?? (e.deflate ? TestDeflate.compress(e.data) : e.data)
            let method: UInt16 = e.method ?? (e.deflate ? 8 : 0)
            let crc = Crc32.compute(e.data)
            let name = Array(e.name.utf8)
            let size = UInt32(e.declaredSize ?? e.data.count)
            let offset = UInt32(out.count)
            u32(0x04034b50, &out); u16(20, &out); u16(e.flags, &out); u16(method, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(UInt32(compressed.count), &out); u32(size, &out); u16(UInt16(name.count), &out); u16(UInt16((e.localExtra ?? e.extra).count), &out)
            out += name; out += e.localExtra ?? e.extra; out += compressed
            u32(0x02014b50, &central); u16(e.versionMadeBy, &central); u16(20, &central); u16(e.flags, &central); u16(method, &central)
            u16(0, &central); u16(0, &central); u32(crc, &central); u32(UInt32(compressed.count), &central); u32(size, &central)
            u16(UInt16(name.count), &central); u16(UInt16(e.extra.count), &central); u16(0, &central); u16(0, &central); u16(0, &central)
            u32(e.externalAttributes, &central); u32(offset, &central); central += name; central += e.extra
        }
        let centralOffset = UInt32(out.count)
        out += central
        u32(0x06054b50, &out); u16(0, &out); u16(0, &out); u16(UInt16(entries.count), &out); u16(UInt16(entries.count), &out)
        u32(UInt32(central.count), &out); u32(centralOffset, &out); u16(UInt16(comment.count), &out); out += comment
        return out
    }
}

/// A valid package: a manifest declaring the given resources (text/plain unless named otherwise) and no characters, one script.
enum TestPack {
    static let script = Array("Version 1.0\nPublic Sub Main()\nEnd Sub\n".utf8)

    static func manifest(resources: [(id: String, path: String, type: String, data: [UInt8])], extraScripts: Bool = true) -> [UInt8] {
        var items = [String]()
        for r in resources {
            items.append("{\"id\":\"\(r.id)\",\"type\":\"\(r.type)\",\"path\":\"\(r.path)\",\"size\":\(r.data.count),\"sha256\":\"\(sha256Hex(r.data))\"}")
        }
        let scripts = "\"requires\":{\"characterScript\":\"1.0\"},\"scripts\":[{\"id\":\"main\",\"path\":\"scripts/main.charscript\",\"size\":\(script.count),\"sha256\":\"\(sha256Hex(script))\",\"entries\":[\"Main\"]}],"
        return Array("{\"characterpack\":\"1.0\",\"id\":\"org.example.test\",\"version\":\"1.0.0\",\"name\":\"Test\",\(scripts)\"characters\":[],\"resources\":[\(items.joined(separator: ","))]}".utf8)
    }

    /// A ZIP with the manifest, the script and the resources.
    static func zip(_ resources: [(id: String, path: String, type: String, data: [UInt8])], deflate: Bool = true) -> TestZip {
        var z = TestZip()
        z.add("characterpack.json", manifest(resources: resources))
        z.add("scripts/main.charscript", script, deflate: deflate)
        for r in resources { z.add(r.path, r.data, deflate: deflate) }
        return z
    }

    static let note = (id: "note", path: "docs/note.txt", type: "text/plain", data: Array("Hello, CharacterPack.".utf8))
    static func basic() -> [UInt8] { zip([note]).build() }
}

/// The shared conformance inputs (base64 archives).
enum FixtureArchives {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance/pack/inputs")
    static func load(_ name: String) throws -> [UInt8] {
        let text = try String(contentsOf: root.appendingPathComponent(name + ".b64"), encoding: .utf8)
        return [UInt8](Data(base64Encoded: text.filter { !$0.isWhitespace })!)
    }
}
