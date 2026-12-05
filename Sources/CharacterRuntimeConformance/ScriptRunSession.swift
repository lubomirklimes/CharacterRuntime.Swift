// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): ScriptRunSession.cs.

import Foundation
import CharacterRuntimeAcs
import CharacterRuntimeCore
import CharacterRuntimeScript
import CharacterRuntimePack

/// One run of a `script-run` fixture (Conformance.md §13.5) in one variant of §13.6: the agents of §6.1 on one agent host with a manual
/// clock, a `ScriptHost` over them, the fixture's bindings (host characters, loadable characters, scripted host objects, resources), then
/// the steps. Records the result of §6.2 (events, requests, frames, images, audio, calls, final, end) and the script events and
/// executions of §13.5.
final class ScriptRunSession {
    let input: [String: CValue]
    let named: (String) throws -> [UInt8]
    let variant: String
    let clock = ManualClock()
    var slots: [Slot] = []
    var events: [CValue] = [], frames: [CValue] = [], audio: [CValue] = [], calls: [CValue] = [], script: [CValue] = [], inspections: [CValue] = []
    var images: [String: CValue] = [:]
    var instances: [String: ScriptHostInstance] = [:]
    var executions: [Int: ScriptHostExecution] = [:]
    var hostObjects: [(name: String, object: ScriptHostObject)] = []
    var hostCalls: [Int: ScriptHostCall] = [:]
    var loadNumbers: [String: Int] = [:]
    let multi: Bool
    var agentHost: AgentHost!
    var scriptHost: ScriptHost!
    var loadingName: String?
    var runnerError: ConformanceError?

    final class Slot {
        let id: String
        var agent: CharacterAgent!
        var requests: [Int64: AgentRequest] = [:]
        var images: [String: CValue] = [:]
        var shown: String?
        var unloaded = false
        init(_ id: String) { self.id = id }
    }

    /// Creates the instance of a `scriptCreate` step instead of parsing `source`: the pack bridge's `createInstance` for
    /// `pack-script-resources` (CF §14.5). Nil for `script-run`.
    let createInstance: ((ScriptHost, ScriptBindings, ScriptInstanceOptions) throws -> ScriptCreateResult)?

    init(input: [String: CValue], named: @escaping (String) throws -> [UInt8], variant: String,
         create: ((ScriptHost, ScriptBindings, ScriptInstanceOptions) throws -> ScriptCreateResult)? = nil) {
        self.input = input; self.named = named; self.variant = variant; self.createInstance = create
        multi = (input["steps"]?.list ?? []).contains { $0["instance"] != nil }
    }

    var nowMs: Double { clock.nowMs }

    /// A runner error raised inside a callback (it cannot be thrown through the runtime or the script host).
    func record(_ error: ConformanceError) { if runnerError == nil { runnerError = error } }

    func run() throws -> CValue {
        let host = AgentHost(clock: clock)
        agentHost = host
        defer { host.dispose() }
        for a in In.listOrEmpty(.object(input), "agents") { slots.append(try load(a)) }
        let sh = try ScriptHost(agentHost: host, clock: clock)
        scriptHost = sh
        defer { try? sh.dispose() }
        sh.oracleMode = variant == "oracle"
        sh.afterRuntimeAdvance = { [unowned self] in self.tick($0) }
        sh.afterRuntimeEvents = { [unowned self] in self.recordEvents($0) }
        sh.afterSettleRound = { [unowned self] in self.tick([]) }
        sh.characterOptions = { [unowned self] in self.characterOptions($0) }
        sh.onCharacterLoaded = { [unowned self] e in
            let slot = Slot(self.loadingName ?? e.id)
            slot.agent = e.agent
            self.slots.append(slot)
            self.loadingName = nil
        }
        sh.onCharacterUnloaded = { [unowned self] e in self.slotOf(e.agent)?.unloaded = true }
        try buildHostObjects()
        let steps = try In.list(.object(input), "steps")
        for (i, step) in steps.enumerated() {
            try self.step(i, step)
            if let runnerError { throw runnerError }
        }
        for slot in slots where !slot.images.isEmpty { images[slot.id] = .object(slot.images) }
        var requests = [CValue]()
        for s in slots { for r in s.requests.values.sorted(by: { $0.id < $1.id }) { requests.append(try request(s, r)) } }
        var final = [String: CValue]()
        for s in slots { final[s.id] = try finalState(s) }
        var executionList = [CValue]()
        for id in executions.keys.sorted() { executionList.append(execution(executions[id]!)) }
        var result: [String: CValue] = ["events": .list(events), "frames": .list(frames), "images": .object(images), "audio": .list(audio),
                                        "calls": .list(calls), "requests": .list(requests), "final": .object(final),
                                        "end": .int(try Canonical.milli(clock.nowMs)), "script": .list(script), "executions": .list(executionList)]
        // §13.5 Inspection: the member exists only in fixtures with a debugInspect step
        if steps.contains(where: { $0["op"]?.string == "debugInspect" }) { result["inspections"] = .list(inspections) }
        return .object(result)
    }

