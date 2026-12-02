// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CharacterRuntimeCore
import CharacterRuntimeApple

extension UTType {
    /// ACS character files (no system type is registered for them).
    static let acsCharacter = UTType(filenameExtension: "acs", conformingTo: .data) ?? .data
}

/// True where the panels must fit a narrow (iPhone) width: rows become two-line and toolbars wrap.
struct CompactLayoutKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var compactLayout: Bool { get { self[CompactLayoutKey.self] } set { self[CompactLayoutKey.self] = newValue } }
}

/// Lays its content out in a row, or in a column when the layout is compact.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.compactLayout) private var compact
    @ViewBuilder var content: () -> Content
    var body: some View {
        if compact { VStack(alignment: .leading, spacing: 6) { content() } } else { HStack { content() } }
    }
}

func ms(_ value: Double?) -> String { value.map { String(format: "%.0f", $0) } ?? "–" }

// MARK: Lists of the selected character

struct AnimationList: View {
    @ObservedObject var model: PlayerModel
    @State private var filter = ""
    var body: some View {
        let names = model.selected?.character.animationNames ?? []
        let shown = filter.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(filter) }
        VStack(spacing: 4) {
            TextField("Filter", text: $filter).textFieldStyle(.roundedBorder)
            List(shown, id: \.self, selection: $model.selectedAnimation) { name in
                Text(name).lineLimit(1).tag(name)
            }
            .listStyle(.plain)
        }
    }
}

struct StateList: View {
    @ObservedObject var model: PlayerModel
    var body: some View {
        let states = model.selected?.character.states ?? []
        List(states, id: \.name, selection: $model.selectedState) { state in
            HStack {
                Text(state.name).lineLimit(1)
                Spacer()
                Text("\(state.animations.count)").foregroundStyle(.secondary).monospacedDigit()
            }
            .help(state.animations.joined(separator: ", "))
            .tag(state.name)
        }
        .listStyle(.plain)
    }
}

// MARK: Requests

struct RequestsPanel: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.compactLayout) private var compact
    @State private var selectedOnly = false
    @State private var selection: String?
    var body: some View {
        let _ = model.statusTick
        let rows = model.requestRows.filter { !selectedOnly || $0.character == model.selected?.name }.reversed()
        VStack(spacing: 4) {
            if compact { Toggle("Selected character only", isOn: $selectedOnly) }
            HStack {
                if !compact { Toggle("Selected character only", isOn: $selectedOnly); Spacer() }
                Button("Cancel") { rows.first { $0.id == selection }?.handle?.cancel() }
                    .help("Queued: removed; running: stops gracefully through its exit path").disabled(selection == nil)
                Button(compact ? "Wait for it" : "Selected waits for it") { if let r = rows.first(where: { $0.id == selection }) { model.waitFor(r) } }
                    .help("The selected character's queue holds until this request is terminal").disabled(selection == nil)
                Button("Clear finished") { model.clearFinishedRequests() }
            }
            .controlSize(.small)
            List(Array(rows), selection: $selection) { r in
                if compact {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("\(r.character) #\(r.requestId) \(r.kind.name)").bold()
                            Spacer()
                            Text(r.status.rawValue).foregroundStyle(r.status == .failed ? .red : r.status == .running ? .accentColor : .primary)
                        }
                        Text(r.name).lineLimit(1)
                        Text([r.reason, "\(ms(r.startedAtMs))–\(ms(r.endedAtMs)) ms", r.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                            .foregroundStyle(.secondary).font(.caption).lineLimit(2)
                    }
                    .tag(r.id)
                } else {
                HStack(spacing: 8) {
                    Text(r.character).frame(width: 90, alignment: .leading).lineLimit(1)
                    Text("#\(r.requestId)").frame(width: 36, alignment: .trailing).monospacedDigit()
                    Text(r.kind.name).frame(width: 52, alignment: .leading)
                    Text(r.name).frame(minWidth: 80, alignment: .leading).lineLimit(1)
                    Text(r.status.rawValue).foregroundStyle(r.status == .failed ? .red : r.status == .running ? .accentColor : .primary)
                        .frame(width: 70, alignment: .leading)
                    Text(r.reason).frame(width: 110, alignment: .leading).foregroundStyle(.secondary)
                    Text("\(ms(r.startedAtMs))–\(ms(r.endedAtMs))").monospacedDigit().foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                    Text(r.detail).lineLimit(1).foregroundStyle(.secondary)
                }
                .font(.callout)
                .tag(r.id)
                }
            }
            .listStyle(.plain)
        }
    }
}

