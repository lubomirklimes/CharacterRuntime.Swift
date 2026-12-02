// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import CharacterRuntimeCore

/// The request kinds a sequence step can submit.
enum StepAction: String, CaseIterable, Codable, Identifiable {
    case play, state, show, hide, speak, think, move, gesture
    var id: String { rawValue }
    var label: String {
        switch self {
        case .play: return "Play"; case .state: return "Play state"; case .show: return "Show"; case .hide: return "Hide"
        case .speak: return "Speak"; case .think: return "Think"; case .move: return "Move to"; case .gesture: return "Gesture at"
        }
    }
    var needsText: Bool { self == .play || self == .state || self == .speak || self == .think }
    var needsPoint: Bool { self == .move || self == .gesture }
}

/// One step: a request of one character (by display name). This is the reference players' request list, read and written in the
/// CharacterPlayer.Web sequence format (version 1); it is not a character scripting format.
struct SequenceStep: Identifiable, Equatable {
    var id = UUID()
    var character: String
    var action: StepAction
    var text = ""
    var x = 0.0
    var y = 0.0
    var fast = false

    var argument: String {
        if action.needsText { return text }
        if action.needsPoint { return "\(Int(x)), \(Int(y))" }
        return fast ? "fast" : ""
    }
    var problem: String? {
        if character.isEmpty { return "The step has no character." }
        if action.needsText && text.trimmingCharacters(in: .whitespaces).isEmpty { return "\(action.label) needs \(action == .speak || action == .think ? "text" : "a name")." }
        if text.utf16.count > 4096 { return "The text is too long." }
        if action.needsPoint && !(x.isFinite && y.isFinite) { return "\(action.label) needs finite x and y." }
        return nil
    }
}

enum SequenceFile {
    static let format = "CharacterPlayer.Web request sequence"
    static let version = 1
    static let maxSteps = 1000

    static func serialize(_ steps: [SequenceStep]) throws -> Data {
        let list: [[String: Any]] = steps.map { s in
            var o: [String: Any] = ["character": s.character, "action": s.action.rawValue]
            if s.action.needsText { o["text"] = s.text }
            if s.action.needsPoint { o["x"] = s.x; o["y"] = s.y }
            if (s.action == .show || s.action == .hide) && s.fast { o["fast"] = true }
            return o
        }
        return try JSONSerialization.data(withJSONObject: ["format": format, "version": version, "steps": list], options: [.prettyPrinted, .sortedKeys])
    }
    static func parse(_ data: Data) throws -> [SequenceStep] {
        guard let doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PlayerError("The file is not JSON.") }
        guard doc["format"] as? String == format else { throw PlayerError("The file is not a request sequence.") }
        guard (doc["version"] as? NSNumber)?.intValue == version else { throw PlayerError("Unsupported sequence version \(doc["version"] ?? "none").") }
        guard let steps = doc["steps"] as? [[String: Any]] else { throw PlayerError("The sequence has no step list.") }
        if steps.count > maxSteps { throw PlayerError("The sequence has more than \(maxSteps) steps.") }
        return try steps.enumerated().map { i, r in
            guard let action = (r["action"] as? String).flatMap(StepAction.init(rawValue:)) else { throw PlayerError("Step \(i + 1): unknown action.") }
            let step = SequenceStep(character: r["character"] as? String ?? "", action: action, text: r["text"] as? String ?? "",
                                    x: (r["x"] as? NSNumber)?.doubleValue ?? 0, y: (r["y"] as? NSNumber)?.doubleValue ?? 0, fast: r["fast"] as? Bool ?? false)
            if let p = step.problem { throw PlayerError("Step \(i + 1): \(p)") }
            return step
        }
    }
}

/// One run of a sequence. Every step is submitted at once to its character's queue; a step whose character differs from the previous
/// step's is preceded by a Wait on that step's request, so the sequence plays in order across characters. Progress and outcomes come
/// from the request handles.
@MainActor
final class SequenceRun {
    struct StepRun { let agent: CharacterAgent; let wait: AgentRequest?; let request: AgentRequest }
    let steps: [StepRun]

    init(_ steps: [SequenceStep], resolve: (String) -> CharacterAgent?) throws {
        if steps.isEmpty { throw PlayerError("The sequence is empty.") }
        let agents: [CharacterAgent] = try steps.enumerated().map { i, step in
            if let p = step.problem { throw PlayerError("Step \(i + 1): \(p)") }
            guard let agent = resolve(step.character) else { throw PlayerError("Step \(i + 1): no loaded character is named \(step.character).") }
            return agent
        }
        var runs = [StepRun]()
        do {
            for (i, step) in steps.enumerated() {
                let agent = agents[i]
                let wait = try runs.last.flatMap { $0.agent !== agent ? try agent.wait(for: $0.request) : nil }
                do { runs.append(StepRun(agent: agent, wait: wait, request: try SequenceRun.submit(step, agent))) }
                catch { wait?.cancel(); throw error }
            }
        } catch {
            for r in runs.reversed() { r.request.cancel(); r.wait?.cancel() }
            throw PlayerError("Step \(runs.count + 1): \(error)")
        }
        self.steps = runs
    }
    static func submit(_ step: SequenceStep, _ agent: CharacterAgent) throws -> AgentRequest {
        switch step.action {
        case .play: return try agent.play(step.text)
        case .state: return try agent.playState(step.text)
        case .show: return try agent.show(fast: step.fast)
        case .hide: return try agent.hide(fast: step.fast)
        case .speak: return try agent.speak(step.text)
        case .think: return try agent.think(step.text)
        case .move: return try agent.moveTo(x: step.x, y: step.y)
        case .gesture: return try agent.gestureAt(x: step.x, y: step.y)
        }
    }
    var finished: Bool { steps.allSatisfy { $0.request.isTerminal && ($0.wait?.isTerminal ?? true) } }
    /// Cancels every request that is not terminal (later steps first). Returns the number cancelled.
    @discardableResult func stop() -> Int {
        var n = 0
        for s in steps.reversed() { if s.request.cancel() { n += 1 }; if s.wait?.cancel() == true { n += 1 } }
        return n
    }
}

struct PlayerError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
