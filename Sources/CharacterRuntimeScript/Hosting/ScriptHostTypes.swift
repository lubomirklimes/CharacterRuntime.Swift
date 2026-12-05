// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// What a host binds for one script instance (CharacterScript.md §10.1 `createInstance`): the agents `HostCharacter` names (§8.1), the
/// host objects `HostObject` names (§10.2), extra interface descriptions, and the resolver of `LoadCharacter`, `LoadResource` and
/// `LoadResString` (§8.1, §10.3). Binding names are data and are compared exactly (Unicode scalar by scalar, never by canonical
/// equivalence or case). A value: `createInstance` takes a snapshot, so later changes do not affect existing instances.
public struct ScriptBindings {
    /// `HostCharacter("name")` → an agent of the script host's `AgentHost` (host-bound: the script never unloads it), in binding order.
    public private(set) var characters: [(name: String, agent: CharacterAgent)] = []
    /// `HostObject("name")` → a host object, in binding order; its interface description is part of the validation environment.
    public private(set) var hostObjects: [(name: String, object: ScriptHostObject)] = []
    /// Interface descriptions of host types the script may declare without a bound object (§10.2).
    public var interfaces: [ScriptInterfaceDescription] = []
    /// The resolver of character and resource ids; nil resolves nothing (errors 1031 and 1040).
    public var resolver: ScriptResolver?
    /// The characters the resolver offers, with their animation and state names (§8.1, §10.1). When set, `createInstance` resolves
    /// `LoadCharacter` ids and the animation and state names used on them against this list: an unresolved name is a diagnostic and no
    /// instance is created (§14). Nil: not checked (resolution failures are run-time errors, 1031).
    public var characterDescriptions: [ScriptCharacterDescription]?
    /// The resources the resolver offers (id, media type, language, declared duration; §10.3). When set, unresolved `LoadResource` and
    /// `LoadResString` ids refuse the instance; nil: not checked (error 1040 at run time).
    public var resourceDescriptions: [ScriptResourceDescription]?

    public init(resolver: ScriptResolver? = nil, characterDescriptions: [ScriptCharacterDescription]? = nil,
                resourceDescriptions: [ScriptResourceDescription]? = nil) {
        self.resolver = resolver; self.characterDescriptions = characterDescriptions; self.resourceDescriptions = resourceDescriptions
    }

    /// Binds `HostCharacter(name)` to `agent`; a binding with exactly the same name is replaced.
    public mutating func bindCharacter(_ name: String, to agent: CharacterAgent) {
        if let i = characters.firstIndex(where: { ExactName.equal($0.name, name) }) { characters[i].agent = agent }
        else { characters.append((name, agent)) }
    }

    /// Binds `HostObject(name)` to `object`; a binding with exactly the same name is replaced.
    public mutating func bindHostObject(_ name: String, to object: ScriptHostObject) {
        if let i = hostObjects.firstIndex(where: { ExactName.equal($0.name, name) }) { hostObjects[i].object = object }
        else { hostObjects.append((name, object)) }
    }

    /// The agent bound under exactly `name`, or nil.
    public func character(named name: String) -> CharacterAgent? { characters.first { ExactName.equal($0.name, name) }?.agent }
    /// The host object bound under exactly `name`, or nil.
    public func hostObject(named name: String) -> ScriptHostObject? { hostObjects.first { ExactName.equal($0.name, name) }?.object }
}

/// The host's resolver (CharacterScript.md §8.1, §10.3; for a script from a package `PackScripts` builds it, CharacterPack.md §6.3):
/// character sources by id for `LoadCharacter` and resources by id for `LoadResource`/`LoadResString`. Nil, or a thrown error, means
/// "not found" (errors 1031, 1040). Ids are opaque; there is no file-name or URL form.
public struct ScriptResolver {
    public var characters: ((String) throws -> CharacterSource?)?
    public var resources: ((String) throws -> ScriptResource?)?
    public init(characters: ((String) throws -> CharacterSource?)? = nil, resources: ((String) throws -> ScriptResource?)? = nil) {
        self.characters = characters; self.resources = resources
    }
}

