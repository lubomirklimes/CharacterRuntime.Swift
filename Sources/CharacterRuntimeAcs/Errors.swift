// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A format failure of a character file or one of its records. `code` is the portable error code of the conformance
/// specification (for example `bounds`, `compression`, `palette`); `message` is diagnostic text and not a contract.
public struct AcsFormatError: Error, CustomStringConvertible, Sendable, Equatable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
    /// True for image codes that describe a damaged or unsupported image block: the image and the layers in front of it are not
    /// drawn (CharacterRuntime rule).
    public var isUndecodableImage: Bool {
        ["compression", "image-bounds", "image-length", "unsupported-image", "palette"].contains(code)
    }
    public var description: String { "\(code): \(message)" }
}

/// A valid request for something the runtime does not support (an unsupported codec, a refused construct).
public struct UnsupportedError: Error, CustomStringConvertible, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { "not supported: \(message)" }
}

/// A malformed argument or malformed data of a supported kind (for example a truncated WAVE chunk), or API misuse.
public struct InvalidArgumentError: Error, CustomStringConvertible, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { "invalid argument: \(message)" }
}

/// An operation that is not valid in the current state.
public struct InvalidOperationError: Error, CustomStringConvertible, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { "invalid operation: \(message)" }
}
