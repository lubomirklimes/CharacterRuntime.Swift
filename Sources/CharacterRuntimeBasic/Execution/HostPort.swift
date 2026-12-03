// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

// The object binding port of CharacterScript.md §14: the only way the portable engine reaches characters, resources and host objects.
// The Hosting layer (the CharacterRuntime adapter and the host capability adapter) implements ScriptEngineHost; the headless runner of
// the conformance kind script-eval implements it without any object (ScriptEvalRunner). The engine knows objects only as opaque handles
// and members only as the binder's ObjectMember descriptors.

/// An opaque handle of an object a script holds (§6.1: a character, a resource or a host object). `Is` (§6.5), leases (§9.4) and event
/// subscriptions (§9.5) compare handles by identity (`===`): the host must give one handle per agent (or resource, or bound object) per
/// instance, and a new handle after an `Unload` and a new `LoadCharacter` (§8.1).
package protocol ScriptObject: AnyObject {
    var kind: ObjectKind { get }
    /// `Err.Source` for failures of this object (§12.2): the character's `Name` or the host binding name.
    var sourceName: String { get }
}

/// Where a host operation comes from: the execution, its branch (§9.4) and the statement (§16.4 events).
package struct ScriptCallContext {
    package let execution: ScriptExecution
    package let branch: ScriptFiber
    package let statement: Int
    package init(_ execution: ScriptExecution, _ branch: ScriptFiber, _ statement: Int) {
        self.execution = execution; self.branch = branch; self.statement = statement
    }
}

package enum ScriptOperationState: Sendable, Hashable { case pending, completed, failed, abandoned }

/// One argument of a member call (`ScriptEngineHost.invoke`): a scalar already converted to the parameter type, an object, or `.none`
/// (an omitted optional parameter without default, or `Nothing`).
package enum ScriptArgument {
    case value(ScriptValue)
    case object(ScriptObject)
    case none

    package var value: ScriptValue? { if case .value(let v) = self { return v }; return nil }
    package var object: ScriptObject? { if case .object(let o) = self { return o }; return nil }
}

/// A member call in progress (§8.3 request methods, §10.2 host methods, control methods). The host returns it from
/// `ScriptEngineHost.invoke` completed (the statement continues at once) or pending (a blocking point, §9.2). The host later calls
/// `complete` or `fail`; the waiting statement resumes in the next settle round (§9.3). When the waiting execution or branch is cancelled
/// the engine calls `abandon`, which invokes `abandoned` once; a later completion is ignored (§10.2 "Cancellation").
package final class ScriptOperation {
    package private(set) var state: ScriptOperationState = .pending
    /// The value of a host `function` (converted by the engine to the declared type; a value that does not convert is error 1060,
    /// §10.2); nil for subs and requests.
    package private(set) var result: ScriptValue?
    package private(set) var errorNumber: Int32 = 0
    package private(set) var errorSource = ""
    package private(set) var errorDescription: String?
    /// Called once when the engine abandons a pending operation (cancellation).
    package var abandoned: (() -> Void)?
    package var changed: (() -> Void)?

    /// A pending operation.
    package init() {}

    package static func done(_ result: ScriptValue? = nil) -> ScriptOperation {
        let o = ScriptOperation(); o.state = .completed; o.result = result; return o
    }
    package static func error(_ number: Int32, _ source: String, _ description: String? = nil) -> ScriptOperation {
        let o = ScriptOperation(); o.state = .failed; o.errorNumber = number; o.errorSource = source; o.errorDescription = description; return o
    }

    package var isPending: Bool { state == .pending }

    /// Completes a pending operation; ignored when it is not pending.
    package func complete(_ result: ScriptValue? = nil) {
        if state != .pending { return }
        state = .completed; self.result = result
        changed?()
    }

    /// Fails a pending operation with a run-time error (request failures 1001–1012, 1020; host failures 1060, 438, 20,000–29,999);
    /// ignored when it is not pending.
    package func fail(_ number: Int32, _ source: String, _ description: String? = nil) {
        if state != .pending { return }
        state = .failed; errorNumber = number; errorSource = source; errorDescription = description
        changed?()
    }

    func abandon() {
        if state != .pending { return }
        state = .abandoned
        let a = abandoned
        abandoned = nil
        a?()
    }
}

