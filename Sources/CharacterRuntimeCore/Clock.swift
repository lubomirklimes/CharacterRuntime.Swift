// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// The runtime clock: monotonic milliseconds as a finite, non-negative `Double`. The runtime never starts its own timers; a host reads
/// time from a clock and passes it to `advance` (conformance/specifications/Runtime.md §2).
public protocol AgentClock: AnyObject, Sendable {
    /// The current time. Two reads never decrease.
    var nowMs: Double { get }
}

/// A clock that only moves when told to (tests, conformance fixtures, offline rendering). Thread-safe.
public final class ManualClock: AgentClock, @unchecked Sendable {
    // @unchecked: `now` is only accessed while holding `gate`.
    private let gate = NSLock()
    private var now: Double
    public init(start: Double = 0) {
        precondition(start.isFinite && start >= 0, "The start time must be finite and non-negative.")
        now = start
    }
    public var nowMs: Double { gate.lock(); defer { gate.unlock() }; return now }
    /// Moves the clock forward by `milliseconds` (≥ 0) and returns the new time.
    @discardableResult public func advance(_ milliseconds: Double) -> Double {
        precondition(milliseconds.isFinite && milliseconds >= 0, "The clock only moves forward.")
        gate.lock(); defer { gate.unlock() }
        now += milliseconds
        return now
    }
    /// Sets the clock to `time`, which must not be earlier than the current time.
    public func set(_ time: Double) {
        gate.lock(); defer { gate.unlock() }
        precondition(time.isFinite && time >= now, "The clock is monotonic.")
        now = time
    }
}

/// The platform's monotonic clock, starting at 0 when created. Each read converts the integer nanosecond difference since creation, so
/// no rounding error accumulates.
public final class SystemClock: AgentClock, Sendable {
    private let start = DispatchTime.now().uptimeNanoseconds
    public init() {}
    public var nowMs: Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
}

/// A clock read through a host function (for example an application's playback clock). The function must be monotonic.
public final class DelegateClock: AgentClock, Sendable {
    private let now: @Sendable () -> Double
    public init(_ now: @escaping @Sendable () -> Double) { self.now = now }
    public var nowMs: Double { now() }
}