    // MARK: Agents (CF §6.1)

    func load(_ a: CValue) throws -> Slot {
        let slot = Slot(try In.text(a, "id"))
        if slot.id.unicodeScalars.contains("#") || slots.contains(where: { $0.id == slot.id }) {
            throw ConformanceError("fixture", "Agent ids are unique and contain no '#'.")
        }
        guard let object = a.object else { throw ConformanceError("fixture", "An agent is an object.") }
        let bytes = try ConformanceRunner.bytes(object, named)
        var options = self.options(slot.id)
        if let list = a["samples"]?.list { options.random = ScriptedRandom(list.map { Int($0.int ?? 0) }) }
        switch a["idle"] {
        case .bool(true)?: options.idle = IdleOptions(enabled: true)
        case .object?: options.idle = IdleOptions(enabled: true, firstDelayMs: Double(In.int(a["idle"]!, "firstDelayMs", 4000)),
                                                  intervalMs: Double(In.int(a["idle"]!, "intervalMs", 4000)), playsBeforeNextLevel: Int(In.int(a["idle"]!, "plays", 10)))
        default: options.idle = IdleOptions(enabled: false)
        }
        options.seed = In.int(a, "seed", 0)
        options.initialVisibility = In.flag(a, "visible", true) ? .visible : .hidden
        options.initialPosition = AgentPoint(x: Double(In.int(a, "x", 0)), y: Double(In.int(a, "y", 0)))
        options.soundEffects = In.flag(a, "soundEffects", true)
        if In.flag(a, "speechProvider") { options.speech = RunSpeechProvider(session: self) }
        options.speechOptions = SpeechOptions(voiceId: In.textOrNil(a, "voice"), enabled: In.flagOrNil(a, "speechEnabled"))
        options.movement = MovementOptions(speed: Double(In.int(a, "speed", 400)))
        slot.agent = try agentHost.load(bytes: bytes, sourceName: slot.id, options: options)
        if let balloon = In.flagOrNil(a, "balloon") { slot.agent.balloonEnabled = balloon }
        return slot
    }

    /// The defaults of §6.1 with recording outputs.
    func options(_ id: String) -> AgentOptions {
        var o = AgentOptions()
        o.name = id
        o.idle = IdleOptions(enabled: false)
        o.audio = { [unowned self] in RunRecordingSink(session: self, agent: id, channel: "effects") }
        o.speechAudio = { [unowned self] in RunRecordingSink(session: self, agent: id, channel: "speech") }
        return o
    }

    /// A character the script loads: §6.1 defaults (the script host makes it start hidden), named by its id or `id#n`.
    func characterOptions(_ id: String) -> AgentOptions {
        let n = (loadNumbers[id] ?? 0) + 1
        loadNumbers[id] = n
        let name = n == 1 ? id : id + "#" + String(n)
        loadingName = name
        return options(name)
    }

    func slotOf(_ agent: CharacterAgent) -> Slot? { slots.first { $0.agent === agent } }
    func agentName(_ agent: CharacterAgent) throws -> String {
        guard let slot = slotOf(agent) else { throw ConformanceError("runner", "An agent without a slot.") }
        return slot.id
    }
    func slotOf(_ id: String) throws -> Slot {
        guard let s = slots.first(where: { $0.id == id }) else { throw ConformanceError("fixture", "Unknown agent: " + id) }
        return s
    }

    // MARK: Bindings (CF §13.5)

    var bindingsInput: CValue { input["bindings"] ?? .object([:]) }

