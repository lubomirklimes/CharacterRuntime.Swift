// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The script host (CharacterScript.md §9.3, §10.1 `createScriptHost`): it owns the `AgentHost`'s manual clock and is advanced by the
/// application instead of the agent host. Its state is the processed time T, the instances in creation order and a queue of pending host
/// input. `advance(to:)` implements the clock algorithm of §9.3 exactly: it steps the clock to the next `Sleep` deadline, the target, or —
/// only while some execution waits for a request — the agent host's `nextDueTime()` (runtime extension R2, RT §4.7); it never polls in
/// fixed steps. Interpretation is synchronous, statement by statement, inside `advance`; a waiting script never blocks a thread.
///
/// Single-threaded: every member must be called from one thread (the application's update loop), except the completion of a
/// `ScriptHostCall` and `ScriptHostObject.raiseEvent`, which may come from any thread and are queued as host input.
///
/// Ownership: the script host holds its instances; an instance refers back to its script host weakly. `dispose()` cancels every
/// execution and unloads the characters scripts loaded; releasing the script host without disposing it frees its instances but leaves
/// script-loaded agents on the agent host.
public final class ScriptHost {
    var instanceList: [ScriptHostInstance] = []
    let input = HostInputQueue()
    var requests: [RequestRecord] = []
    var runtimeEvents: [AgentEvent] = []
    var scriptEvents: [ScriptEvent] = []
    var trace: [ScriptTraceItem] = []
    let budget = ScriptStatementBudget(ScriptStatementBudget.defaultLimit)
    /// The settle pass the per-advance budget stopped (decision N.3), continued first by the next `advance`.
    private var stopped: StoppedPass?
    private var executionIds = 0, callIds = 0, operations = 0
    private var listenerFailure: Error?
    private var requestSequence: Int64 = 0
    private var disposed = false, advancing = false, polling = false, runtimeCalled = false, delivered = false

    /// Creates the script host of `agentHost`, whose clock must be `clock`. T starts at the clock's time. The script host does not own
    /// the agent host (disposing it unloads only the characters scripts loaded).
    /// - Throws: `ScriptHostMisuseError` when the agent host runs on another clock.
    public init(agentHost: AgentHost, clock: ManualClock) throws {
        guard agentHost.clock === clock else { throw ScriptHostMisuseError.argument("The agent host must run on the given manual clock.") }
        self.agentHost = agentHost; self.clock = clock; processedTime = clock.nowMs
    }

    /// The default per-advance budget in work units (CharacterScript.md §9.3 *Partial advance*, §17).
    public static let defaultAdvanceBudget = ScriptStatementBudget.defaultLimit

    /// The work units one `advance` may run over all executions of the script host (§9.3 *Partial advance*, §17; default 1,000,000).
    /// Running out fails nothing: the advance returns early with `reachedTarget` false, and the next one continues exactly where it
    /// stopped. Change it with `setAdvanceBudget(_:)`.
    public var advanceBudget: Int { budget.limit }

    /// Sets `advanceBudget`.
    /// - Throws: `ScriptHostMisuseError` for a value below 1 or a change during an advance.
    public func setAdvanceBudget(_ value: Int) throws {
        if value < 1 { throw ScriptHostMisuseError.argument("The advance budget is at least 1.") }
        if advancing { throw ScriptHostMisuseError.operation("The advance budget cannot change during an advance.") }
        budget.limit = value
    }

    public let agentHost: AgentHost
    public let clock: ManualClock
    /// The processed logical time T in milliseconds (§9.3).
    public private(set) var processedTime: Double
    /// Agent options for the characters scripts load with `LoadCharacter` (by id); the script host then makes them start hidden at (0, 0)
    /// under the id as name (§8.1). Nil: the runtime defaults.
    public var characterOptions: ((String) -> AgentOptions)?
    /// The live instances in creation order.
    public var instances: [ScriptHostInstance] { instanceList }
    /// An instance is suspended by the debugger: `advance` does not move T (§9.3 "Paused execution").
    public var isSuspended: Bool { instanceList.contains { $0.isSuspended } }
    public var isDisposed: Bool { disposed }
    /// A script loaded a character (`LoadCharacter`, §8.1): its agent is now on the agent host. An error the listener throws is rethrown
    /// by the public call that was running, after the script host finished its work (decision N.6).
    public var onCharacterLoaded: ((ScriptCharacterEvent) throws -> Void)?
    /// A script-owned character was unloaded (`Unload`, end or disposal of its instance) and removed from the agent host.
    public var onCharacterUnloaded: ((ScriptCharacterEvent) throws -> Void)?

