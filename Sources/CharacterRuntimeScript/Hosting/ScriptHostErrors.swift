// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

// The error types of the script host SDK. Each kind of failure has its own type:
//
// - `ScriptHostMisuseError`: misuse of the SDK by the application (an invalid argument, a call at the wrong time, an object already
//   disposed). It is the Swift counterpart of the .NET argument and `InvalidOperationException`s, and of decision N.11: misuse inside a
//   host callback propagates out of the script host instead of failing the script's call.
// - `ScriptCreateError` / `ScriptStartError`: `createInstance` and `run` refused (script diagnostics and refusal codes, CS §10.1).
// - `ScriptExecutionError`: the run-time error an execution failed with (CS §10.1, §12).
// - `ScriptHostCallError`: thrown by an application's host method to fail the script's call with a host error number (CS §10.2).
// - `ScriptResourceError`: a resource provider's entry failed its integrity or content check (CS §10.3, error 1042 in the script).
// - Runtime request results are the runtime's own (`AgentRequestError`); invalid package input is the pack's (`PackDiagnostic`,
//   `PackInputError`).

/// Misuse of the script host SDK (decision N.11): never a script error. Thrown by public members called with invalid arguments, at a
/// time they are not allowed (a reentrant `advance`, a change of the advance budget during an advance), or on a disposed object. When a
/// host callback (a host method, a property accessor, a resource reader) throws it, it propagates out of the script host's public call
/// that was running instead of becoming error 1060 or 1042 in the script.
public struct ScriptHostMisuseError: Error, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable, Hashable {
        /// An argument is invalid (the .NET `ArgumentException` family).
        case invalidArgument
        /// The call is not allowed in the current state (the .NET `InvalidOperationException`).
        case invalidOperation
        /// The object (script host, instance) was disposed or released.
        case disposed
    }
    public let kind: Kind
    public let message: String
    public init(_ kind: Kind, _ message: String) { self.kind = kind; self.message = message }
    public var description: String { "Script host misuse (\(kind.rawValue)): \(message)" }

    static func argument(_ message: String) -> ScriptHostMisuseError { ScriptHostMisuseError(.invalidArgument, message) }
    static func operation(_ message: String) -> ScriptHostMisuseError { ScriptHostMisuseError(.invalidOperation, message) }
    static func disposed(_ what: String) -> ScriptHostMisuseError { ScriptHostMisuseError(.disposed, "The \(what) is disposed.") }
}

/// `createInstance` refused the script (CharacterScript.md §10.1): its diagnostics and the sorted distinct refusal codes. Thrown by
/// `ScriptCreateResult.get()`.
public struct ScriptCreateError: Error, Sendable, CustomStringConvertible {
    public let diagnostics: [ScriptDiagnostic]
    public let refusals: [String]
    public var description: String { "The script instance was refused: " + refusals.joined(separator: ", ") }
}

/// `run` refused the entry (CharacterScript.md §10.1): the sorted refusal codes (`instance-busy`, `instance-ended`, `unknown-entry`,
/// `argument-missing`, `argument-unknown`, `argument-type`). Thrown by `ScriptStartResult.get()`.
public struct ScriptStartError: Error, Sendable, CustomStringConvertible {
    public let refusals: [String]
    public var description: String { "The entry was refused: " + refusals.joined(separator: ", ") }
}

/// Thrown by a host method handler (or the body of an asynchronous host method) to fail the script's call with a host error
/// (CharacterScript.md §10.2): `number` 20,000 … 29,999, or nil for error 1060. Any other error a handler throws is error 1060.
public struct ScriptHostCallError: Error, Sendable, CustomStringConvertible {
    public let number: Int?
    public init(_ number: Int? = nil) { self.number = number }
    public var description: String { number.map { "Host error \($0)" } ?? "Host call failed" }
}

/// A resource entry failed its integrity or content check when read (CharacterPack.md §10.2): error 1042 in the script.
public struct ScriptResourceError: Error, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// A defect of the host adapter (never expected): propagates out of the script host as a host fault.
struct ScriptHostFault: Error, CustomStringConvertible {
    let description: String
}