    func buildHostObjects() throws {
        for spec in In.listOrEmpty(bindingsInput, "hostObjects") {
            let name = try In.text(spec, "name")
            guard let interface = spec["interface"], case .object = interface else { throw ConformanceError("fixture", "A host object needs an 'interface'.") }
            let (parsed, problems) = ScriptInterfaceDescription.fromJson(Canonical.serialize(interface))
            guard let description = parsed else {
                throw ConformanceError("fixture", "Invalid interface description: " + problems.map(\.message).joined(separator: "; "))
            }
            let target = ScriptHostObject(description)
            let behavior = spec["behavior"]?.object ?? [:]
            let properties = spec["properties"]?.object ?? [:]
            for member in description.members {
                if member.kind == .property {
                    guard let initial = properties[member.name] else { throw ConformanceError("fixture", "Property \(member.name) has no initial value.") }
                    let box = ValueBox(try TypedValues.fromTyped(initial))
                    try target.property(member.name, get: { box.value }, set: member.isWritable ? { box.value = $0 } : nil)
                    continue
                }
                guard let b = behavior[member.name], case .object = b else {
                    if member.isOptional { continue }
                    throw ConformanceError("fixture", "Required member \(member.name) has no behavior.")
                }
                let result: ScriptValue? = try b["result"].flatMap { $0 == .null ? nil : try TypedValues.fromTyped($0) }
                try target.method(member.name) { [unowned self] call in
                    self.hostCalls[call.number] = call
                    if In.flag(b, "defer") { return }
                    if let error = b["error"], case .object = error {
                        try call.fail(error["number"]?.int.map { Int($0) })
                        return
                    }
                    call.complete(result)
                }
            }
            hostObjects.append((name, target))
        }
    }

    final class ValueBox { var value: ScriptValue; init(_ value: ScriptValue) { self.value = value } }

    func createBindings() throws -> ScriptBindings {
        var bindings = ScriptBindings(resolver: ScriptResolver(
            characters: { [unowned self] in self.resolveCharacter($0) },
            resources: { [unowned self] in try self.resolveResource($0) }))
        if let characters = bindingsInput["characters"]?.object {
            for (name, agent) in characters.sorted(by: { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }) {
                guard let id = agent.string else { throw ConformanceError("fixture", "A character binding names an agent id.") }
                bindings.bindCharacter(name, to: try slotOf(id).agent)
            }
        }
        for (name, target) in hostObjects { bindings.bindHostObject(name, to: target) }
        return bindings
    }

    func resolveCharacter(_ id: String) -> CharacterSource? {
        guard let entry = bindingsInput["loadable"]?[id]?.object else { return nil }
        do {
            let bytes = try ConformanceRunner.bytes(entry, named)
            return AcsCharacterSource(try AcsDocument(bytes: bytes, source: id))
        } catch let e as ConformanceError { record(e); return nil }
        catch { return nil }
    }

    func resolveResource(_ id: String) throws -> ScriptResource? {
        for r in In.listOrEmpty(.object(input), "resources") {
            guard try In.text(r, "id") == id else { continue }
            let type = try In.text(r, "type")
            let bytes: [UInt8]
            do {
                bytes = r["base64"] != nil ? try FixtureInputs.base64(try In.text(r, "base64")) : try named(try In.text(r, "input"))
                if let sha = r["inputSha256"]?.string, SHA256.hex(bytes) != sha {
                    throw ConformanceError("input-hash", "Resource '\(id)' does not have the SHA-256 the fixture names.")
                }
                if !["image/png", "image/jpeg", "audio/wav", "audio/mpeg", "text/plain", "text/markdown", "application/json"].contains(type) {
                    throw ConformanceError("fixture", "Not a media type of CharacterPack.md §8: " + type)
                }
            } catch let e as ConformanceError { record(e); return nil }
            let duration = r["durationMs"]?.int.map { Int($0) }
            do {
                // The provider applies the content check of CP §8 at first use (CF §13.5).
                return try ScriptResource(id: id, mediaType: type, language: In.textOrNil(r, "language"), durationMs: duration) {
                    if let problem = ContentChecks.check(type, bytes) { throw ScriptResourceError(problem) }
                    return bytes
                }
            } catch { record(ConformanceError("fixture", "Invalid resource '\(id)': \(error)")); return nil }
        }
        return nil
    }

    // MARK: Steps

    func instanceOf(_ step: CValue) throws -> ScriptHostInstance {
        let key = In.textOrNil(step, "instance") ?? ""
        if multi && key.isEmpty { throw ConformanceError("fixture", "Fixtures with several instances name the instance of every script step.") }
        guard let instance = instances[key] else { throw ConformanceError("fixture", "Unknown instance: " + key) }
        return instance
    }