    /// Test mode of conformance runners (Conformance.md §13.6 `oracle`): the R2 candidate is replaced by T + 1 ms.
    package var oracleMode = false
    /// Called with the events of every `AgentHost.advance(to:)` the loop makes (conformance frame sampling).
    package var afterRuntimeAdvance: (([AgentEvent]) -> Void)?
    /// Called with the runtime events delivered at T between two steps (decision N.4), without a step of the clock.
    package var afterRuntimeEvents: (([AgentEvent]) -> Void)?
    /// Called after a settle round in which scripts called the runtime, once its events were delivered (conformance frame sampling at T).
    package var afterSettleRound: (() -> Void)?

    // MARK: createInstance (§10.1)

    /// `scriptHost.createInstance(tree, bindings, {seed, limits})` (§10.1): validates the script against the bound characters, host objects
    /// and interfaces (decision H.4), then creates the instance (module variables and `Static` locals, §17.1). A script with errors, or with
    /// members the environment cannot check, is refused with its diagnostics; storage beyond the limits is refused with `limit-exceeded`.
    /// - Throws: `ScriptHostMisuseError`: the script host is disposed, invalid limits, a bound agent of another agent host, a host object
    ///   missing a required member.
    public func createInstance(_ tree: ScriptSyntaxTree, bindings: ScriptBindings = ScriptBindings(),
                               options: ScriptInstanceOptions = ScriptInstanceOptions()) throws -> ScriptCreateResult {
        if disposed { throw ScriptHostMisuseError.disposed("script host") }
        do { try (options.limits ?? .default).validate() } catch { throw ScriptHostMisuseError.argument("\(error)") }
        let agents = agentHost.agents
        for (name, agent) in bindings.characters where !agents.contains(where: { $0 === agent }) {
            throw ScriptHostMisuseError.argument("The character bound as '\(name)' is not an agent of this script host's agent host.")
        }
        for (name, target) in bindings.hostObjects { try target.checkImplemented(name) }
        var interfaces = [ScriptInterfaceDescription]()
        for d in bindings.interfaces + bindings.hostObjects.map({ $0.object.interface })
        where !interfaces.contains(where: { ASCIIText.equalsIgnoringCase($0.name, d.name) }) { interfaces.append(d) }
        let environment = ScriptEnvironment(
            characters: bindings.characterDescriptions, resources: bindings.resourceDescriptions, interfaces: interfaces,
            hostCharacters: bindings.characters.map(\.name),
            hostObjects: bindings.hostObjects.map { ScriptHostObjectDescription(name: $0.name, interface: $0.object.interface.name) })
        let (program, diagnostics) = CharacterScript.bind(tree, environment: environment)
        if !program.isExecutable {
            var refusing = diagnostics.filter(\.isError)
            if refusing.isEmpty { refusing = diagnostics.filter { $0.code.utf8.starts(with: "unchecked".utf8) } }
            return ScriptCreateResult(instance: nil, diagnostics: diagnostics, refusals: ASCIIText.sortedDistinct(refusing.map(\.code)))
        }
        let instance = ScriptHostInstance(self, bindings)
        let created: (instance: ScriptInstance?, refusals: [String])
        do { created = try ScriptInstance.create(program, instance.port, seed: options.seed, limits: options.limits) }
        catch { throw ScriptHostMisuseError.argument("\(error)") }
        guard let engine = created.instance else {
            return ScriptCreateResult(instance: nil, diagnostics: diagnostics, refusals: ASCIIText.sortedDistinct(created.refusals))
        }
        engine.budget = budget
        instance.attach(engine)
        instanceList.append(instance)
        return ScriptCreateResult(instance: instance, diagnostics: diagnostics, refusals: [])
    }

    // MARK: advance (§9.3)

