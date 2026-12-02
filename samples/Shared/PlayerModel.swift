// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import CoreGraphics
import SwiftUI
import CharacterRuntimeCore
import CharacterRuntimeApple

/// Where a character is presented.
enum HostingMode: String { case embedded, desktop }

/// One loaded character of the player.
@MainActor
final class CharacterEntry: Identifiable, ObservableObject {
    let id = UUID()
    let name: String
    let fileName: String
    let character: HostedCharacter
    @Published var mode = HostingMode.embedded
    var agent: CharacterAgent { character.agent }
    init(name: String, fileName: String, character: HostedCharacter) { self.name = name; self.fileName = fileName; self.character = character }
}

/// One runtime request in the request list (submitted by the player, or by the runtime itself for idle requests).
struct RequestRow: Identifiable {
    let id: String
    let character: String
    let requestId: Int64
    let kind: RequestKind
    let name: String
    var handle: AgentRequest?
    var status: RequestStatus = .queued
    var reason = ""
    var detail = ""
    var startedAtMs: Double?
    var endedAtMs: Double?
    var isTerminal: Bool { status == .completed || status == .cancelled || status == .failed }
}

/// Stage backgrounds.
enum StageBackground: String, CaseIterable, Identifiable {
    case checkerboard = "Checkerboard", light = "Light", dark = "Dark", desktopBlue = "Blue"
    var id: String { rawValue }
}

/// The state of a reference player: the host, the loaded characters, the request list, the event history and the request sequence.
/// All runtime work goes through the CharacterRuntime SDK; the model only submits requests and displays their outcomes.
@MainActor
final class PlayerModel: ObservableObject {
    let host: CharacterHost
    @Published private(set) var entries: [CharacterEntry] = []
    @Published var selectedID: CharacterEntry.ID?
    /// Increments on every host tick (the stage observes it).
    @Published private(set) var frameTick = 0
    /// Increments a few times per second (inspectors and lists observe it).
    @Published private(set) var statusTick = 0
    @Published var background = StageBackground.checkerboard
    @Published var fast = false
    @Published var bottomTab = "requests"
    @Published var selectedAnimation: String?
    @Published var selectedState: String?
    @Published var message: String?
    @Published var steps: [SequenceStep] = []
    @Published private(set) var sequenceStatus = "No run."
    @Published var hiddenCategories = EventCategory.hiddenByDefault
    @Published var eventCharacterFilter: String?
    @Published var stageSize = CGSize(width: 640, height: 400)
    let events = EventLog()
    #if os(macOS)
    /// Characters presented in borderless desktop windows.
    let desktop = DesktopHosting()
    #endif
    private(set) var requests: [RequestRow] = []
    private var sequenceRun: SequenceRun?
    private var lastStatus = Date.distantPast
    private let keptRequests = 300

    init() {
        host = CharacterHost()
        host.onEvents = { [weak self] events in self?.received(events) }
        host.onTick = { [weak self] in self?.ticked() }
        #if os(macOS)
        desktop.model = self
        #endif
        host.onLifecycle = { [weak self] e in self?.note("Host: \(e)") }
    }

    var selected: CharacterEntry? { entries.first { $0.id == selectedID } }
    var nowMs: Double { host.runtime.clock.nowMs }

    // MARK: Loading

    /// Loads character files (several may be selected; the same file may be loaded again as another instance).
    func load(urls: [URL]) async {
        for url in urls {
            do {
                var options = CharacterOptions()
                options.position = CGPoint(x: 40 + Double(entries.count % 5) * 60, y: 40 + Double(entries.count % 3) * 40)
                let character = try await host.loadCharacter(from: url, options: options)
                add(character, fileName: url.lastPathComponent)
            } catch {
                report("Cannot open \(url.lastPathComponent): \(error)")
            }
        }
    }
    func load(bytes: [UInt8], fileName: String) {
        do { add(try host.loadCharacter(bytes: bytes, name: fileName), fileName: fileName) }
        catch { report("Cannot open \(fileName): \(error)") }
    }
    /// Loads another instance of the selected character (same file, separate runtime state).
    func duplicateSelected() {
        guard let e = selected else { return }
        do {
            var options = CharacterOptions(); options.position = CGPoint(x: e.character.position.x + 40, y: e.character.position.y + 20)
            add(try host.loadCharacter(source: e.agent.source, options: options), fileName: e.fileName)
        } catch { report("Cannot duplicate \(e.name): \(error)") }
    }
    private func add(_ character: HostedCharacter, fileName: String) {
        let base = character.info.name.isEmpty ? (fileName as NSString).deletingPathExtension : character.info.name
        var name = base, n = 2
        while entries.contains(where: { $0.name == name }) { name = "\(base) \(n)"; n += 1 }
        let entry = CharacterEntry(name: name, fileName: fileName, character: character)
        entries.append(entry)
        selectedID = entry.id
        events.note(nowMs, name, character.agent.id, "Loaded \(fileName): \(character.info.width)×\(character.info.height), \(character.animationNames.count) animations, \(character.states.count) states")
        do { track(try character.agent.show(), entry) } catch { report("\(error)") }
        objectWillChange.send()
    }
    func remove(_ entry: CharacterEntry) {
        events.note(nowMs, entry.name, entry.agent.id, "Removed")
        #if os(macOS)
        desktop.close(entry)
        #endif
        entry.mode = .embedded
        host.remove(entry.character)
        requests.removeAll { $0.character == entry.name }
        entries.removeAll { $0 === entry }
        if selectedID == entry.id { selectedID = entries.last?.id }
    }
    func removeAll() { for e in entries { remove(e) } }

