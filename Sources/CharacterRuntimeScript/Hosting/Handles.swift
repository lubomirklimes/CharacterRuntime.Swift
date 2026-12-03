// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A character as a script instance holds it (CharacterScript.md §8.1, §8.2): one handle per agent per instance, so `Is`, leases and
/// subscriptions compare agents; a new handle after `Unload` and a new `LoadCharacter`.
final class CharacterHandle: ScriptObject {
    var kind: ObjectKind { .character }
    /// The character's `Name` (§8.3): the binding name or the id passed to `LoadCharacter`; also `Err.Source`.
    let sourceName: String
    let agent: CharacterAgent
    let hostBound: Bool
    var unloaded = false
    init(_ agent: CharacterAgent, _ name: String, hostBound: Bool) { self.agent = agent; sourceName = name; self.hostBound = hostBound }
}

/// A resource as a script instance holds it (§10.3): one handle per id per instance.
final class ResourceHandle: ScriptObject {
    var kind: ObjectKind { .resource }
    var sourceName: String { resource.id }
    let resource: ScriptResource
    init(_ resource: ScriptResource) { self.resource = resource }
}

/// A bound host object as a script instance holds it (§10.2); `Err.Source` is the binding name.
final class HostObjectHandle: ScriptObject {
    var kind: ObjectKind { .host }
    let sourceName: String
    let target: ScriptHostObject
    init(_ binding: String, _ target: ScriptHostObject) { sourceName = binding; self.target = target }
}

/// A request a script submitted (§8.3, §9.6): the owner (instance, execution, branch), the operation the submitting statement waits for,
/// and whether a cancellation of it is the owner's own (its execution's cancellation, `Stop`, `StopAll` or `Interrupt:=True` of the same
/// execution), which completes the wait without error 1020.
final class RequestRecord {
    let sequence: Int64
    let request: AgentRequest
    let character: CharacterHandle
    let instance: ScriptHostInstance
    let execution: ScriptHostExecution
    let branch: ScriptFiber
    let statement: Int
    /// `PlayState`: the statement resumes when the request starts (or ends without starting).
    let waitsForStart: Bool
    var operation: ScriptOperation?
    var ownCancel = false
    init(_ sequence: Int64, _ request: AgentRequest, _ character: CharacterHandle, _ instance: ScriptHostInstance, _ execution: ScriptHostExecution,
         _ branch: ScriptFiber, _ statement: Int, _ waitsForStart: Bool) {
        self.sequence = sequence; self.request = request; self.character = character; self.instance = instance; self.execution = execution
        self.branch = branch; self.statement = statement; self.waitsForStart = waitsForStart
    }
}