    /// `scriptHost.advance(target)` (§9.3): settles at T, then, while T < target, moves the clock to the earliest of the target, every
    /// `Sleep` deadline after T and — while an execution or branch waits for a request — the agent host's next due time, advances the
    /// agent host there and settles. Returns the runtime events and script events in trace order (with the script events produced since
    /// the previous call first). While an instance is suspended by the debugger nothing runs, T does not move and `reachedTarget` is false
    /// (§9.3 *Paused execution*).
    ///
    /// Host input (§9.3): the advance takes the input delivered before it began, and the input its own callbacks deliver on this thread;
    /// input other threads deliver while it runs waits for the next advance.
    ///
    /// Disposal during the advance (from a listener or host callback): the advance stops at once — the clock and the agent host are not
    /// moved further — and returns the events so far with `reachedTarget` false.
    ///
    /// Partial advance (§9.3, decision N.3): when the per-advance budget runs out, the advance returns at once — without settling the
    /// other instances, taking input or moving the clock — with T ≤ target and `reachedTarget` false. The next advance resets the budget
    /// and continues the same settle pass from the stopped instance, so outcomes never depend on how the host splits time into advances.
    /// - Throws: `ScriptHostMisuseError` for a target before T or not finite, a call from inside an `advance`, a clock moved by someone
    ///   else, a disposed script host; a listener's error (decision N.6); a host callback's failure.
    @discardableResult
    public func advance(to target: Double) throws -> ScriptAdvanceResult {
        if disposed { throw ScriptHostMisuseError.disposed("script host") }
        if advancing { throw ScriptHostMisuseError.operation("advance is not reentrant: host callbacks deliver input instead (CharacterScript.md §9.3).") }
        if !target.isFinite || target < processedTime { throw ScriptHostMisuseError.argument("The target must be finite and not before the processed time.") }
        if clock.nowMs != processedTime { throw ScriptHostMisuseError.operation("The script host owns the agent host's clock: only advance moves it (CharacterScript.md §9.3).") }
        advancing = true
        operations += 1
        input.begin()
        let early: Bool
        do { early = try advanceLoop(target) } catch {
            input.end()
            advancing = false
            endOperation(normal: false)
            throw error
        }
        input.end()
        advancing = false
        if early || disposed {
            let result = drain(false)
            try endOperationRethrowing()
            return result
        }
        try endOperationRethrowing()
        return drain(processedTime == target && !isSuspended)
    }

    /// The loop of `advance`; true when the budget stopped it (a partial advance).
    private func advanceLoop(_ target: Double) throws -> Bool {
        if isSuspended { return false }
        budget.reset()
        var lastStep = Double.nan
        var progressed = true
        let afterStep = stopped?.afterStep ?? false
        guard let settled = try settle(afterStep: afterStep) else { return true }
        if afterStep { lastStep = processedTime; progressed = settled }
        while processedTime < target && !isSuspended && !disposed {
            var t = target
            for instance in instanceList {
                if let deadline = instance.engine.nextSleepDeadline(after: processedTime), deadline < t { t = deadline }
            }
            if awaitsRequest, var due = oracleMode ? oracleCandidate() : agentHost.nextDueTime() {
                due = max(due, processedTime)
                // R2 never names T again right after an advance at T unless something was called in between (RT §4.7); asynchronously
                // due work that keeps naming T without any progress is left to the next step.
                let stale = due == processedTime && lastStep == processedTime && !progressed
                if !stale && due < t { t = due }
            }
            step(t)
            lastStep = t
            guard let next = try settle(afterStep: true) else { return true }
            progressed = next
        }
        return false
    }

    /// The oracle's candidate (Conformance.md §13.6): T + 1 ms instead of R2's future times; work already due at T (events and sound cues
    /// a call recorded, RT §4.7) is still processed at T, as the R2 loop does, so the oracle never delays it.
    private func oracleCandidate() -> Double {
        if let due = agentHost.nextDueTime(), due <= processedTime { return processedTime }
        return processedTime + 1
    }

    /// One step of the loop: the clock to `t`, the agent host's work due by then, then the requests that became terminal.
    private func step(_ t: Double) {
        if t > clock.nowMs { clock.set(t) }
        processedTime = t
        let events = agentHost.advance(to: t)
        for e in events { runtimeEvents.append(e); trace.append(.runtime(e)) }
        afterRuntimeAdvance?(events)
        poll()
    }

    /// A settle pass the per-advance budget stopped: its round (instances in creation order), the stopped instance's position, the
    /// round's and the pass's progress, and whether the pass followed a step (the advance loop's stale-time guard, §9.3).
    private struct StoppedPass {
        let round: [ScriptHostInstance]
        let index: Int
        let progressed: Bool
        let any: Bool
        let afterStep: Bool
    }