    func callRecord(_ index: Int, _ op: String, _ key: String, _ value: CValue) -> CValue {
        .object(["step": .int(Int64(index)), "op": .string(op), key: value])
    }

    func step(_ index: Int, _ step: CValue) throws {
        let op = try In.text(step, "op")
        do {
            switch op {
            case "scriptCreate": try create(index, step); return
            case "scriptRun": try runEntry(index, step); return
            case "scriptCancel":
                let id = Int(try In.int(step, "execution"))
                guard let execution = executions[id] else { throw ConformanceError("fixture", "Execution \(id) does not exist.") }
                calls.append(callRecord(index, op, "result", .bool(try execution.cancel())))
                return
            case "scriptDispose": try instanceOf(step).dispose(); return
            case "reportClick": try instanceOf(step).reportClick(try slotOf(In.textOrNil(step, "agent") ?? slots[0].id).agent); return
            case "reportDoubleClick": try instanceOf(step).reportDoubleClick(try slotOf(In.textOrNil(step, "agent") ?? slots[0].id).agent); return
            case "hostEvent":
                let objectName = try In.text(step, "object")
                guard let target = hostObjects.first(where: { $0.name == objectName })?.object else { throw ConformanceError("fixture", "Unknown host object.") }
                try target.raiseEvent(try In.text(step, "event"), try In.listOrEmpty(step, "arguments").map(TypedValues.fromTyped))
                return
            case "hostCallComplete":
                let number = Int(try In.int(step, "call"))
                guard let call = hostCalls[number] else { throw ConformanceError("fixture", "Host call \(number) was not made.") }
                if let error = step["error"], case .object = error { try call.fail(error["number"]?.int.map { Int($0) }) }
                else { call.complete(try step["result"].flatMap { $0 == .null ? nil : try TypedValues.fromTyped($0) }) }
                return
            case "advance": try advance(try In.int(step, "target")); return
            case "debugBreakpoints": try instanceOf(step).setBreakpoints(try In.list(step, "statements").map { Int($0.int ?? -1) }); return
            case "debugResume": try instanceOf(step).resume(); return
            case "debugStep":
                let instance = try instanceOf(step)
                switch try In.text(step, "mode") {
                case "into": try instance.stepInto()
                case "over": try instance.stepOver()
                case "out": try instance.stepOut()
                default: throw ConformanceError("fixture", "debugStep mode is into, over or out.")
                }
                return
            case "debugSuspend": try instanceOf(step).suspend(); return
            case "debugCancelSuspend": calls.append(callRecord(index, op, "result", .bool(try instanceOf(step).cancelSuspend()))); return
            case "debugInspect":
                inspections.append(try ScriptInspection.record(index, try instanceOf(step), step, agentName: { [unowned self] in try self.agentName($0) }))
                return
            case "advanceRuntime", "run", "runUntilIdle", "runDue":
                throw ConformanceError("fixture", "Only the script steps move the clock in script-run (CF §13.5).")
            default: break
            }
            try runtimeStep(index, op, step)
        } catch let misuse as ScriptHostMisuseError {
            switch misuse.kind {
            case .invalidArgument: calls.append(callRecord(index, op, "throws", .string("invalid-argument")))
            case .disposed: calls.append(callRecord(index, op, "throws", .string("disposed")))
            case .invalidOperation: throw misuse
            }
        } catch is InvalidArgumentError {
            calls.append(callRecord(index, op, "throws", .string("invalid-argument")))
        } catch is AgentDisposedError {
            calls.append(callRecord(index, op, "throws", .string("disposed")))
        }
    }

    func create(_ index: Int, _ step: CValue) throws {
        let key = In.textOrNil(step, "instance") ?? ""
        if instances[key] != nil { throw ConformanceError("fixture", "The instance exists already.") }
        guard let stepObject = step.object else { throw ConformanceError("fixture", "A step is an object.") }
        let limits = try ScriptKinds.limits(stepObject)
        // statementsPerAdvance sets the script host's per-advance budget (CF §13.1), not an instance limit
        if step["limits"]?["statementsPerAdvance"] != nil { try scriptHost.setAdvanceBudget(ScriptKinds.advanceBudget(stepObject)) }
        let options = ScriptInstanceOptions(seed: In.int(step, "seed", 0), limits: limits)
        let result: ScriptCreateResult
        if let createInstance {
            result = try createInstance(scriptHost, try createBindings(), options)
        } else {
            let parsed = try CharacterScript.parse(utf8: try ScriptKinds.source(input), limits: limits ?? .default)
            guard let tree = parsed.tree, parsed.success else {
                calls.append(callRecord(index, "scriptCreate", "refused",
                                        .list(Self.sortedDistinct(parsed.diagnostics.filter(\.isError).map(\.code)).map(CValue.string))))
                return
            }
            result = try scriptHost.createInstance(tree, bindings: try createBindings(), options: options)
        }
        guard let instance = result.instance else {
            calls.append(callRecord(index, "scriptCreate", "refused", .list(result.refusals.map(CValue.string))))
            return
        }
        instances[key] = instance
        instance.onScriptEvent = { [unowned self] e in
            do { try self.recordScript(key, e) } catch let error as ConformanceError { self.record(error) }
        }
    }

