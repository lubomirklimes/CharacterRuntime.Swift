// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeBasic

/// An object handle of the test host.
final class ExecTestObject: ScriptObject, CustomStringConvertible {
    let kind: ObjectKind
    let sourceName: String
    var properties: [String: ScriptValue] = [:]
    init(_ kind: ObjectKind, _ name: String) { self.kind = kind; sourceName = name }
    var description: String { sourceName }
}

/// A member call the test host received.
struct ExecTestCall {
    let target: ExecTestObject
    let member: String
    let arguments: [ScriptArgument]
    let context: ScriptCallContext
    var operation: ScriptOperation
    let time: Double
}

/// A scriptable host for the interpreter tests (the .NET `TestHost`): characters by id (one handle per id while loaded), host objects
/// by binding name, member calls recorded with their operation (pending by default for requests and host calls, completed for control
/// methods), and every observation. The clock is set by the tests (or by `advance`).
final class ExecTestHost: ScriptEngineHost {
    var ids = 0
    var characters: [String: ExecTestObject] = [:]
    var now: Double = 0
    var observations: [ScriptObservation] = []
    var calls: [ExecTestCall] = []
    var raised: [(event: String, arguments: [ScriptValue])] = []
    var cancelledBranches: [ScriptFiber] = []
    var finished: [ScriptExecution] = []
    var hostObjects: [String: ExecTestObject] = [:]
    var resStrings: [String: String] = [:]
    /// Decides the operation of a call; nil: requests and host calls stay pending, everything else completes.
    var onInvoke: ((ExecTestCall) -> ScriptOperation?)?
    var onRaise: ((EventSymbol, [ScriptValue]) -> Void)?
    var ended = 0

    func nextExecutionId() -> Int { ids += 1; return ids }
    func observe(_ observation: ScriptObservation) { observations.append(observation) }

    func character(_ id: String) -> ExecTestObject {
        let key = id.lowercased()
        if let c = characters[key] { return c }
        let c = ExecTestObject(.character, id.prefix(1).uppercased() + id.dropFirst())
        characters[key] = c
        return c
    }

    func loadCharacter(_ context: ScriptCallContext, _ id: String) throws -> ScriptObject {
        if id.hasPrefix("missing") { throw ScriptRuntimeError(ScriptErrors.characterUnavailable) }
        return character(id)
    }
    func hostCharacter(_ context: ScriptCallContext, _ name: String) throws -> ScriptObject { character(name) }
    func hostObject(_ context: ScriptCallContext, _ name: String, _ interfaceName: String) throws -> ScriptObject {
        if let o = hostObjects[name.lowercased()] { return o }
        let o = ExecTestObject(.host, name)
        hostObjects[name.lowercased()] = o
        return o
    }
    func loadResource(_ context: ScriptCallContext, _ id: String) throws -> ScriptObject { ExecTestObject(.resource, id) }
    func loadResString(_ context: ScriptCallContext, _ id: String) throws -> String {
        guard let s = resStrings[id.lowercased()] else { throw ScriptRuntimeError(ScriptErrors.resourceNotFound) }
        return s
    }

    func getProperty(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember) throws -> ScriptValue {
        let o = target as! ExecTestObject
        if let v = o.properties[member.name.lowercased()] { return v }
        return member.name == "Name" ? .string(o.sourceName) : .defaultValue((member.valueType as! ScalarType).scalar)
    }

    func setProperty(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember, _ value: ScriptValue) throws {
        if member.name == "Scale", (value.numericValue ?? 0) <= 0 { throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall) }
        (target as! ExecTestObject).properties[member.name.lowercased()] = value
    }

    func invoke(_ context: ScriptCallContext, _ target: ScriptObject, _ member: ObjectMember, _ arguments: [ScriptArgument]) throws -> ScriptOperation {
        var call = ExecTestCall(target: target as! ExecTestObject, member: member.name, arguments: arguments, context: context,
                                operation: ScriptOperation.done(), time: now)
        call.operation = onInvoke?(call) ?? (member.isRequest || member.isHostCall ? ScriptOperation() : ScriptOperation.done())
        calls.append(call)
        return call.operation
    }

    func unload(_ context: ScriptCallContext, _ character: ScriptObject) throws {
        let o = character as! ExecTestObject
        if o.sourceName == "Guide" { throw ScriptRuntimeError(ScriptErrors.invalidProcedureCall) }
        characters[o.sourceName.lowercased()] = nil
    }

    func raiseEvent(_ context: ScriptCallContext, _ event: EventSymbol, _ arguments: [ScriptValue]) throws {
        raised.append((event.name, arguments))
        onRaise?(event, arguments)
    }

    func executionFinished(_ execution: ScriptExecution) { finished.append(execution) }
    func branchCancelled(_ branch: ScriptFiber) { cancelledBranches.append(branch) }
    func instanceEnded(_ instance: ScriptInstance) { ended += 1 }

    /// The pending operations, oldest first.
    var pending: [ExecTestCall] { calls.filter { $0.operation.isPending } }

    /// The `script-error` events as (number, statement, handled).
    var errors: [ScriptEvalErrorEvent] {
        observations.compactMap {
            if case .error(_, let e, let handled) = $0 { return ScriptEvalErrorEvent(number: e.number, statement: e.statement, handled: handled) }
            return nil
        }
    }

    /// The raised events, formatted as text, one string per event: "Name a, b".
    var out: [String] {
        raised.map { $0.arguments.isEmpty ? $0.event : $0.event + " " + $0.arguments.map(ExecTestHost.text).joined(separator: ", ") }
    }

    static func text(_ v: ScriptValue) -> String {
        if let s = v.stringValue { return s }
        if let b = v.booleanValue { return b ? "True" : "False" }
        return ScriptFormatting.toText(v)
    }

    /// A simplified `advance(target)` of §9.3 without agents: settle, then step to each Sleep deadline up to the target. When the
    /// advance budget runs out it stops where it is (decision N.3) and returns false; calling it again continues.
    @discardableResult
    func advance(_ instance: ScriptInstance, _ target: Double) throws -> Bool {
        instance.budget.reset()
        if instance.isSuspended { return true }
        try instance.settle()
        if instance.budget.isExhausted { return false }
        while now < target && !instance.isSuspended {
            let d = instance.nextSleepDeadline(after: now)
            now = d.map { $0 < target ? $0 : target } ?? target
            try instance.settle()
            if instance.budget.isExhausted { return false }
        }
        return true
    }

    /// `advance` repeated until the target is reached; returns the number of calls.
    @discardableResult
    func advanceFully(_ instance: ScriptInstance, _ target: Double) throws -> Int {
        var calls = 1
        while try !advance(instance, target) { calls += 1 }
        return calls
    }
}