// MARK: Sequence

struct SequencePanel: View {
    @ObservedObject var model: PlayerModel
    @State private var draft = SequenceStep(character: "", action: .play)
    @State private var selection: SequenceStep.ID?
    @State private var importing = false
    @State private var exporting = false
    var body: some View {
        let _ = model.statusTick
        VStack(spacing: 4) {
            AdaptiveStack {
                HStack {
                Picker("Character", selection: $draft.character) {
                    ForEach(model.entries) { Text($0.name).tag($0.name) }
                }.labelsHidden().frame(maxWidth: 140)
                Picker("Action", selection: $draft.action) {
                    ForEach(StepAction.allCases) { Text($0.label).tag($0) }
                }.labelsHidden().frame(maxWidth: 120)
                }
                HStack {
                if draft.action.needsText {
                    TextField("Animation, state or text", text: $draft.text).textFieldStyle(.roundedBorder)
                } else if draft.action.needsPoint {
                    TextField("x", value: $draft.x, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                    TextField("y", value: $draft.y, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                } else {
                    Toggle("Fast", isOn: $draft.fast)
                }
                Button("Add step") {
                    var step = draft; step.id = UUID()
                    if step.character.isEmpty { step.character = model.selected?.name ?? "" }
                    if let p = step.problem { model.report(p) } else { model.addStep(step) }
                }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) { HStack {
                Button("Run") { model.runSequence() }.help("Each character's steps queue in order; a step of another character waits for the previous step")
                Button("Stop") { model.stopSequence() }
                Button("Replay") { model.replaySequence() }
                Divider().frame(height: 14)
                Button("Up") { move(-1) }.disabled(selection == nil)
                Button("Down") { move(1) }.disabled(selection == nil)
                Button("Remove") { model.steps.removeAll { $0.id == selection } }.disabled(selection == nil)
                Button("Clear") { model.steps.removeAll() }
                Divider().frame(height: 14)
                Button("Save…") { exporting = true }.disabled(model.steps.isEmpty)
                Button("Load…") { importing = true }
            } }
            .controlSize(.small)
            Text(model.sequenceStatus).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing).font(.caption)
            List(selection: $selection) {
                ForEach(Array(model.steps.enumerated()), id: \.element.id) { i, step in
                    HStack {
                        Text("\(i + 1)").monospacedDigit().frame(width: 28, alignment: .trailing).foregroundStyle(.secondary)
                        Text(step.character).frame(width: 110, alignment: .leading)
                        Text(step.action.label).frame(width: 80, alignment: .leading)
                        Text(step.argument).lineLimit(1)
                    }
                    .tag(step.id)
                }
                .onMove { model.steps.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { model.steps.remove(atOffsets: $0) }
            }
            .listStyle(.plain)
        }
        .onAppear { if draft.character.isEmpty { draft.character = model.selected?.name ?? "" } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { model.loadSequence(from: url) }
        }
        .fileExporter(isPresented: $exporting, document: SequenceDocument(steps: model.steps), contentType: .json, defaultFilename: "sequence.json") { _ in }
    }
    func move(_ delta: Int) {
        guard let i = model.steps.firstIndex(where: { $0.id == selection }) else { return }
        let j = i + delta
        guard j >= 0 && j < model.steps.count else { return }
        model.steps.swapAt(i, j)
    }
}

/// A sequence as a document for the standard save panel.
struct SequenceDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var steps: [SequenceStep]
    init(steps: [SequenceStep]) { self.steps = steps }
    init(configuration: ReadConfiguration) throws { steps = try SequenceFile.parse(configuration.file.regularFileContents ?? Data()) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: try SequenceFile.serialize(steps)) }
}

// MARK: Events

struct EventsPanel: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.compactLayout) private var compact
    @State private var paused = false
    @State private var frozen: [LogRow] = []
    var body: some View {
        let _ = model.statusTick
        let rows = Array((paused ? frozen : model.filteredEvents).suffix(1000))
        VStack(spacing: 4) {
            HStack {
                Picker("Character", selection: $model.eventCharacterFilter) {
                    Text("All characters").tag(String?.none)
                    ForEach(model.entries) { Text($0.name).tag(Optional($0.name)) }
                }.labelsHidden().frame(maxWidth: 160)
                Menu("Categories") {
                    ForEach(EventCategory.allCases) { c in
                        Toggle(c.rawValue, isOn: Binding(get: { !model.hiddenCategories.contains(c) },
                                                         set: { if $0 { model.hiddenCategories.remove(c) } else { model.hiddenCategories.insert(c) } }))
                    }
                }.frame(maxWidth: 120)
                Toggle(compact ? "Pause" : "Pause list", isOn: $paused).onChange(of: paused) { _, on in if on { frozen = model.filteredEvents } }
                Spacer()
                if !compact { Text("\(model.events.rows.count) kept").foregroundStyle(.secondary) }
                Button("Copy") { Clipboard.copy(model.eventText(rows)) }
                Button("Clear") { model.events.clear(); frozen = [] }
            }
            .controlSize(.small)
            ScrollViewReader { proxy in
                List(rows) { r in
                    if compact {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(String(format: "%.3f  ", r.timeMs / 1000) + "\(r.character) · \(r.category.rawValue)").font(.caption).foregroundStyle(r.category == .error ? .red : .secondary)
                            Text(r.text).font(.callout).lineLimit(3)
                        }
                        .id(r.id)
                    } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(String(format: "%.3f", r.timeMs / 1000)).monospacedDigit().frame(width: 70, alignment: .trailing).foregroundStyle(.secondary)
                        Text(r.character).frame(width: 90, alignment: .leading).lineLimit(1)
                        Text(r.category.rawValue).frame(width: 80, alignment: .leading).foregroundStyle(r.category == .error ? .red : .secondary)
                        Text(r.text).lineLimit(2).textSelection(.enabled)
                    }
                    .font(.callout).id(r.id)
                    }
                }
                .listStyle(.plain)
                .onChange(of: rows.last?.id) { _, last in if let last, !paused { proxy.scrollTo(last, anchor: .bottom) } }
            }
        }
    }
}

