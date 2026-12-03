// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript
import CharacterRuntimeTestSupport

/// An original synthetic character for the runtime services (the .NET `RuntimeCharacter`): Showing/Hiding, Speaking (looping, with
/// mouth overlays), directional Moving (looping) and Gesturing states, three idle levels, a sound effect and `Forever`, a loop that never
/// ends by itself. All frames are 100 ms; every byte is made here.
enum HostCharacter {
    static func mouths() -> [MouthOverlayRecord] {
        (0..<7).map { t in MouthOverlayRecord(type: UInt8(t), replaceFlag: 0, imageIndex: UInt32(1 + t % 2), x: 2, y: 2, unknownX: 0, unknownY: 0) }
    }

    static func frame(exit: Int16 = -1, branches: [(target: UInt16, percent: UInt16)] = [], mouths: [MouthOverlayRecord] = [], sound: Int16 = -1) -> SyntheticFrame {
        SyntheticFrame(layers: [(0, 0, 0)], sound: sound, ticks: 10, exit: exit, branches: branches, mouths: mouths)
    }
    static func loop(_ name: String, mouths: [MouthOverlayRecord] = []) -> SyntheticAnimation {
        SyntheticAnimation(name, frames: [frame(exit: 1, branches: [(0, 100)], mouths: mouths), frame()])
    }
    static func simple(_ name: String, _ frames: Int = 2) -> SyntheticAnimation {
        SyntheticAnimation(name, frames: (0..<frames).map { _ in frame() })
    }

    static func base() -> SyntheticAcs {
        var c = SyntheticAcs()
        c.width = 24; c.height = 20
        c.palette = [0x00ff00ff, 0x00102030, 0x00c04010, 0x0020a040]
        c.images = [.filled(8, 6, 1), .filled(4, 2, 2), .filled(4, 2, 3)]
        return c
    }

    static let bytes: [UInt8] = {
        var c = base()
        c.animations = [
            simple("Greet", 3), simple("Wave"), simple("Appear"), simple("Vanish"),
            loop("Talk", mouths: mouths()), loop("WalkLeft"), loop("WalkRight"), loop("WalkUp"), loop("WalkDown"),
            simple("PointLeft"), simple("PointRight"), simple("PointUp"), simple("PointDown"),
            simple("Idle1a", 1), simple("Idle1b", 1), simple("Idle2", 1), simple("Idle3", 1),
            SyntheticAnimation("RestPose", frames: [frame(mouths: mouths())]),
            SyntheticAnimation("Chime", frames: [frame(sound: 0), frame()]),
            loop("Forever"),
        ]
        c.states = [
            ("SHOWING", ["Appear"]), ("HIDING", ["Vanish"]), ("SPEAKING", ["Talk"]),
            ("MOVINGLEFT", ["WalkLeft"]), ("MOVINGRIGHT", ["WalkRight"]), ("MOVINGUP", ["WalkUp"]), ("MOVINGDOWN", ["WalkDown"]),
            ("GESTURINGLEFT", ["PointLeft"]), ("GESTURINGRIGHT", ["PointRight"]), ("GESTURINGUP", ["PointUp"]), ("GESTURINGDOWN", ["PointDown"]),
            ("IDLINGLEVEL1", ["Idle1a", "Idle1b"]), ("IDLINGLEVEL2", ["Idle2"]), ("IDLINGLEVEL3", ["Idle3"]),
            ("GREETINGS", ["Greet", "Wave", "Missing"]),
        ]
        c.sounds = [pcm8(ms: 250)]
        return c.build()
    }()

    /// A character source over `bytes` (default: the runtime character).
    static func source(_ data: [UInt8] = bytes, name: String = "Runtime.acs") -> CharacterSource {
        AcsCharacterSource(try! AcsDocument(bytes: data, source: name))
    }

    /// 8 kHz 8-bit mono PCM of `ms` milliseconds.
    static func pcm8(ms: Int) -> [UInt8] {
        let samples = ms * 8
        var b = [UInt8]()
        func u32(_ v: Int) { for i in 0..<4 { b.append(UInt8((v >> (8 * i)) & 0xFF)) } }
        func u16(_ v: Int) { b.append(UInt8(v & 0xFF)); b.append(UInt8((v >> 8) & 0xFF)) }
        b += Array("RIFF".utf8); u32(36 + samples); b += Array("WAVEfmt ".utf8); u32(16)
        u16(1); u16(1); u32(8000); u32(8000); u16(1); u16(8); b += Array("data".utf8); u32(samples)
        b += [UInt8](repeating: 0x80, count: samples)
        return b
    }
}

/// The text of a raised event's argument, as the .NET tests print it.
func hostText(_ v: ScriptValue) -> String {
    if let s = v.stringValue { return s }
    if let b = v.booleanValue { return b ? "True" : "False" }
    if v.isInteger, let n = v.exactInteger { return String(n) }
    return v.description
}

