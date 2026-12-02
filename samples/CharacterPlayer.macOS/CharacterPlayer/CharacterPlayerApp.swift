// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI
import AppKit

@main
struct CharacterPlayerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = PlayerModel()

    var body: some Scene {
        Window("CharacterPlayer", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 980, minHeight: 620)
                .onAppear {
                    delegate.model = model
                    // Files named in CHARACTERPLAYER_FILES (colon-separated) and files opened before the window existed load at start.
                    let env = ProcessInfo.processInfo.environment["CHARACTERPLAYER_FILES"] ?? ""
                    let files = env.split(separator: ":").map { URL(fileURLWithPath: String($0)) } + delegate.pending
                    delegate.pending = []
                    if !files.isEmpty { Task { await model.load(urls: files) } }
                }
        }
        .defaultSize(width: 1320, height: 820)
        .commands { PlayerCommands(model: model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: PlayerModel?
    var pending: [URL] = []
    /// Character files opened from the Finder or dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        let acs = urls.filter { $0.pathExtension.lowercased() == "acs" }
        MainActor.assumeIsolated {
            if let model { Task { await model.load(urls: acs) } } else { pending += acs }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    /// Every desktop character window closes and every character is released when the application exits.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.desktop.closeAll(); model?.removeAll(); model?.host.dispose() }
    }
}

struct PlayerCommands: Commands {
    @ObservedObject var model: PlayerModel
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Character…") { model.openPanel() }.keyboardShortcut("o")
            Button("Open Another Instance") { model.duplicateSelected() }.keyboardShortcut("d").disabled(model.selected == nil)
        }
        CommandMenu("Character") {
            Button("Show") { model.show() }.keyboardShortcut(.init("7"), modifiers: [.command])
            Button("Hide") { model.hide() }.keyboardShortcut(.init("8"), modifiers: [.command])
            Toggle("Fast Show and Hide", isOn: $model.fast)
            Divider()
            Button("Play") { model.play() }.keyboardShortcut("p", modifiers: [.command])
            Button("Play Now (Interrupt)") { model.play(interrupt: true) }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Play State") { model.playState() }.keyboardShortcut("y", modifiers: [.command])
            Button("Stop") { model.stop() }.keyboardShortcut(.escape, modifiers: [])
            Button("Stop All") { model.stopAll() }.keyboardShortcut(.escape, modifiers: [.shift])
            Button("Pause or Resume") { model.togglePause() }.keyboardShortcut("u", modifiers: [.command])
            Button("Reset") { model.reset() }
            Divider()
            Button(model.selected?.mode == .desktop ? "Return to Stage" : "Move to Desktop") { model.toggleDesktop() }
                .keyboardShortcut("k", modifiers: [.command]).disabled(model.selected == nil)
            Button("Return All to Stage") { model.desktop.returnAll() }
            Divider()
            Button("Remove") { if let e = model.selected { model.remove(e) } }.keyboardShortcut(.delete, modifiers: [.command]).disabled(model.selected == nil)
        }
    }
}
