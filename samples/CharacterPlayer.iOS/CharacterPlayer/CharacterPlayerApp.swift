// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import SwiftUI

@main
struct CharacterPlayerApp: App {
    @StateObject private var model = PlayerModel()
    var body: some Scene {
        WindowGroup { RootView(model: model) }
    }
}

/// iPhone (compact width) and iPad (regular width) layouts over the same model.
struct RootView: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var importing = false

    var body: some View {
        Group {
            if sizeClass == .compact { PhoneView(model: model, importing: $importing) }
            else { PadView(model: model, importing: $importing) }
        }
        .environment(\.compactLayout, sizeClass == .compact)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.acsCharacter, .data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.load(urls: urls) }
            case .failure(let error): model.report("Cannot open the files: \(error.localizedDescription)")
            }
        }
        .alert("CharacterPlayer", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }
}
