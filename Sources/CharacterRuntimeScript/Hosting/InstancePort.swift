// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The object binding port of one instance (CharacterScript.md §14): the CharacterRuntime adapter (characters, §8), the resource provider
/// (§10.3) and the host capability adapter (host objects, §10.2). Every method runs synchronously inside a statement at the script host's
/// processed time T. Run-time failures are `ScriptRuntimeError`s with `Err.Source`. The adapter maps script calls onto the existing
/// runtime API (`CharacterAgent` requests and properties, `AgentHost` agents); it never schedules anything itself.
final class InstancePort: ScriptEngineHost {
    /// The longest `Speak`/`Think` text in UTF-16 code units (the runtime's limit, RT §19; §8.3).
    static let maxTextLength = 4096

    unowned let instance: ScriptHostInstance
    let bindings: ScriptBindings
    private var characters: [ObjectIdentifier: CharacterHandle] = [:]
    private var loaded = SlotOrderedMap<CharacterHandle>()
    private var loads: [ExactName: Int] = [:]
    private var resources: [ExactName: ResourceHandle] = [:]
    private var hostObjects: [ExactName: HostObjectHandle] = [:]
    private var boundTargets: [ScriptHostObject] = []

    init(_ instance: ScriptHostInstance, _ bindings: ScriptBindings) { self.instance = instance; self.bindings = bindings }

    private var host: ScriptHost { instance.scriptHost }
    var now: Double { host.processedTime }
    /// The instance's string limit in scalar values (§17): longer host strings are refused (decision N.7).
    var maxStringLength: Int { instance.engine.limits.maxStringLength }
    func nextExecutionId() -> Int { host.nextExecutionId() }

    // MARK: Bindings

    func bindHostObjects() {
        // one handle per object identity (decision N.9): an object bound under two names is one object for leases, events and Err.Source
        // (the first binding name in binding order)
        var byTarget: [ObjectIdentifier: HostObjectHandle] = [:]
        for (name, target) in bindings.hostObjects {
            let handle: HostObjectHandle
            if let h = byTarget[ObjectIdentifier(target)] { handle = h } else {
                handle = HostObjectHandle(name, target)
                byTarget[ObjectIdentifier(target)] = handle
                target.bind(instance, handle, instance.input, maxStringLength)
                boundTargets.append(target)
            }
            hostObjects[ExactName(name)] = handle
        }
    }

    func unbindHostObjects() {
        for target in boundTargets { target.unbind(instance) }
        boundTargets.removeAll()
    }

    /// The instance's handle of an agent (host-bound or script-owned and loaded), or nil.
    func handleOf(_ agent: CharacterAgent) -> CharacterHandle? {
        guard let h = characters[ObjectIdentifier(agent)], !h.unloaded, h.agent === agent else { return nil }
        return h
    }

    // MARK: Observations (§16.4)

    func observe(_ observation: ScriptObservation) {
        host.poll()
        let t = host.processedTime
        var e: ScriptEvent
        switch observation {
        case .started(let execution, let entry, let arguments):
            e = ScriptEvent(.started, t, instance); e.execution = instance.wrap(execution); e.entry = entry; e.arguments = arguments
        case .statement(let execution, let statement, let branch):
            e = ScriptEvent(.statement, t, instance); e.execution = instance.wrap(execution); e.statement = statement; e.branch = branch
        case .raised(let execution, let event, let arguments):
            e = ScriptEvent(.raised, t, instance); e.execution = instance.wrap(execution); e.event = event; e.arguments = arguments
        case .eventQueued(let event, let source, let arguments, let dropped):
            e = ScriptEvent(dropped ? .eventDropped : .eventQueued, t, instance); e.event = event; e.source = Self.source(source); e.arguments = arguments
        case .eventTaken(let event, let source, let arguments, let execution, let byHandler, let statement):
            e = ScriptEvent(.eventTaken, t, instance); e.event = event; e.source = Self.source(source); e.arguments = arguments
            e.execution = instance.wrap(execution); e.by = byHandler ? "handler" : "wait-for"; e.statement = byHandler ? nil : statement
        case .eventRemoved(let event, let source, let arguments, let byEnd):
            e = ScriptEvent(.eventRemoved, t, instance); e.event = event; e.source = Self.source(source); e.arguments = arguments
            e.by = byEnd ? "end" : "rebinding"
        case .error(let execution, let error, let handled):
            e = ScriptEvent(.error, t, instance); e.execution = instance.wrap(execution); e.error = ScriptHostExecution.map(error)
            e.statement = error.statement < 0 ? nil : error.statement; e.branch = error.branch; e.handled = handled
            e.callStack = error.callStack.map(ScriptHostExecution.frame)
        case .paused(let execution, let branch, let statement, let reason, let callStack):
            e = ScriptEvent(.paused, t, instance); e.execution = instance.wrap(execution); e.branch = branch; e.statement = statement
            e.reason = ScriptDebugFacts.reason(reason).rawValue; e.callStack = callStack.map(ScriptHostExecution.frame)
        case .ended(let execution, let status, let error):
            e = ScriptEvent(.ended, t, instance); e.execution = instance.wrap(execution); e.status = ScriptHostExecution.map(status).rawValue
            e.error = error.map(ScriptHostExecution.map)
            // Decision N.6: the execution's completion is set before listeners hear script-ended.
            instance.wrap(execution).finished()
        }
        instance.emit(e)
    }

