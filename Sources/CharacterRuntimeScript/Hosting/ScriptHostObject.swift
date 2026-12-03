// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// A host object (CharacterScript.md §10.2): application functionality a script reaches through `HostObject("name")`, described by an
/// interface. The host implements the interface's methods (`method`) and properties (`property`) with closures — there is no reflection
/// and no access to arbitrary application objects; a member marked optional may be left out (calling it is error 438). Every required
/// member must be implemented before the object is bound at `createInstance`. `raiseEvent` delivers an event to every instance the object
/// is bound to, as host input (§9.3). Members are matched ignoring ASCII case, as the script matches them.
///
/// Thread safety: configure the object (methods, properties) before binding it. `raiseEvent` and the completion of a `ScriptHostCall`
/// may be called from any thread; everything else runs on the script host's thread.
public final class ScriptHostObject: @unchecked Sendable {
    // @unchecked: the member tables and the binding list are guarded by `gate`.
    private let gate = NSLock()
    private var methods: [String: (ScriptHostCall) throws -> Void] = [:]
    private var properties: [String: (get: () throws -> ScriptValue, set: ((ScriptValue) throws -> Void)?)] = [:]
    private var bindings: [Binding] = []

    private struct Binding {
        weak var instance: ScriptHostInstance?
        let handle: HostObjectHandle
        let input: HostInputQueue
        let maxStringLength: Int
    }

    public let interface: ScriptInterfaceDescription

    public init(_ interface: ScriptInterfaceDescription) { self.interface = interface }

    /// Implements the `sub` or `function` `name`. The handler is called synchronously inside the script's statement, at the script host's
    /// processed time; it completes the call there or later (§10.2, a blocking point). A handler that throws `ScriptHostCallError` fails
    /// the call with its number; any other error is error 1060 (unless it is `ScriptHostMisuseError`, which propagates).
    /// - Throws: `ScriptHostMisuseError` when the interface has no such method.
    @discardableResult
    public func method(_ name: String, _ handler: @escaping (ScriptHostCall) throws -> Void) throws -> ScriptHostObject {
        guard let member = interface.member(name), member.kind != .property else {
            throw ScriptHostMisuseError.argument("The interface \(interface.name) has no method \(name).")
        }
        gate.lock(); methods[ASCIIText.lower(member.name)] = handler; gate.unlock()
        return self
    }

    /// Implements the `sub` or `function` `name` with Swift concurrency at the API boundary: `body` runs in a new `Task` with the converted
    /// arguments; its value completes the call, a thrown `ScriptHostCallError` fails it with its number, any other error fails it with
    /// 1060. The call is always deferred: the completion is host input (§9.3), moved in by the first `advance` that starts after the task
    /// finished — never inside the statement that made the call, even when the task finishes at once. So the logical time at which the
    /// statement resumes depends on when the task finishes relative to the host's `advance` calls (a host that needs determinism waits for
    /// its tasks between advances). When the script abandons the call (cancellation, §9.6) the task is cancelled.
    @discardableResult
    public func asyncMethod(_ name: String, _ body: @escaping @Sendable ([ScriptValue]) async throws -> ScriptValue?) throws -> ScriptHostObject {
        try method(name) { call in
            call.deferOnly()            // before the task exists: it may finish before the handler returns
            let arguments = call.arguments
            let task = Task {
                do {
                    let value = try await body(arguments)
                    call.complete(value)
                } catch let error as ScriptHostCallError {
                    _ = try? call.fail(error.number)
                } catch {
                    _ = try? call.fail()
                }
            }
            call.onCancel { task.cancel() }
        }
    }

    /// Implements the property `name`: reads and writes are synchronous (§10.2). A `readwrite` property needs `set`. A getter or setter
    /// that throws is error 1060 in the script.
    /// - Throws: `ScriptHostMisuseError` when the interface has no such property, or a `readwrite` property has no setter.
    @discardableResult
    public func property(_ name: String, get: @escaping () throws -> ScriptValue, set: ((ScriptValue) throws -> Void)? = nil) throws -> ScriptHostObject {
        guard let member = interface.member(name), member.kind == .property else {
            throw ScriptHostMisuseError.argument("The interface \(interface.name) has no property \(name).")
        }
        if member.isWritable && set == nil { throw ScriptHostMisuseError.argument("The property \(name) is readwrite: it needs a setter.") }
        gate.lock(); properties[ASCIIText.lower(member.name)] = (get, set); gate.unlock()
        return self
    }

