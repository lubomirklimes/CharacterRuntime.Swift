// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// The terminal outcome of a request.
public struct RequestResult: Sendable {
    public let requestId: Int64
    public let kind: RequestKind
    public let name: String
    public let status: RequestStatus
    public let reason: RequestEndReason
    public let detail: String
    public let startedAtMs: Double?
    public let endedAtMs: Double
    /// For a failed request: the portable failure code; otherwise empty.
    public let failureCode: String
    public var isCompleted: Bool { status == .completed }
}

/// Thrown by `AgentRequest.completed()` when a request did not complete (requests never throw by themselves).
public struct AgentRequestError: Error, CustomStringConvertible, Sendable {
    public let result: RequestResult
    public var description: String {
        "Request #\(result.requestId) (\(result.kind) \(result.name)) \(result.status.rawValue) (\(result.reason.rawValue))" + (result.detail.isEmpty ? "" : ": " + result.detail)
    }
}

/// Progress of the speech of a Speak or Think request.
public enum SpeechProgress: String, Sendable { case none, synthesizing, ready, speaking, ended }

/// The handle of one submitted request. Thread-safe. `result()` and `started()` never throw: they return data (Runtime.md §4).
public final class AgentRequest: @unchecked Sendable, CustomStringConvertible {
    // @unchecked: every mutable member is guarded by `gate`.
    private let gate = NSLock()
    private var statusValue = RequestStatus.queued
    private var reasonValue = RequestEndReason.none
    private var detailValue = "", failureCodeValue = ""
    private var startedAt: Double?, endedAt: Double?
    private var speech = SpeechProgress.none
    private var speechAudio = false
    private var speechMs: Double?
    private var speechNoteValue = ""
    private var startedFlag: Bool?
    private var resultValue: RequestResult?
    private var startWaiters: [CheckedContinuation<Bool, Never>] = []
    private var resultWaiters: [CheckedContinuation<RequestResult, Never>] = []
    private var idValue: Int64 = 0

    /// The agent that owns the request (nil once the agent was released).
    public private(set) weak var agent: CharacterAgent?
    public let kind: RequestKind
    public let name: String
    /// For a Wait request: the request it waits for.
    public let waitTarget: AgentRequest?

    init(agent: CharacterAgent, kind: RequestKind, name: String, waitTarget: AgentRequest? = nil) {
        self.agent = agent; self.kind = kind; self.name = name; self.waitTarget = waitTarget
    }

    /// Stable id within its agent (the scheduler request id; 0 until submitted).
    public var id: Int64 { gate.lock(); defer { gate.unlock() }; return idValue }
    public var status: RequestStatus { gate.lock(); defer { gate.unlock() }; return statusValue }
    public var reason: RequestEndReason { gate.lock(); defer { gate.unlock() }; return reasonValue }
    public var detail: String { gate.lock(); defer { gate.unlock() }; return detailValue }
    public var failureCode: String { gate.lock(); defer { gate.unlock() }; return failureCodeValue }
    public var startedAtMs: Double? { gate.lock(); defer { gate.unlock() }; return startedAt }
    /// Logical time of the terminal state (nil while queued or running).
    public var endedAtMs: Double? { gate.lock(); defer { gate.unlock() }; return endedAt }
    public var isTerminal: Bool { endedAtMs != nil }
    public var speechProgress: SpeechProgress { gate.lock(); defer { gate.unlock() }; return speech }
    public var speechHasAudio: Bool { gate.lock(); defer { gate.unlock() }; return speechAudio }
    public var speechDurationMs: Double? { gate.lock(); defer { gate.unlock() }; return speechMs }
    public var speechNote: String { gate.lock(); defer { gate.unlock() }; return speechNoteValue }
    /// The outcome when terminal, otherwise nil.
    public var currentResult: RequestResult? { gate.lock(); defer { gate.unlock() }; return resultValue }

    /// True when the request started; false when it ended without starting (cancelled while queued, or failed at submission).
    public func started() async -> Bool {
        await withCheckedContinuation { c in
            gate.lock()
            if let s = startedFlag { gate.unlock(); c.resume(returning: s) } else { startWaiters.append(c); gate.unlock() }
        }
    }
    /// The outcome, once terminal. Never throws.
    public func result() async -> RequestResult {
        await withCheckedContinuation { c in
            gate.lock()
            if let r = resultValue { gate.unlock(); c.resume(returning: r) } else { resultWaiters.append(c); gate.unlock() }
        }
    }
    /// The outcome, throwing `AgentRequestError` unless the request completed.
    @discardableResult public func completed() async throws -> RequestResult {
        let r = await result()
        if !r.isCompleted { throw AgentRequestError(result: r) }
        return r
    }
    /// Cancels this request (queued: removed; running: stops gracefully). False when it is already terminal.
    @discardableResult public func cancel() -> Bool { agent?.cancel(self) ?? false }

    func setSpeech(_ progress: SpeechProgress, audio: Bool? = nil, durationMs: Double? = nil, note: String? = nil) {
        gate.lock(); speech = progress
        if let audio { speechAudio = audio }; if let durationMs { speechMs = durationMs }; if let note { speechNoteValue = note }
        gate.unlock()
    }

    func update(_ record: AnimationRequest) {
        var start: Bool?; var result: RequestResult?
        var startList: [CheckedContinuation<Bool, Never>] = [], resultList: [CheckedContinuation<RequestResult, Never>] = []
        gate.lock()
        if endedAt != nil { gate.unlock(); return }
        idValue = record.id; statusValue = record.status; reasonValue = record.reason; detailValue = record.detail; failureCodeValue = record.failureCode
        startedAt = record.startedAtMs
        if record.status == .running { start = true }
        if record.isTerminal {
            endedAt = record.endedAtMs ?? record.queuedAtMs
            if start == nil { start = startedAt != nil }
            result = RequestResult(requestId: idValue, kind: kind, name: name, status: statusValue, reason: reasonValue, detail: detailValue,
                                   startedAtMs: startedAt, endedAtMs: endedAt!, failureCode: failureCodeValue)
            resultValue = result; resultList = resultWaiters; resultWaiters = []
        }
        if let start, startedFlag == nil { startedFlag = start; startList = startWaiters; startWaiters = [] }
        gate.unlock()
        for c in startList { c.resume(returning: start!) }
        if let result { for c in resultList { c.resume(returning: result) } }
    }

    public var description: String { "#\(id) \(kind) \(name) \(status.rawValue)" }
}