    /// `settle()` at T (§9.3): host input into the instances, then every instance in creation order runs what is runnable, in rounds until
    /// nothing is runnable and no input is pending. Returns true when anything happened, or nil when the per-advance budget stopped an
    /// instance (the pass is kept in `stopped`; a pending stopped pass is continued instead of starting a new one).
    private func settle(afterStep initial: Bool) throws -> Bool? {
        var afterStep = initial
        var any = false
        while true {
            var progressed = false
            let round: [ScriptHostInstance]
            var from = 0
            if let resume = stopped {
                // continue the stopped pass exactly: no input is taken and no other instance settles before the stopped one
                stopped = nil
                round = resume.round; from = resume.index; progressed = resume.progressed; any = resume.any; afterStep = resume.afterStep
            } else {
                poll()   // requests the host or the agent host ended between two calls are observed at T
                while let action = input.take() { try action(); progressed = true }
                round = instanceList
            }
            var i = from
            while i < round.count {
                let instance = round[i]
                if !instance.isDisposed {
                    if try instance.engine.settle() { progressed = true }
                    if instance.engine.isStoppedByBudget {
                        stopped = StoppedPass(round: round, index: i, progressed: progressed, any: any, afterStep: afterStep)
                        return nil
                    }
                    poll()
                }
                i += 1
            }
            if runtimeCalled { deliver(); poll(); runtimeCalled = false }
            any = any || progressed
            if disposed { return any }
            if !progressed && !input.hasItems {
                // Where the loop used to make a step at T (work due at T while a statement waits for a request), the conformance observer
                // samples now (CF §6.2 frames).
                if delivered && awaitsRequest { afterSettleRound?() }
                delivered = false
                return any
            }
        }
    }

    // MARK: Requests

    func nextExecutionId() -> Int { executionIds += 1; return executionIds }
    func nextCallNumber() -> Int { callIds += 1; return callIds }

    /// Some execution or branch waits for a request (§9.3: R2 is consulted only then).
    private var awaitsRequest: Bool { requests.contains { $0.operation?.isPending ?? false } }

    func track(_ request: AgentRequest, _ character: CharacterHandle, _ instance: ScriptHostInstance, _ execution: ScriptHostExecution,
               _ branch: ScriptFiber, _ statement: Int, _ waitsForStart: Bool) -> RequestRecord {
        requestSequence += 1
        let record = RequestRecord(requestSequence, request, character, instance, execution, branch, statement, waitsForStart)
        requests.append(record)
        return record
    }

    /// The script's live requests (not yet observed terminal), in submission order.
    var liveRequests: [RequestRecord] { requests }

    /// Observes the script's requests (§8.3): a `PlayState` that started resumes its statement; every request that became terminal is
    /// reported (`script-request-ended`, at its own end time, in end-time then submission order) and resolves the statement waiting for
    /// it — completed; failed with the error of §12.3; cancelled without error when the cancellation was the owner's own, else 1020.
    /// Called after every runtime call the script host makes, so the waits are satisfied in the settle round in which they end.
    func poll() {
        if polling { return }
        polling = true
        defer { polling = false }
        while true {
            var ended: [(record: RequestRecord, end: Double)] = []
            for r in requests {
                if let end = r.request.endedAtMs { ended.append((r, end)) }
                else if r.waitsForStart, let op = r.operation, op.isPending, r.request.startedAtMs != nil { op.complete() }
            }
            if ended.isEmpty { return }
            ended.sort { $0.end != $1.end ? $0.end < $1.end : $0.record.sequence < $1.record.sequence }
            for (r, _) in ended {
                requests.removeAll { $0 === r }
                Self.resolve(r)
                r.instance.requestEnded(r)
            }
        }
    }

    /// Decision N.4: the runtime events recorded since the last delivery are taken from the agent host (`advance(to: T)`, which processes
    /// only work due at T) after every runtime call and every settle round, so script activity at one logical time can never fill the
    /// runtime's bounded event buffer, and the trace keeps execution order.
    private func deliver() {
        if disposed || clock.nowMs != processedTime { return }
        let events = agentHost.advance(to: processedTime)
        if events.isEmpty { return }
        delivered = true
        for e in events { runtimeEvents.append(e); trace.append(.runtime(e)) }
        afterRuntimeEvents?(events)
    }

