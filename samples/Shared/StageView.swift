// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI
import CharacterRuntimeCore
import CharacterRuntimeApple

/// The embedded character stage: every embedded character's current frame (nearest-neighbor, Retina-aware through SwiftUI), its word
/// balloon and the selection outline. Interaction is added by each platform (mouse or touch).
struct StageView: View {
    @ObservedObject var model: PlayerModel
    var showsSelection = true

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                StageBackgroundView(background: model.background)
                let _ = model.frameTick
                ForEach(model.entries.filter { $0.mode == .embedded }) { entry in
                    CharacterSprite(image: entry.character.image, bounds: entry.character.bounds, selected: showsSelection && entry.id == model.selectedID)
                }
                ForEach(model.entries.filter { $0.mode == .embedded && $0.character.balloon.visible }) { entry in
                    BalloonView(balloon: entry.character.balloon)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .onAppear { model.stageSize = geometry.size }
            .onChange(of: geometry.size) { _, size in model.stageSize = size }
        }
    }
}

/// One character's current frame at its position and scale.
struct CharacterSprite: View {
    let image: CGImage?
    let bounds: CGRect
    var selected: Bool
    var body: some View {
        let b = bounds
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: b.width, height: b.height)
            }
            if selected {
                Rectangle().strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: b.width, height: b.height)
            }
        }
        .frame(width: b.width, height: b.height)
        .position(x: b.midX, y: b.midY)
        .allowsHitTesting(false)
    }
}

/// A word balloon drawn from the runtime's balloon state (its wrapped, visible lines; colors from the character's balloon style).
struct BalloonView: View {
    let balloon: BalloonState
    static func color(_ colorRef: UInt32) -> Color {
        Color(red: Double(colorRef & 0xFF) / 255, green: Double((colorRef >> 8) & 0xFF) / 255, blue: Double((colorRef >> 16) & 0xFF) / 255)
    }
    var body: some View {
        let style = balloon.style
        let lines = balloon.visibleLines.isEmpty ? [" "] : balloon.visibleLines
        let size = max(10, CGFloat(abs(style.fontHeight)) * 0.9)
        let thought = balloon.kind == .thought
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.custom(style.fontName, size: size).weight(style.fontWeight >= 600 ? .bold : .regular))
                    .foregroundColor(Self.color(style.foreColor)).lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: thought ? 14 : 6).fill(Self.color(style.backColor)))
        .overlay(RoundedRectangle(cornerRadius: thought ? 14 : 6).stroke(Self.color(style.borderColor), lineWidth: 1))
        .fixedSize()
        .alignmentGuide(.bottom) { $0[.bottom] }
        .modifier(BalloonPlacement(anchor: CGPoint(x: balloon.anchor.x, y: balloon.anchor.y)))
        .allowsHitTesting(false)
    }
}

/// Places a balloon centred above its anchor (the top centre of the character), kept on the stage.
struct BalloonPlacement: ViewModifier {
    let anchor: CGPoint
    @State private var size = CGSize.zero
    func body(content: Content) -> some View {
        content
            .background(GeometryReader { g in Color.clear.onAppear { size = g.size }.onChange(of: g.size) { _, new in size = new } })
            .position(x: max(size.width / 2 + 2, anchor.x), y: max(size.height / 2 + 2, anchor.y - size.height / 2 - 6))
    }
}

struct StageBackgroundView: View {
    let background: StageBackground
    var body: some View {
        switch background {
        case .light: Color(white: 0.96)
        case .dark: Color(white: 0.16)
        case .desktopBlue: Color(red: 0.18, green: 0.36, blue: 0.56)
        case .checkerboard:
            Canvas { context, size in
                let cell: CGFloat = 12
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.93)))
                var y: CGFloat = 0, row = 0
                while y < size.height {
                    var x: CGFloat = row % 2 == 0 ? 0 : cell
                    while x < size.width { context.fill(Path(CGRect(x: x, y: y, width: cell, height: cell)), with: .color(Color(white: 0.85))); x += cell * 2 }
                    y += cell; row += 1
                }
            }
        }
    }
}