    // MARK: Requests of the selected character

    func perform(_ label: String, _ body: (CharacterEntry) throws -> AgentRequest?) {
        guard let e = selected else { report("Load and select a character first."); return }
        do { if let r = try body(e) { track(r, e) } } catch { report("\(label): \(error)") }
    }
    func show() { perform("Show") { try $0.agent.show(fast: fast) } }
    func hide() { perform("Hide") { try $0.agent.hide(fast: fast) } }
    func play(interrupt: Bool = false) {
        guard let name = selectedAnimation else { report("Select an animation."); return }
        perform("Play") { try $0.agent.play(name, interrupt: interrupt) }
    }
    func playState(interrupt: Bool = false) {
        guard let name = selectedState else { report("Select a state."); return }
        perform("Play state") { try $0.agent.playState(name, interrupt: interrupt) }
    }
    func stop() { perform("Stop") { e in _ = e.agent.activeRequest?.cancel(); return nil } }
    func stopAll() { perform("Stop all") { e in let n = e.agent.stopAll(); self.events.note(self.nowMs, e.name, e.agent.id, "Stop all cancelled \(n) request(s)"); return nil } }
    func togglePause() { perform("Pause") { e in if e.agent.isPaused { e.agent.resume() } else { e.agent.pause() }; return nil } }
    func reset() { perform("Reset") { e in e.agent.reset(); return nil } }
    func moveTo(_ p: CGPoint, entry: CharacterEntry? = nil, speed: Double? = nil) {
        guard let e = entry ?? selected else { return }
        let c = topLeft(for: p, entry: e)
        do { track(try e.agent.moveTo(x: c.x, y: c.y, speed: speed), e) } catch { report("Move: \(error)") }
    }
    func place(_ p: CGPoint, entry: CharacterEntry) { try? entry.agent.setPosition(x: Double(p.x), y: Double(p.y)) }
    func gesture(at p: CGPoint, entry: CharacterEntry? = nil) {
        guard let e = entry ?? selected else { return }
        do { track(try e.agent.gestureAt(x: Double(p.x), y: Double(p.y)), e) } catch { report("Gesture: \(error)") }
    }
    /// The top-left position that centres the character's canvas horizontally on `p` with its feet near `p`.
    func topLeft(for p: CGPoint, entry: CharacterEntry) -> CGPoint {
        let b = entry.character.bounds
        return CGPoint(x: (p.x - b.width / 2).rounded(), y: (p.y - b.height * 0.9).rounded())
    }
    func speak(_ text: String, now: Bool = false) {
        perform("Speak") { try $0.agent.speak(text, options: SpeakOptions(interrupt: now)) }
    }
    func think(_ text: String) { perform("Think") { try $0.agent.think(text) } }
    func speakRecorded(_ url: URL, text: String) {
        perform("Speak recorded") { e in
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let wave = try WaveAudio.read([UInt8](try Data(contentsOf: url)))
            return try e.agent.speak(SpeechContent(text: text.isEmpty ? url.lastPathComponent : text, audio: wave))
        }
    }
    func cancelSpeech() {
        perform("Cancel speech") { e in
            for r in [e.agent.activeRequest].compactMap({ $0 }) + e.agent.queuedRequests where r.kind == .speak || r.kind == .think { r.cancel() }
            return nil
        }
    }
    func dismissBalloon() { selected?.agent.dismissBalloon() }
    /// The selected character waits for `row`'s request (cross-character dependency).
    func waitFor(_ row: RequestRow) {
        guard let target = row.handle else { report("The request is no longer available."); return }
        perform("Wait") { try $0.agent.wait(for: target) }
    }

    // MARK: Request list