    /// Raises the interface event `name` to every instance this object is bound to (§9.5 "Multiple instances"). The arguments are converted
    /// to the event's parameter types as for assignment (§6.2). Each instance queues the event at the next `settle` of its script host,
    /// stamped with the host's processed time. May be called from any thread.
    /// - Throws: `ScriptHostMisuseError` for a missing event, a wrong number of arguments, a value that does not convert, or a String
    ///   longer than the string limit of an instance the event goes to (decision N.7).
    public func raiseEvent(_ name: String, _ arguments: [ScriptValue] = []) throws {
        guard let e = interface.event(name) else { throw ScriptHostMisuseError.argument("The interface \(interface.name) has no event \(name).") }
        if arguments.count != e.parameters.count { throw ScriptHostMisuseError.argument("The event \(e.name) takes \(e.parameters.count) arguments.") }
        gate.lock()
        bindings.removeAll { $0.instance == nil }
        let targets = bindings
        gate.unlock()
        let maxLength = targets.map(\.maxStringLength).min() ?? HostValues.maxStringLength
        var values = [ScriptValue]()
        for (i, argument) in arguments.enumerated() {
            if let s = argument.stringValue, HostValues.scalarCount(s) > maxLength {
                throw ScriptHostMisuseError.argument("Argument \(i + 1) of \(e.name) is longer than the string limit (\(maxLength) scalar values).")
            }
            guard let converted = HostValues.convert(argument, e.parameters[i].type, maxLength) else {
                throw ScriptHostMisuseError.argument("Argument \(i + 1) of \(e.name) does not convert to \(e.parameters[i].type).")
            }
            values.append(converted)
        }
        let eventName = e.name
        for target in targets {
            let handle = target.handle
            target.input.enqueue { [weak instance = target.instance] in try instance?.deliverEvent(handle, eventName, values) }
        }
    }

    func methodOf(_ name: String) -> ((ScriptHostCall) throws -> Void)? { gate.lock(); defer { gate.unlock() }; return methods[ASCIIText.lower(name)] }
    func propertyOf(_ name: String) -> (get: () throws -> ScriptValue, set: ((ScriptValue) throws -> Void)?)? {
        gate.lock(); defer { gate.unlock() }; return properties[ASCIIText.lower(name)]
    }

    /// Misuse unless every required member is implemented (checked at `createInstance`).
    func checkImplemented(_ binding: String) throws {
        gate.lock(); defer { gate.unlock() }
        for m in interface.members where !m.isOptional {
            let key = ASCIIText.lower(m.name)
            let present = m.kind == .property ? properties[key] != nil : methods[key] != nil
            if !present {
                throw ScriptHostMisuseError.argument("The host object '\(binding)' does not implement the required member \(interface.name).\(m.name).")
            }
        }
    }

    func bind(_ instance: ScriptHostInstance, _ handle: HostObjectHandle, _ input: HostInputQueue, _ maxStringLength: Int) {
        gate.lock(); bindings.append(Binding(instance: instance, handle: handle, input: input, maxStringLength: maxStringLength)); gate.unlock()
    }
    func unbind(_ instance: ScriptHostInstance) {
        gate.lock(); bindings.removeAll { $0.instance == nil || $0.instance === instance }; gate.unlock()
    }
    /// The instances the object is bound to (tests).
    var bindingCount: Int { gate.lock(); defer { gate.unlock() }; return bindings.filter { $0.instance != nil }.count }
}