/// A resource a resolver supplies (CharacterScript.md §10.3): its id, media type (CharacterPack.md §8), language variant and, for
/// `audio/mpeg`, the declared duration (CP §8.1). The bytes are read through `read` when the script first uses them (`Speak … Audio:=`,
/// `LoadResString`); `read` throws (`ScriptResourceError`) when the entry fails its integrity or content check (error 1042). The result
/// (bytes or failure) is kept for later uses. Thread-safe.
public final class ScriptResource: @unchecked Sendable {
    // @unchecked: the cached outcome is guarded by `gate`.
    private let gate = NSLock()
    private let read: () throws -> [UInt8]
    private var bytes: [UInt8]?
    private var failure: Error?

    public let id: String
    public let mediaType: String
    /// The BCP 47 tag of the variant, or nil for a language-neutral one.
    public let language: String?
    /// The declared duration of an `audio/mpeg` resource; nil for other types.
    public let durationMs: Int?

    /// - Parameter durationMs: required for `audio/mpeg` (0 … 600,000 ms, the runtime's limit, RT §16.5); not allowed for other types.
    /// - Throws: `ScriptHostMisuseError` (`invalidArgument`) when `durationMs` is missing or out of range for `audio/mpeg`, or given for
    ///   another type.
    public init(id: String, mediaType: String, language: String? = nil, durationMs: Int? = nil, read: @escaping () throws -> [UInt8]) throws {
        let mpeg = ASCIIText.equalsIgnoringCase(mediaType, EncodedAudio.mpeg)
        if mpeg {
            guard let d = durationMs, d >= 0, d <= EncodedAudio.maxDurationMs else {
                throw ScriptHostMisuseError.argument("audio/mpeg resources declare their duration, 0 … \(EncodedAudio.maxDurationMs) ms (CharacterPack.md §8.1).")
            }
        } else if durationMs != nil {
            throw ScriptHostMisuseError.argument("Only audio/mpeg resources have a declared duration.")
        }
        self.id = id; self.mediaType = mediaType; self.language = language; self.durationMs = durationMs; self.read = read
    }

    /// The verified bytes (read once); rethrows the read function's error, which the script sees as error 1042 (decision N.10). A failed
    /// read is kept; SDK misuse (`ScriptHostMisuseError`) is not kept and propagates. `package`: the conformance runner hashes what a
    /// pack bridge resource reads (Conformance.md §14.5).
    package func readBytes() throws -> [UInt8] {
        gate.lock()
        if let failure { gate.unlock(); throw failure }
        if let bytes { gate.unlock(); return bytes }
        gate.unlock()
        do {
            let b = try read()
            gate.lock(); bytes = b; gate.unlock()
            return b
        } catch let misuse as ScriptHostMisuseError {
            throw misuse
        } catch {
            gate.lock(); failure = error; gate.unlock()
            throw error
        }
    }
}

/// Options of `createInstance` (CharacterScript.md §10.1): the instance seed (§11.5) and host limits (§17).
public struct ScriptInstanceOptions: Sendable {
    public var seed: Int64
    public var limits: ScriptLimits?
    public init(seed: Int64 = 0, limits: ScriptLimits? = nil) { self.seed = seed; self.limits = limits }
}

/// The result of `createInstance`: the instance, or the refusal (the diagnostics and their sorted distinct codes).
public struct ScriptCreateResult {
    public let instance: ScriptHostInstance?
    public let diagnostics: [ScriptDiagnostic]
    public let refusals: [String]
    package init(instance: ScriptHostInstance?, diagnostics: [ScriptDiagnostic], refusals: [String]) {
        self.instance = instance; self.diagnostics = diagnostics; self.refusals = refusals
    }
    public var succeeded: Bool { instance != nil }
    /// The instance; throws `ScriptCreateError` with the diagnostics and refusal codes when the script was refused.
    public func get() throws -> ScriptHostInstance {
        guard let instance else { throw ScriptCreateError(diagnostics: diagnostics, refusals: refusals) }
        return instance
    }
}

