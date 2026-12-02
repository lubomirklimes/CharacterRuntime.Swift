// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import AppKit
import SwiftUI
import CharacterRuntimeCore
import CharacterRuntimeApple

/// Desktop hosting: each desktop character is drawn in its own transparent, borderless, non-activating panel that follows the
/// character's position. Positions are global screen coordinates in points with the origin at the top-left corner of the main
/// (menu bar) screen, so characters may sit on any display, including at negative coordinates. A panel takes mouse events only while the
/// pointer is over an opaque pixel of the character, so the rest of its rectangle never blocks other applications.
@MainActor
final class DesktopHosting {
    weak var model: PlayerModel?
    /// The embedded stage's mapping to and from global top-left screen coordinates (set by the stage view).
    var stageToScreen: ((CGPoint) -> CGPoint)?
    var screenToStage: ((CGPoint) -> CGPoint)?
    private var panels: [UUID: DesktopPanel] = [:]
    static let balloonSpace: CGFloat = 160

    /// Height of the main screen, the reference for flipping between AppKit's bottom-left and top-left screen coordinates.
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }
    static func appKitPoint(topLeft p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: mainHeight - p.y) }
    static func topLeftPoint(appKit p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: mainHeight - p.y) }

    func move(_ entry: CharacterEntry, to mode: HostingMode) {
        guard entry.mode != mode else { return }
        let p = entry.character.position
        if mode == .desktop {
            let screen = stageToScreen?(p) ?? CGPoint(x: 200, y: 200)
            try? entry.agent.setPosition(x: screen.x, y: screen.y)
            entry.mode = .desktop
            let panel = DesktopPanel(entry: entry, hosting: self)
            panels[entry.id] = panel
            panel.refresh()
            panel.orderFrontRegardless()
        } else {
            let stage = screenToStage?(p) ?? CGPoint(x: 40, y: 40)
            close(entry)
            // Keep the character on the stage even when it was left on another display.
            let size = model?.stageSize ?? CGSize(width: 600, height: 400), b = entry.character.bounds
            try? entry.agent.setPosition(x: min(max(stage.x, 0), max(0, size.width - b.width)), y: min(max(stage.y, 0), max(0, size.height - b.height)))
            entry.mode = .embedded
        }
        model?.objectWillChange.send()
    }
    func close(_ entry: CharacterEntry) {
        panels.removeValue(forKey: entry.id)?.close()
    }
    func returnAll() { for e in model?.entries ?? [] where e.mode == .desktop { move(e, to: .embedded) } }
    func closeAll() { for p in panels.values { p.close() }; panels.removeAll() }
    func update() { for p in panels.values { p.refresh() } }
}

/// The transparent panel of one desktop character.
@MainActor
final class DesktopPanel: NSPanel {
    let entry: CharacterEntry
    unowned let hosting: DesktopHosting
    private let content: NSHostingView<DesktopCharacterView>
    private let container = DesktopContentView()
    private var dragOffset: CGPoint?
    private var dragged = false

    init(entry: CharacterEntry, hosting: DesktopHosting) {
        self.entry = entry; self.hosting = hosting
        content = NSHostingView(rootView: DesktopCharacterView(image: nil, bounds: .zero, balloon: nil, origin: .zero))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = false; level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        container.panel = self
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)
        contentView = container
        ignoresMouseEvents = true
    }
    override var canBecomeKey: Bool { false }

    /// Places the panel over the character (with room for the balloon above it) and refreshes its content.
    func refresh() {
        let c = entry.character, b = c.bounds
        let balloon = c.balloon.visible ? c.balloon : nil
        let pad = DesktopHosting.balloonSpace
        let topLeft = CGRect(x: b.minX - pad, y: b.minY - pad, width: b.width + pad * 2, height: b.height + pad)
        let origin = DesktopHosting.appKitPoint(topLeft: CGPoint(x: topLeft.minX, y: topLeft.maxY))
        let frame = CGRect(origin: origin, size: topLeft.size)
        if self.frame != frame { setFrame(frame, display: false); content.frame = container.bounds }
        content.rootView = DesktopCharacterView(image: c.image, bounds: b, balloon: balloon, origin: topLeft.origin)
        isVisible ? () : orderFrontRegardless()
        // Pixel-aware interaction: accept the mouse only over opaque character pixels (or while dragging).
        let mouse = DesktopHosting.topLeftPoint(appKit: NSEvent.mouseLocation)
        ignoresMouseEvents = dragOffset == nil && !c.hitTest(mouse)
    }

    override func mouseDown(with event: NSEvent) {
        let mouse = DesktopHosting.topLeftPoint(appKit: NSEvent.mouseLocation)
        dragOffset = CGPoint(x: mouse.x - entry.character.position.x, y: mouse.y - entry.character.position.y); dragged = false
        hosting.model?.selectedID = entry.id
    }
    override func mouseDragged(with event: NSEvent) {
        guard let offset = dragOffset else { return }
        let mouse = DesktopHosting.topLeftPoint(appKit: NSEvent.mouseLocation)
        dragged = true
        try? entry.agent.setPosition(x: (mouse.x - offset.x).rounded(), y: (mouse.y - offset.y).rounded())
    }
    override func mouseUp(with event: NSEvent) { dragOffset = nil }
    override func rightMouseDown(with event: NSEvent) {
        hosting.model?.selectedID = entry.id
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Return to Stage") { [weak self] in guard let self else { return }; self.hosting.move(self.entry, to: .embedded) })
        menu.addItem(ClosureMenuItem("Stop") { [weak self] in self?.entry.agent.activeRequest?.cancel() })
        menu.addItem(ClosureMenuItem("Hide") { [weak self] in _ = try? self?.entry.agent.hide() })
        menu.addItem(.separator())
        for state in entry.character.states.map(\.name).prefix(20) {
            menu.addItem(ClosureMenuItem("Play \(state)") { [weak self] in
                guard let self, let model = self.hosting.model, let r = try? self.entry.agent.playState(state) else { return }
                model.track(r, self.entry)
            })
        }
        NSMenu.popUpContextMenu(menu, with: event, for: container)
    }
}

/// The panel's content view: it takes every mouse event of the panel (the SwiftUI content only draws).
final class DesktopContentView: NSView {
    weak var panel: DesktopPanel?
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { panel?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { panel?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { panel?.mouseUp(with: event) }
    override func rightMouseDown(with event: NSEvent) { panel?.rightMouseDown(with: event) }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let action_: () -> Void
    init(_ title: String, _ action: @escaping () -> Void) {
        action_ = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func run() { action_() }
}

/// The content of a desktop panel: the character and its balloon in panel coordinates.
struct DesktopCharacterView: View {
    let image: CGImage?
    let bounds: CGRect
    let balloon: BalloonState?
    let origin: CGPoint
    var shifted: BalloonState? {
        guard var b = balloon else { return nil }
        b.anchor = AgentPoint(x: b.anchor.x - origin.x, y: b.anchor.y - origin.y)
        return b
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            CharacterSprite(image: image, bounds: bounds.offsetBy(dx: -origin.x, dy: -origin.y), selected: false)
            if let b = shifted { BalloonView(balloon: b) }
        }
    }
}