    static func sortedDistinct(_ codes: [String]) -> [String] {
        var seen = Set<String>(), out = [String]()
        for c in codes where seen.insert(c).inserted { out.append(c) }
        return out.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
    }

    func runEntry(_ index: Int, _ step: CValue) throws {
        let instance = try instanceOf(step)
        let entry = In.textOrNil(step, "entry") ?? "Main"
        var positional: [ScriptValue]?
        var namedArguments: [(name: String, value: ScriptValue)]?
        switch step["arguments"] {
        case nil, .null?: break
        case .object(let map)?:
            namedArguments = try map.sorted(by: { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }).map { ($0.key, try TypedValues.fromTyped($0.value)) }
        case .list(let list)?: positional = try list.map(TypedValues.fromTyped)
        default: throw ConformanceError("fixture", "'arguments' is a list or an object of typed values.")
        }
        let result = try instance.run(entry, arguments: positional, named: namedArguments)
        if let execution = result.execution { executions[execution.id] = execution }
        else { calls.append(callRecord(index, "scriptRun", "refused", .list(result.refusals.map(CValue.string)))) }
    }

    /// An `advance` step in this run's variant (§13.6).
    func advance(_ target: Int64) throws {
        let size: Int64 = variant == "step10" ? 10 : variant == "step70" ? 70 : 0
        let start = scriptHost.processedTime
        let goal = Double(target)
        if size == 0 || goal < start { try advanceUntilReached(goal); return }
        var k: Int64 = 1
        while true {
            let next = min(start + Double(k * size), goal)
            try advanceUntilReached(next)
            if next >= goal { return }
            k += 1
        }
    }

    /// One `advance` of CF §13.5: `scriptHost.advance(target)` repeated until `reachedTarget` (CS §9.3 *Partial advance*), or once while the
    /// debugger suspends an instance (T does not move).
    func advanceUntilReached(_ target: Double) throws {
        while try !scriptHost.advance(to: target).reachedTarget && !scriptHost.isSuspended {
            if let runnerError { throw runnerError }
        }
    }

    /// The runtime steps of CF §6.1 that `script-run` accepts.
    static let runtimeOps: Set<String> = ["play", "playState", "show", "hide", "moveTo", "gestureAt", "think", "speak", "timedWait", "cancel", "stopAll",
                                          "pause", "resume", "reset", "setPosition", "dismissBalloon", "set", "unload"]

