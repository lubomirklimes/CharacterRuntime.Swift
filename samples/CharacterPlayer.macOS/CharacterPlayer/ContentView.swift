// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CharacterRuntimeCore
import CharacterRuntimeApple

struct ContentView: View {
    @ObservedObject var model: PlayerModel
    @State private var showInspector = true
    @State private var dropTargeted = false

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
        } detail: {
            VSplitView {
                ZStack {
                    StageView(model: model)
                    MouseSurface(model: model)
                    if model.entries.isEmpty {
                        Text("Open or drop ACS characters (⌘O)").foregroundStyle(.secondary)
                    }
                    if dropTargeted { Rectangle().stroke(Color.accentColor, lineWidth: 3) }
                }
                .frame(minHeight: 240)
                .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                    for p in providers {
                        _ = p.loadObject(ofClass: URL.self) { url, _ in
                            if let url { Task { @MainActor in await model.load(urls: [url]) } }
                        }
                    }
                    return true
                }
                TabView(selection: $model.bottomTab) {
                    RequestsPanel(model: model).padding(6).tabItem { Text("Requests") }.tag("requests")
                    SequencePanel(model: model).padding(6).tabItem { Text("Sequence") }.tag("sequence")
                    EventsPanel(model: model).padding(6).tabItem { Text("Events") }.tag("events")
                }
                .frame(minHeight: 160, idealHeight: 240)
            }
            .inspector(isPresented: $showInspector) {
                InspectorPanel(model: model).inspectorColumnWidth(min: 300, ideal: 340, max: 440)
            }
        }
        .toolbar { toolbar }
        .alert("CharacterPlayer", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.openPanel() } label: { Label("Open", systemImage: "folder") }.help("Open ACS characters (2.x or 1.5); several files may be selected")
            Button { if let e = model.selected { model.remove(e) } } label: { Label("Remove", systemImage: "trash") }
                .help("Remove the selected character").disabled(model.selected == nil)
        }
        ToolbarItemGroup(placement: .principal) {
            ControlGroup {
                Button("Show") { model.show() }.help("Show the selected character")
                Button("Hide") { model.hide() }.help("Hide the selected character")
            }
            Toggle("Fast", isOn: $model.fast).toggleStyle(.checkbox).help("Show and Hide without the Showing/Hiding animation")
            ControlGroup {
                Button("Play") { model.play() }.help("Queue the selected animation")
                Button("Interrupt") { model.play(interrupt: true) }.help("Play the selected animation now: the running request leaves through its exit branch and the queue is cancelled")
                Button("State") { model.playState() }.help("Queue one usable animation of the selected state")
            }
            ControlGroup {
                Button("Stop") { model.stop() }.help("Cancel the running request gracefully")
                Button("Stop All") { model.stopAll() }.help("Cancel every request except Show and Hide")
                Button(model.selected?.agent.isPaused == true ? "Resume" : "Pause") { model.togglePause() }
                Button("Reset") { model.reset() }.help("Cancel every request immediately (no exit path)")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.toggleDesktop() } label: {
                Label(model.selected?.mode == .desktop ? "Return to Stage" : "Desktop", systemImage: model.selected?.mode == .desktop ? "rectangle.inset.filled" : "macwindow.on.rectangle")
            }.help("Move the selected character between the stage and the desktop").disabled(model.selected == nil)
            Picker("Background", selection: $model.background) {
                ForEach(StageBackground.allCases) { Text($0.rawValue).tag($0) }
            }.help("Stage background")
            Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
        }
    }
}

