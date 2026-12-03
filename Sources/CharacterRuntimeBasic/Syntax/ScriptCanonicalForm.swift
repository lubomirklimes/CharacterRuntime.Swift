// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A value of the canonical model of Conformance.md §3: null, boolean, 64-bit integer, string, list or object (keys sorted by UTF-16
/// code unit order when serialized).
public indirect enum ScriptCanonicalValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int64)
    case string(String)
    case list([ScriptCanonicalValue])
    case object([String: ScriptCanonicalValue])

    /// The canonical serialization of Conformance.md §3.2 (UTF-8 text without insignificant whitespace).
    public var json: String { var out = [UInt8](); ScriptCanonicalForm.write(&out, self); return String(decoding: out, as: UTF8.self) }
}

/// The canonical form of a syntax tree (CharacterScript.md §16.1): every node becomes an object with `kind` (the `ScriptSyntaxKind`
/// name), `line` and `column` (the start of its first token), `id` (statement and clause kinds only: the statement id, null outside
/// procedures) and the members of its kind. Trivia and punctuation are omitted; keywords are in canonical spelling; names as written;
/// floating literals as their source text.
package enum ScriptCanonicalForm {
    package static func of(_ node: ScriptNode) -> ScriptCanonicalValue {
        var members: [String: ScriptCanonicalValue] = [:]
        node.addCanonical(&members)
        members["kind"] = .string(node.kind.name)
        let span = node.span
        members["line"] = .int(Int64(span.startLine))
        members["column"] = .int(Int64(span.startColumn))
        if node.isStatement { members["id"] = node.statementId < 0 ? .null : .int(Int64(node.statementId)) }
        return .object(members)
    }

    static func node(_ node: ScriptNode?) -> ScriptCanonicalValue { node.map(of) ?? .null }
    static func nodes(_ nodes: [ScriptNode]) -> ScriptCanonicalValue { .list(nodes.map(of)) }
    static func name(_ token: ScriptToken?) -> ScriptCanonicalValue { token.map { .string($0.canonicalText) } ?? .null }
    static func text(_ token: ScriptToken?) -> ScriptCanonicalValue { token.map { .string($0.text) } ?? .null }
    static func bounds(_ bounds: [ArrayBound]?) -> ScriptCanonicalValue { bounds.map { nodes($0) } ?? .null }

    /// Operator text in the canonical form: symbols as written, word operators in canonical keyword spelling.
    static func operatorText(_ op: ScriptToken) -> ScriptCanonicalValue { .string(op.isKeyword ? op.canonicalText : op.text) }

    static func write(_ out: inout [UInt8], _ value: ScriptCanonicalValue) {
        switch value {
        case .null: out += Array("null".utf8)
        case .bool(let b): out += Array((b ? "true" : "false").utf8)
        case .int(let n): out += Array(String(n).utf8)
        case .string(let s): writeString(&out, s)
        case .list(let items):
            out.append(UInt8(ascii: "["))
            for (i, item) in items.enumerated() { if i > 0 { out.append(UInt8(ascii: ",")) }; write(&out, item) }
            out.append(UInt8(ascii: "]"))
        case .object(let map):
            out.append(UInt8(ascii: "{"))
            for (i, key) in map.keys.sorted(by: ASCII.ordinalLess).enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                writeString(&out, key); out.append(UInt8(ascii: ":")); write(&out, map[key]!)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    static func writeString(_ out: inout [UInt8], _ s: String) {
        out.append(UInt8(ascii: "\""))
        let hex = Array("0123456789abcdef".utf8)
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out += [0x5C, 0x22]
            case 0x5C: out += [0x5C, 0x5C]
            case 0..<0x20: out += Array("\\u00".utf8); out.append(hex[Int(scalar.value >> 4)]); out.append(hex[Int(scalar.value & 15)])
            default: out += Array(String(scalar).utf8)
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}