/// The result of `instance.run` (§10.1): the execution, or the sorted refusal codes.
public struct ScriptStartResult {
    public let execution: ScriptHostExecution?
    public let refusals: [String]
    public var succeeded: Bool { execution != nil }
    /// The execution; throws `ScriptStartError` with the refusal codes when the entry was refused.
    public func get() throws -> ScriptHostExecution {
        guard let execution else { throw ScriptStartError(refusals: refusals) }
        return execution
    }
}

/// Execution states (§10.1).
public enum ScriptExecutionState: String, Sendable, Hashable { case running, completed, failed, cancelled, ended }

/// One frame of a call stack (§16.4 `callStack`, innermost first): the procedure in its declared spelling and the statement id (nil for an
/// entry frame that could not be allocated, §12.2).
public struct ScriptCallFrame: Sendable, Hashable {
    public let procedure: String
    public let statement: Int?
}

/// A run-time error an execution raised (§10.1, §16.4): number, description (not normative, §12.2), `Err.Source`, the statement that
/// raised it (nil when no statement did), the branch path and the call stack. Thrown by `ScriptExecutionResult.get()` for a failed
/// execution.
public struct ScriptExecutionError: Error, Sendable, Hashable, CustomStringConvertible {
    public let number: Int
    public let errorDescription: String
    public let source: String
    public let statement: Int?
    public let branch: [Int]
    public let callStack: [ScriptCallFrame]
    public var description: String { "CharacterScript error \(number): \(errorDescription)" + (statement.map { " (statement \($0))" } ?? "") }
}

/// The outcome of an execution (`completion`, §10.1).
public struct ScriptExecutionResult: Sendable, Hashable {
    public let state: ScriptExecutionState
    public let error: ScriptExecutionError?
    /// The final state; throws the execution's `ScriptExecutionError` when it failed.
    @discardableResult public func get() throws -> ScriptExecutionState {
        if let error, state == .failed { throw error }
        return state
    }
}

/// The object that raised a script event (§16.4 `source`): a character's agent, or a host object by its binding name.
public struct ScriptEventSource {
    public let agent: CharacterAgent?
    public let binding: String?
}

/// The script events of CharacterScript.md §16.4.
public enum ScriptEventType: String, Sendable, Hashable {
    case started = "script-started", statement = "script-statement", submitted = "script-submitted"
    case requestEnded = "script-request-ended", hostCall = "script-host-call", hostResult = "script-host-result"
    case raised = "script-raised", eventQueued = "script-event-queued", eventDropped = "script-event-dropped"
    case eventTaken = "script-event-taken", eventRemoved = "script-event-removed", error = "script-error", paused = "script-paused"
    case ended = "script-ended"
}

/// A script event (CharacterScript.md §16.4) at the logical time it happened (§9.3). The members are set as the table of §16.4 lists
/// them for the event's type; `script-request-ended` carries the request's own logical end time.
public struct ScriptEvent {
    public let type: ScriptEventType
    public let timeMs: Double
    public let instance: ScriptHostInstance
    public var execution: ScriptHostExecution?
    public var statement: Int?
    /// `script-statement`, `script-error`, `script-paused`: the branch path (statement ids of the enclosing `Branch` clauses, outermost
    /// first; empty outside `Parallel`).
    public var branch: [Int]?
    /// `script-started`: the entry point or handler.
    public var entry: String?
    public var arguments: [ScriptValue]?
    /// `script-submitted`, `script-request-ended`: the agent and the request.
    public var agent: CharacterAgent?
    public var request: AgentRequest?
    /// `script-request-ended`: completed, cancelled or failed; `script-ended`: the execution state.
    public var status: String?
    /// `script-request-ended`: the failure code, or nil.
    public var code: String?
    /// `script-host-call`, `script-host-result`: the call number (1, 2, … per script host).
    public var call: Int?
    /// `script-host-call`: the binding name and the member in its declared spelling.
    public var object: String?
    public var member: String?
    /// `script-host-result`: the value of a function (nil for a sub or a failure).
    public var result: ScriptValue?
    /// `script-host-result`: the error number of a failed call.
    public var errorNumber: Int?
    /// Event names (`script-raised`, `script-event-*`) in their declared spelling.
    public var event: String?
    public var source: ScriptEventSource?
    /// `script-event-taken`: handler or wait-for; `script-event-removed`: rebinding or end.
    public var by: String?
    /// `script-paused`: `breakpoint`, `step` or `pause` (§16.6 *Reasons*; the raw values of `ScriptSuspendReason`).
    public var reason: String?
    /// `script-error`: the error; `script-ended`: the execution's error or nil.
    public var error: ScriptExecutionError?
    public var handled: Bool?
    public var callStack: [ScriptCallFrame]?

