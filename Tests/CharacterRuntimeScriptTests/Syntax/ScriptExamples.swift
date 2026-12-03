// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// The approved CharacterScript examples, read from the conformance submodule (conformance/examples/script/*.charscript).

import Foundation

enum ScriptExamples {
    /// The examples directory (…/Tests/CharacterRuntimeScriptTests/Syntax/<file> → four levels up, then conformance/examples/script).
    static let directory: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("conformance/examples/script")
    }()

    /// (file name, text) in ordinal order of the names.
    static let all: [(name: String, text: String)] = {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".charscript") }.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }.map { name in
            (name, (try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? "")
        }
    }()
}
