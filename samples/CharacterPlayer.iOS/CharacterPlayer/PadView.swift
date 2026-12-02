// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI

/// iPad: characters, animations and states in the sidebar; the stage with requests, sequence and events below it; the selected
/// character's inspector on the trailing side.
struct PadView: View {
    @ObservedObject var model: PlayerModel
    @Binding var importing: Bool
    @State private var inspector = true

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedID) {
                Section("Characters") {
                    ForEach(model.entries) { e in
                        Label(e.name, systemImage: e.character.isVisible ? "person.crop.circle" : "person.crop.circle.badge.xmark").tag(e.id)
                            .swipeActions { Button("Remove", role: .destructive) { model.remove(e) } }
                            .contextMenu {
                                Button("Open Another Instance") { model.selectedID = e.id; model.duplicateSelected() }
                                Button("Remove", role: .destructive) { model.remove(e) }
                            }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                AnimatePanel(model: model).frame(height: 360).padding(8).background(.bar)
            }
            .navigationTitle("CharacterPlayer")
            .toolbar {
                Button { importing = true } label: { Label("Open", systemImage: "plus") }
            }
        } detail: {
            GeometryReader { g in
            VStack(spacing: 0) {
                TouchStage(model: model)
                PlaybackBar(model: model).padding(6)
                Divider()
                TabView(selection: $model.bottomTab) {
                    RequestsPanel(model: model).padding(8).tabItem { Label("Requests", systemImage: "list.bullet") }.tag("requests")
                    SequencePanel(model: model).padding(8).tabItem { Label("Sequence", systemImage: "list.number") }.tag("sequence")
                    EventsPanel(model: model).padding(8).tabItem { Label("Events", systemImage: "clock") }.tag("events")
                }
                .frame(height: 300)
                // A narrow detail column (sidebar and inspector open) uses the two-line rows of the phone layout.
                .environment(\.compactLayout, g.size.width < 640)
            }
            }
            .toolbar {
                Picker("Background", selection: $model.background) {
                    ForEach(StageBackground.allCases) { Text($0.rawValue).tag($0) }
                }
                Button { inspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
            }
            .inspector(isPresented: $inspector) { InspectorPanel(model: model) }
        }
    }
}