    init(_ type: ScriptEventType, _ timeMs: Double, _ instance: ScriptHostInstance) { self.type = type; self.timeMs = timeMs; self.instance = instance }
}

/// One item of the trace of an `advance` (§9.3 "Trace order"): a runtime event or a script event.
public enum ScriptTraceItem {
    case runtime(AgentEvent)
    case script(ScriptEvent)
}

/// What one `advance` returned (§9.3): the runtime events of the frame, the script events, and both in trace order. Script events
/// produced between two `advance` calls (by `run`, `cancel`, `dispose`) come first. `reachedTarget` is `reachedTarget` of §9.3: false
/// when the per-advance budget stopped the advance before the target (the next `advance` continues exactly there) or the debugger
/// suspended an instance.
public struct ScriptAdvanceResult {
    public let runtimeEvents: [AgentEvent]
    public let scriptEvents: [ScriptEvent]
    public let trace: [ScriptTraceItem]
    public let reachedTarget: Bool
}

/// A `RaiseEvent` of a script (§9.5): delivered synchronously to the instance's listener.
public struct ScriptRaisedEvent {
    public let execution: ScriptHostExecution
    /// The event name in its declared spelling.
    public let name: String
    public let arguments: [ScriptValue]
}

/// A script-owned character was loaded by `LoadCharacter` (§8.1) or unloaded.
public struct ScriptCharacterEvent {
    public let instance: ScriptHostInstance
    public let id: String
    public let agent: CharacterAgent
}

/// A variable as the debugger shows it (§16.6): its declared `name` and `type`, its `category` (with the `passing` of a parameter), its
/// `declaration`, and its value — a scalar `value`, an object (`object`: the character name, resource id or binding name, with
/// `objectKind` and the character's `agent`; nil for `Nothing`), the fields of a record (`children`), or an array (`array`: its dimensions
/// and element count; read its elements in pages with `ScriptHostInstance.arrayElements(of:start:count:)`). `children` of an array lists
/// its first 1,000 elements only for a variable's own array in the compatibility views (`ScriptHostInstance.frames(_:)` of an execution
/// and `moduleVariables()`); it is nil in the paged views and for arrays inside elements and fields. An immutable copy: it never changes.
///
/// Equality compares the members above (a character by identity); the array storage a variable gives access to is not compared.
public struct ScriptDebugVariable: @unchecked Sendable, Hashable {
    // @unchecked: `agent` is Sendable; `storage` and `owner` are only handed back to the owning instance (on its thread) by
    // `arrayElements(of:start:count:)` and `arrayInfo(of:)`.
    public let name: String
    public let type: String
    public let value: ScriptValue?
    public let object: String?
    public let children: [ScriptDebugVariable]?
    /// Parameter, function result, local, `Static`, module variable, record field or array element.
    public let category: ScriptVariableCategory
    /// How a parameter is passed; nil for other categories.
    public let passing: ScriptParameterPassing?
    /// A module variable declared `WithEvents`.
    public let isWithEvents: Bool
    /// The span of the declared name; nil for array elements.
    public let declaration: SourceSpan?
    /// The kind of the object an object variable holds; nil for `Nothing` and for other values.
    public let objectKind: ScriptObjectKind?
    /// The agent of a character the variable holds, or nil.
    public let agent: CharacterAgent?
    /// Array metadata (§16.6) of an array variable, or nil.
    public let array: ScriptArrayInfo?
    let storage: ScriptArray?
    weak var owner: ScriptHostInstance?

