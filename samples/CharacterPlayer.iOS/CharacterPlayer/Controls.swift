// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI
import CharacterRuntimeCore

/// The playback controls of the selected character, sized for touch.
struct PlaybackBar: View {
    @ObservedObject var model: PlayerModel
    var body: some View {
        let _ = model.statusTick
        let paused = model.selected?.agent.isPaused == true
        HStack(spacing: 6) {
            Button { model.show() } label: { Label("Show", systemImage: "eye") }
            Button { model.hide() } label: { Label("Hide", systemImage: "eye.slash") }
            Button { model.play() } label: { Label("Play", systemImage: "play.fill") }
            Button { model.play(interrupt: true) } label: { Label("Now", systemImage: "forward.fill") }
            Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
            Menu {
                Button("Stop All") { model.stopAll() }
                Button(paused ? "Resume" : "Pause") { model.togglePause() }
                Button("Reset", role: .destructive) { model.reset() }
                Toggle("Fast Show and Hide", isOn: $model.fast)
            } label: { Label("More", systemImage: "ellipsis.circle") }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .padding(.horizontal, 8)
        .disabled(model.selected == nil)
    }
}

/// Characters as horizontally scrolling chips with add, duplicate and remove.
struct CharacterStrip: View {
    @ObservedObject var model: PlayerModel
    @Binding var importing: Bool
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button { importing = true } label: { Label("Open", systemImage: "plus") }.buttonStyle(.borderedProminent)
                ForEach(model.entries) { e in
                    Button { model.selectedID = e.id } label: {
                        Text(e.name).lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .tint(e.id == model.selectedID ? .accentColor : .secondary)
                    .contextMenu {
                        Button("Open Another Instance") { model.selectedID = e.id; model.duplicateSelected() }
                        Button("Remove", role: .destructive) { model.remove(e) }
                    }
                }
            }
            .padding(.horizontal, 8)
        }
    }
}

/// Animation and state choices with play actions (a tap selects, the buttons play).
struct AnimatePanel: View {
    @ObservedObject var model: PlayerModel
    @State private var showStates = false
    var body: some View {
        VStack(spacing: 6) {
            Picker("List", selection: $showStates) { Text("Animations").tag(false); Text("States").tag(true) }.pickerStyle(.segmented)
            if showStates {
                StateList(model: model)
                HStack {
                    Button("Play state") { model.playState() }
                    Button("State now") { model.playState(interrupt: true) }
                }.buttonStyle(.bordered).disabled(model.selectedState == nil)
            } else {
                AnimationList(model: model)
                HStack {
                    Button("Play") { model.play() }
                    Button("Play now") { model.play(interrupt: true) }
                }.buttonStyle(.bordered).disabled(model.selectedAnimation == nil)
            }
        }
    }
}