// MARK: Inspector

struct InspectorPanel: View {
    @ObservedObject var model: PlayerModel
    @State private var speechText = "Hello! I am a CharacterRuntime character."
    @State private var language = ""
    @State private var targetX = 200.0
    @State private var targetY = 120.0
    var target: CGPoint { CGPoint(x: targetX, y: targetY) }
    @State private var speed = 400.0
    @State private var recording = false
    @AppStorage("speechPitch") private var pitch = 1.0
    @AppStorage("speechVolume") private var volume = 1.0

    var body: some View {
        let _ = model.statusTick
        Form {
            if let e = model.selected {
                Section("Now") { NowSection(entry: e, tick: model.statusTick) }
                Section("Speech and voice") { speech(e) }
                Section("Position and scale") { position(e) }
                Section("Settings") { settings(e) }
                Section("Character") { PropertiesSection(entry: e) }
            } else {
                Text("Open a character (.acs) to start.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $recording, allowedContentTypes: [.wav, .audio]) { result in
            if case .success(let url) = result { model.speakRecorded(url, text: speechText) }
        }
        .onChange(of: pitch) { _, v in model.host.speechProvider.pitchMultiplier = Float(v) }
        .onChange(of: volume) { _, v in model.host.speechProvider.volume = Float(v) }
        .onAppear { model.host.speechProvider.pitchMultiplier = Float(pitch); model.host.speechProvider.volume = Float(volume) }
    }

    @ViewBuilder func speech(_ e: CharacterEntry) -> some View {
        TextField("Speech text", text: $speechText, axis: .vertical).lineLimit(2...4)
        HStack {
            Button("Speak") { model.speak(speechText) }.keyboardShortcut(.return, modifiers: .command).help("Queue a Speak request")
            Button("Now") { model.speak(speechText, now: true) }.help("Speak now, interrupting the running request")
            Button("Think") { model.think(speechText) }.help("Show the text in a thought balloon (no audio)")
            Button("WAV…") { recording = true }.help("Speak a recorded sound file (PCM, ADPCM, G.711, float or MP3 WAVE) with this text in the balloon")
        }
        .buttonStyle(.bordered) // separate buttons inside one form row
        .lineLimit(1).fixedSize()
        HStack {
            Button("Cancel") { model.cancelSpeech() }.help("Cancel the character's Speak and Think requests")
            Button("Dismiss") { model.dismissBalloon() }.help("Hide the word balloon now")
        }
        .buttonStyle(.bordered) // separate buttons inside one form row
        .lineLimit(1).fixedSize()
        Toggle("Word balloons", isOn: Binding(get: { e.agent.balloonEnabled }, set: { e.agent.balloonEnabled = $0 }))
            .help("Session setting; the default follows the character's balloon style bit")
        Picker("Language", selection: $language) {
            Text("Any").tag("")
            ForEach(model.languages, id: \.self) { Text($0).tag($0) }
        }
        Picker("Voice", selection: Binding(get: { e.agent.voiceId ?? "" }, set: { e.agent.voiceId = $0.isEmpty ? nil : $0 })) {
            Text("Character default").tag("")
            ForEach(model.voices.filter { language.isEmpty || $0.language == language }, id: \.id) { Text("\($0.name) (\($0.language))").tag($0.id) }
        }
        Picker("Speech audio", selection: Binding(get: { e.agent.speechEnabled.map { $0 ? 1 : 0 } ?? 2 },
                                                  set: { e.agent.speechEnabled = $0 == 2 ? nil : $0 == 1 })) {
            Text("On").tag(1); Text("Off (balloon only)").tag(0); Text("Character's TTS setting").tag(2)
        }
        LabeledContent("Rate \(e.agent.speechRatePercent) %") {
            Slider(value: Binding(get: { Double(e.agent.speechRatePercent) }, set: { e.agent.speechRatePercent = Int($0) }), in: 50...200, step: 5)
        }
        LabeledContent(String(format: "Pitch %.1f", pitch)) { Slider(value: $pitch, in: 0.5...2, step: 0.1) }.help("Speech pitch (all characters)")
        LabeledContent(String(format: "Volume %.0f %%", volume * 100)) { Slider(value: $volume, in: 0...1, step: 0.05) }.help("Speech volume (all characters)")
        Text(e.agent.currentVoiceDecision.reason).font(.caption).foregroundStyle(.secondary)
        if let problem = e.agent.speechAudioProblem { Text(problem).font(.caption).foregroundStyle(.orange) }
    }

    @ViewBuilder func position(_ e: CharacterEntry) -> some View {
        HStack {
            TextField("X", value: $targetX, format: .number).frame(width: 60)
            TextField("Y", value: $targetY, format: .number).frame(width: 60)
            TextField("Speed", value: $speed, format: .number).frame(width: 60).help("Units per second (0: instantly)")
        }
        .textFieldStyle(.roundedBorder)
        HStack {
            Button("Move to") { do { model.track(try e.agent.moveTo(x: target.x, y: target.y, speed: speed), e) } catch { model.report("\(error)") } }
                .help("Queued request with the directional Moving state")
            Button("Place") { model.place(target, entry: e) }.help("Immediate position change (not queued)")
            Button("Gesture at") { model.gesture(at: target, entry: e) }
        }
        .buttonStyle(.bordered) // separate buttons inside one form row
        .lineLimit(1).fixedSize()
        LabeledContent(String(format: "Scale %.1f×", e.agent.scale)) {
            Slider(value: Binding(get: { e.agent.scale }, set: { e.agent.scale = max(0.25, $0) }), in: 0.5...4, step: 0.25)
        }
    }

    @ViewBuilder func settings(_ e: CharacterEntry) -> some View {
        Toggle("Idle animations", isOn: Binding(get: { e.agent.idleEnabled }, set: { e.agent.idleEnabled = $0 }))
        Toggle("Sound effects", isOn: Binding(get: { e.agent.soundEffects }, set: { e.agent.soundEffects = $0 }))
    }
}

struct NowSection: View {
    let entry: CharacterEntry
    let tick: Int
    var body: some View {
        let a = entry.agent, f = entry.character.frame
        let animation = f.animation >= 0 ? a.character.animations[f.animation].name : "–"
        LabeledContent("Request", value: a.activeRequest.map { "#\($0.id) \($0.kind) \($0.name)" } ?? "idle")
        LabeledContent("Queue", value: "\(a.queuedRequests.count)")
        LabeledContent("Frame", value: f.animation >= 0 ? "\(animation) \(f.frame + 1)\(f.mouth.map { ", mouth \($0)" } ?? "")" : "–")
        LabeledContent("Visibility", value: a.visibility.rawValue + (a.isPaused ? ", paused" : ""))
        LabeledContent("Position", value: String(format: "%.0f, %.0f", f.position.x, f.position.y))
        LabeledContent("Idle level", value: "\(a.idleLevel)")
        LabeledContent("Speech audio", value: a.speechAudioStatus).lineLimit(2)
        LabeledContent("Effects", value: a.audio.player?.status ?? "no effect played yet")
        let s = a.resources.statistics
        LabeledContent("Caches", value: String(format: "images %.1f MB, frames %.1f MB", Double(s.images.bytes) / 1_048_576, Double(s.frames.bytes) / 1_048_576))
        if let p = entry.character.problem { Text(p).foregroundStyle(.red).font(.caption) }
    }
}

struct PropertiesSection: View {
    let entry: CharacterEntry
    var body: some View {
        let a = entry.agent, info = a.info, c = a.character
        LabeledContent("Name", value: info.name)
        LabeledContent("File", value: entry.fileName)
        LabeledContent("Format", value: "\(a.source.format == .acs15 ? "ACS 1.5" : "ACS 2.x") (\(c.major).\(c.minor))")
        LabeledContent("Size", value: "\(info.width) × \(info.height)")
        LabeledContent("Animations", value: "\(c.animations.count)")
        LabeledContent("States", value: "\(c.states.count)")
        LabeledContent("Images / sounds", value: "\(c.images.count) / \(c.sounds.count)")
        LabeledContent("TTS", value: info.tts.map { $0.voice.map { "LANGID 0x\(String($0.language, radix: 16)), gender \($0.gender)" } ?? "engine only" } ?? "none")
        LabeledContent("Balloon", value: info.balloon.map { "\($0.lines) lines, \($0.charsPerLine) chars, \($0.fontName)" } ?? "default")
        if !a.source.unavailableAnimations.isEmpty {
            LabeledContent("Unavailable", value: a.source.unavailableAnimations.keys.sorted().joined(separator: ", "))
        }
        if !info.description.isEmpty { Text(info.description).font(.caption).foregroundStyle(.secondary) }
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
