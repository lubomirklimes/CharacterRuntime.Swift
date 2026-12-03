// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
@testable import CharacterRuntimePack

/// Archives that other ZIP readers interpret differently (CharacterPack.md §10.1 rows 1, 4, 6 and 10).
@Suite struct PackAmbiguityTests {
    func code(_ bytes: [UInt8]) throws -> String? { try CharacterPack.open(bytes).error?.code }

    /// An end record of an empty archive whose (empty) central directory is at `offset`.
    func emptyEnd(offset: Int, comment: Int = 0) -> [UInt8] {
        [0x50, 0x4B, 0x05, 0x06, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
         UInt8(offset & 0xFF), UInt8(offset >> 8 & 0xFF), UInt8(offset >> 16 & 0xFF), UInt8(offset >> 24 & 0xFF),
         UInt8(comment & 0xFF), UInt8(comment >> 8)]
    }

    @Test func theLastEndSignatureIsTheEndRecord() throws {
        // A signature that starts inside the end record (on its comment length 0x4B50, the comment starting 05 06): the last signature
        // is that one, and its comment does not end the archive.
        var z = TestPack.zip([TestPack.note])
        z.comment = [0x05, 0x06] + [UInt8](repeating: 0, count: 0x4B50 - 2)
        #expect(try code(z.build()) == "archive-structure")
        // A complete end record of an empty archive as the comment: it is the end record; every entry is unaccounted (row 12).
        z = TestPack.zip([TestPack.note])
        let real = z.build()
        z.comment = emptyEnd(offset: real.count)
        #expect(try code(z.build()) == "archive-structure")
        // A signature in the last 3 bytes cannot hold a whole record.
        z.comment = [0x50, 0x4B, 0x05, 0x06]
        #expect(try code(z.build()) == "archive-structure")
        // Signatures before the end record (in an unknown extra field) do not matter; nor does a comment without a signature.
        z = TestPack.zip([TestPack.note]); z.entries[2].extra = [0x99, 0x99, 22, 0] + emptyEnd(offset: 0)
        z.comment = Array("PK\u{5} not a signature".utf8)
        #expect(try code(z.build()) == nil)
        #expect(ZipReader.lastEndSignature([0x50, 0x4B, 0x05, 0x06, 0x50, 0x4B, 0x05, 0x06, 0]) == 4)
        #expect(ZipReader.lastEndSignature([0x50, 0x4B, 0x05]) == nil)
    }

    @Test func unicodePathFieldIsRefusedInEitherHeader() throws {
        let field: [UInt8] = [0x75, 0x70, 5, 0, 1, 0, 0, 0, 0]
        var z = TestPack.zip([TestPack.note]); z.entries[2].extra = field
        #expect(try code(z.build()) == "unsupported-archive-feature")
        z = TestPack.zip([TestPack.note]); z.entries[2].extra = field; z.entries[2].localExtra = []
        #expect(try code(z.build()) == "unsupported-archive-feature")
        z = TestPack.zip([TestPack.note]); z.entries[2].localExtra = field
        #expect(try CharacterPack.open(z.build()).error?.path == "docs/note.txt")
        #expect(try code(z.build()) == "unsupported-archive-feature")
        // A block header whose data overruns the field still counts.
        z = TestPack.zip([TestPack.note]); z.entries[2].extra = [0x99, 0x99, 0, 0, 0x75, 0x70, 40, 0]
        #expect(try code(z.build()) == "unsupported-archive-feature")
        // Row 4 runs over every record before row 5: the field of a later record wins over an earlier invalid name.
        z = TestPack.zip([TestPack.note]); z.add("../bad.txt", [1]); z.add("later.txt", [1]); z.entries[4].extra = field
        let error = try #require(try CharacterPack.open(z.build()).error)
        #expect(error.code == "unsupported-archive-feature" && error.path == "later.txt")
        // Not a Unicode Path field: the Unicode Comment field and the id inside another block's data.
        z = TestPack.zip([TestPack.note]); z.entries[2].extra = [0x75, 0x63, 5, 0, 1, 0, 0, 0, 0, 0x99, 0x99, 2, 0, 0x75, 0x70]
        #expect(try code(z.build()) == nil)
    }

    @Test func fileTypesUnderEveryHost() throws {
        func entry(_ madeBy: UInt16, _ attributes: UInt32, directory: Bool = false) throws -> String? {
            var z = TestPack.zip([TestPack.note])
            if directory { z.add("docs/", [], deflate: false); z.entries[3].versionMadeBy = madeBy; z.entries[3].externalAttributes = attributes }
            else { z.entries[2].versionMadeBy = madeBy; z.entries[2].externalAttributes = attributes }
            return try code(z.build())
        }
        // A symbolic link under the MS-DOS, NTFS and OS X hosts as under Unix.
        for madeBy: UInt16 in [0x0014, 0x0A14, 0x1314, 0x0314] { #expect(try entry(madeBy, 0xA1FF_0000) == "symlink") }
        #expect(try entry(0x0014, 0x1000_0000) == "invalid-entry")        // FIFO
        #expect(try entry(0x0014, 0xC000_0000) == "invalid-entry")        // socket
        #expect(try entry(0x0014, 0x41ED_0000) == "invalid-entry")        // a directory type on a file entry
        #expect(try entry(0x0014, 0x0000_0010) == "invalid-entry")        // the DOS directory attribute on a file entry
        #expect(try entry(0x0014, 0x81A4_0000, directory: true) == "invalid-entry")
        // Windows-style and other ordinary attributes are accepted.
        #expect(try entry(0x0014, 0x0000_0020) == nil)                    // archive bit
        #expect(try entry(0x0A3F, 0x0000_0001) == nil)                    // read-only, NTFS host
        #expect(try entry(0x0314, 0x81A4_0000) == nil)
        #expect(try entry(0x0014, 0x0000_0010, directory: true) == nil)
        #expect(try entry(0x0314, 0x41ED_0010, directory: true) == nil)
        #expect(try entry(0x0314, 0x41ED_4000, directory: true) == nil)   // ditto
        #expect(try entry(0x0014, 0x41FF_0010, directory: true) == nil)
    }
}
