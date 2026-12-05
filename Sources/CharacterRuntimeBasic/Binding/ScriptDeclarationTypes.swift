// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

// Declaration facts shared by the semantic model (CharacterScript.md §16.7) and the debugger's inspection (§16.6).

/// How a parameter is passed (§7.4): `ByVal`, `ByRef`, or an array parameter (always a reference, §5.2). The raw value is the spelling
/// of §16.6 and §16.7.
public enum ScriptParameterPassing: String, Sendable, Hashable {
    case byVal = "ByVal"
    case byRef = "ByRef"
    case array
}

/// One dimension of an array: its lower and upper bound (inclusive).
public struct ScriptArrayBound: Sendable, Hashable, CustomStringConvertible {
    public let lower: Int
    public let upper: Int

    public init(lower: Int, upper: Int) { self.lower = lower; self.upper = upper }

    /// The number of elements of the dimension.
    public var length: Int64 { Int64(upper) - Int64(lower) + 1 }
    public var description: String { "\(lower) To \(upper)" }
}
