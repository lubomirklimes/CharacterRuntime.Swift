// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeAcs

/// The character file formats CharacterRuntime reads.
public enum CharacterFormat: String, Sendable { case unknown, acs2, acs15 }

/// The character input of the runtime: playback metadata plus on-demand images and sounds of an opened document.
public protocol CharacterSource: AnyObject, Sendable {
    var character: Character { get }
    /// Where the character came from (diagnostics only).
    var source: String { get }
    var format: CharacterFormat { get }
    var document: AcsDocumentProtocol { get }
    /// Sound `index` as playable data.
    func readSound(_ index: Int) throws -> WaveAudio
    /// Animations the source names but cannot provide (damaged ACS 1.5 streams), by name, with the reason.
    var unavailableAnimations: [String: String] { get }
}

/// A compiled ACS 2.x file as a runtime character source.
public final class AcsCharacterSource: CharacterSource {
    public let acsDocument: AcsDocument
    public init(_ document: AcsDocument) { acsDocument = document }
    public var document: AcsDocumentProtocol { acsDocument }
    public var character: Character { acsDocument.character }
    public var source: String { acsDocument.source }
    public var format: CharacterFormat { .acs2 }
    public func readSound(_ index: Int) throws -> WaveAudio { try acsDocument.readSound(index) }
    public var unavailableAnimations: [String: String] { [:] }
}

/// An ACS 1.5 character as a runtime character source, played directly through the same scheduler, composition and audio as ACS 2.x.
public final class Acs15CharacterSource: CharacterSource {
    public let legacyDocument: Acs15Document
    public let unavailableAnimations: [String: String]
    public init(_ document: Acs15Document) {
        legacyDocument = document
        var u = [String: String]()
        for e in document.unavailable { u[e.name] = "Animation '\(e.name)' is unavailable: stream \(e.streamName) is damaged (\(e.category): \(e.message))" }
        unavailableAnimations = u
    }
    public var document: AcsDocumentProtocol { legacyDocument }
    public var character: Character { legacyDocument.character }
    public var source: String { legacyDocument.source }
    public var format: CharacterFormat { .acs15 }
    public func readSound(_ index: Int) throws -> WaveAudio { try legacyDocument.readSound(index) }
}

/// Opens a character file of either supported format, detected by its leading signature bytes.
public enum CharacterFile {
    public static func detect(_ head: [UInt8]) -> CharacterFormat {
        if Acs15Reader.isCandidate(head) { return .acs15 }
        if AcsReader.hasSignature(head) { return .acs2 }
        return .unknown
    }
    /// Opens a character from bytes in memory. `sourceName` only labels diagnostics.
    public static func open(_ bytes: [UInt8], sourceName: String, limits: DecodeLimits = DecodeLimits()) throws -> CharacterSource {
        detect(bytes) == .acs15 ? Acs15CharacterSource(try Acs15Document(bytes: bytes, source: sourceName, limits: limits))
            : AcsCharacterSource(try AcsDocument(bytes: bytes, source: sourceName, limits: limits))
    }
    /// Opens a character file.
    public static func open(contentsOf url: URL, limits: DecodeLimits = DecodeLimits()) throws -> CharacterSource {
        try open(try CharacterFiles.readBounded(url), sourceName: url.path, limits: limits)
    }
}
