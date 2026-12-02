// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeAcs

public enum AgentVisibility: String, Sendable { case hidden, showing, visible, hiding }

/// What an event reports (Runtime.md §18).
public enum AgentEventKind: Sendable {
    // Request lifecycle
    case requestQueued(request: Int64, kind: RequestKind, name: String)
    case requestStarted(request: Int64, kind: RequestKind, name: String, animation: Int)
    case requestCompleted(request: Int64, kind: RequestKind, name: String)
    case requestCancelled(request: Int64, kind: RequestKind, name: String, reason: RequestEndReason)
    case requestFailed(request: Int64, kind: RequestKind, name: String, reason: String, code: String)
    // Animation playback
    /// An animation segment begins; cause: animation, named-return, interrupt-exit, exit-return or release-exit.
    case animationStarted(request: Int64, animation: Int, animationName: String, frame: Int, cause: String)
    /// A timed frame becomes the shown frame, or (resting) a zero-duration frame with images ends the reached path.
    case frame(request: Int64, animation: Int, frame: Int, isReturn: Bool, isResting: Bool)
    case soundCue(request: Int64, animation: Int, frame: Int, sound: Int)
    case stateRequested(request: Int64, state: String)
    case paused
    case resumed
    // Runtime services
    case visibility(AgentVisibility)
    case idleLevel(Int)
    case moveStarted(request: Int64, from: AgentPoint, to: AgentPoint, durationMs: Double)
    case moveEnded(request: Int64, position: AgentPoint, completed: Bool)
    case position(AgentPoint)
    case scale(Double)
    case speechStarted(request: Int64, text: String, voice: String?, lipSync: LipSyncSource, durationMs: Double, note: String)
    case speechWord(request: Int64, word: Int, textStart: Int, textLength: Int)
    case speechEnded(request: Int64, completed: Bool)
    /// The mouth overlay changed (nil = the frame's own mouth).
    case mouth(request: Int64, shape: MouthShape?)
    case balloon(BalloonState)
    /// A runtime service reported a problem that did not fail a request (source: speech, speech-audio, exit-cycle, return-skipped).
    case runtimeError(source: String, message: String)
}

/// A typed runtime event: its logical time, the raising agent and what happened.
public struct AgentEvent: Sendable {
    public let timeMs: Double
    public var agentId: Int
    public let kind: AgentEventKind
    /// The scheduler record this event was derived from (nil for events of runtime services).
    public var trace: AnimationEvent?
    public init(timeMs: Double, agentId: Int = 0, kind: AgentEventKind, trace: AnimationEvent? = nil) {
        self.timeMs = timeMs; self.agentId = agentId; self.kind = kind; self.trace = trace
    }

    /// The typed events of one scheduler record (none for control frames and other trace-only records).
    static func fromTrace(_ e: AnimationEvent, scheduler: AnimationScheduler, character: Character, agentId: Int) -> [AgentEvent] {
        let request = scheduler.find(e.requestId)
        let kind = request?.kind ?? .play, name = request?.name ?? ""
        func animationName(_ index: Int) -> String { index >= 0 && index < character.animations.count ? character.animations[index].name : "" }
        var typed: AgentEventKind?
        switch e.kind {
        case "queued": typed = .requestQueued(request: e.requestId, kind: kind, name: name)
        case "started": typed = .requestStarted(request: e.requestId, kind: kind, name: name, animation: e.animationIndex)
        case "completed": typed = .requestCompleted(request: e.requestId, kind: kind, name: name)
        case "cancelled": typed = .requestCancelled(request: e.requestId, kind: kind, name: name, reason: request?.reason ?? .cancelledByCaller)
        case "failed": typed = .requestFailed(request: e.requestId, kind: kind, name: name, reason: e.detail, code: request?.failureCode ?? "")
        case "transition": typed = .animationStarted(request: e.requestId, animation: e.animationIndex, animationName: animationName(e.animationIndex),
                                                     frame: e.frameIndex, cause: e.detail)
        case "frame": typed = .frame(request: e.requestId, animation: e.animationIndex, frame: e.frameIndex, isReturn: e.detail == "return", isResting: false)
        case "rest": typed = .frame(request: e.requestId, animation: e.animationIndex, frame: e.frameIndex, isReturn: false, isResting: true)
        case "exit-cycle", "return-skipped": typed = .runtimeError(source: e.kind, message: e.detail)
        case "state": typed = .stateRequested(request: e.requestId, state: e.detail)
        case "paused": typed = .paused
        case "resumed": typed = .resumed
        default: typed = nil
        }
        var result = [AgentEvent]()
        if let typed { result.append(AgentEvent(timeMs: e.timeMs, agentId: agentId, kind: typed, trace: e)) }
        if e.kind == "frame", e.animationIndex >= 0, e.animationIndex < character.animations.count,
           e.frameIndex >= 0, e.frameIndex < character.animations[e.animationIndex].frames.count {
            let sound = character.animations[e.animationIndex].frames[e.frameIndex].sound
            if sound >= 0 {
                result.append(AgentEvent(timeMs: e.timeMs, agentId: agentId, kind: .soundCue(request: e.requestId, animation: e.animationIndex, frame: e.frameIndex,
                                                                                            sound: Int(sound)), trace: e))
            }
        }
        return result
    }
}
