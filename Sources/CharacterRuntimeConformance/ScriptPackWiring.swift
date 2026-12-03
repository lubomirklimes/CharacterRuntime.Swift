// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import CharacterRuntimePack
import CharacterRuntimeScriptPack

/// Wires the CharacterRuntimeScriptPack bridge's script checker (CharacterPack.md §12.2) into the `pack-validate` fixtures: the
/// initial value of `PackKinds.makeScriptChecker`.
enum ScriptPackWiring {
    static let makeScriptChecker: (PackVersion) -> PackScriptChecker = { ScriptPackChecker(supportedVersion: $0) }
}
