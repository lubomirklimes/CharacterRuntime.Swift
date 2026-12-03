// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic

/// Helpers for the binder tests.
enum BT {
    static let codeEditorJson = """
        {
          "interface": "CodeEditor",
          "members": [
            { "name": "HighlightLine", "kind": "sub", "parameters": [ { "name": "Line", "type": "Long" } ] },
            { "name": "ShowHint", "kind": "sub", "optional": true,
              "parameters": [ { "name": "Message", "type": "String" }, { "name": "Seconds", "type": "Integer", "default": 5 } ] },
            { "name": "LineCount", "kind": "function", "parameters": [], "returns": "Long" },
            { "name": "CurrentLine", "kind": "property", "type": "Long", "access": "read" },
            { "name": "ReadOnly", "kind": "property", "type": "Boolean", "access": "readwrite" }
          ],
          "events": [
            { "name": "RunFinished", "parameters": [ { "name": "Success", "type": "Boolean" } ] },
            { "name": "LineChanged", "parameters": [ { "name": "Line", "type": "Long" } ] },
            { "name": "TextChanged", "parameters": [] }
          ]
        }
        """

    static var codeEditor: ScriptInterfaceDescription {
        let (description, diagnostics) = ScriptInterfaceDescription.fromJson(codeEditorJson)
        #expect(diagnostics.isEmpty)
        return description!
    }

    static let animations = ["Applause", "Blink", "Bow", "Congratulate", "Dance", "Explain", "Greet", "Land", "Laugh", "Listen", "RestPose", "Sad",
                             "Surprised", "Think", "Wave", "Count", "Waiting", "Pleased", "Search", "GetAttention", "Read", "Write", "Fly", "Hide", "Show"]

    /// An environment in which every approved example resolves.
    static var exampleEnvironment: ScriptEnvironment {
        ScriptEnvironment(
            characters: ["owl", "fox", "robot", "ada", "bit", "tutor", "bear", "bee"].map {
                ScriptCharacterDescription(id: $0, animations: animations, states: ["Speaking", "Idling", "Moving", "Hearing", "Listening", "Thinking"])
            },
            resources: [
                ScriptResourceDescription(id: "intro-audio", type: "audio/wav"), ScriptResourceDescription(id: "step1-audio", type: "audio/wav"),
                ScriptResourceDescription(id: "step2-audio", type: "audio/wav"), ScriptResourceDescription(id: "step3-audio", type: "audio/wav"),
                ScriptResourceDescription(id: "welcome-audio", type: "audio/mpeg", language: "en", durationMs: 2400),
                ScriptResourceDescription(id: "welcome-text", type: "text/plain"),
            ],
            interfaces: [codeEditor], hostCharacters: ["guide"], hostObjects: [ScriptHostObjectDescription(name: "editor", interface: "CodeEditor")])
    }

    /// All diagnostics of a script (parse and validation).
    static func diagnostics(_ body: String, _ environment: ScriptEnvironment? = nil) -> [ScriptDiagnostic] {
        let parsed = ST.parse(body)
        guard let tree = parsed.tree else { Issue.record("no tree: \(parsed.diagnostics)"); return [] }
        return CharacterScript.validate(tree, environment: environment)
    }

    static func codes(_ body: String, _ environment: ScriptEnvironment? = nil) -> [String] { diagnostics(body, environment).map(\.code) }

    /// The diagnostics of a script with the body of `Public Sub Main()`.
    static func mainCodes(_ statements: String, _ declarations: String = "", _ environment: ScriptEnvironment? = nil) -> [String] {
        codes(declarations + "\nPublic Sub Main()\n" + statements + "\nEnd Sub\n", environment)
    }

    static func found(_ body: String, _ environment: ScriptEnvironment? = nil) -> [String] {
        diagnostics(body, environment).map { "\($0.code) \($0.span.startLine):\($0.span.startColumn)" }
    }

    /// Binds a script that must have no diagnostics at all.
    static func program(_ body: String, _ environment: ScriptEnvironment? = nil, sourceLocation: SourceLocation = #_sourceLocation) -> BoundProgram {
        let parsed = ST.parse(body)
        #expect(parsed.success, "\(parsed.diagnostics)", sourceLocation: sourceLocation)
        let (program, diagnostics) = CharacterScript.bind(parsed.tree!, environment: environment ?? exampleEnvironment)
        #expect(diagnostics.isEmpty, "\(diagnostics)", sourceLocation: sourceLocation)
        return program
    }

    /// The bound statements of `Main` in a program with the given statements.
    static func mainStatements(_ statements: String, _ declarations: String = "", sourceLocation: SourceLocation = #_sourceLocation) -> [BoundStatement] {
        program(declarations + "\nPublic Sub Main()\n" + statements + "\nEnd Sub\n", sourceLocation: sourceLocation).entry("Main")!.body!.statements
    }
}
