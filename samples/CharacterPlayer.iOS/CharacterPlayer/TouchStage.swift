// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CharacterRuntimeCore

/// The character stage with touch interaction: tap a character to select it, tap the stage to walk the selected character there, drag a
/// character to place it, and touch and hold to gesture toward that point. Dragging starts only on a character's drawn pixels, so the
/// stage never captures scrolling or navigation gestures elsewhere. Characters can also be dropped onto the stage as files (iPad).
struct TouchStage: View {
    @ObservedObject var model: PlayerModel
    @State private var dropTargeted = false
    var body: some View {
        ZStack {
            StageView(model: model)
            TouchSurface(model: model)
            if model.entries.isEmpty {
                Text("Open ACS characters to start").foregroundStyle(.secondary)
            }
            if dropTargeted { Rectangle().stroke(Color.accentColor, lineWidth: 3) }
        }
        .onDrop(of: [.fileURL, .data], isTargeted: $dropTargeted) { providers in
            for p in providers {
                let name = p.suggestedName ?? "Dropped character"
                _ = p.loadDataRepresentation(forTypeIdentifier: UTType.data.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in model.load(bytes: [UInt8](data), fileName: name.hasSuffix(".acs") ? name : name + ".acs") }
                }
            }
            return true
        }
    }
}

struct TouchSurface: UIViewRepresentable {
    @ObservedObject var model: PlayerModel
    func makeUIView(context: Context) -> SurfaceView { let v = SurfaceView(); v.model = model; return v }
    func updateUIView(_ view: SurfaceView, context: Context) { view.model = model }

    final class SurfaceView: UIView, UIGestureRecognizerDelegate {
        weak var model: PlayerModel?
        private var drag: (entry: CharacterEntry, offset: CGPoint)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            pan.delegate = self; hold.minimumPressDuration = 0.45
            tap.require(toFail: hold)
            for g in [tap, pan, hold] { addGestureRecognizer(g) }
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        func entry(at p: CGPoint) -> CharacterEntry? {
            MainActor.assumeIsolated { model?.entries.last { $0.mode == .embedded && $0.character.isVisible && $0.character.hitTest(p) } }
        }
        /// A pan begins only on a character, so other drags (sheets, scrolling, navigation) are not captured.
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g is UIPanGestureRecognizer else { return true }
            return entry(at: g.location(in: self)) != nil
        }
        @objc func tapped(_ g: UITapGestureRecognizer) {
            let p = g.location(in: self)
            MainActor.assumeIsolated {
                if let e = entry(at: p) { model?.selectedID = e.id } else { model?.moveTo(p) }
            }
        }
        @objc func panned(_ g: UIPanGestureRecognizer) {
            let p = g.location(in: self)
            MainActor.assumeIsolated {
                switch g.state {
                case .began:
                    if let e = entry(at: p) {
                        model?.selectedID = e.id
                        drag = (e, CGPoint(x: p.x - e.character.position.x, y: p.y - e.character.position.y))
                    }
                case .changed:
                    if let d = drag { model?.place(CGPoint(x: (p.x - d.offset.x).rounded(), y: (p.y - d.offset.y).rounded()), entry: d.entry) }
                default: drag = nil
                }
            }
        }
        @objc func held(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began else { return }
            let p = g.location(in: self)
            MainActor.assumeIsolated { model?.gesture(at: p) }
        }
    }
}