    func track(_ request: AgentRequest, _ entry: CharacterEntry) {
        let key = "\(entry.agent.id):\(request.id)"
        if !requests.contains(where: { $0.id == key }) {
            requests.append(RequestRow(id: key, character: entry.name, requestId: request.id, kind: request.kind, name: request.name, handle: request))
            trimRequests()
        }
        refreshRequests()
    }
    private func trimRequests() {
        while requests.count > keptRequests { requests.remove(at: requests.firstIndex { $0.isTerminal } ?? 0) }
    }
    private func refreshRequests() {
        for i in requests.indices where !requests[i].isTerminal {
            guard let h = requests[i].handle else { continue }
            requests[i].status = h.status; requests[i].startedAtMs = h.startedAtMs; requests[i].endedAtMs = h.endedAtMs
            requests[i].reason = h.reason == .none ? "" : h.reason.rawValue
            requests[i].detail = h.detail.isEmpty && h.speechProgress != .none ? Self.speechText(h) : h.detail
        }
    }
    static func speechText(_ r: AgentRequest) -> String {
        let d = r.speechDurationMs.map { String(format: "%.1f s", $0 / 1000) } ?? "?"
        switch r.speechProgress {
        case .synthesizing: return "synthesizing…"
        case .ready: return "ready (\(d)\(r.speechHasAudio ? " audio" : ", no audio"))"
        case .speaking: return r.speechHasAudio ? "speaking, \(d) audio" : "speaking without audio — \(r.speechNote)"
        case .ended: return r.speechHasAudio ? "spoken, \(d) audio" : "ended without audio — \(r.speechNote)"
        case .none: return ""
        }
    }
    var requestRows: [RequestRow] { requests }
    func clearFinishedRequests() { requests.removeAll { $0.isTerminal }; objectWillChange.send() }

    // MARK: Sequence

    func addStep(_ step: SequenceStep) { steps.append(step) }
    func runSequence() {
        sequenceRun?.stop()
        do {
            let run = try SequenceRun(steps) { name in self.entries.first { $0.name == name }?.agent }
            for s in run.steps {
                guard let entry = entries.first(where: { $0.agent === s.agent }) else { continue }
                if let w = s.wait { track(w, entry) }
                track(s.request, entry)
            }
            sequenceRun = run
            sequenceStatus = "Running \(steps.count) step(s)."
        } catch { sequenceStatus = "\(error)"; report("\(error)") }
    }
    func stopSequence() { if let n = sequenceRun?.stop() { sequenceStatus = "Stopped (\(n) request(s) cancelled)." } }
    func replaySequence() { stopSequence(); runSequence() }
    func saveSequence(to url: URL) {
        do { try SequenceFile.serialize(steps).write(to: url) } catch { report("Cannot save the sequence: \(error)") }
    }
    func loadSequence(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { steps = try SequenceFile.parse(try Data(contentsOf: url)) } catch { report("Cannot load the sequence: \(error)") }
    }

    // MARK: Events and ticks

    private func received(_ list: [AgentEvent]) {
        events.add(list) { id in self.entries.first { $0.agent.id == id }?.name }
        // Requests the runtime submits itself (idle) join the request list.
        for e in list {
            if case let .requestQueued(r, kind, _) = e.kind, kind == .idle, let entry = entries.first(where: { $0.agent.id == e.agentId }),
               let handle = ([entry.agent.activeRequest] + entry.agent.queuedRequests).compactMap({ $0 }).first(where: { $0.id == r }) {
                track(handle, entry)
            }
        }
    }
    private func ticked() {
        frameTick &+= 1
        #if os(macOS)
        desktop.update()
        #endif
        let now = Date()
        if now.timeIntervalSince(lastStatus) > 0.25 {
            lastStatus = now
            refreshRequests()
            if let run = sequenceRun, run.finished {
                let failed = run.steps.filter { $0.request.status != .completed }.count
                sequenceStatus = failed == 0 ? "Finished: every step completed." : "Finished: \(failed) step(s) did not complete."
                sequenceRun = nil
            }
            statusTick &+= 1
        }
    }
    var filteredEvents: [LogRow] {
        events.rows.filter { !hiddenCategories.contains($0.category) && (eventCharacterFilter == nil || $0.character == eventCharacterFilter) }
    }
    func eventText(_ rows: [LogRow]) -> String {
        rows.map { String(format: "%10.3f", $0.timeMs / 1000) + "  \($0.character)  \($0.category.rawValue)  \($0.text)" }.joined(separator: "\n")
    }

    func note(_ text: String) { events.note(nowMs, "Player", 0, text) }
    func report(_ text: String) { message = text; events.note(nowMs, selected?.name ?? "Player", selected?.agent.id ?? 0, text, .error) }

    // MARK: Speech settings

    var voices: [SpeechVoice] { host.speechProvider.voices() }
    var languages: [String] { Array(Set(voices.map { $0.language })).sorted() }
}