/// A time as the tests print it (whole milliseconds without a fraction).
func ms(_ t: Double) -> String { t == t.rounded() && abs(t) < 1e15 ? String(Int64(t)) : String(t) }

/// A host interface description from its JSON text (CS §10.2).
func hostInterface(_ json: String) -> ScriptInterfaceDescription {
    let (description, diagnostics) = ScriptInterfaceDescription.fromJson(json)
    #expect(description != nil, "\(diagnostics)")
    return description!
}

let calcJson = """
    {"interface": "Calc", "events": [{"name": "Rang", "parameters": [{"name": "N", "type": "Long"}]}], "members": [
        {"name": "Add", "kind": "function", "returns": "Long", "parameters": [{"name": "A", "type": "Long"}, {"name": "B", "type": "Long"}]},
        {"name": "Hint", "kind": "sub", "optional": true, "parameters": []},
        {"name": "Count", "kind": "property", "type": "Long", "access": "readwrite"}]}
    """

/// A script host on a manual clock with the runtime character (idle off), recording every agent-host step the advance loop makes
/// (CharacterScript.md §9.3), every script event and every `RaiseEvent` of the scripts ("name arg1 arg2 @time"). Tests call `close()`.
final class Rig {
    let clock = ManualClock()
    let agents: AgentHost
    let host: ScriptHost
    /// The clock time of every `AgentHost.advance` the loop made.
    var steps: [Double] = []
    var events: [ScriptEvent] = []
    var raised: [String] = []

    init() {
        agents = AgentHost(clock: clock)
        host = try! ScriptHost(agentHost: agents, clock: clock)
        host.afterRuntimeAdvance = { [unowned self] _ in steps.append(clock.nowMs) }
    }

    func close() {
        try? host.dispose()
        for agent in agents.agents { agents.unload(agent) }
    }

    func agentOptions(_ name: String, hidden: Bool = false) -> AgentOptions {
        var o = AgentOptions()
        o.name = name
        o.initialVisibility = hidden ? .hidden : .visible
        o.idle = IdleOptions(enabled: false)
        return o
    }

    @discardableResult
    func agent(_ name: String = "a", hidden: Bool = false) -> CharacterAgent {
        try! agents.load(bytes: HostCharacter.bytes, sourceName: name, options: agentOptions(name, hidden: hidden))
    }

    func create(_ source: String, _ bindings: ScriptBindings = ScriptBindings(), options: ScriptInstanceOptions = ScriptInstanceOptions(),
                sourceLocation: SourceLocation = #_sourceLocation) throws -> ScriptHostInstance {
        let parsed = CharacterScript.parse("Version 1.0\n" + source)
        #expect(parsed.success, "\(parsed.diagnostics)", sourceLocation: sourceLocation)
        let created = try host.createInstance(parsed.tree!, bindings: bindings, options: options)
        #expect(created.succeeded, "\(created.refusals) \(created.diagnostics)", sourceLocation: sourceLocation)
        let instance = try created.get()
        listen(instance)
        return instance
    }

    func listen(_ instance: ScriptHostInstance) {
        instance.onEventRaised = { [unowned self] e in
            raised.append(([e.name] + e.arguments.map(hostText)).joined(separator: " ") + " @" + ms(host.processedTime))
        }
    }

    @discardableResult
    func run(_ instance: ScriptHostInstance, _ entry: String = "Main", _ arguments: [ScriptValue]? = nil,
             sourceLocation: SourceLocation = #_sourceLocation) throws -> ScriptHostExecution {
        let started = try instance.run(entry, arguments: arguments)
        #expect(started.succeeded, "\(started.refusals)", sourceLocation: sourceLocation)
        return try started.get()
    }

    @discardableResult
    func advance(_ target: Double) throws -> ScriptAdvanceResult {
        let result = try host.advance(to: target)
        events += result.scriptEvents
        return result
    }

    func of(_ type: ScriptEventType) -> [ScriptEvent] { events.filter { $0.type == type } }

    /// The raised events without their times.
    var raisedTexts: [String] { raised.map { String($0[..<$0.range(of: " @", options: .backwards)!.lowerBound]) } }
}

/// A reference that does not keep `object` alive (leak checks).
func weakReference(_ object: AnyObject) -> () -> AnyObject? { { [weak object] in object } }

/// The kind of a `ScriptHostMisuseError` thrown by `body`, or nil.
func misuseKind(_ body: () throws -> Void) -> ScriptHostMisuseError.Kind? {
    do { try body(); return nil } catch let e as ScriptHostMisuseError { return e.kind } catch { return nil }
}

/// Runs `body` with a rig and closes it afterwards.
func withRig<T>(_ body: (Rig) throws -> T) throws -> T {
    let rig = Rig()
    defer { rig.close() }
    return try body(rig)
}

extension AgentEvent {
    var isRequestCompleted: Bool { if case .requestCompleted = kind { true } else { false } }
    var isRequestCancelled: Bool { if case .requestCancelled = kind { true } else { false } }
    var speechEnded: Bool { if case .speechEnded = kind { true } else { false } }
}
