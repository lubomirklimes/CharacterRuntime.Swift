// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI

/// iPhone: a large stage, the playback bar and the characters on top; one section of controls at a time below (or beside the stage in
/// landscape).
struct PhoneView: View {
    @ObservedObject var model: PlayerModel
    @Binding var importing: Bool
    @State private var section = Section.animate
    enum Section: String, CaseIterable, Identifiable {
        case animate = "film", speak = "text.bubble", sequence = "list.number", activity = "clock", character = "slider.horizontal.3"
        var id: String { rawValue }
        var title: String {
            switch self { case .animate: return "Animate"; case .speak: return "Speak"; case .sequence: return "Sequence"; case .activity: return "Activity"; case .character: return "Character" }
        }
    }

    var body: some View {
        GeometryReader { g in
            let landscape = g.size.width > g.size.height
            if landscape {
                HStack(spacing: 0) {
                    stageColumn.frame(width: g.size.width * 0.55)
                    Divider()
                    sections
                }
            } else {
                VStack(spacing: 0) {
                    stageColumn.frame(height: g.size.height * 0.48)
                    Divider()
                    sections
                }
            }
        }
    }

    var stageColumn: some View {
        VStack(spacing: 6) {
            CharacterStrip(model: model, importing: $importing).padding(.top, 4)
            TouchStage(model: model).clipShape(RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 6)
            PlaybackBar(model: model).padding(.bottom, 6)
        }
    }

    var sections: some View {
        VStack(spacing: 6) {
            Picker("Section", selection: $section) {
                ForEach(Section.allCases) { s in Image(systemName: s.rawValue).accessibilityLabel(s.title).tag(s) }
            }
            .pickerStyle(.segmented).padding(.horizontal, 8).padding(.top, 6)
            Group {
                switch section {
                case .animate: AnimatePanel(model: model)
                case .speak: SpeakPanel(model: model)
                case .sequence: SequencePanel(model: model)
                case .activity: ActivityPanel(model: model)
                case .character: InspectorPanel(model: model)
                }
            }
            .padding(.horizontal, 8)
        }
    }
}

/// Requests and events of the session.
struct ActivityPanel: View {
    @ObservedObject var model: PlayerModel
    @State private var events = false
    var body: some View {
        VStack(spacing: 6) {
            Picker("Activity", selection: $events) { Text("Requests").tag(false); Text("Events").tag(true) }.pickerStyle(.segmented)
            if events { EventsPanel(model: model) } else { RequestsPanel(model: model) }
        }
    }
}

/// The speech controls on their own, for the iPhone section bar.
struct SpeakPanel: View {
    @ObservedObject var model: PlayerModel
    @State private var text = "Hello! I am a CharacterRuntime character."
    @FocusState private var editing: Bool
    var body: some View {
        Form {
            Section {
                TextField("Speech text", text: $text, axis: .vertical).lineLimit(2...5).focused($editing)
                HStack {
                    Button("Speak") { editing = false; model.speak(text) }
                    Button("Now") { editing = false; model.speak(text, now: true) }
                    Button("Think") { editing = false; model.think(text) }
                }.buttonStyle(.bordered)
                HStack {
                    Button("Cancel speech") { model.cancelSpeech() }
                    Button("Dismiss balloon") { model.dismissBalloon() }
                }.buttonStyle(.bordered)
            }
            Section("Voice, rate, pitch and volume are in the Character section.") { EmptyView() }
        }
        .scrollDismissesKeyboard(.interactively)
    }
}