/// One call of a host method (CharacterScript.md §10.2), handed to the method's handler. Complete it with `complete` (a `function` needs
/// a value that converts to its declared type and, a String, fits the instance's string limit; another value fails the call with error
/// 1060, decision N.7) or `fail` (20,000–29,999, or no number: 1060) — inside the handler (the statement continues at once) or later,
/// from any thread (the statement resumes in the script host's next `settle`). When the script abandons the call (§9.6) `isCancelled`
/// becomes true and the `onCancel` handlers run; a completion after that, and every completion after the first, is ignored.
public final class ScriptHostCall: @unchecked Sendable {
    // @unchecked: mutable state is guarded by `gate`.
    private let gate = NSLock()
    private let input: HostInputQueue
    private let memberDescription: ScriptInterfaceMember
    private let maxStringLength: Int
    private var completed = false, inside = true, cancelled = false, deferredOnly = false
    /// A completion of a deferred-only call made before the handler returned, delivered as input once it has.
    private var early: (ScriptValue?, Int?)?
    private var deferred: ((ScriptValue?, Int?) -> Void)?
    private var cancelHandlers: [@Sendable () -> Void] = []

    init(_ input: HostInputQueue, _ number: Int, _ binding: String, _ member: ScriptInterfaceMember, _ arguments: [ScriptValue], _ maxStringLength: Int) {
        self.input = input; memberDescription = member; self.maxStringLength = maxStringLength
        self.number = number; self.binding = binding; self.arguments = arguments
    }

    /// The call number (1, 2, … per script host, §16.4).
    public let number: Int
    /// The binding name of the object.
    public let binding: String
    /// The member in its declared spelling.
    public var member: String { memberDescription.name }
    /// The arguments, converted to the parameter types, defaults filled.
    public let arguments: [ScriptValue]
    public var isCompleted: Bool { gate.lock(); defer { gate.unlock() }; return completed }
    /// The script abandoned the call (§9.6).
    public var isCancelled: Bool { gate.lock(); defer { gate.unlock() }; return cancelled }

    /// Registers `handler` to run when the script abandons the call (at once when it already did).
    public func onCancel(_ handler: @escaping @Sendable () -> Void) {
        gate.lock()
        if cancelled { gate.unlock(); handler(); return }
        cancelHandlers.append(handler)
        gate.unlock()
    }

    /// Completes the call (a `sub` ignores `result`).
    public func complete(_ result: ScriptValue? = nil) { finish(result, nil) }

    /// Fails the call with a host error 20,000–29,999, or without a number (error 1060).
    /// - Throws: `ScriptHostMisuseError` for a number outside 20,000 … 29,999.
    public func fail(_ number: Int? = nil) throws {
        if let n = number, !(20_000...29_999).contains(n) {
            throw ScriptHostMisuseError.argument("Host errors are 20,000 to 29,999 (CharacterScript.md §10.2).")
        }
        finish(nil, number ?? Int(ScriptErrors.hostCallFailed))
    }

    /// The value or the error of a completion, as the script sees it: a function result that does not convert is error 1060.
    private func outcome(_ result: ScriptValue?, _ error: Int?) -> (ScriptValue?, Int?) {
        if let error { return (nil, error) }
        if memberDescription.kind != .function { return (nil, nil) }
        if let value = result, let type = memberDescription.type, let converted = HostValues.convert(value, type, maxStringLength) { return (converted, nil) }
        return (nil, Int(ScriptErrors.hostCallFailed))
    }

    private func finish(_ result: ScriptValue?, _ error: Int?) {
        gate.lock()
        if completed { gate.unlock(); return }
        completed = true
        let (r, e) = outcome(result, error)
        if inside {
            if deferredOnly { early = (r, e) } else { syncResult = r; syncError = e }
            gate.unlock()
            return
        }
        let later = deferred
        deferred = nil
        gate.unlock()
        input.enqueue { later?(r, e) }
    }

    // ---- the script host's side ----
    private(set) var syncResult: ScriptValue?
    private(set) var syncError: Int?

    /// The handler returned: from now on a completion is host input applied by `apply` at the next settle. Returns true when the call
    /// completed inside the handler.
    func endHandler(_ apply: @escaping (ScriptValue?, Int?) -> Void) -> Bool {
        gate.lock()
        inside = false
        if let (r, e) = early {
            early = nil
            gate.unlock()
            input.enqueue(foreign: true) { apply(r, e) }
            return false
        }
        defer { gate.unlock() }
        if !completed { deferred = apply }
        return completed
    }