    func runtimeStep(_ index: Int, _ op: String, _ step: CValue) throws {
        guard Self.runtimeOps.contains(op) else { throw ConformanceError("fixture", "Unknown script-run operation: " + op) }
        if slots.isEmpty { throw ConformanceError("fixture", "The runtime step \(op) needs an agent.") }
        let slot = try slotOf(In.textOrNil(step, "agent") ?? slots[0].id)
        let agent = slot.agent!
        switch op {
        case "play": track(slot, try agent.play(try In.text(step, "animation"), interrupt: In.flag(step, "interrupt")))
        case "playState": track(slot, try agent.playState(try In.text(step, "state"), interrupt: In.flag(step, "interrupt")))
        case "show": track(slot, try agent.show(fast: In.flag(step, "fast")))
        case "hide": track(slot, try agent.hide(fast: In.flag(step, "fast")))
        case "moveTo": track(slot, try agent.moveTo(x: Double(try In.int(step, "x")), y: Double(try In.int(step, "y")), speed: step["speed"]?.int.map(Double.init)))
        case "gestureAt": track(slot, try agent.gestureAt(x: Double(try In.int(step, "x")), y: Double(try In.int(step, "y"))))
        case "think": track(slot, try agent.think(try In.text(step, "text"), interrupt: In.flag(step, "interrupt")))
        case "speak": track(slot, try agent.speak(try In.text(step, "text"), options: SpeakOptions(balloon: In.flagOrNil(step, "balloon"), interrupt: In.flag(step, "interrupt"))))
        case "timedWait":
            let ms = try In.int(step, "ms")
            track(slot, try agent.wait(milliseconds: ms < Int64(Int32.min) || ms > Int64(Int32.max) ? -1 : Int(ms), interrupt: In.flag(step, "interrupt")))
        case "cancel":
            let id = try In.int(step, "request")
            guard let request = slot.requests[id] else { throw ConformanceError("fixture", "Request #\(id) of \(slot.id) does not exist.") }
            calls.append(callRecord(index, op, "result", .bool(request.cancel())))
        case "stopAll":
            calls.append(callRecord(index, op, "result", .int(Int64(agent.stopAll(In.textOrNil(step, "kinds") == "all" ? .all : .stopAllDefault)))))
        case "pause": agent.pause()
        case "resume": agent.resume()
        case "reset": agent.reset()
        case "setPosition": try agent.setPosition(x: Double(try In.int(step, "x")), y: Double(try In.int(step, "y")))
        case "dismissBalloon": agent.dismissBalloon()
        case "set":
            if let idle = In.flagOrNil(step, "idle") { agent.idleEnabled = idle }
            if let effects = In.flagOrNil(step, "soundEffects") { agent.soundEffects = effects }
            if let balloon = In.flagOrNil(step, "balloon") { agent.balloonEnabled = balloon }
        case "unload": agentHost.unload(agent); slot.unloaded = true
        default: throw ConformanceError("fixture", "Unknown script-run operation: " + op)
        }
    }

    func track(_ slot: Slot, _ request: AgentRequest) { slot.requests[request.id] = request }

    // MARK: Observation

    /// After every `AgentHost.advance` of the script host: the runtime events and a frame sample per agent (§6.2).
    func tick(_ batch: [AgentEvent]) {
        do { try tickCore(batch) } catch let e as ConformanceError { record(e) } catch { record(ConformanceError("non-finite", "\(error)")) }
    }

    private func tickCore(_ batch: [AgentEvent]) throws {
        try recordEventsCore(batch)
        for slot in slots where !slot.unloaded {
            let frame = slot.agent.currentFrame
            var key: String?
            if frame.hasImage {
                let k = "\(frame.animation)/\(frame.frame)" + (frame.mouth.map { "/\($0.rawValue)" } ?? "")
                key = k
                if slot.images[k] == nil { slot.images[k] = .string(compose(slot.agent)) }
            }
            var sample: [String: CValue] = ["agent": .string(slot.id), "animation": .int(Int64(frame.animation)), "frame": .int(Int64(frame.frame)),
                                            "mouth": frame.mouth.map { .int(Int64($0.rawValue)) } ?? .null, "blank": .bool(frame.blank), "visible": .bool(frame.visible),
                                            "x": .int(try Canonical.milli(frame.position.x)), "y": .int(try Canonical.milli(frame.position.y)),
                                            "image": key.map(CValue.string) ?? .null]
            let text = Canonical.serialize(.object(sample))
            if slot.shown == text { continue }
            slot.shown = text
            sample["t"] = .int(try Canonical.milli(clock.nowMs))
            frames.append(.object(sample))
        }
    }

    /// The runtime events of one delivery (a step, or a delivery at T between steps, decision N.4) in delivery order.
    func recordEvents(_ batch: [AgentEvent]) {
        do { try recordEventsCore(batch) } catch let e as ConformanceError { record(e) } catch { record(ConformanceError("non-finite", "\(error)")) }
    }

    private func recordEventsCore(_ batch: [AgentEvent]) throws {
        for e in batch {
            if let slot = slots.first(where: { $0.agent.id == e.agentId }) { events.append(try TraceEvents.describe(e, agent: slot.id)) }
        }
    }

    func compose(_ agent: CharacterAgent) -> String {
        do { return try agent.composeFrame().map { SHA256.hex($0.pixels) } ?? "none" }
        catch { if let code = ConformanceRunner.errorCode(error) { return "error:" + code }; return "error:unknown" }
    }