struct Sidebar: View {
    @ObservedObject var model: PlayerModel
    var body: some View {
        VSplitView {
            VStack(alignment: .leading, spacing: 2) {
                Text("Characters (\(model.entries.count))").font(.headline).padding(.horizontal, 8).padding(.top, 6)
                List(model.entries, selection: $model.selectedID) { e in
                    HStack {
                        Text(e.name).lineLimit(1)
                        Spacer()
                        if e.mode == .desktop { Image(systemName: "macwindow").foregroundStyle(.secondary).help("On the desktop") }
                        if !e.character.isVisible { Image(systemName: "eye.slash").foregroundStyle(.secondary).help("Hidden") }
                    }
                    .tag(e.id)
                    .contextMenu {
                        Button("Open Another Instance") { model.selectedID = e.id; model.duplicateSelected() }
                        Button(e.mode == .desktop ? "Return to Stage" : "Move to Desktop") { model.selectedID = e.id; model.toggleDesktop() }
                        Button("Remove") { model.remove(e) }
                    }
                }
            }
            .frame(minHeight: 100, idealHeight: 150)
            VStack(alignment: .leading, spacing: 2) {
                Text("Animations").font(.headline).padding(.horizontal, 8).padding(.top, 6)
                AnimationList(model: model).padding(.horizontal, 6)
            }
            .frame(minHeight: 160)
            VStack(alignment: .leading, spacing: 2) {
                Text("States").font(.headline).padding(.horizontal, 8).padding(.top, 6)
                StateList(model: model)
            }
            .frame(minHeight: 100, idealHeight: 160)
        }
    }
}

extension PlayerModel {
    /// The standard open panel for character files.
    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.acsCharacter]
        panel.allowsMultipleSelection = true
        panel.message = "Choose ACS characters (version 2.x or 1.5)."
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await load(urls: urls) }
    }
    func toggleDesktop() {
        guard let e = selected else { return }
        desktop.move(e, to: e.mode == .desktop ? .embedded : .desktop)
    }
}

/// Mouse interaction with the embedded stage: drag a character to place it, click the stage to walk the selected character there,
/// secondary-click to gesture toward a point. Hit testing uses the drawn pixels, so transparent parts of a character do not catch clicks.
struct MouseSurface: NSViewRepresentable {
    @ObservedObject var model: PlayerModel
    func makeNSView(context: Context) -> SurfaceView {
        let view = SurfaceView(); view.model = model
        return view
    }
    func updateNSView(_ view: SurfaceView, context: Context) { view.model = model }

    final class SurfaceView: NSView {
        weak var model: PlayerModel?
        private var dragging: (entry: CharacterEntry, offset: CGPoint)?
        private var moved = false
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            MainActor.assumeIsolated {
                model?.desktop.stageToScreen = { [weak self] p in self?.screen(p) ?? p }
                model?.desktop.screenToStage = { [weak self] p in self?.stage(p) ?? p }
            }
        }
        /// Stage (view) point → global top-left screen point.
        func screen(_ p: CGPoint) -> CGPoint {
            guard let window else { return p }
            let inWindow = convert(p, to: nil)
            return MainActor.assumeIsolated { DesktopHosting.topLeftPoint(appKit: window.convertPoint(toScreen: inWindow)) }
        }
        func stage(_ p: CGPoint) -> CGPoint {
            guard let window else { return p }
            let appKit = MainActor.assumeIsolated { DesktopHosting.appKitPoint(topLeft: p) }
            return convert(window.convertPoint(fromScreen: appKit), from: nil)
        }
        func entry(at p: CGPoint) -> CharacterEntry? {
            MainActor.assumeIsolated { model?.entries.last { $0.mode == .embedded && $0.character.isVisible && $0.character.hitTest(p) } }
        }
        override func mouseDown(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            moved = false
            MainActor.assumeIsolated {
                if let e = entry(at: p) {
                    model?.selectedID = e.id
                    dragging = (e, CGPoint(x: p.x - e.character.position.x, y: p.y - e.character.position.y))
                } else { dragging = nil }
            }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let d = dragging else { return }
            let p = convert(event.locationInWindow, from: nil)
            moved = true
            MainActor.assumeIsolated { model?.place(CGPoint(x: (p.x - d.offset.x).rounded(), y: (p.y - d.offset.y).rounded()), entry: d.entry) }
        }
        override func mouseUp(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            defer { dragging = nil }
            if dragging == nil && !moved { MainActor.assumeIsolated { model?.moveTo(p) } }
        }
        override func rightMouseDown(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            MainActor.assumeIsolated { model?.gesture(at: p) }
        }
    }
}