    private static func source(_ source: ScriptObject) -> ScriptEventSource {
        if let c = source as? CharacterHandle { return ScriptEventSource(agent: c.agent, binding: nil) }
        return ScriptEventSource(agent: nil, binding: source.sourceName)
    }

    // MARK: Characters (§8.1, §8.2)

    private func isOnHost(_ agent: CharacterAgent) -> Bool { host.agentHost.agents.contains { $0 === agent } }

    func hostCharacter(_ context: ScriptCallContext, _ name: String) throws -> ScriptObject {
        guard let agent = bindings.character(named: name), isOnHost(agent) else {
            throw ScriptRuntimeError(ScriptErrors.characterUnavailable, source: name)
        }
        if let h = characters[ObjectIdentifier(agent)], h.agent === agent { return h }
        let handle = CharacterHandle(agent, name, hostBound: true)
        characters[ObjectIdentifier(agent)] = handle
        return handle
    }

    /// `LoadCharacter(id)` (§8.1): the same handle while loaded; a new agent from the resolver, hidden at (0, 0); error 1031 when the
    /// resolver does not have it or it cannot be loaded; 1050 when the instance already holds the limit of script-owned characters
    /// (counted while loaded).
    func loadCharacter(_ context: ScriptCallContext, _ id: String) throws -> ScriptObject {
        if let existing = loaded[id] { return existing }
        if loaded.count >= instance.engine.limits.maxCharactersPerInstance { throw ScriptRuntimeError(ScriptErrors.limitExceeded, source: id) }
        var source: CharacterSource?
        do { source = try bindings.resolver?.characters?(id) } catch let misuse as ScriptHostMisuseError { throw misuse } catch { source = nil }
        guard let source else { throw ScriptRuntimeError(ScriptErrors.characterUnavailable, source: id) }
        var options = host.characterOptions?(id) ?? AgentOptions()
        // the resolver or the options callback cancelled the execution or disposed the instance or the host (§9.6, §9.7): no character
        // is loaded for it (it would outlive the instance's unloading)
        try context.branch.throwIfCancelled()
        options.initialVisibility = .hidden
        options.initialPosition = AgentPoint(x: 0, y: 0)
        options.name = id
        let agent: CharacterAgent
        do { agent = try host.agentHost.add(try CharacterAgent(source: source, options: host.agentHost.options(options))) }
        catch let misuse as ScriptHostMisuseError { throw misuse }
        catch { throw ScriptRuntimeError(ScriptErrors.characterUnavailable, source: id) }
        let handle = CharacterHandle(agent, id, hostBound: false)
        characters[ObjectIdentifier(agent)] = handle
        loaded.set(id, handle)
        loads[ExactName(id), default: 0] += 1
        host.characterLoaded(ScriptCharacterEvent(instance: instance, id: id, agent: agent))
        return handle
    }

    /// How many times the instance has loaded `id` (1 for the first load).
    func loadNumber(_ id: String) -> Int { loads[ExactName(id)] ?? 0 }