struct ExecFailure: Error, CustomStringConvertible { let description: String }

enum Exec {
    static let outEvent = "Event Out(ByVal S As String)\n"

    static let codeEditorJson = """
        {
          "interface": "CodeEditor",
          "members": [
            { "name": "HighlightLine", "kind": "sub", "parameters": [ { "name": "Line", "type": "Long" } ] },
            { "name": "ShowHint", "kind": "sub", "optional": true,
              "parameters": [ { "name": "Message", "type": "String" }, { "name": "Seconds", "type": "Integer", "default": 5 } ] },
            { "name": "LineCount", "kind": "function", "parameters": [], "returns": "Long" },
            { "name": "CurrentLine", "kind": "property", "type": "Long", "access": "read" },
            { "name": "ReadOnly", "kind": "property", "type": "Boolean", "access": "readwrite" }
          ],
          "events": [
            { "name": "RunFinished", "parameters": [ { "name": "Success", "type": "Boolean" } ] },
            { "name": "LineChanged", "parameters": [ { "name": "Line", "type": "Long" } ] },
            { "name": "TextChanged", "parameters": [] }
          ]
        }
        """

    static let animations = [
        "Applause", "Blink", "Bow", "Congratulate", "Dance", "Explain", "Greet", "Land", "Laugh", "Listen", "RestPose", "Sad",
        "Surprised", "Think", "Wave", "Count", "Waiting", "Pleased", "Search", "GetAttention", "Read", "Write", "Fly", "Hide", "Show",
    ]

    /// An environment in which every approved example resolves (the .NET `BindingTestSupport.ExampleEnvironment`).
    static let exampleEnvironment = ScriptEnvironment(
        characters: ["owl", "fox", "robot", "ada", "bit", "tutor", "bear", "bee"].map {
            ScriptCharacterDescription(id: $0, animations: animations, states: ["Speaking", "Idling", "Moving", "Hearing", "Listening", "Thinking"])
        },
        resources: [
            ScriptResourceDescription(id: "intro-audio", type: "audio/wav"), ScriptResourceDescription(id: "step1-audio", type: "audio/wav"),
            ScriptResourceDescription(id: "step2-audio", type: "audio/wav"), ScriptResourceDescription(id: "step3-audio", type: "audio/wav"),
            ScriptResourceDescription(id: "welcome-audio", type: "audio/mpeg", language: "en", durationMs: 2400),
            ScriptResourceDescription(id: "welcome-text", type: "text/plain"),
        ],
        interfaces: [ScriptInterfaceDescription.fromJson(codeEditorJson).description!],
        hostCharacters: ["guide"],
        hostObjects: [ScriptHostObjectDescription(name: "editor", interface: "CodeEditor")])

    /// Parses (adding the version line when missing) and binds against the example environment; the program must be executable.
    static func program(_ body: String, environment: ScriptEnvironment? = nil) throws -> BoundProgram {
        let trimmed = body.drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        let source = trimmed.prefix(7).lowercased() == "version" ? body : "Version 1.0\n" + body
        let parsed = CharacterScript.parse(source)
        guard parsed.success, let tree = parsed.tree else { throw ExecFailure(description: parsed.diagnostics.map { "\($0)" }.joined(separator: "\n")) }
        let (program, diagnostics) = CharacterScript.bind(tree, environment: environment ?? exampleEnvironment)
        guard program.isExecutable, !diagnostics.contains(where: { $0.isError }) else {
            throw ExecFailure(description: diagnostics.map { "\($0)" }.joined(separator: "\n"))
        }
        return program
    }