    /// The call completes only as host input, never synchronously inside the handler (`asyncMethod`).
    func deferOnly() { gate.lock(); deferredOnly = true; gate.unlock() }

    /// The handler threw: a host failure (1060, or the `ScriptHostCallError`'s number) unless it completed before throwing.
    func handlerFailed(_ number: Int?) {
        if let n = number, (20_000...29_999).contains(n) { finish(nil, n) } else { finish(nil, Int(ScriptErrors.hostCallFailed)) }
    }

    /// The script abandoned the call: signal cancellation; later completions are ignored.
    func abandon() {
        gate.lock()
        if completed { gate.unlock(); return }
        completed = true; cancelled = true; deferred = nil
        let handlers = cancelHandlers
        cancelHandlers = []
        gate.unlock()
        for h in handlers { h() }
    }
}

/// Host input (clicks, host object events, host call completions), queued in delivery order from any thread and moved into the
/// instances at the next settle round (§9.3 "Host event delivery"). Never processed reentrantly.
///
/// §9.3: input delivered between two `advance` calls is moved in by the next advance before anything else runs. An advance takes the input
/// enqueued before it began (`begin`), plus input the advancing thread itself enqueues while it runs (from its callbacks: host calls,
/// listeners); input other threads enqueue during an advance waits for the next one, so an advance never depends on wall time and a
/// producer cannot keep it running. Taking stops at the first item that is not admitted, keeping the delivery order.
final class HostInputQueue: @unchecked Sendable {
    // @unchecked: guarded by `gate`.
    private struct Item { let sequence: Int; let admitted: Bool; let action: () throws -> Void }
    private let gate = NSLock()
    private var items: [Item] = []
    private var head = 0
    private var nextSequence = 0, limit = 0
    private var owner: pthread_t?
    private var closed = false

    /// Queues `action`; `foreign` queues it as if another thread delivered it (an `asyncMethod` completion is never taken by the advance
    /// that made the call).
    func enqueue(foreign: Bool = false, _ action: @escaping () throws -> Void) {
        gate.lock(); defer { gate.unlock() }
        if closed { return }
        let admitted = !foreign && (owner.map { pthread_equal($0, pthread_self()) != 0 } ?? false)
        items.append(Item(sequence: nextSequence, admitted: admitted, action: action))
        nextSequence += 1
    }
    /// An advance begins on the calling thread: the input enqueued so far is takeable.
    func begin() { gate.lock(); limit = nextSequence; owner = pthread_self(); gate.unlock() }
    /// The advance ended: input of any thread is queued for the next one.
    func end() { gate.lock(); owner = nil; gate.unlock() }

    private var takeable: Bool { head < items.count && (items[head].sequence < limit || items[head].admitted) }
    func take() -> (() throws -> Void)? {
        gate.lock(); defer { gate.unlock() }
        guard takeable else { return nil }
        let action = items[head].action
        head += 1
        if head == items.count { items.removeAll(keepingCapacity: true); head = 0 }
        else if head >= 1024 && head * 2 >= items.count { items.removeFirst(head); head = 0 }
        return action
    }
    var hasItems: Bool { gate.lock(); defer { gate.unlock() }; return takeable }
    /// Drops the pending input; a closed queue drops later input too (a disposed script host).
    func clear(close: Bool) { gate.lock(); items.removeAll(); head = 0; if close { closed = true }; gate.unlock() }
}

/// Host values converted to a declared scalar type as for assignment (§6.2, §10.2): numbers to any numeric type (overflow → no value),
/// Strings and Booleans only to their own type.
enum HostValues {
    /// The string limit of CS §17 (scalar values).
    static let maxStringLength = 65_536

    static func scalarCount(_ s: String) -> Int { s.unicodeScalars.count }

    /// The value as `type`, or nil; a String longer than `maxLength` scalar values (the receiving instance's string limit, decision N.7)
    /// has no value.
    static func convert(_ value: ScriptValue, _ type: ScriptScalarType, _ maxLength: Int) -> ScriptValue? {
        if let s = value.stringValue, scalarCount(s) > maxLength { return nil }
        if value.type == type { return value }
        if !value.isNumeric || !type.isNumeric { return nil }
        return try? ScriptConversions.toNumeric(value, type)
    }
}
