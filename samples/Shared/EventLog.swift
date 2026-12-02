// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import CharacterRuntimeCore

/// Event history categories. Frames, sounds, words/mouth and balloon updates are frequent and hidden by default.
enum EventCategory: String, CaseIterable, Identifiable {
    case player = "Player", request = "Request", animation = "Animation", frame = "Frame", sound = "Sound", visibility = "Visibility",
         idle = "Idle", movement = "Movement", speech = "Speech", wordsMouth = "Words/mouth", balloon = "Balloon", error = "Error"
    var id: String { rawValue }
    static let hiddenByDefault: Set<EventCategory> = [.frame, .sound, .wordsMouth, .balloon]
}

/// One line of the history: a runtime event or a player message.
struct LogRow: Identifiable {
    let id: Int
    /// Runtime clock time in milliseconds.
    let timeMs: Double
    let character: String
    let agentId: Int
    let category: EventCategory
    let text: String
}

/// The bounded event history (the newest `kept` rows).
final class EventLog {
    private(set) var rows: [LogRow] = []
    private var seq = 0
    let kept: Int
    init(kept: Int = 5000) { self.kept = kept }

    func add(_ events: [AgentEvent], nameOf: (Int) -> String?) {
        for e in events {
            guard let name = nameOf(e.agentId) else { continue }
            seq += 1
            rows.append(LogRow(id: seq, timeMs: e.timeMs, character: name, agentId: e.agentId, category: Self.category(e.kind), text: Self.describe(e.kind)))
        }
        trim()
    }
    func note(_ timeMs: Double, _ character: String, _ agentId: Int, _ text: String, _ category: EventCategory = .player) {
        seq += 1
        rows.append(LogRow(id: seq, timeMs: timeMs, character: character, agentId: agentId, category: category, text: text)); trim()
    }
    private func trim() { if rows.count > kept { rows.removeFirst(rows.count - kept) } }
    func clear() { rows.removeAll() }

    static func category(_ k: AgentEventKind) -> EventCategory {
        switch k {
        case .requestQueued, .requestStarted, .requestCompleted, .requestCancelled, .requestFailed: return .request
        case .animationStarted, .stateRequested, .paused, .resumed: return .animation
        case .frame: return .frame
        case .soundCue: return .sound
        case .visibility: return .visibility
        case .idleLevel: return .idle
        case .moveStarted, .moveEnded, .position, .scale: return .movement
        case .speechStarted, .speechEnded: return .speech
        case .speechWord, .mouth: return .wordsMouth
        case .balloon: return .balloon
        case .runtimeError: return .error
        }
    }
    static func point(_ p: AgentPoint) -> String { "(\(Int(p.x.rounded())), \(Int(p.y.rounded())))" }
    static func describe(_ k: AgentEventKind) -> String {
        switch k {
        case let .requestQueued(r, kind, name): return "#\(r) \(kind) queued: \(name)"
        case let .requestStarted(r, kind, name, _): return "#\(r) \(kind) started: \(name)"
        case let .requestCompleted(r, kind, name): return "#\(r) \(kind) completed: \(name)"
        case let .requestCancelled(r, kind, name, reason): return "#\(r) \(kind) \(reason == .interrupted ? "interrupted" : "cancelled") (\(reason.rawValue)): \(name)"
        case let .requestFailed(r, kind, name, reason, code): return "#\(r) \(kind) failed [\(code)]: \(name) — \(reason)"
        case let .animationStarted(r, _, name, frame, cause): return "#\(r) animation \(name) from frame \(frame + 1) (\(cause))"
        case let .frame(r, a, f, isReturn, resting): return "#\(r) frame \(f + 1) of animation \(a)\(isReturn ? " (return)" : "")\(resting ? " (resting)" : "")"
        case let .soundCue(r, _, f, s): return "#\(r) sound \(s) at frame \(f + 1)"
        case let .stateRequested(r, s): return "#\(r) state \(s)"
        case .paused: return "paused"
        case .resumed: return "resumed"
        case let .visibility(v): return "visibility \(v.rawValue)"
        case let .idleLevel(l): return "idle level \(l)"
        case let .moveStarted(r, from, to, d): return "#\(r) move \(point(from)) → \(point(to)) in \(Int(d.rounded())) ms"
        case let .moveEnded(r, p, c): return "#\(r) move \(c ? "ended" : "stopped") at \(point(p))"
        case let .position(p): return "position \(point(p))"
        case let .scale(s): return "scale \(s)"
        case let .speechStarted(r, _, voice, lip, d, note): return "#\(r) speech started, \(Int(d.rounded())) ms, voice \(voice ?? "none"), lip-sync \(lip.rawValue)\(note.isEmpty ? "" : " — " + note)"
        case let .speechWord(r, w, _, _): return "#\(r) word \(w + 1)"
        case let .speechEnded(r, c): return "#\(r) speech \(c ? "ended" : "cancelled")"
        case let .mouth(r, s): return "#\(r) mouth \(s.map { "\($0)" } ?? "closed")"
        case let .balloon(b): return b.visible ? "#\(b.requestId) \(b.kind.rawValue) balloon \(b.revealedLength)/\(b.text.utf16.count)" : "balloon hidden"
        case let .runtimeError(source, message): return "\(source): \(message)"
        }
    }
}