    init(name: String, type: String, value: ScriptValue?, object: String?, children: [ScriptDebugVariable]?, category: ScriptVariableCategory,
         passing: ScriptParameterPassing?, isWithEvents: Bool, declaration: SourceSpan?, objectKind: ScriptObjectKind?, agent: CharacterAgent?,
         array: ScriptArrayInfo?, storage: ScriptArray?, owner: ScriptHostInstance?) {
        self.name = name; self.type = type; self.value = value; self.object = object; self.children = children; self.category = category
        self.passing = passing; self.isWithEvents = isWithEvents; self.declaration = declaration; self.objectKind = objectKind; self.agent = agent
        self.array = array; self.storage = storage; self.owner = owner
    }

    public static func == (a: ScriptDebugVariable, b: ScriptDebugVariable) -> Bool {
        a.name == b.name && a.type == b.type && a.value == b.value && a.object == b.object && a.children == b.children && a.category == b.category
            && a.passing == b.passing && a.isWithEvents == b.isWithEvents && a.declaration == b.declaration && a.objectKind == b.objectKind
            && a.agent === b.agent && a.array == b.array
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name); hasher.combine(type); hasher.combine(value); hasher.combine(object); hasher.combine(children)
        hasher.combine(category); hasher.combine(passing); hasher.combine(isWithEvents); hasher.combine(declaration); hasher.combine(objectKind)
        hasher.combine(agent.map(ObjectIdentifier.init)); hasher.combine(array)
    }
}

/// One frame of a call stack with its variables (§16.6), innermost first.
public struct ScriptDebugFrame: Sendable, Hashable {
    public let procedure: String
    public let statement: Int
    public let variables: [ScriptDebugVariable]
}

// MARK: - Helpers

/// Exact comparison of binding names and ids: Unicode scalar by scalar (Swift's `==` on `String` compares canonical equivalence).
struct ExactName: Hashable {
    let scalars: [UInt32]
    init(_ s: String) { scalars = s.unicodeScalars.map(\.value) }
    static func equal(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }
}

enum ASCIIText {
    static func equalsIgnoringCase(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        if x.count != y.count { return false }
        func fold(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 0x20 : c }
        for i in 0..<x.count where fold(x[i]) != fold(y[i]) { return false }
        return true
    }
    static func lower(_ s: String) -> String {
        String(decoding: s.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }, as: UTF8.self)
    }
    static func ordinalLess(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }
    static func sortedDistinct(_ codes: [String]) -> [String] {
        var seen = Set<ExactName>(), out = [String]()
        for c in codes where seen.insert(ExactName(c)).inserted { out.append(c) }
        return out.sorted(by: ordinalLess)
    }
}

/// A map that enumerates like a .NET `Dictionary`: insertion order, where an added key takes the slot most recently freed by a removal.
/// Used where enumeration order is observable (the order in which an ending instance unloads its characters).
struct SlotOrderedMap<Value> {
    private var entries: [(key: ExactName, value: Value)?] = []
    private var free: [Int] = []
    private var index: [ExactName: Int] = [:]
    var count: Int { index.count }
    subscript(key: String) -> Value? { index[ExactName(key)].flatMap { entries[$0]?.value } }
    mutating func set(_ key: String, _ value: Value) {
        let k = ExactName(key)
        if let i = index[k] { entries[i] = (k, value); return }
        let i: Int
        if let f = free.popLast() { i = f; entries[i] = (k, value) } else { i = entries.count; entries.append((k, value)) }
        index[k] = i
    }
    mutating func remove(_ key: String) {
        let k = ExactName(key)
        guard let i = index.removeValue(forKey: k) else { return }
        entries[i] = nil
        free.append(i)
    }
    var values: [Value] { entries.compactMap { $0?.value } }
}