    /// After a runtime call of a script (a request, a property write, Stop, Unload): the call's events are delivered at once (decision
    /// N.4), then the script's requests are observed.
    func afterRuntimeCall() {
        runtimeCalled = true
        if !polling { deliver() }
        poll()
    }

    private static func resolve(_ r: RequestRecord) {
        guard let op = r.operation, op.isPending else { return }
        let request = r.request
        switch request.status {
        case .completed: op.complete()
        case .failed: op.fail(failureNumber(request.failureCode), r.character.sourceName, request.failureCode)
        default:
            if r.ownCancel { op.complete() } else { op.fail(ScriptErrors.requestCancelled, r.character.sourceName) }
        }
    }

    /// Request failure codes and their errors (§12.3).
    static func failureNumber(_ code: String) -> Int32 {
        switch code {
        case RequestFailureCodes.unknownAnimation: 1001
        case RequestFailureCodes.unavailableAnimation: 1002
        case RequestFailureCodes.invalidAnimation: 1003
        case RequestFailureCodes.unknownState: 1004
        case RequestFailureCodes.stateUnusable: 1005
        case RequestFailureCodes.resource: 1006
        case RequestFailureCodes.queueLimit: 1007
        case RequestFailureCodes.updateLimit: 1008
        case RequestFailureCodes.transitionLimit: 1009
        case RequestFailureCodes.effectDuration: 1010
        case RequestFailureCodes.randomSample: 1011
        default: 1012
        }
    }

    /// Cancels requests through the runtime as the owner's own cancellation (§9.6), then observes them.
    func cancelOwned(_ records: [RequestRecord]) {
        for r in records where !r.request.isTerminal {
            r.ownCancel = true
            r.request.cancel()
        }
        poll()
    }

    // MARK: Events

    func record(_ e: ScriptEvent) {
        scriptEvents.append(e)
        trace.append(.script(e))
    }

    private func drain(_ reachedTarget: Bool) -> ScriptAdvanceResult {
        let result = ScriptAdvanceResult(runtimeEvents: runtimeEvents, scriptEvents: scriptEvents, trace: trace, reachedTarget: reachedTarget && stopped == nil)
        runtimeEvents.removeAll(); scriptEvents.removeAll(); trace.removeAll()
        return result
    }

    func characterLoaded(_ e: ScriptCharacterEvent) { notify(onCharacterLoaded, e) }
    func characterUnloaded(_ e: ScriptCharacterEvent) { notify(onCharacterUnloaded, e) }

    // MARK: Listeners (decision N.6)

    /// Calls the application's listener of a script host or instance event. Host state (request resolution, execution completion,
    /// cancellations, completions) is updated before listeners run, and a listener error does not interrupt the script host: the work in
    /// progress finishes, then the first such error is rethrown by the public call that was running (`advance`, a dispose, a cancel, a
    /// run). Script events not yet returned stay for the next `advance`.
    func notify<T>(_ handler: ((T) throws -> Void)?, _ argument: T) {
        guard let handler else { return }
        do { try handler(argument) } catch { if listenerFailure == nil { listenerFailure = error } }
    }

    /// Runs a public operation of the script host or an instance; a listener error it caused is rethrown at its end.
    func operation<T>(_ body: () throws -> T) throws -> T {
        operations += 1
        let value: T
        do { value = try body() } catch {
            endOperation(normal: false)
            throw error
        }
        try endOperationRethrowing()
        return value
    }

    private func endOperation(normal: Bool) {
        operations -= 1
        if operations > 0 { return }
        if !normal { listenerFailure = nil }   // the operation's own error propagates instead
    }

    private func endOperationRethrowing() throws {
        operations -= 1
        if operations > 0 { return }
        if let failure = listenerFailure { listenerFailure = nil; throw failure }
    }

    func remove(_ instance: ScriptHostInstance) { instanceList.removeAll { $0 === instance } }

    /// Disposes every instance (§9.7: their executions are cancelled and their script-owned characters unloaded). The agent host and its
    /// other agents are untouched. Pending host input is dropped, and input delivered later is ignored. Disposing twice is harmless.
    /// - Throws: a listener's error (decision N.6) or a host callback's failure raised while unwinding.
    public func dispose() throws {
        if disposed { return }
        try operation {
            defer {
                disposed = true
                stopped = nil
                input.clear(close: true)
            }
            for instance in instanceList { try instance.dispose() }
        }
    }
}