    /// `Unload` (§8.2): error 5 for a host-bound character; otherwise the instance's requests of the character are cancelled (without
    /// error in the unloading execution, 1020 in others) and the agent is removed from the agent host.
    func unload(_ context: ScriptCallContext, _ character: ScriptObject) throws {
        let handle = try self.character(character)
        if handle.hostBound { throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall, source: handle.sourceName) }
        let mine = host.liveRequests.filter { $0.instance === instance && $0.character === handle }
        for r in mine where !r.request.isTerminal && r.execution.engine === context.execution { r.ownCancel = true }
        for r in mine { r.request.cancel() }
        host.afterRuntimeCall()
        unloadOwned(handle)
    }

    private func unloadOwned(_ handle: CharacterHandle) {
        handle.unloaded = true
        loaded.remove(handle.sourceName)
        characters.removeValue(forKey: ObjectIdentifier(handle.agent))
        host.agentHost.unload(handle.agent)
        host.afterRuntimeCall()
        host.characterUnloaded(ScriptCharacterEvent(instance: instance, id: handle.sourceName, agent: handle.agent))
    }

    /// The character of a handle; error 1031 once it is unloaded (by the script or, for a host-bound one, by the host).
    private func character(_ target: ScriptObject) throws -> CharacterHandle {
        guard let handle = target as? CharacterHandle else { throw ScriptHostFault(description: "A character member was called on another object.") }
        if handle.unloaded || !isOnHost(handle.agent) { throw ScriptRuntimeError(ScriptErrors.characterUnavailable, source: handle.sourceName) }
        return handle
    }

    // MARK: Resources (§10.3)

    func loadResource(_ context: ScriptCallContext, _ id: String) throws -> ScriptObject {
        if let existing = resources[ExactName(id)] { return existing }
        let handle = ResourceHandle(try resolve(id))
        resources[ExactName(id)] = handle
        return handle
    }

    private func resolve(_ id: String) throws -> ScriptResource {
        var resource: ScriptResource?
        do { resource = try bindings.resolver?.resources?(id) } catch let misuse as ScriptHostMisuseError { throw misuse } catch { resource = nil }
        guard let resource else { throw ScriptRuntimeError(ScriptErrors.resourceNotFound, source: id) }
        return resource
    }

    /// `LoadResString(id)`: the UTF-8 text of a `text/plain` or `text/markdown` resource (a leading byte-order mark is not part of the
    /// text); 1040, 1041, 1042 (the length limit, error 14, is the engine's).
    func loadResString(_ context: ScriptCallContext, _ id: String) throws -> String {
        let resource = try resources[ExactName(id)]?.resource ?? resolve(id)
        if !Self.isType(resource, "text/plain") && !Self.isType(resource, "text/markdown") {
            throw ScriptRuntimeError(ScriptErrors.resourceTypeMismatch, source: id)
        }
        var bytes = try Self.bytes(resource)[...]
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard let text = Self.strictUtf8(bytes) else { throw ScriptRuntimeError(ScriptErrors.resourceInvalid, source: id) }
        return text
    }

    /// Strict UTF-8 decoding (no replacement): nil for ill-formed input (overlong forms, surrogates, truncated sequences).
    static func strictUtf8(_ bytes: ArraySlice<UInt8>) -> String? {
        var scalars = String.UnicodeScalarView()
        var decoder = UTF8()
        var iterator = bytes.makeIterator()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue(let s): scalars.append(s)
            case .emptyInput: return String(scalars)
            case .error: return nil
            }
        }
    }

    static func isType(_ r: ScriptResource, _ type: String) -> Bool { ASCIIText.equalsIgnoringCase(r.mediaType, type) }

    /// The resource's bytes: any error of the read function is error 1042 (decision N.10), except SDK misuse.
    static func bytes(_ resource: ScriptResource) throws -> [UInt8] {
        do { return try resource.readBytes() }
        catch let misuse as ScriptHostMisuseError { throw misuse }
        catch { throw ScriptRuntimeError(ScriptErrors.resourceInvalid, source: resource.id) }
    }

    // MARK: Host objects (§10.2)

    func hostObject(_ context: ScriptCallContext, _ name: String, _ interfaceName: String) throws -> ScriptObject {
        guard let handle = hostObjects[ExactName(name)] else { throw ScriptRuntimeError(ScriptErrors.characterUnavailable, source: name) }
        return handle
    }

    // MARK: Properties

    func getProperty(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember) throws -> ScriptValue {
        if let r = target as? ResourceHandle {
            // strings from the host longer than the instance's string limit are error 1060 (§10.1, decision N.7)
            let text = member.resource == .name ? r.resource.id : r.resource.mediaType
            guard let value = HostValues.convert(.string(text), .string, maxStringLength) else { throw ScriptRuntimeError(ScriptErrors.hostCallFailed) }
            return value
        }
        if let o = target as? HostObjectHandle {
            guard let accessors = o.target.propertyOf(member.name), let type = member.host?.type else {
                throw ScriptRuntimeError(ScriptErrors.notSupportedMember, source: o.sourceName)
            }
            var value: ScriptValue?
            do { value = HostValues.convert(try accessors.get(), type, maxStringLength) }
            catch let misuse as ScriptHostMisuseError { throw misuse }
            catch { value = nil }
            guard let value else { throw ScriptRuntimeError(ScriptErrors.hostCallFailed, source: o.sourceName) }
            return value
        }
        let handle = try character(target)
        let agent = handle.agent
        // A Double property value that is not finite (e.g. Width after Scale = 1E+307) is an overflow (error 6, decision N.5).
        func number(_ value: Double) throws -> ScriptValue {
            guard let v = ScriptValue.double(value) else { throw ScriptRuntimeError(ScriptErrors.overflow, source: handle.sourceName) }
            return v
        }
        switch member.character {
        case .name?: return .string(handle.sourceName)
        case .left?: return try number(agent.position.x)
        case .top?: return try number(agent.position.y)
        case .width?: return try number(Double(agent.info.width) * agent.scale)
        case .height?: return try number(Double(agent.info.height) * agent.scale)
        case .scale?: return try number(agent.scale)
        case .visible?: return .boolean(agent.visibility == .showing || agent.visibility == .visible)
        case .idleEnabled?: return .boolean(agent.idleEnabled)
        case .soundEffectsEnabled?: return .boolean(agent.soundEffects)
        case .speechEnabled?: return .boolean(agent.speechEnabled ?? agent.info.hasTts)
        case .balloonEnabled?: return .boolean(agent.balloonEnabled)
        default: throw ScriptHostFault(description: "\(member.name) is not a character property.")
        }
    }

    func setProperty(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember, _ value: ScriptValue) throws {
        if let o = target as? HostObjectHandle {
            guard let setter = o.target.propertyOf(member.name)?.set else { throw ScriptRuntimeError(ScriptErrors.notSupportedMember, source: o.sourceName) }
            do { try setter(value) }
            catch let misuse as ScriptHostMisuseError { throw misuse }
            catch { throw ScriptRuntimeError(ScriptErrors.hostCallFailed, source: o.sourceName) }
            return
        }
        let handle = try character(target)
        let agent = handle.agent
        let invalid = ScriptRuntimeError(ScriptErrors.invalidProcedureCall, source: handle.sourceName)
        let number = value.numericValue ?? .nan
        let flag = value.booleanValue ?? false
        do {
            switch member.character {
            case .left?: try agent.setPosition(x: number, y: agent.position.y)
            case .top?: try agent.setPosition(x: agent.position.x, y: number)
            case .scale?:
                if !number.isFinite || number <= 0 { throw invalid }
                agent.scale = number
            case .idleEnabled?: agent.idleEnabled = flag
            case .soundEffectsEnabled?: agent.soundEffects = flag
            case .speechEnabled?: agent.speechEnabled = flag
            case .balloonEnabled?: agent.balloonEnabled = flag
            default: throw ScriptHostFault(description: "\(member.name) is not a writable character property.")
            }
        } catch is InvalidArgumentError { throw invalid }
        catch is AgentDisposedError { throw ScriptRuntimeError(ScriptErrors.characterUnavailable, source: handle.sourceName) }
        host.afterRuntimeCall()
    }

    // MARK: Methods

    func invoke(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember, _ arguments: [ScriptArgument]) throws -> ScriptOperation {
        if let o = target as? HostObjectHandle { return try callHost(context, o, member, arguments) }
        return try callCharacter(context, try character(target), member, arguments)
    }

    private func callCharacter(_ context: ScriptCallContext, _ handle: CharacterHandle, _ member: ObjectMember, _ args: [ScriptArgument]) throws -> ScriptOperation {
        let agent = handle.agent
        let source = handle.sourceName
        func text(_ i: Int) -> String { i < args.count ? args[i].value?.stringValue ?? "" : "" }
        func flag(_ i: Int) -> Bool { i < args.count ? args[i].value?.booleanValue ?? false : false }
        func number(_ i: Int) -> Double { i < args.count ? args[i].value?.numericValue ?? .nan : .nan }
        guard let which = member.character else { throw ScriptHostFault(description: "\(member.name) is not a character method.") }
        switch which {
        case .stop:
            try asOwner(handle, context) { agent.stopAll(.stopAllDefault) }
            return .done()
        case .stopAll:
            try asOwner(handle, context) { agent.stopAll(.all) }
            return .done()
        case .dismissBalloon:
            agent.dismissBalloon()
            host.afterRuntimeCall()
            return .done()
        default: break
        }
        let interrupt: Bool
        switch which {
        case .play, .playState, .think: interrupt = flag(1)
        case .speak: interrupt = flag(3)
        default: interrupt = false
        }
        if (which == .speak || which == .think) && text(0).utf16.count > Self.maxTextLength {
            throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall, source: source)
        }
        let submit: () throws -> AgentRequest
        switch which {
        case .show: let fast = flag(0); submit = { try agent.show(fast: fast) }
        case .hide: let fast = flag(0); submit = { try agent.hide(fast: fast) }
        case .play: let name = text(0); submit = { try agent.play(name, interrupt: interrupt) }
        case .playState: let name = text(0); submit = { try agent.playState(name, interrupt: interrupt) }
        case .think: let t = text(0); submit = { try agent.think(t, interrupt: interrupt) }
        case .moveTo:
            let x = number(0), y = number(1)
            let speed = args.count > 2 ? args[2].value?.numericValue : nil
            submit = { try agent.moveTo(x: x, y: y, speed: speed) }
        case .gestureAt: let x = number(0), y = number(1); submit = { try agent.gestureAt(x: x, y: y) }
        case .wait:
            let ms = args.first?.value?.exactInteger ?? -1
            if ms < 0 || ms > Int64(CharacterAgent.maxWaitMs) { throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall, source: source) }
            submit = { try agent.wait(milliseconds: Int(ms)) }
        case .speak:
            let audio = args.count > 1 ? args[1].object as? ResourceHandle : nil
            let balloon = args.count > 2 ? args[2].value?.booleanValue : nil
            submit = try Self.speakSubmission(agent, text(0), audio, balloon, interrupt)
        default: throw ScriptHostFault(description: "\(member.name) is not a character method.")
        }
        var submitted: AgentRequest?
        if interrupt { try asOwner(handle, context) { submitted = try Self.submit(handle, submit) } }
        else { submitted = try Self.submit(handle, submit) }
        guard let request = submitted else { throw ScriptHostFault(description: "No request was submitted.") }

        let execution = instance.wrap(context.execution)
        let record = host.track(request, handle, instance, execution, context.branch, context.statement, which == .playState)
        let operation = ScriptOperation()
        record.operation = operation
        operation.abandoned = { [weak record, weak host = self.host] in
            if let record, !record.request.isTerminal { record.ownCancel = true; record.request.cancel() }
            host?.afterRuntimeCall()
        }
        var e = ScriptEvent(.submitted, host.processedTime, instance)
        e.execution = execution; e.statement = context.statement; e.branch = context.branch.branchPath; e.agent = agent; e.request = request
        instance.emit(e)
        host.afterRuntimeCall()
        return operation
    }

    /// `Speak … Audio:=` (§8.3, §10.3): WAV as recorded speech (RT §16.1), MP3 as encoded audio with the declared duration (R3, RT §16.5);
    /// another type is 1041, an invalid entry 1042.
    private static func speakSubmission(_ agent: CharacterAgent, _ text: String, _ audio: ResourceHandle?, _ balloon: Bool?, _ interrupt: Bool) throws
        -> () throws -> AgentRequest {
        let options = SpeakOptions(balloon: balloon, interrupt: interrupt)
        guard let audio else { return { try agent.speak(text, options: options) } }
        let resource = audio.resource
        if isType(resource, "audio/wav") {
            let wave: WaveAudio
            do { wave = try WaveAudio.read(try bytes(resource)) }
            catch let e as ScriptRuntimeError { throw e }
            catch let misuse as ScriptHostMisuseError { throw misuse }
            catch { throw ScriptRuntimeError(ScriptErrors.resourceInvalid, source: resource.id) }
            return { try agent.speak(SpeechContent(text: text, audio: wave), options: options) }
        }
        if isType(resource, EncodedAudio.mpeg) {
            let data = try bytes(resource)
            let encoded: EncodedAudio
            do { encoded = try EncodedAudio(data: data, mediaType: EncodedAudio.mpeg, durationMs: resource.durationMs ?? -1) }
            catch { throw ScriptRuntimeError(ScriptErrors.resourceInvalid, source: resource.id) }
            return { try agent.speak(text, audio: encoded, options: options) }
        }
        throw ScriptRuntimeError(ScriptErrors.resourceTypeMismatch, source: resource.id)
    }

    private static func submit(_ handle: CharacterHandle, _ submit: () throws -> AgentRequest) throws -> AgentRequest {
        do { return try submit() }
        catch is AgentDisposedError { throw ScriptRuntimeError(ScriptErrors.characterUnavailable, source: handle.sourceName) }
        catch is InvalidArgumentError { throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall, source: handle.sourceName) }
    }

    /// `Stop`, `StopAll` and `Interrupt:=True` act on the whole agent (§8.2, §8.3): the requests of the same execution they end continue
    /// their waiters without error; those of other executions and of the host raise 1020.
    private func asOwner(_ handle: CharacterHandle, _ context: ScriptCallContext, _ action: () throws -> Void) throws {
        let mine = host.liveRequests.filter { $0.character.agent === handle.agent && $0.execution.engine === context.execution && !$0.ownCancel }
        for r in mine { r.ownCancel = true }
        do {
            defer { for r in mine where !r.request.isTerminal { r.ownCancel = false } }
            do { try action() }
            catch is AgentDisposedError { throw ScriptRuntimeError(ScriptErrors.characterUnavailable, source: handle.sourceName) }
        }
        host.afterRuntimeCall()
    }

    /// A host method call (§10.2): numbered per script host, reported (`script-host-call`, then `script-host-result` when it completes),
    /// completed inside the handler or later as host input; an absent optional member is error 438.
    private func callHost(_ context: ScriptCallContext, _ target: HostObjectHandle, _ member: ObjectMember, _ args: [ScriptArgument]) throws -> ScriptOperation {
        guard let description = member.host else { throw ScriptHostFault(description: "A host member without a description.") }
        guard let handler = target.target.methodOf(description.name) else { return .error(ScriptErrors.notSupportedMember, target.sourceName) }
        var values = [ScriptValue]()
        for (i, a) in args.enumerated() {
            if let v = a.value { values.append(v); continue }
            guard i < description.parameters.count, let d = description.parameters[i].defaultValue else {
                throw ScriptHostFault(description: "A host argument is missing.")
            }
            values.append(d)
        }
        let number = host.nextCallNumber()
        let execution = instance.wrap(context.execution)
        var e = ScriptEvent(.hostCall, host.processedTime, instance)
        e.execution = execution; e.statement = context.statement; e.branch = context.branch.branchPath; e.call = number
        e.object = target.sourceName; e.member = description.name; e.arguments = values
        instance.emit(e)
        let call = ScriptHostCall(instance.input, number, target.sourceName, description, values, maxStringLength)
        // a failing handler is error 1060; SDK misuse inside it propagates as misuse (decision N.11)
        do { try handler(call) }
        catch let misuse as ScriptHostMisuseError { throw misuse }
        catch let hostError as ScriptHostCallError { call.handlerFailed(hostError.number) }
        catch { call.handlerFailed(nil) }
        let operation = ScriptOperation()
        let binding = target.sourceName
        if call.endHandler({ [weak self, weak operation] result, error in
            guard let self, let operation else { return }
            self.complete(operation, number, binding, result, error)
        }) {
            complete(operation, number, binding, call.syncResult, call.syncError)
            return operation
        }
        operation.abandoned = { call.abandon() }
        return operation
    }

    private func complete(_ operation: ScriptOperation, _ number: Int, _ binding: String, _ result: ScriptValue?, _ error: Int?) {
        if !operation.isPending || instance.isDisposed { return }
        var e = ScriptEvent(.hostResult, host.processedTime, instance)
        e.call = number
        e.result = error == nil ? result : nil
        e.errorNumber = error
        instance.emit(e)
        if let n = error { operation.fail(Int32(n), binding) } else { operation.complete(result) }
    }

    // MARK: Events and lifetime

    func raiseEvent(_ context: ScriptCallContext, _ event: EventSymbol, _ arguments: [ScriptValue]) throws {
        instance.raise(instance.wrap(context.execution), event.name, arguments)
    }

    func executionFinished(_ execution: ScriptExecution) {
        if execution.status != .completed { host.cancelOwned(host.liveRequests.filter { $0.execution.engine === execution }) }
        instance.forget(execution)
    }

    func branchCancelled(_ branch: ScriptFiber) {
        host.cancelOwned(host.liveRequests.filter { $0.branch === branch || branch.isAncestor(of: $0.branch) })
    }

    func instanceEnded(_ ended: ScriptInstance) {
        host.cancelOwned(host.liveRequests.filter { $0.instance === instance })
        for handle in loaded.values { unloadOwned(handle) }
    }
}