    static func instance(_ body: String, _ host: ExecTestHost, limits: ScriptLimits? = nil, seed: Int64 = 0) throws -> ScriptInstance {
        let (instance, refusals) = try ScriptInstance.create(try program(body), host, seed: seed, limits: limits)
        guard let instance else { throw ExecFailure(description: refusals.joined(separator: ", ")) }
        return instance
    }

    /// Creates an instance, runs `entry` and settles at T = now.
    static func start(_ body: String, _ host: ExecTestHost, entry: String = "Main", limits: ScriptLimits? = nil,
                      arguments: [ScriptValue]? = nil) throws -> (instance: ScriptInstance, execution: ScriptExecution) {
        let instance = try instance(body, host, limits: limits)
        let (execution, refusals) = instance.run(entry, positional: arguments)
        guard let execution else { throw ExecFailure(description: refusals.joined(separator: ", ")) }
        try host.advance(instance, host.now)
        return (instance, execution)
    }

    /// The script-eval runner over a script body (the version line is added).
    static func eval(_ body: String, limits: ScriptLimits? = nil, seed: Int64 = 0, entry: String = "Main", arguments: [ScriptValue]? = nil,
                     named: [(name: String, value: ScriptValue)]? = nil) throws -> ScriptEvalResult {
        let result = try ScriptEvalRunner.run("Version 1.0\n" + body, entry: entry, positional: arguments, named: named, seed: seed, limits: limits)
        if let d = result.diagnostics, d.contains(where: { $0.isError }) { throw ExecFailure(description: d.map { "\($0)" }.joined(separator: "\n")) }
        return result
    }

    /// Runs `Main` with the given statements (and `Event Out(ByVal S As String)`).
    static func evalMain(_ statements: String, _ declarations: String = "", limits: ScriptLimits? = nil, seed: Int64 = 0) throws -> ScriptEvalResult {
        try eval(outEvent + declarations + "\nPublic Sub Main()\n" + statements + "\nEnd Sub\n", limits: limits, seed: seed)
    }

    /// The statement id of the first statement whose source starts with `text` (trimmed).
    static func statementId(_ program: BoundProgram, _ text: String) -> Int {
        let source = program.tree.text
        let units = Array(source.utf16)
        var best = Int.max
        for (id, s) in program.statementsById {
            let span = s.span
            let end = min(span.end, units.count)
            guard span.start <= end else { continue }
            let slice = String(decoding: units[span.start..<end], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if slice.hasPrefix(text) { best = min(best, id) }
        }
        return best == Int.max ? -1 : best
    }

    /// The statement id in a script body (the version line is added).
    static func id(_ body: String, _ statement: String) throws -> Int { statementId(try program("Version 1.0\n" + body), statement) }

    static func limits(_ change: (inout ScriptLimits) -> Void) -> ScriptLimits {
        var l = ScriptLimits()
        change(&l)
        return l
    }
}

extension ScriptEvalResult {
    var out: [String] {
        raised.map { $0.arguments.count == 1 ? ExecTestHost.text($0.arguments[0]) : $0.arguments.map(ExecTestHost.text).joined(separator: ", ") }
    }
    var isCompleted: Bool { refused == nil && status == "completed" }
    var summary: String { "status \(status ?? "nil"), refused \(refused ?? []), error \(error.map { "\($0.number)@\($0.statement)" } ?? "nil"), errors \(errors)" }
    var errorNumber: Int32? { error?.number }
}

func ev(_ number: Int32, _ statement: Int, _ handled: Bool) -> ScriptEvalErrorEvent {
    ScriptEvalErrorEvent(number: number, statement: statement, handled: handled)
}

/// The only element of a list (the .NET `Assert.Single`).
func single<T>(_ list: [T], sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
    try #require(list.count == 1, "expected one element, found \(list.count)", sourceLocation: sourceLocation)
    return list[0]
}

extension ExecTestHost {
    var pausedReports: [(branch: [Int], statement: Int, reason: SuspendReason, callStack: [ScriptStackEntry])] {
        observations.compactMap { if case .paused(_, let b, let s, let r, let c) = $0 { return (b, s, r, c) }; return nil }
    }
    var takenByHandler: Int { observations.filter { if case .eventTaken(_, _, _, _, true, _) = $0 { return true }; return false }.count }
    var droppedEvents: Int { observations.filter { if case .eventQueued(_, _, _, true) = $0 { return true }; return false }.count }
    var removedEvents: Int { observations.filter { if case .eventRemoved = $0 { return true }; return false }.count }
    var errorPairs: [ErrorPair] { errors.map { ErrorPair($0.number, $0.handled) } }
}

/// (number, handled) of a `script-error`.
struct ErrorPair: Equatable, CustomStringConvertible {
    let number: Int32
    let handled: Bool
    init(_ number: Int32, _ handled: Bool) { self.number = number; self.handled = handled }
    var description: String { "(\(number), \(handled))" }
}

extension ScriptEvalResult {
    var errorPairs: [ErrorPair] { errors.map { ErrorPair($0.number, $0.handled) } }
}