    /// The canonical script event of CS §16.4 / CF §13.5.
    func recordScript(_ instance: String, _ e: ScriptEvent) throws {
        if e.type == .statement { return }
        if let x = e.execution, executions[x.id] == nil { executions[x.id] = x }
        if e.type == .submitted, let agent = e.agent, let request = e.request, let owner = slotOf(agent) { track(owner, request) }
        var o: [String: CValue] = ["t": .int(try Canonical.milli(e.timeMs)), "type": .string(e.type.rawValue)]
        func values(_ v: [ScriptValue]?) -> CValue { .list((v ?? []).map(TypedValues.toTyped)) }
        func source() throws -> CValue {
            if let agent = e.source?.agent { return .string(try agentName(agent)) }
            return e.source?.binding.map(CValue.string) ?? .null
        }
        func stack() -> CValue {
            .list((e.callStack ?? []).map { .object(["procedure": .string($0.procedure), "statement": $0.statement.map { .int(Int64($0)) } ?? .null]) })
        }
        func optInt(_ v: Int?) -> CValue { v.map { .int(Int64($0)) } ?? .null }
        func optString(_ v: String?) -> CValue { v.map(CValue.string) ?? .null }
        let executionId: CValue = e.execution.map { .int(Int64($0.id)) } ?? .null
        switch e.type {
        case .started: o["execution"] = executionId; o["entry"] = optString(e.entry); o["arguments"] = values(e.arguments)
        case .submitted:
            o["execution"] = executionId; o["statement"] = optInt(e.statement); o["agent"] = .string(try agentName(e.agent!))
            o["request"] = .int(e.request!.id)
        case .requestEnded:
            o["execution"] = executionId; o["agent"] = .string(try agentName(e.agent!)); o["request"] = .int(e.request!.id)
            o["status"] = optString(e.status); o["code"] = optString(e.code)
        case .hostCall:
            o["execution"] = executionId; o["statement"] = optInt(e.statement); o["call"] = optInt(e.call); o["object"] = optString(e.object)
            o["member"] = optString(e.member); o["arguments"] = values(e.arguments)
        case .hostResult:
            o["call"] = optInt(e.call)
            if let number = e.errorNumber { o["error"] = .object(["number": .int(Int64(number))]) }
            else { o["result"] = e.result.map(TypedValues.toTyped) ?? .null }
        case .raised: o["execution"] = executionId; o["event"] = optString(e.event); o["arguments"] = values(e.arguments)
        case .eventQueued, .eventDropped: o["event"] = optString(e.event); o["source"] = try source(); o["arguments"] = values(e.arguments)
        case .eventTaken:
            o["event"] = optString(e.event); o["source"] = try source(); o["arguments"] = values(e.arguments); o["execution"] = executionId
            o["by"] = optString(e.by)
            if e.by == "wait-for" { o["statement"] = optInt(e.statement) }
        case .eventRemoved: o["event"] = optString(e.event); o["source"] = try source(); o["arguments"] = values(e.arguments); o["by"] = optString(e.by)
        case .error:
            o["execution"] = executionId; o["branch"] = .list((e.branch ?? []).map { .int(Int64($0)) }); o["statement"] = optInt(e.statement)
            o["number"] = optInt(e.error?.number); o["source"] = optString(e.error?.source); o["handled"] = e.handled.map(CValue.bool) ?? .null
            o["callStack"] = stack()
        case .paused:
            o["execution"] = executionId; o["branch"] = .list((e.branch ?? []).map { .int(Int64($0)) }); o["statement"] = optInt(e.statement); o["reason"] = optString(e.reason); o["callStack"] = stack()
        case .ended:
            o["execution"] = executionId; o["status"] = optString(e.status)
            o["error"] = e.error.map { .object(["number": .int(Int64($0.number)), "statement": optInt($0.statement)]) } ?? .null
        case .statement: return
        }
        if multi { o["instance"] = .string(instance) }
        script.append(.object(o))
    }

    func execution(_ x: ScriptHostExecution) -> CValue {
        var o: [String: CValue] = ["execution": .int(Int64(x.id)), "entry": .string(x.entry), "status": .string(x.state.rawValue),
                                   "error": x.error.map { .object(["number": .int(Int64($0.number)), "statement": $0.statement.map { .int(Int64($0)) } ?? .null]) } ?? .null]
        if multi, let key = instances.first(where: { $0.value === x.instance })?.key { o["instance"] = .string(key) }
        return .object(o)
    }