/// The engine's view of its host (§14 "Object binding port"; .NET `IScriptHost`). Every method is called synchronously from inside a
/// statement at the script host's processed time T; none may block. Run-time failures are reported by throwing `ScriptRuntimeError`
/// with the error number and `Err.Source` (its `source`); any other error thrown is a host bug and propagates to the caller of
/// `ScriptInstance.settle()`.
package protocol ScriptEngineHost: AnyObject {
    /// The processed logical time T in milliseconds (§9.3): the clock of `Sleep` deadlines and of the statement limits.
    var now: Double { get }
    /// The id of a new execution (§10.1; conformance numbers them 1, 2, … in start order, CF §13.5).
    func nextExecutionId() -> Int
    /// A script event of §16.4 produced by the engine, at T (the host stamps the time and adds its own request and host-call events).
    func observe(_ observation: ScriptObservation)

    /// `LoadCharacter(id)` (§8.1): the same handle while loaded; error 1031 when unresolvable, 1050 above the character limit.
    func loadCharacter(_ context: ScriptCallContext, _ id: String) throws -> ScriptObject
    /// `HostCharacter(name)` (§8.1): error 1031 when not bound.
    func hostCharacter(_ context: ScriptCallContext, _ name: String) throws -> ScriptObject
    /// `HostObject(name)` (§10.2): the bound object, checked against `interfaceName` at `createInstance`.
    func hostObject(_ context: ScriptCallContext, _ name: String, _ interfaceName: String) throws -> ScriptObject
    /// `LoadResource(id)` (§10.3): error 1040 when missing.
    func loadResource(_ context: ScriptCallContext, _ id: String) throws -> ScriptObject
    /// `LoadResString(id)` (§10.3): errors 1040, 1041, 1042, 14.
    func loadResString(_ context: ScriptCallContext, _ id: String) throws -> String
    /// A property read (§8.3, §10.2, §10.3): synchronous; the value has the member's type.
    func getProperty(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember) throws -> ScriptValue
    /// A property write (§8.3, §10.2): synchronous; the value has the member's type (error 5 for an invalid value).
    func setProperty(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember, _ value: ScriptValue) throws
    /// A method call (§8.3 request and control methods, §10.2 host subs and functions). `arguments` has one entry per member parameter
    /// in parameter order. Argument checks (error 5) and the request limit of the runtime are the host's. Submission failures are
    /// thrown; the rest is the returned operation.
    func invoke(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember, _ arguments: [ScriptArgument]) throws -> ScriptOperation
    /// `Unload x` (§8.2): cancels the instance's requests of the character and unloads it (error 5 for a host-bound character). The
    /// engine then sets every reference of the instance to `Nothing`.
    func unload(_ context: ScriptCallContext, _ character: ScriptObject) throws
    /// `RaiseEvent` (§9.5): the host's listeners, synchronously, with scalar values. A listener may deliver input (queued) or cancel the
    /// execution (honoured at the next statement); it must not start an execution of this instance (`instance-busy`).
    func raiseEvent(_ context: ScriptCallContext, _ event: EventSymbol, _ arguments: [ScriptValue]) throws
    /// An execution ended (§9.6, §10.1): for `failed`, `cancelled` and `ended` the host cancels every request the execution still has.
    func executionFinished(_ execution: ScriptExecution)
    /// A branch was cancelled (a losing `Parallel Any` branch, or the branches of a failing `Parallel`, §9.4): the host cancels the
    /// requests the branch submitted that are still pending. Called after the branch has unwound.
    func branchCancelled(_ branch: ScriptFiber)
    /// The instance ended (`End` or disposal, §9.7): unload the script-owned characters, cancel the instance's requests.
    func instanceEnded(_ instance: ScriptInstance)
}

/// The work-unit budget of one `advance` call over all instances (§9.3, §17, decision N.3: 1,000,000 by default). The script host
/// shares one budget between its instances and resets it at the start of every `advance`. It never fails anything: once `isExhausted`,
/// every fiber stops before its next statement (`ScriptInstance.settle()` returns and the instance reports `isStoppedByBudget`); after
/// `reset()` the next settle continues exactly there.
package final class ScriptStatementBudget {
    /// The default per-advance budget in work units (CharacterScript.md §17; a setting of the script host, not an instance limit).
    package static let defaultLimit = 1_000_000
    package var limit: Int
    /// Work units used since `reset()`; may exceed `limit` by the bulk work of the last statement.
    package private(set) var used: Int64 = 0
    package init(_ limit: Int = ScriptStatementBudget.defaultLimit) { self.limit = limit }
    @inline(__always) package var isExhausted: Bool { used >= Int64(limit) }
    package func reset() { used = 0 }
    @inline(__always) package func take(_ units: Int64) { used &+= units }
}
