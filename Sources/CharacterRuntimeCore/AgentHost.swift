// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import CharacterRuntimeAcs

/// Several independent agents on one clock, advanced in a fixed order (Runtime.md §17). Each agent keeps its own queue, scheduler,
/// random stream, idle, speech, audio, balloon and resources; the host only shares time and the update order, which makes cross-agent
/// waits deterministic. Thread-safe.
public final class AgentHost: @unchecked Sendable {
    // @unchecked: the agent list is guarded by `gate`.
    private let gate = NSLock()
    private var list: [CharacterAgent] = []
    private var disposed = false
    public let clock: AgentClock

    public init(clock: AgentClock = SystemClock()) { self.clock = clock }
    public var agents: [CharacterAgent] { gate.lock(); defer { gate.unlock() }; return list }

    /// Options for agents of this host: the host's clock.
    public func options(_ options: AgentOptions = AgentOptions()) -> AgentOptions { var o = options; o.clock = clock; return o }

    /// Opens a character from bytes and adds an agent for it (advanced after the agents added before it).
    @discardableResult public func load(bytes: [UInt8], sourceName: String, options: AgentOptions = AgentOptions()) throws -> CharacterAgent {
        try add(try CharacterAgent(bytes: bytes, sourceName: sourceName, options: self.options(options)))
    }
    /// Opens a character file and adds an agent for it.
    @discardableResult public func load(contentsOf url: URL, options: AgentOptions = AgentOptions()) throws -> CharacterAgent {
        try add(try CharacterAgent(contentsOf: url, options: self.options(options)))
    }
    /// Adds an agent created on this host's clock.
    @discardableResult public func add(_ agent: CharacterAgent) throws -> CharacterAgent {
        if agent.clock !== clock { throw InvalidArgumentError("The agent uses another clock; create it with AgentHost.options.") }
        gate.lock(); defer { gate.unlock() }
        if disposed { throw AgentDisposedError() }
        if !list.contains(where: { $0 === agent }) { list.append(agent) }
        return agent
    }
    /// Removes and disposes one agent (its requests are cancelled; requests of other agents that wait for them then continue).
    @discardableResult public func unload(_ agent: CharacterAgent) -> Bool {
        gate.lock()
        let index = list.firstIndex { $0 === agent }
        if let index { list.remove(at: index) }
        gate.unlock()
        if index != nil { agent.dispose() }
        return index != nil
    }
    /// Advances every agent to the clock's current time, in the order they were added, and returns all their events.
    @discardableResult public func advance() -> [AgentEvent] { advance(to: clock.nowMs) }
    @discardableResult public func advance(to now: Double) -> [AgentEvent] {
        gate.lock(); if disposed { gate.unlock(); return [] }; let current = list; gate.unlock()
        return current.flatMap { $0.advance(to: now) }
    }
    /// The earliest `CharacterAgent.nextDueTime()` of this host's agents, or nil when none has scheduled work (extension R2, Runtime.md
    /// §4.7). A host that sleeps until this time (or until a call or an asynchronous completion) misses no work. Read-only.
    public func nextDueTime() -> Double? {
        gate.lock(); if disposed { gate.unlock(); return nil }; let current = list; gate.unlock()
        var due: Double?
        for agent in current { if let t = agent.nextDueTime(), due == nil || t < due! { due = t } }
        return due
    }
    /// Advances a manual clock in steps until `done` holds or `maxMs` passed (deterministic hosts).
    public func run(until done: () -> Bool, stepMs: Double = 10, maxMs: Double = 600_000) {
        guard let manual = clock as? ManualClock else { preconditionFailure("run(until:) needs a ManualClock.") }
        let end = manual.nowMs + maxMs
        advance()
        while !done() && manual.nowMs < end { manual.advance(stepMs); advance() }
    }
    public func dispose() {
        gate.lock(); if disposed { gate.unlock(); return }; disposed = true; let current = list; list = []; gate.unlock()
        for agent in current { agent.dispose() }
    }
}