    func request(_ slot: Slot, _ r: AgentRequest) throws -> CValue {
        .object(["agent": .string(slot.id), "id": .int(r.id), "kind": .string(r.kind.name), "status": .string(r.status.rawValue), "reason": .string(r.reason.rawValue),
                 "code": r.failureCode.isEmpty ? .null : .string(r.failureCode),
                 "started": try r.startedAtMs.map { .int(try Canonical.milli($0)) } ?? .null, "ended": try r.endedAtMs.map { .int(try Canonical.milli($0)) } ?? .null])
    }

    func finalState(_ slot: Slot) throws -> CValue {
        if slot.unloaded { return .object(["unloaded": .bool(true)]) }
        let a = slot.agent!, f = a.currentFrame
        return .object(["visibility": .string(a.visibility.rawValue), "x": .int(try Canonical.milli(a.position.x)), "y": .int(try Canonical.milli(a.position.y)),
                        "idleLevel": .int(Int64(a.idleLevel)), "animation": .int(Int64(f.animation)), "frame": .int(Int64(f.frame)), "blank": .bool(f.blank),
                        "active": a.activeRequest.map { .int($0.id) } ?? .null, "queued": .int(Int64(a.queuedRequests.count)), "paused": .bool(a.isPaused),
                        "balloon": .bool(a.balloon.visible)])
    }

    func recordAudio(agent: String, channel: String, op: String, clip: WaveAudio?, offsetMs: Double) {
        do {
            var o: [String: CValue] = ["t": .int(try Canonical.milli(clock.nowMs)), "agent": .string(agent), "channel": .string(channel), "op": .string(op)]
            if let clip { o["pcm16"] = Pcm.hash(clip); o["duration"] = .int(try Canonical.milli(clip.durationMs)); o["offset"] = .int(try Canonical.milli(offsetMs)) }
            audio.append(.object(o))
        } catch let e as ConformanceError { record(e) } catch { record(ConformanceError("non-finite", "\(error)")) }
    }

    func recordEncoded(agent: String, _ sent: EncodedAudio, offsetMs: Double) {
        do {
            audio.append(.object(["t": .int(try Canonical.milli(clock.nowMs)), "agent": .string(agent), "channel": .string("speech"), "op": .string("play"),
                                  "encoded": .string(SHA256.hex(sent.data)), "type": .string(sent.mediaType),
                                  "duration": .int(try Canonical.milli(Double(sent.durationMs))), "offset": .int(try Canonical.milli(offsetMs))]))
        } catch let e as ConformanceError { record(e) } catch { record(ConformanceError("non-finite", "\(error)")) }
    }

    /// A recording output (CF §6.2 `audio`): clips started, encoded speech sent (played for its declared duration), and stops that cut
    /// sound still playing.
    final class RunRecordingSink: EncodedAudioSink {
        unowned let session: ScriptRunSession
        let agent: String, channel: String
        var soundingUntil = -1.0
        init(session: ScriptRunSession, agent: String, channel: String) { self.session = session; self.agent = agent; self.channel = channel }
        func playEncoded(_ audio: EncodedAudio, offsetMs: Double, problem: @escaping @Sendable (String) -> Void) {
            session.recordEncoded(agent: agent, audio, offsetMs: offsetMs)
            soundingUntil = session.nowMs + Double(audio.durationMs) - offsetMs
        }
        func play(_ clip: WaveAudio, offsetMs: Double) {
            session.recordAudio(agent: agent, channel: channel, op: "play", clip: clip, offsetMs: offsetMs)
            soundingUntil = session.nowMs + clip.durationMs - offsetMs
        }
        func stop() {
            if soundingUntil > session.nowMs { session.recordAudio(agent: agent, channel: channel, op: "stop", clip: nil, offsetMs: 0) }
            soundingUntil = -1
        }
        func close() {}
    }

    /// The scripted speech provider of `script-run` agents (CF §6.1 `speechProvider`): a script-run fixture has no `speech` objects, so a
    /// synthesis is a fixture error.
    final class RunSpeechProvider: SpeechProvider {
        unowned let session: ScriptRunSession
        init(session: ScriptRunSession) { self.session = session }
        var name: String { "Conformance" }
        func voices() -> [SpeechVoice] { [ScriptedSpeechProvider.english, ScriptedSpeechProvider.czech] }
        func synthesize(_ request: SpeechSynthesisRequest) -> SpeechSynthesis {
            session.record(ConformanceError("fixture", "A Speak step of an agent with a speech provider needs a 'speech' object."))
            return .failed("no speech object")
        }
    }
}
